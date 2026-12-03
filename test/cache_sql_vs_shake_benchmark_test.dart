import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pr_app/modo_sql/db/caja_sql.dart';
import 'package:pr_app/modo_sql/media_server/shake_xor_molde.dart';

const _totalBytes = 8 * 1024 * 1024;
const _chunkCount = 16;
const _chunkSize = _totalBytes ~/ _chunkCount;
const _repetitions = 3;
const _passphrase = 'cache-benchmark-index-pass';
const _manifestMagic = [0x53, 0x48, 0x43, 0x48];

void main() {
  test('benchmarks SQL ChaCha20 against SHAKE cache storage', () async {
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

    final indexSalt = Uint8List.fromList(
      List<int>.generate(ShakeXorMolde.saltLength, (i) => (i * 3) & 0xff),
    );
    final keyWatch = Stopwatch()..start();
    final derivedKey = await Argon2id(
      parallelism: 1,
      memory: 128 * 1024,
      iterations: 2,
      hashLength: 32,
    ).deriveKey(
      secretKey: SecretKey(utf8.encode(_passphrase)),
      nonce: indexSalt,
    );
    keyWatch.stop();
    final shakeKey = Uint8List.fromList(await derivedKey.extractBytes());

    final sqlResult = await _benchmarkSql(
      directory: Directory('${directory.path}/sql'),
      chunks: chunks,
    );
    final shakeResult = await _benchmarkShake(
      directory: Directory('${directory.path}/shake'),
      key: shakeKey,
      chunks: chunks,
    );

    print(
      'Cache benchmark: ${_totalBytes ~/ (1024 * 1024)} MiB, '
      '$_chunkCount chunks x ${_chunkSize ~/ 1024} KiB, $_repetitions runs',
    );
    print(
      'Argon2id index-key derivation (128 MiB, excluded from I/O): '
      '${_ms(keyWatch.elapsedMicroseconds)} ms',
    );
    print('Backend | write median | read median | disk bytes');
    print(
      'SQLite ChaCha20 | ${_ms(sqlResult.writeUs)} ms | '
      '${_ms(sqlResult.readUs)} ms | ${sqlResult.diskBytes}',
    );
    print(
      'SHAKE256-XOR + encrypted metadata | '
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
  required Directory directory,
  required Uint8List key,
  required List<Uint8List> chunks,
}) async {
  await directory.create(recursive: true);
  final writeTimes = <int>[];
  final readTimes = <int>[];
  var valid = true;

  for (var run = 0; run < _repetitions; run++) {
    final writeWatch = Stopwatch()..start();
    await _writeShakeCache(directory: directory, key: key, chunks: chunks);
    writeWatch.stop();
    writeTimes.add(writeWatch.elapsedMicroseconds);

    final readWatch = Stopwatch()..start();
    final decoded = await _readShakeCache(directory: directory, key: key);
    readWatch.stop();
    readTimes.add(readWatch.elapsedMicroseconds);
    if (decoded.length != chunks.length) {
      valid = false;
      continue;
    }
    for (var i = 0; i < chunks.length; i++) {
      if (!_sameBytes(decoded[i], chunks[i])) valid = false;
    }
  }

  return _BenchmarkResult(
    writeUs: _median(writeTimes),
    readUs: _median(readTimes),
    diskBytes: await _directoryBytes(directory),
    roundTripValid: valid,
  );
}

Future<void> _writeShakeCache({
  required Directory directory,
  required Uint8List key,
  required List<Uint8List> chunks,
}) async {
  final manifestSalt = ShakeXorMolde.nuevaSal();
  final entries = <Map<String, Object>>[];
  final dataFile = File('${directory.path}/cache.data');
  final output = await dataFile.open(mode: FileMode.writeOnly);
  var offset = 0;
  try {
    for (var i = 0; i < chunks.length; i++) {
      final salt = ShakeXorMolde.nuevaSal();
      final encrypted = ShakeXorMolde.xorIndexedBlock(
        key: key,
        salt: salt,
        fileIndex: 0,
        blockIndex: i,
        input: chunks[i],
      );
      await output.writeFrom(encrypted);
      entries.add({
        'index': i,
        'offset': offset,
        'length': encrypted.length,
        'salt': _hex(salt),
        'sha256': await _sha256Hex(chunks[i]),
      });
      offset += encrypted.length;
    }
  } finally {
    await output.close();
  }

  final manifest = utf8.encode(jsonEncode({
    'version': 1,
    'entries': entries,
  }));
  final encryptedManifest = ShakeXorMolde.xorManifest(
    key: key,
    salt: manifestSalt,
    input: Uint8List.fromList(manifest),
  );
  final header = Uint8List.fromList([
    ..._manifestMagic,
    1,
    ...manifestSalt,
  ]);
  await File('${directory.path}/cache.meta').writeAsBytes(
    [...header, ...encryptedManifest],
    flush: true,
  );
}

Future<List<Uint8List>> _readShakeCache({
  required Directory directory,
  required Uint8List key,
}) async {
  final encoded = await File('${directory.path}/cache.meta').readAsBytes();
  final headerLength = _manifestMagic.length + 1 + ShakeXorMolde.saltLength;
  if (encoded.length < headerLength ||
      !_sameBytes(
        Uint8List.sublistView(encoded, 0, _manifestMagic.length),
        Uint8List.fromList(_manifestMagic),
      ) ||
      encoded[_manifestMagic.length] != 1) {
    throw const FormatException('SHAKE cache metadata header is invalid');
  }
  final saltStart = _manifestMagic.length + 1;
  final manifestSalt = Uint8List.sublistView(encoded, saltStart, headerLength);
  final manifestClear = ShakeXorMolde.xorManifest(
    key: key,
    salt: manifestSalt,
    input: Uint8List.sublistView(encoded, headerLength),
  );
  final decoded =
      jsonDecode(utf8.decode(manifestClear)) as Map<String, dynamic>;
  if (decoded['version'] != 1 || decoded['entries'] is! List) {
    throw const FormatException('SHAKE cache metadata version is invalid');
  }

  final dataFile =
      await File('${directory.path}/cache.data').open(mode: FileMode.read);
  try {
    final result = <Uint8List>[];
    final entries = decoded['entries'] as List;
    for (final rawEntry in entries) {
      final entry = rawEntry as Map<String, dynamic>;
      final index = entry['index'] as int;
      final offset = entry['offset'] as int;
      final length = entry['length'] as int;
      final expectedHash = entry['sha256'] as String;
      await dataFile.setPosition(offset);
      final encrypted = await dataFile.read(length);
      if (encrypted.length != length) {
        throw const FormatException('SHAKE cache chunk is truncated');
      }
      final clear = ShakeXorMolde.xorIndexedBlock(
        key: key,
        salt: _fromHex(entry['salt'] as String),
        fileIndex: 0,
        blockIndex: index,
        input: encrypted,
      );
      if (await _sha256Hex(clear) != expectedHash) {
        throw const FormatException('SHAKE cache chunk checksum mismatch');
      }
      result.add(clear);
    }
    return result;
  } finally {
    await dataFile.close();
  }
}

Future<String> _sha256Hex(List<int> bytes) async {
  final digest = await Sha256().hash(bytes);
  return _hex(Uint8List.fromList(digest.bytes));
}

Uint8List _fromHex(String value) {
  if (value.length != ShakeXorMolde.saltLength * 2 ||
      !RegExp(r'^[0-9a-f]{128}$').hasMatch(value)) {
    throw const FormatException('SHAKE cache salt is invalid');
  }
  return Uint8List.fromList([
    for (var i = 0; i < value.length; i += 2)
      int.parse(value.substring(i, i + 2), radix: 16),
  ]);
}

String _hex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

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
