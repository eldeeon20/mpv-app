import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:hashlib/hashlib.dart' as hashlib;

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
    return _derivarClaveMetadatos(
      clave: clave,
      anillo: anillo,
      salHex: salHex,
      domain: 'mediablock-master-v3\u0000',
    );
  }

  static Future<Uint8List> derivarClaveMetadatosV4({
    required String claveMolde,
    required Uint8List anillo,
    required String salMoldeHex,
  }) {
    return _derivarClaveMetadatos(
      clave: claveMolde,
      anillo: anillo,
      salHex: salMoldeHex,
      domain: 'mediablock-metadata-key-v4\u0000',
    );
  }

  static Future<Uint8List> _derivarClaveMetadatos({
    required String clave,
    required Uint8List anillo,
    required String salHex,
    required String domain,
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
          'domain': domain,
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
    return hashlib.Shake256(claveMaestra.length).convert(seed).bytes;
  }

  static Future<Uint8List> derivarClaveArchivoV4({
    required Uint8List anillo,
    required String claveMolde,
    required Uint8List salArchivo,
  }) {
    if (anillo.length < 64 || anillo.length > 1024) {
      throw ArgumentError.value(
        anillo.length,
        'anillo',
        'el anillo debe medir entre 64 y 1024 bytes',
      );
    }
    if (claveMolde.isEmpty) {
      throw ArgumentError('La pass del molde no puede estar vacía');
    }
    if (salArchivo.length != saltLength) {
      throw ArgumentError.value(
        salArchivo.length,
        'salArchivo',
        'debe medir $saltLength bytes',
      );
    }
    return Isolate.run(() {
      final passBytes = utf8.encode(claveMolde);
      final seed = BytesBuilder(copy: false)
        ..add(utf8.encode('mediablock-file-key-v4\u0000'))
        ..add(_lengthPrefix(anillo.length))
        ..add(anillo)
        ..add(_lengthPrefix(passBytes.length))
        ..add(passBytes)
        ..add(_lengthPrefix(salArchivo.length))
        ..add(salArchivo);
      return hashlib.Shake256(anillo.length).convert(seed.takeBytes()).bytes;
    });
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
    ..add(utf8.encode(message['domain'] as String))
    ..add(_lengthPrefix(pass.length))
    ..add(pass)
    ..add(_lengthPrefix(ring.length))
    ..add(ring)
    ..add(_lengthPrefix(salt.length))
    ..add(salt);
  final seed = input.takeBytes();
  return hashlib.Shake256(ring.length).convert(seed).bytes;
}

Uint8List _lengthPrefix(int length) {
  final prefix = Uint8List(4);
  ByteData.sublistView(prefix).setUint32(0, length, Endian.big);
  return prefix;
}
