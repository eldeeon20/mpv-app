import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/digests/shake.dart';
import 'package:pr_app/modo_sql/media_server/claves_molde_v3.dart';
import 'package:pr_app/modo_sql/media_server/shake_xor_molde.dart';

const _chunkSize = 64 * 1024;
const _fileSize = 8 * 1024 * 1024;
const _shakeOutputSize = 8 * 1024 * 1024;
const _repetitions = 3;
const _passphrase = 'benchmark-passphrase';
const _moldName = 'benchmark-mold';
const _fileName = 'payload.bin';

typedef _Encrypt = Future<List<Uint8List>> Function(
  Uint8List key,
  List<Uint8List> chunks,
);
typedef _Decrypt = Future<Uint8List> Function(
  Uint8List key,
  List<Uint8List> encrypted,
);

void main() {
  test('benchmarks historical v2/v3 and current SHAKE-XOR MLDX modes',
      () async {
    final clear = Uint8List(_fileSize);
    final random = Random(20260601);
    for (var i = 0; i < clear.length; i++) {
      clear[i] = random.nextInt(256);
    }
    final chunks = <Uint8List>[
      for (var offset = 0; offset < clear.length; offset += _chunkSize)
        Uint8List.sublistView(
          clear,
          offset,
          offset + _chunkSize,
        ),
    ];

    final legacySalt = Uint8List.fromList(
      List<int>.generate(16, (index) => index),
    );
    final shakeSalt = Uint8List.fromList(
      List<int>.generate(ShakeXorMolde.saltLength, (index) => index),
    );
    final ring = Uint8List.fromList(
      List<int>.generate(64, (index) => (index * 7) & 0xff),
    );

    final results = <_BenchmarkResult>[
      await _benchmark(
        name: 'v2 PBKDF2 + AES-GCM',
        clear: clear,
        chunks: chunks,
        deriveKey: () => _deriveV2(legacySalt),
        encrypt: _encryptGcm,
        decrypt: _decryptGcm,
      ),
      await _benchmark(
        name: 'v3 Argon2id + HKDF + AES-GCM',
        clear: clear,
        chunks: chunks,
        deriveKey: () => _deriveV3(legacySalt),
        encrypt: _encryptGcm,
        decrypt: _decryptGcm,
      ),
      await _benchmark(
        name: ShakeXorMolde.marker,
        clear: clear,
        chunks: chunks,
        deriveKey: () => ClavesMoldeV3.derivarMaestra(
          clave: _passphrase,
          anillo: ring,
          salHex: _hex(shakeSalt),
        ),
        encrypt: (key, input) => _encryptShake(
          key: key,
          salt: shakeSalt,
          chunks: input,
        ),
        decrypt: (key, encrypted) => _decryptShake(
          key: key,
          salt: shakeSalt,
          encrypted: encrypted,
        ),
      ),
    ];

    print(
      'MLDX benchmark: ${_fileSize ~/ (1024 * 1024)} MiB, '
      '${_chunkSize ~/ 1024} KiB chunks, $_repetitions repetitions',
    );
    print('Mode | key derivation enc/dec | encrypt median | decrypt median');
    for (final result in results) {
      print(
        '${result.name} | '
        '${_ms(result.deriveEncryptUs)}/${_ms(result.deriveDecryptUs)} ms | '
        '${_ms(result.encryptUs)} ms | ${_ms(result.decryptUs)} ms',
      );
    }

    final shakeOutputResults = <_ShakeOutputResult>[
      for (final requestSize in [4 * 1024, 64 * 1024])
        await _benchmarkShakeOutput(requestSize),
    ];
    expect(
      shakeOutputResults[1].output,
      shakeOutputResults[0].output,
      reason: 'Different request sizes must produce the same SHAKE stream',
    );
    print(
      'SHAKE256 output generation: '
      '${_shakeOutputSize ~/ (1024 * 1024)} MiB requested incrementally',
    );
    print('Request size | calls | median | throughput');
    for (final result in shakeOutputResults) {
      print(
        '${result.requestSize ~/ 1024} KiB | ${result.calls} | '
        '${_ms(result.medianUs)} ms | '
        '${_mibPerSecond(_shakeOutputSize, result.medianUs)} MiB/s',
      );
    }
  });
}

Future<_ShakeOutputResult> _benchmarkShakeOutput(int requestSize) async {
  final seed = utf8.encode('mldx-shake-output-throughput');
  final times = <int>[];
  Uint8List? output;
  final calls = _shakeOutputSize ~/ requestSize;

  for (var repetition = 0; repetition < _repetitions; repetition++) {
    final digest = SHAKEDigest(256)..update(seed, 0, seed.length);
    final currentOutput = Uint8List(_shakeOutputSize);
    final watch = Stopwatch()..start();
    for (var offset = 0; offset < _shakeOutputSize; offset += requestSize) {
      digest.doOutput(currentOutput, offset, requestSize);
    }
    watch.stop();
    times.add(watch.elapsedMicroseconds);
    output = currentOutput;
  }

  return _ShakeOutputResult(
    requestSize: requestSize,
    calls: calls,
    medianUs: _median(times),
    output: output!,
  );
}

Future<_BenchmarkResult> _benchmark({
  required String name,
  required Uint8List clear,
  required List<Uint8List> chunks,
  required Future<Uint8List> Function() deriveKey,
  required _Encrypt encrypt,
  required _Decrypt decrypt,
}) async {
  final encryptKeyWatch = Stopwatch()..start();
  final encryptKey = await deriveKey();
  encryptKeyWatch.stop();

  final encryptTimes = <int>[];
  List<Uint8List>? encrypted;
  for (var i = 0; i < _repetitions; i++) {
    final watch = Stopwatch()..start();
    encrypted = await encrypt(encryptKey, chunks);
    watch.stop();
    encryptTimes.add(watch.elapsedMicroseconds);
  }

  final decryptKeyWatch = Stopwatch()..start();
  final decryptKey = await deriveKey();
  decryptKeyWatch.stop();

  final decryptTimes = <int>[];
  Uint8List? decrypted;
  for (var i = 0; i < _repetitions; i++) {
    final watch = Stopwatch()..start();
    decrypted = await decrypt(decryptKey, encrypted!);
    watch.stop();
    decryptTimes.add(watch.elapsedMicroseconds);
    expect(decrypted, clear, reason: '$name round-trip differs');
  }

  return _BenchmarkResult(
    name: name,
    deriveEncryptUs: encryptKeyWatch.elapsedMicroseconds,
    deriveDecryptUs: decryptKeyWatch.elapsedMicroseconds,
    encryptUs: _median(encryptTimes),
    decryptUs: _median(decryptTimes),
  );
}

Future<Uint8List> _deriveV2(Uint8List salt) async {
  final derived = await Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: 20000,
    bits: 256,
  ).deriveKey(
    secretKey: SecretKey(utf8.encode('$_passphrase|$_moldName|$_fileName')),
    nonce: salt,
  );
  return Uint8List.fromList(await derived.extractBytes());
}

Future<Uint8List> _deriveV3(Uint8List salt) async {
  final master = await Argon2id(
    parallelism: 1,
    memory: 128 * 1024,
    iterations: 2,
    hashLength: 32,
  ).deriveKey(
    secretKey: SecretKey(utf8.encode(_passphrase)),
    nonce: salt,
  );
  final fileKey = await Hkdf(
    hmac: Hmac.sha256(),
    outputLength: 32,
  ).deriveKey(
    secretKey: master,
    nonce: salt,
    info: utf8.encode('mediablock-file-v3\u0000$_moldName\u0000$_fileName'),
  );
  return Uint8List.fromList(await fileKey.extractBytes());
}

Future<List<Uint8List>> _encryptGcm(
  Uint8List key,
  List<Uint8List> chunks,
) async {
  final encrypted = <Uint8List>[];
  for (var i = 0; i < chunks.length; i++) {
    final chunkKey = await _chunkKey(key, i);
    final box = await AesGcm.with256bits().encrypt(
      chunks[i],
      secretKey: SecretKey(chunkKey),
      nonce: _nonce(i),
    );
    encrypted.add(Uint8List.fromList(box.concatenation()));
  }
  return encrypted;
}

Future<Uint8List> _decryptGcm(
  Uint8List key,
  List<Uint8List> encrypted,
) async {
  final clear = BytesBuilder(copy: false);
  for (var i = 0; i < encrypted.length; i++) {
    final chunkKey = await _chunkKey(key, i);
    final block = await AesGcm.with256bits().decrypt(
      SecretBox.fromConcatenation(
        encrypted[i],
        nonceLength: 12,
        macLength: 16,
      ),
      secretKey: SecretKey(chunkKey),
    );
    clear.add(block);
  }
  return clear.takeBytes();
}

Future<List<Uint8List>> _encryptShake({
  required Uint8List key,
  required Uint8List salt,
  required List<Uint8List> chunks,
}) {
  final stream = ShakeXorMolde.iniciarFlujoArchivo(
    key: key,
    salt: salt,
    fileIndex: 0,
    passphrase: _passphrase,
  );
  return Future.value([
    for (var i = 0; i < chunks.length; i++)
      stream.xorNext(chunks[i], chunkIndex: i),
  ]);
}

Future<Uint8List> _decryptShake({
  required Uint8List key,
  required Uint8List salt,
  required List<Uint8List> encrypted,
}) {
  final stream = ShakeXorMolde.iniciarFlujoArchivo(
    key: key,
    salt: salt,
    fileIndex: 0,
    passphrase: _passphrase,
  );
  final clear = BytesBuilder(copy: false);
  for (var i = 0; i < encrypted.length; i++) {
    clear.add(stream.xorNext(encrypted[i], chunkIndex: i));
  }
  return Future.value(clear.takeBytes());
}

Future<Uint8List> _chunkKey(Uint8List fileKey, int index) async {
  final mac = await Hmac.sha256().calculateMac(
    utf8.encode('molde-chunk|$index'),
    secretKey: SecretKey(fileKey),
  );
  return Uint8List.fromList(mac.bytes);
}

Uint8List _nonce(int index) {
  final nonce = Uint8List(12);
  ByteData.sublistView(nonce).setUint64(4, index, Endian.big);
  return nonce;
}

String _hex(Uint8List bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

int _median(List<int> values) {
  final sorted = List<int>.from(values)..sort();
  return sorted[sorted.length ~/ 2];
}

String _ms(int microseconds) => (microseconds / 1000).toStringAsFixed(2);

String _mibPerSecond(int bytes, int microseconds) =>
    (bytes / (1024 * 1024) * 1000000 / microseconds).toStringAsFixed(2);

class _BenchmarkResult {
  const _BenchmarkResult({
    required this.name,
    required this.deriveEncryptUs,
    required this.deriveDecryptUs,
    required this.encryptUs,
    required this.decryptUs,
  });

  final String name;
  final int deriveEncryptUs;
  final int deriveDecryptUs;
  final int encryptUs;
  final int decryptUs;
}

class _ShakeOutputResult {
  const _ShakeOutputResult({
    required this.requestSize,
    required this.calls,
    required this.medianUs,
    required this.output,
  });

  final int requestSize;
  final int calls;
  final int medianUs;
  final Uint8List output;
}
