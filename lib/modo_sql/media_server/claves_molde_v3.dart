import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:pointycastle/digests/shake.dart';

/// Derivación de claves para el formato SHAKE256-XOR del molde.
class ClavesMoldeV3 {
  ClavesMoldeV3._();

  static const marker = 'shake256-xor-v3';
  static const saltLength = 64;

  static Future<Uint8List> derivarMaestra({
    required String clave,
    required Uint8List anillo,
    required String salHex,
  }) {
    if (clave.isEmpty) {
      throw ArgumentError('mediablock: clave vacía');
    }
    if (anillo.length < 64 || anillo.length > 1024) {
      throw ArgumentError.value(
        anillo.length,
        'anillo',
        'el anillo debe medir entre 64 y 1024 bytes',
      );
    }
    return Isolate.run(() => _derivarMaestra({
          'clave': clave,
          'anillo': Uint8List.fromList(anillo),
          'sal': _salBytes(salHex),
        }));
  }

  static Future<Uint8List> derivarArchivo({
    required Uint8List claveMaestra,
    required String molde,
    required String nombre,
    required String salHex,
  }) async {
    if (claveMaestra.length < 64 || claveMaestra.length > 1024) {
      throw ArgumentError.value(
        claveMaestra.length,
        'claveMaestra',
        'debe medir entre 64 y 1024 bytes',
      );
    }
    final moldBytes = utf8.encode(molde);
    final nameBytes = utf8.encode(nombre);
    final salt = _salBytes(salHex);
    final input = BytesBuilder(copy: false)
      ..add(utf8.encode('mediablock-file-key-v3\u0000'))
      ..add(_lengthPrefix(claveMaestra.length))
      ..add(claveMaestra)
      ..add(_lengthPrefix(salt.length))
      ..add(salt)
      ..add(_lengthPrefix(moldBytes.length))
      ..add(moldBytes)
      ..add(_lengthPrefix(nameBytes.length))
      ..add(nameBytes);
    final seed = input.takeBytes();
    final key = Uint8List(claveMaestra.length);
    final shake = SHAKEDigest(256)..update(seed, 0, seed.length);
    shake.doFinalRange(key, 0, key.length);
    return key;
  }
}

List<int> _salBytes(String salHex) {
  if (salHex.length.isOdd || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(salHex)) {
    throw ArgumentError('mediablock: sal v3 inválida');
  }
  final bytes = <int>[];
  for (var i = 0; i < salHex.length; i += 2) {
    bytes.add(int.parse(salHex.substring(i, i + 2), radix: 16));
  }
  if (bytes.length != ClavesMoldeV3.saltLength) {
    throw ArgumentError(
      'mediablock: la sal v3 debe tener ${ClavesMoldeV3.saltLength} bytes',
    );
  }
  return bytes;
}

Future<Uint8List> _derivarMaestra(Map<String, Object?> message) async {
  final pass = utf8.encode(message['clave'] as String);
  final ring = message['anillo'] as Uint8List;
  final salt = (message['sal'] as List).cast<int>();
  final input = BytesBuilder(copy: false)
    ..add(utf8.encode('mediablock-master-v3\u0000'))
    ..add(_lengthPrefix(pass.length))
    ..add(pass)
    ..add(_lengthPrefix(ring.length))
    ..add(ring)
    ..add(_lengthPrefix(salt.length))
    ..add(salt);
  final seed = input.takeBytes();
  final master = Uint8List(ring.length);
  final shake = SHAKEDigest(256)..update(seed, 0, seed.length);
  shake.doFinalRange(master, 0, master.length);
  return master;
}

Uint8List _lengthPrefix(int length) {
  final prefix = Uint8List(4);
  ByteData.sublistView(prefix).setUint32(0, length, Endian.big);
  return prefix;
}
