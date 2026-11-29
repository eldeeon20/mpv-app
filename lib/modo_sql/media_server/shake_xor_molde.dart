import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/digests/shake.dart';

/// Primitives and framing for the SHAKE256-XOR mold format.
class ShakeXorMolde {
  ShakeXorMolde._();

  static const marker = 'shake256-xor-v3';
  static const saltLength = 64;
  static const headerLength = 4 + 1 + saltLength;
  static const footerLength = 8;
  static const magic = [0x4d, 0x4c, 0x44, 0x58]; // MLDX
  static const version = 3;

  static Uint8List nuevaSal() {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(saltLength, (_) => random.nextInt(256)),
    );
  }

  static Uint8List salDesdeHex(String hex) {
    if (hex.length != saltLength * 2 ||
        !RegExp(r'^[0-9a-fA-F]+$').hasMatch(hex)) {
      throw FormatException('Salt MLDX inválido');
    }
    return Uint8List.fromList([
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ]);
  }

  static Uint8List crearCabecera(Uint8List salt) {
    if (salt.length != saltLength) {
      throw ArgumentError.value(
          salt.length, 'salt', 'debe tener $saltLength bytes');
    }
    return Uint8List.fromList([...magic, version, ...salt]);
  }

  static Uint8List leerSal(Uint8List header) {
    if (header.length != headerLength ||
        !_same(header.sublist(0, magic.length), magic) ||
        header[magic.length] != version) {
      throw FormatException('Cabecera MLDX inválida o no soportada');
    }
    return Uint8List.fromList(header.sublist(magic.length + 1));
  }

  /// Starts one continuous SHAKE256 stream for a file.
  static ShakeXorFileStream iniciarFlujoArchivo({
    required Uint8List key,
    required Uint8List salt,
    required int fileIndex,
    required String passphrase,
  }) {
    _validarKeySalt(key, salt);
    if (passphrase.isEmpty) {
      throw ArgumentError('La pass del molde no puede estar vacía');
    }
    if (fileIndex < 0) {
      throw ArgumentError('Índice de archivo MLDX negativo');
    }
    final seed = _seed(
      key: key,
      salt: salt,
      domain: 'mldx-file-stream-v3',
      indexes: [fileIndex],
      passphrase: passphrase,
    );
    final digest = SHAKEDigest(256)..update(seed, 0, seed.length);
    return ShakeXorFileStream._(digest);
  }

  /// Gets a requested file chunk by advancing its continuous SHAKE stream.
  /// Sequential processing should reuse [iniciarFlujoArchivo] instead.
  static Uint8List xorChunk({
    required Uint8List key,
    required Uint8List salt,
    required int fileIndex,
    required int chunkIndex,
    required String passphrase,
    int chunkSize = 64 * 1024,
    required Uint8List input,
  }) {
    if (chunkIndex < 0 || chunkSize <= 0) {
      throw ArgumentError('Índice o tamaño de chunk MLDX inválido');
    }
    final stream = iniciarFlujoArchivo(
      key: key,
      salt: salt,
      fileIndex: fileIndex,
      passphrase: passphrase,
    );
    stream.seekToChunk(chunkIndex, chunkSize);
    return stream.xorNext(input, chunkIndex: chunkIndex);
  }

  /// Encrypts/decrypts the manifest with the same XOR construction.
  static Uint8List xorManifest({
    required Uint8List key,
    required Uint8List salt,
    required Uint8List input,
  }) {
    _validarKeySalt(key, salt);
    final seed = _seed(
      key: key,
      salt: salt,
      domain: 'mldx-manifest-v1',
    );
    return _xor(input, _shake(seed, input.length));
  }

  /// Encrypts/decrypts the fixed-size manifest length stored at EOF.
  static Uint8List xorManifestLength({
    required Uint8List key,
    required Uint8List salt,
    required Uint8List input,
  }) {
    _validarKeySalt(key, salt);
    if (input.length != footerLength) {
      throw ArgumentError.value(
          input.length, 'input', 'debe medir $footerLength bytes');
    }
    final seed = _seed(
      key: key,
      salt: salt,
      domain: 'mldx-manifest-length-v1',
    );
    return _xor(input, _shake(seed, footerLength));
  }

  static Uint8List codificarLongitudManifiesto(int length) {
    if (length < 0) throw ArgumentError.value(length, 'length');
    final bytes = Uint8List(footerLength);
    ByteData.sublistView(bytes).setUint64(0, length, Endian.big);
    return bytes;
  }

  static int decodificarLongitudManifiesto(Uint8List bytes) {
    if (bytes.length != footerLength) {
      throw FormatException('Longitud de manifiesto MLDX inválida');
    }
    final value = ByteData.sublistView(bytes).getUint64(0, Endian.big);
    if (value > 0x7fffffffffffffff) {
      throw FormatException('Longitud de manifiesto MLDX fuera de rango');
    }
    return value;
  }

  static Uint8List codificarManifiesto(List<Map<String, Object?>> files) {
    final body = <String, Object?>{
      'version': version,
      'count': files.length,
      'files': files,
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(body)));
  }

  static List<Map<String, Object?>> decodificarManifiesto(
    Uint8List plaintext,
  ) {
    final value = jsonDecode(utf8.decode(plaintext));
    if (value is! Map<String, dynamic> ||
        value['version'] != version ||
        value['files'] is! List) {
      throw FormatException('Manifiesto MLDX inválido');
    }
    final files = (value['files'] as List).map((entry) {
      if (entry is! Map<String, dynamic>) {
        throw FormatException('Entrada de archivo MLDX inválida');
      }
      final index = entry['index'];
      final name = entry['name'];
      final offset = entry['offset'];
      final length = entry['length'];
      final hash = entry['sha256'];
      if (index is! int ||
          name is! String ||
          name.isEmpty ||
          offset is! int ||
          length is! int ||
          index < 0 ||
          offset < headerLength ||
          length < 0 ||
          hash is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
        throw FormatException('Rango o hash MLDX inválido');
      }
      return Map<String, Object?>.from(entry);
    }).toList(growable: false);
    if (value['count'] != files.length) {
      throw FormatException('Cantidad de archivos MLDX no coincide');
    }
    return files;
  }

  static void validarRangosManifiesto(
    List<Map<String, Object?>> files,
    int dataEnd,
  ) {
    var previousEnd = headerLength;
    for (var i = 0; i < files.length; i++) {
      final entry = files[i];
      final index = entry['index'] as int;
      final offset = entry['offset'] as int;
      final length = entry['length'] as int;
      final end = offset + length;
      if (index != i || offset < previousEnd || end > dataEnd) {
        throw FormatException('Rango de archivo MLDX inválido');
      }
      previousEnd = end;
    }
  }

  static Uint8List codificarFooter({
    required Uint8List key,
    required Uint8List salt,
    required int manifestLength,
  }) {
    return xorManifestLength(
      key: key,
      salt: salt,
      input: codificarLongitudManifiesto(manifestLength),
    );
  }

  static int leerLongitudDesdeFooter({
    required Uint8List key,
    required Uint8List salt,
    required Uint8List footer,
  }) {
    return decodificarLongitudManifiesto(
      xorManifestLength(key: key, salt: salt, input: footer),
    );
  }

  static Future<List<Map<String, Object?>>> leerManifiestoArchivo({
    required String path,
    required Uint8List key,
    Uint8List? expectedSalt,
  }) async {
    final file = File(path);
    final length = await file.length();
    if (length < headerLength + footerLength) {
      throw FormatException('Molde MLDX truncado');
    }
    final raf = file.openSync(mode: FileMode.read);
    try {
      final header = raf.readSync(headerLength);
      if (header.length != headerLength) {
        throw FormatException('Cabecera MLDX incompleta');
      }
      final salt = leerSal(Uint8List.fromList(header));
      if (expectedSalt != null && !_same(salt, expectedSalt)) {
        throw FormatException('El salt MLDX no coincide con el índice');
      }
      raf.setPositionSync(length - footerLength);
      final footer = raf.readSync(footerLength);
      final manifestLength = leerLongitudDesdeFooter(
        key: key,
        salt: salt,
        footer: Uint8List.fromList(footer),
      );
      final manifestStart = length - footerLength - manifestLength;
      if (manifestLength <= 0 || manifestStart < headerLength) {
        throw FormatException('Rango de manifiesto MLDX inválido');
      }
      raf.setPositionSync(manifestStart);
      final encrypted = raf.readSync(manifestLength);
      if (encrypted.length != manifestLength) {
        throw FormatException('Manifiesto MLDX incompleto');
      }
      final clear = xorManifest(
        key: key,
        salt: salt,
        input: Uint8List.fromList(encrypted),
      );
      final files = decodificarManifiesto(clear);
      validarRangosManifiesto(files, manifestStart);
      return files;
    } finally {
      raf.closeSync();
    }
  }

  static Future<String> sha256Archivo(String path) async {
    final file = File(path).openSync(mode: FileMode.read);
    final digest = SHA256Digest();
    try {
      while (true) {
        final chunk = file.readSync(64 * 1024);
        if (chunk.isEmpty) break;
        digest.update(chunk, 0, chunk.length);
      }
      final output = Uint8List(32);
      digest.doFinal(output, 0);
      return output
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
    } finally {
      file.closeSync();
    }
  }

  static Future<String> sha256Bytes(List<int> bytes) async {
    final digest = await Sha256().hash(bytes);
    return digest.bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static Uint8List _seed({
    required Uint8List key,
    required Uint8List salt,
    required String domain,
    List<int> indexes = const [],
    String? passphrase,
  }) {
    final builder = BytesBuilder(copy: false)
      ..add(utf8.encode(domain))
      ..add([0])
      ..add(_length(key.length))
      ..add(key);
    if (passphrase != null) {
      final passBytes = utf8.encode(passphrase);
      builder
        ..add(_length(passBytes.length))
        ..add(passBytes);
    }
    builder.add(salt);
    for (final index in indexes) {
      final bytes = Uint8List(8);
      ByteData.sublistView(bytes).setUint64(0, index, Endian.big);
      builder.add(bytes);
    }
    return builder.takeBytes();
  }

  static Uint8List _length(int value) {
    final bytes = Uint8List(4);
    ByteData.sublistView(bytes).setUint32(0, value, Endian.big);
    return bytes;
  }

  static void _validarKeySalt(Uint8List key, Uint8List salt) {
    if (key.isEmpty || salt.length != saltLength) {
      throw ArgumentError('Llave o salt MLDX inválido');
    }
  }

  static Uint8List _shake(Uint8List seed, int length) {
    final output = Uint8List(length);
    final digest = SHAKEDigest(256)..update(seed, 0, seed.length);
    digest.doFinalRange(output, 0, output.length);
    return output;
  }

  static Uint8List _xor(Uint8List left, Uint8List right) {
    final output = Uint8List(left.length);
    for (var i = 0; i < left.length; i++) {
      output[i] = left[i] ^ right[i];
    }
    return output;
  }

  static bool _same(List<int> left, List<int> right) {
    if (left.length != right.length) return false;
    var difference = 0;
    for (var i = 0; i < left.length; i++) {
      difference |= left[i] ^ right[i];
    }
    return difference == 0;
  }
}

class ShakeXorFileStream {
  ShakeXorFileStream._(this._digest);

  final SHAKEDigest _digest;
  var _nextChunkIndex = 0;
  var _started = false;

  Uint8List xorNext(Uint8List input, {required int chunkIndex}) {
    if (chunkIndex != _nextChunkIndex) {
      throw StateError(
        'chunkIndex $chunkIndex no coincide con el esperado $_nextChunkIndex',
      );
    }
    final streamBytes = Uint8List(input.length);
    _digest.doOutput(streamBytes, 0, streamBytes.length);
    _started = true;
    _nextChunkIndex++;
    return ShakeXorMolde._xor(input, streamBytes);
  }

  void seekToChunk(int chunkIndex, int chunkSize) {
    if (_started || chunkIndex < 0 || chunkSize <= 0) {
      throw StateError('No se puede posicionar el flujo SHAKE');
    }
    var remaining = chunkIndex * chunkSize;
    final discard = Uint8List(min(64 * 1024, remaining));
    while (remaining > 0) {
      final length = min(discard.length, remaining);
      _digest.doOutput(discard, 0, length);
      remaining -= length;
    }
    _nextChunkIndex = chunkIndex;
  }
}
