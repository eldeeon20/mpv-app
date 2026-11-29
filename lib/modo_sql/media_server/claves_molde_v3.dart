import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:pointycastle/digests/shake.dart';

/// Derivación de claves para el formato SHAKE256-XOR del molde.
class ClavesMoldeV3 {
  ClavesMoldeV3._();

  static const marker = 'shake256-xor-v2';
  static const saltLength = 64;

  static Future<Uint8List> derivarMaestra({
    required String clave,
    required Uint8List llaveGlobal,
    required String salHex,
  }) {
    if (clave.isEmpty) {
      throw ArgumentError('mediablock: clave vacía');
    }
    if (llaveGlobal.length < 32) {
      throw ArgumentError.value(
        llaveGlobal.length,
        'llaveGlobal',
        'debe tener al menos 32 bytes',
      );
    }
    return Isolate.run(() => _derivarMaestra({
          'clave': clave,
          'llaveGlobal': Uint8List.fromList(llaveGlobal),
          'sal': _salBytes(salHex),
        }));
  }

  static Future<Uint8List> derivarArchivo({
    required Uint8List claveMaestra,
    required String molde,
    required String nombre,
    required String salHex,
  }) async {
    if (claveMaestra.length < 32) {
      throw ArgumentError.value(
        claveMaestra.length,
        'claveMaestra',
        'debe tener al menos 32 bytes',
      );
    }
    final derivada = await Hkdf(
      hmac: Hmac.sha256(),
      outputLength: 32,
    ).deriveKey(
      secretKey: SecretKey(claveMaestra),
      nonce: _salBytes(salHex),
      info: utf8.encode('mediablock-file-v2\u0000$molde\u0000$nombre'),
    );
    return Uint8List.fromList(await derivada.extractBytes());
  }
}

List<int> _salBytes(String salHex) {
  if (salHex.length.isOdd || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(salHex)) {
    throw ArgumentError('mediablock: sal v2 inválida');
  }
  final bytes = <int>[];
  for (var i = 0; i < salHex.length; i += 2) {
    bytes.add(int.parse(salHex.substring(i, i + 2), radix: 16));
  }
  if (bytes.length != ClavesMoldeV3.saltLength) {
    throw ArgumentError(
      'mediablock: la sal v2 debe tener ${ClavesMoldeV3.saltLength} bytes',
    );
  }
  return bytes;
}

Future<Uint8List> _derivarMaestra(Map<String, Object?> message) async {
  final pass = utf8.encode(message['clave'] as String);
  final globalKey = message['llaveGlobal'] as Uint8List;
  final salt = (message['sal'] as List).cast<int>();
  final input = BytesBuilder(copy: false)
    ..add(utf8.encode('mediablock-master-v2\u0000'))
    ..add(_lengthPrefix(pass.length))
    ..add(pass)
    ..add(_lengthPrefix(globalKey.length))
    ..add(globalKey)
    ..add(_lengthPrefix(salt.length))
    ..add(salt);
  final seed = input.takeBytes();
  final master = Uint8List(64);
  final shake = SHAKEDigest(256)..update(seed, 0, seed.length);
  shake.doFinalRange(master, 0, master.length);
  return master;
}

Uint8List _lengthPrefix(int length) {
  final prefix = Uint8List(4);
  ByteData.sublistView(prefix).setUint32(0, length, Endian.big);
  return prefix;
}
