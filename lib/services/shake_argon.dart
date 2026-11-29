import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:pointycastle/digests/shake.dart';

/// Genera llaves deterministas mediante SHAKE256 y Argon2id.
class ShakeArgon {
  ShakeArgon._();

  static const int minBits = 512;
  static const int maxBits = 8192;
  static const int shakeSecretLength = 1024;
  static const int saltLength = 64;
  static const int memoriaKiB = 128 * 1024;
  static const int iteraciones = 2;

  /// Deriva una llave de [bits] bits. Los mismos valores producen la misma
  /// llave; [bits] debe estar entre 512 y 8192 y ser múltiplo de 8.
  static Future<Uint8List> deriveKey({
    required String passphrase,
    required String palabraClave,
    required int bits,
  }) {
    if (passphrase.isEmpty) {
      throw ArgumentError.value(
        passphrase,
        'passphrase',
        'no puede estar vacío',
      );
    }
    if (palabraClave.isEmpty) {
      throw ArgumentError.value(
        palabraClave,
        'palabraClave',
        'no puede estar vacía',
      );
    }
    if (bits < minBits || bits > maxBits || bits % 8 != 0) {
      throw ArgumentError.value(
        bits,
        'bits',
        'debe ser múltiplo de 8 entre $minBits y $maxBits',
      );
    }

    return Isolate.run(
      () => _deriveKeyInIsolate(passphrase, palabraClave, bits),
    );
  }
}

Future<Uint8List> _deriveKeyInIsolate(
  String passphrase,
  String palabraClave,
  int bits,
) async {
  final passBytes = utf8.encode(passphrase);
  final phraseBytes = utf8.encode(palabraClave);
  final input = BytesBuilder(copy: false)
    ..add(utf8.encode('shake-argon-v1\u0000'))
    ..add(_lengthPrefix(passBytes.length))
    ..add(passBytes)
    ..add(_lengthPrefix(phraseBytes.length))
    ..add(phraseBytes);

  final material = Uint8List(
    ShakeArgon.shakeSecretLength + ShakeArgon.saltLength,
  );
  final shakeInput = input.takeBytes();
  final shake = SHAKEDigest(256)..update(shakeInput, 0, shakeInput.length);
  shake.doFinalRange(material, 0, material.length);

  final secret = Uint8List.sublistView(
    material,
    0,
    ShakeArgon.shakeSecretLength,
  );
  final salt = Uint8List.sublistView(material, ShakeArgon.shakeSecretLength);
  final derived = await Argon2id(
    parallelism: 1,
    memory: ShakeArgon.memoriaKiB,
    iterations: ShakeArgon.iteraciones,
    hashLength: bits ~/ 8,
  ).deriveKey(secretKey: SecretKey(secret), nonce: salt);
  return Uint8List.fromList(await derived.extractBytes());
}

Uint8List _lengthPrefix(int length) {
  final prefix = Uint8List(4);
  ByteData.sublistView(prefix).setUint32(0, length, Endian.big);
  return prefix;
}
