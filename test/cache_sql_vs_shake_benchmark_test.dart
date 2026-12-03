import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pr_app/modo_sql/cache/shake_cache_store.dart';
import 'package:pr_app/modo_sql/db/caja_sql.dart';

const _totalBytes = 8 * 1024 * 1024;
const _chunkCount = 16;
const _chunkSize = _totalBytes ~/ _chunkCount;
const _repetitions = 3;
const _passphrase = 'cache-benchmark-index-pass';

void main() {
  test('benchmarks SQL against the production SHAKE cache backend', () async {
    final directory =
        await Directory.systemTemp.createTemp('cache_storage_benchmark_');
    addTearDown(() => directory.delete(recursive: true));

    final random = Random(20260602);
    final chunks = <Uint8List>[
      for (var chunk = 0; chunk < _chunkCount; chunk++)
        Uint8List.fromList(
          List<int>.generate(_chunkSize, (_) => random.nextInt(256)),
        ),
    ];

    final sqlResult = await _benchmarkSql(
      directory: Directory('${directory.path}/sql'),
      chunks: chunks,
    );
    final shakeDirectory = Directory('${directory.path}/shake');
    final openWatch = Stopwatch()..start();
    var store = await ShakeCacheStore.abrir(
      directorio: shakeDirectory,
      passphrase: _passphrase,
    );
    openWatch.stop();
    final shakeResult = await _benchmarkShake(
      store: store,
      directory: shakeDirectory,
      chunks: chunks,
    );
    await store.cerrar();

    final wrongPassWatch = Stopwatch()..start();
    await expectLater(
      ShakeCacheStore.abrir(
        directorio: shakeDirectory,
        passphrase: 'incorrect-index-pass',
      ),
      throwsA(isA<StateError>()),
    );
    wrongPassWatch.stop();

    final reopenWatch = Stopwatch()..start();
    store = await ShakeCacheStore.abrir(
      directorio: shakeDirectory,
      passphrase: _passphrase,
    );
    reopenWatch.stop();
    final persisted = await store.leerTrozos(
      molde: 'benchmark',
      archivo: 'payload.bin',
      indices: List.generate(_chunkCount, (index) => index),
    );
    expect(persisted.length, _chunkCount);
    for (var i = 0; i < chunks.length; i++) {
      expect(_sameBytes(persisted[i]!, chunks[i]), isTrue);
    }

    await _testEvictionAndClear(store);
    await store.cerrar();

    print(
      'Cache benchmark: ${_totalBytes ~/ (1024 * 1024)} MiB, '
      '$_chunkCount chunks x ${_chunkSize ~/ 1024} KiB, $_repetitions runs',
    );
    print(
      'SHAKE backend open + Argon2id (128 MiB): '
      '${_ms(openWatch.elapsedMicroseconds)} ms; '
      'reopen: ${_ms(reopenWatch.elapsedMicroseconds)} ms; '
      'wrong-pass rejection: ${_ms(wrongPassWatch.elapsedMicroseconds)} ms',
    );
    print('Backend | write median | read median | disk bytes');
    print(
      'SQLite ChaCha20 | ${_ms(sqlResult.writeUs)} ms | '
      '${_ms(sqlResult.readUs)} ms | ${sqlResult.diskBytes}',
    );
    print(
      'SHAKE256-XOR + authenticated records | '
      '${_ms(shakeResult.writeUs)} ms | '
      '${_ms(shakeResult.readUs)} ms | ${shakeResult.diskBytes}',
    );

    expect(sqlResult.roundTripValid, isTrue);
    expect(shakeResult.roundTripValid, isTrue);
    expect(shakeResult.diskBytes, greaterThan(0));
    expect(sqlResult.diskBytes, greaterThan(0));
  });
}

Future<_BenchmarkResult> _benchmarkSql({
  required Directory directory,
  required List<Uint8List> chunks,
}) async {
  await directory.create(recursive: true);
  final caja = CajaSql();
  await caja.abrir(
    'cache_sql_benchmark',
    carpeta: directory.path,
    clave: _passphrase,
  );
  try {
    caja.db.execute(
      'CREATE TABLE IF NOT EXISTS cache_trozos('
      'molde TEXT NOT NULL, archivo TEXT NOT NULL, indice INTEGER NOT NULL, '
      'tamano INTEGER NOT NULL, ultimo INTEGER NOT NULL, datos BLOB NOT NULL, '
      'PRIMARY KEY(molde, archivo, indice));',
    );
    final writeTimes = <int>[];
    final readTimes = <int>[];
    var valid = true;

    for (var run = 0; run < _repetitions; run++) {
      final writeWatch = Stopwatch()..start();
      for (var i = 0; i < chunks.length; i++) {
        caja.db.execute(
          'INSERT OR REPLACE INTO cache_trozos'
          '(molde, archivo, indice, tamano, ultimo, datos) '
          'VALUES (?, ?, ?, ?, ?, ?);',
          [
            'benchmark',
            'payload.bin',
            i,
            chunks[i].length,
            run,
            chunks[i],
          ],
        );
      }
      writeWatch.stop();
      writeTimes.add(writeWatch.elapsedMicroseconds);

      final readWatch = Stopwatch()..start();
      final rows = caja.db.select(
        'SELECT rowid AS id, indice, datos FROM cache_trozos '
        'WHERE molde = ? AND archivo = ? ORDER BY indice;',
        ['benchmark', 'payload.bin'],
      );
      if (rows.length != chunks.length) {
        valid = false;
        readWatch.stop();
        readTimes.add(readWatch.elapsedMicroseconds);
        continue;
      }
      final ids = <int>[];
      for (var i = 0; i < rows.length; i++) {
        final value = rows[i]['datos'];
        final data = value is Uint8List
            ? value
            : Uint8List.fromList((value as List).cast<int>());
        if (rows[i]['indice'] != i || !_sameBytes(data, chunks[i])) {
          valid = false;
        }
        ids.add(rows[i]['id'] as int);
      }
      final marks = List.filled(ids.length, '?').join(', ');
      caja.db.execute(
        'UPDATE cache_trozos SET ultimo = ? WHERE rowid IN ($marks);',
        [run, ...ids],
      );
      readWatch.stop();
      readTimes.add(readWatch.elapsedMicroseconds);
    }

    return _BenchmarkResult(
      writeUs: _median(writeTimes),
      readUs: _median(readTimes),
      diskBytes: await _directoryBytes(directory),
      roundTripValid: valid,
    );
  } finally {
    caja.cerrar();
  }
}

Future<_BenchmarkResult> _benchmarkShake({
  required ShakeCacheStore store,
  required Directory directory,
  required List<Uint8List> chunks,
}) async {
  final writeTimes = <int>[];
  final readTimes = <int>[];
  var valid = true;

  for (var run = 0; run < _repetitions; run++) {
    final writeWatch = Stopwatch()..start();
    await store.guardar(
      items: [
        for (var i = 0; i < chunks.length; i++)
          ShakeCacheItem(
            tipo: 'trozo',
            molde: 'benchmark',
            archivo: 'payload.bin',
            grupo: 'payload.bin:$i',
            indice: i,
            datos: chunks[i],
          ),
      ],
      limiteMoldeBytes: _totalBytes + 1,
      tiposLimitados: const {'trozo'},
    );
    writeWatch.stop();
    writeTimes.add(writeWatch.elapsedMicroseconds);

    final readWatch = Stopwatch()..start();
    final decoded = await store.leerTrozos(
      molde: 'benchmark',
      archivo: 'payload.bin',
      indices: List.generate(_chunkCount, (index) => index),
    );
    readWatch.stop();
    readTimes.add(readWatch.elapsedMicroseconds);
    if (decoded.length != chunks.length) {
      valid = false;
      continue;
    }
    for (var i = 0; i < chunks.length; i++) {
      if (!_sameBytes(decoded[i]!, chunks[i])) valid = false;
    }
  }

  return _BenchmarkResult(
    writeUs: _median(writeTimes),
    readUs: _median(readTimes),
    diskBytes: await _directoryBytes(directory),
    roundTripValid: valid,
  );
}

Future<void> _testEvictionAndClear(ShakeCacheStore store) async {
  const molde = 'eviction-check';
  const archivo = 'payload.bin';
  final tipo = Uint8List.fromList([1, 2, 3, 4]);
  for (var indice = 0; indice < 2; indice++) {
    if (indice != 0) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    await store.guardar(
      items: [
        ShakeCacheItem(
          tipo: 'trozo',
          molde: molde,
          archivo: archivo,
          grupo: '$archivo:$indice',
          indice: indice,
          datos: tipo,
        ),
      ],
      limiteMoldeBytes: tipo.length,
      tiposLimitados: const {'trozo'},
    );
  }
  final disponibles = await store.leerTrozos(
    molde: molde,
    archivo: archivo,
    indices: const [0, 1],
  );
  expect(disponibles.keys.toSet(), {1});
  await store.limpiar(molde: molde, tipos: const {'trozo'});
  expect(await store.bytes(molde: molde), 0);
}

bool _sameBytes(List<int> first, List<int> second) {
  if (first.length != second.length) return false;
  for (var i = 0; i < first.length; i++) {
    if (first[i] != second[i]) return false;
  }
  return true;
}

Future<int> _directoryBytes(Directory directory) async {
  var total = 0;
  await for (final entity in directory.list(recursive: true)) {
    if (entity is File) total += await entity.length();
  }
  return total;
}

int _median(List<int> values) {
  final sorted = List<int>.from(values)..sort();
  return sorted[sorted.length ~/ 2];
}

String _ms(int microseconds) => (microseconds / 1000).toStringAsFixed(2);

class _BenchmarkResult {
  const _BenchmarkResult({
    required this.writeUs,
    required this.readUs,
    required this.diskBytes,
    required this.roundTripValid,
  });

  final int writeUs;
  final int readUs;
  final int diskBytes;
  final bool roundTripValid;
}
