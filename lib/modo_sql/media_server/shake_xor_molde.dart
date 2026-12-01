import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:hashlib/hashlib.dart' as hashlib;

/// Primitives and framing for the SHAKE256-XOR mold format.
class ShakeXorMolde {
  ShakeXorMolde._();

  static const marker = 'shake256-xor-v4';
  static const legacyMarker = 'shake256-xor-v3';
  static const saltLength = 64;
  static const legacyVersion = 3;
  static const legacyHeaderLength = 4 + 1 + saltLength;
  static const headerLength = legacyHeaderLength + 8 + 8;
  static const footerLength = 8;
  static const magic = [0x4d, 0x4c, 0x44, 0x58]; // MLDX
  static const version = 4;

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

  static Uint8List crearCabecera(
    Uint8List salt, {
    int formatVersion = version,
    int manifestOffset = 0,
    int manifestLength = 0,
  }) {
    if (salt.length != saltLength) {
      throw ArgumentError.value(
          salt.length, 'salt', 'debe tener $saltLength bytes');
    }
    if (formatVersion == legacyVersion) {
      return Uint8List.fromList([...magic, formatVersion, ...salt]);
    }
    if (formatVersion != version || manifestOffset < 0 || manifestLength < 0) {
      throw ArgumentError('Versión o rango de manifiesto MLDX inválido');
    }
    final header = Uint8List(headerLength)
      ..setRange(0, magic.length, magic)
      ..setRange(magic.length + 1, legacyHeaderLength, salt);
    header[magic.length] = formatVersion;
    final fields = ByteData.sublistView(header);
    fields.setUint64(legacyHeaderLength, manifestOffset, Endian.big);
    fields.setUint64(legacyHeaderLength + 8, manifestLength, Endian.big);
    return header;
  }

  static Uint8List leerSal(Uint8List header) {
    return leerCabecera(header).salt;
  }

  static int longitudCabecera(int formatVersion) {
    switch (formatVersion) {
      case legacyVersion:
        return legacyHeaderLength;
      case version:
        return headerLength;
      default:
        throw FormatException('Versión MLDX no soportada: $formatVersion');
    }
  }

  static int versionDesdePrefijo(Uint8List prefix) {
    if (prefix.length < magic.length + 1 ||
        !_same(prefix.sublist(0, magic.length), magic)) {
      throw FormatException('Prefijo MLDX inválido');
    }
    final formatVersion = prefix[magic.length];
    longitudCabecera(formatVersion);
    return formatVersion;
  }

  static MldxHeader leerCabecera(Uint8List header) {
    final formatVersion = versionDesdePrefijo(header);
    final expectedLength = longitudCabecera(formatVersion);
    if (header.length != expectedLength) {
      throw FormatException('Cabecera MLDX incompleta');
    }
    final salt = Uint8List.fromList(
      header.sublist(magic.length + 1, legacyHeaderLength),
    );
    if (formatVersion == legacyVersion) {
      return MldxHeader(
        version: formatVersion,
        salt: salt,
        manifestOffset: null,
        manifestLength: null,
      );
    }
    final fields = ByteData.sublistView(header);
    final manifestOffset = fields.getUint64(legacyHeaderLength, Endian.big);
    final manifestLength = fields.getUint64(legacyHeaderLength + 8, Endian.big);
    if (manifestOffset > 0x7fffffffffffffff ||
        manifestLength > 0x7fffffffffffffff) {
      throw FormatException('Rango de manifiesto MLDX fuera de rango');
    }
    return MldxHeader(
      version: formatVersion,
      salt: salt,
      manifestOffset: manifestOffset,
      manifestLength: manifestLength,
    );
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
    return ShakeXorFileStream._(hashlib.shake256generator(seed).iterator);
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

  /// Generates one independent SHAKE output for a random-access file block.
  static Uint8List xorIndexedBlock({
    required Uint8List key,
    required Uint8List salt,
    required int fileIndex,
    required int blockIndex,
    required Uint8List input,
  }) {
    _validarKeySalt(key, salt);
    if (fileIndex < 0 || blockIndex < 0) {
      throw ArgumentError('Índice de archivo o bloque MLDX inválido');
    }
    final seed = _seed(
      key: key,
      salt: salt,
      domain: 'mldx-file-block-v4',
      indexes: [fileIndex, blockIndex],
    );
    return _xor(input, _shake(seed, input.length));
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

  static Uint8List codificarManifiesto(
    List<Map<String, Object?>> files, {
    int formatVersion = version,
    bool saltInline = true,
  }) {
    final body = <String, Object?>{
      'version': formatVersion,
      'count': files.length,
      // Dónde viaja el salt de cada archivo: en claro (viejo) o solo
      // dentro de este manifiesto cifrado (nuevo).
      'saltInline': saltInline,
      'files': files,
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(body)));
  }

  static List<Map<String, Object?>> decodificarManifiesto(
    Uint8List plaintext,
  ) {
    final value = jsonDecode(utf8.decode(plaintext));
    if (value is! Map<String, dynamic> ||
        (value['version'] != legacyVersion && value['version'] != version) ||
        value['files'] is! List) {
      throw FormatException('Manifiesto MLDX inválido');
    }
    final formatVersion = value['version'] as int;
    // Manifiestos viejos no traen el campo: el salt iba en claro.
    final saltInline = value['saltInline'] != false;
    final files = (value['files'] as List).map((entry) {
      if (entry is! Map<String, dynamic>) {
        throw FormatException('Entrada de archivo MLDX inválida');
      }
      final index = entry['index'];
      final name = entry['name'];
      final offset = entry['offset'];
      final length = entry['length'];
      final hash = entry['sha256'];
      final chunkSize = entry['chunkSize'];
      if (index is! int ||
          name is! String ||
          name.isEmpty ||
          offset is! int ||
          length is! int ||
          index < 0 ||
          offset <
              longitudCabecera(formatVersion) +
                  (formatVersion == version && saltInline ? saltLength : 0) ||
          length < 0 ||
          hash is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
        throw FormatException('Rango o hash MLDX inválido');
      }
      if (formatVersion == version) {
        final fileSalt = entry['salt'];
        if (fileSalt is! String ||
            !RegExp(r'^[0-9a-f]{128}$').hasMatch(fileSalt) ||
            entry.containsKey('tags')) {
          throw FormatException('Salt de archivo MLDX inválido');
        }
        if (name.startsWith('.prev/')) {
          if (entry['parentId'] is! int ||
              (entry['parentId'] as int) < 0 ||
              entry.containsKey('fileId')) {
            throw FormatException('ID de previa MLDX inválido');
          }
        } else if (entry['fileId'] is! int ||
            (entry['fileId'] as int) < 0 ||
            entry.containsKey('parentId')) {
          throw FormatException('ID de archivo MLDX inválido');
        }
        if (chunkSize is! int ||
            chunkSize <= 0 ||
            chunkSize > 16 * 1024 * 1024) {
          throw FormatException('Tamaño de bloque MLDX inválido');
        }
      }
      return Map<String, Object?>.from(entry);
    }).toList(growable: false);
    if (value['count'] != files.length) {
      throw FormatException('Cantidad de archivos MLDX no coincide');
    }
    if (formatVersion == version) {
      final originals = files
          .where((entry) => entry.containsKey('fileId'))
          .toList(growable: false);
      for (var i = 0; i < originals.length; i++) {
        if (originals[i]['fileId'] != i) {
          throw FormatException('IDs de archivo MLDX discontinuos');
        }
      }
      final ids = originals.map((entry) => entry['fileId'] as int).toSet();
      for (final preview
          in files.where((entry) => entry.containsKey('parentId'))) {
        if (!ids.contains(preview['parentId'])) {
          throw FormatException('ID padre de previa MLDX inexistente');
        }
      }
    }
    return files;
  }

  static void validarSaltsArchivos(
    List<Map<String, Object?>> files,
    Uint8List metadataSalt,
  ) {
    final seen = <String>{_hex(metadataSalt)};
    for (final entry in files) {
      final salt = entry['salt'];
      if (salt is! String || !seen.add(salt)) {
        throw FormatException('Salt MLDX reutilizado o inválido');
      }
    }
  }

  static void validarRangosManifiesto(
    List<Map<String, Object?>> files,
    int dataEnd, {
    int formatVersion = version,
  }) {
    // primer offset == header => NO hay salt en claro (formato nuevo).
    final saltInline = files.isEmpty
        ? false
        : files.first['offset'] != longitudCabecera(formatVersion);
    var previousEnd = longitudCabecera(formatVersion);
    for (var i = 0; i < files.length; i++) {
      final entry = files[i];
      final index = entry['index'] as int;
      final offset = entry['offset'] as int;
      final length = entry['length'] as int;
      final end = offset + length;
      final validOffset = formatVersion == version
          ? (saltInline
              ? offset - saltLength == previousEnd
              : offset == previousEnd)
          : offset >= previousEnd;
      if (index != i || !validOffset || end > dataEnd) {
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
    if (length < legacyHeaderLength + footerLength) {
      throw FormatException('Molde MLDX truncado');
    }
    final raf = file.openSync(mode: FileMode.read);
    try {
      final prefix = Uint8List.fromList(raf.readSync(magic.length + 1));
      final formatVersion = versionDesdePrefijo(prefix);
      final headerLengthForFile = longitudCabecera(formatVersion);
      if (length < headerLengthForFile) {
        throw FormatException('Cabecera MLDX incompleta');
      }
      raf.setPositionSync(0);
      final headerBytes = Uint8List.fromList(raf.readSync(headerLengthForFile));
      if (headerBytes.length != headerLengthForFile) {
        throw FormatException('Cabecera MLDX incompleta');
      }
      final header = leerCabecera(headerBytes);
      final salt = header.salt;
      if (expectedSalt != null && !_same(salt, expectedSalt)) {
        throw FormatException('El salt MLDX no coincide con el índice');
      }
      late final int manifestStart;
      late final int manifestLength;
      if (formatVersion == legacyVersion) {
        if (length < legacyHeaderLength + footerLength) {
          throw FormatException('Molde MLDX truncado');
        }
        raf.setPositionSync(length - footerLength);
        final footer = raf.readSync(footerLength);
        manifestLength = leerLongitudDesdeFooter(
          key: key,
          salt: salt,
          footer: Uint8List.fromList(footer),
        );
        manifestStart = length - footerLength - manifestLength;
      } else {
        manifestStart = header.manifestOffset!;
        manifestLength = header.manifestLength!;
      }
      if (manifestLength <= 0 ||
          manifestStart < headerLengthForFile ||
          manifestStart + manifestLength > length ||
          (formatVersion == version &&
              manifestStart + manifestLength != length)) {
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
      if ((jsonDecode(utf8.decode(clear)) as Map<String, dynamic>)['version'] !=
          formatVersion) {
        throw FormatException('Versión del manifiesto MLDX no coincide');
      }
      validarRangosManifiesto(
        files,
        manifestStart,
        formatVersion: formatVersion,
      );
      if (formatVersion == version) {
        validarSaltsArchivos(files, salt);
      }
      return files;
    } finally {
      raf.closeSync();
    }
  }

  /// Hash del molde = SHA-256 del manifiesto CIFRADO (que ya trae
  /// los hash y rangos de cada archivo). Evita releer todo el `.mld`.
  /// '' = formato viejo (sin offset de manifiesto en la cabecera).
  static Future<String> hashManifiestoArchivo(String path) async {
    final file = File(path);
    final raf = file.openSync(mode: FileMode.read);
    try {
      final prefix = raf.readSync(magic.length + 1);
      if (prefix.length < magic.length + 1) return '';
      final formatVersion = versionDesdePrefijo(prefix);
      if (formatVersion != version) return '';
      final headerLengthForFile = longitudCabecera(formatVersion);
      raf.setPositionSync(0);
      final headerBytes = raf.readSync(headerLengthForFile);
      if (headerBytes.length != headerLengthForFile) return '';
      final header = leerCabecera(headerBytes);
      final start = header.manifestOffset!;
      final length = header.manifestLength!;
      if (start < headerLengthForFile || length <= 0) return '';
      raf.setPositionSync(start);
      final bytes = raf.readSync(length);
      if (bytes.length != length) return '';
      return hashlib.sha256.convert(bytes).hex();
    } catch (_) {
      return '';
    } finally {
      raf.closeSync();
    }
  }

  static Future<String> sha256Archivo(String path) async {
    // hashlib (rápido) en vez de pointycastle: un SHA-256 por archivo.
    final digest = await hashlib.sha256.file(File(path));
    return digest.bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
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
    return hashlib.Shake256(length).convert(seed).bytes;
  }

  static String _hex(List<int> bytes) =>
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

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
  ShakeXorFileStream._(this._stream);

  final Iterator<int> _stream;
  var _nextChunkIndex = 0;
  var _started = false;

  Uint8List xorNext(Uint8List input, {required int chunkIndex}) {
    if (chunkIndex != _nextChunkIndex) {
      throw StateError(
        'chunkIndex $chunkIndex no coincide con el esperado $_nextChunkIndex',
      );
    }
    final output = Uint8List(input.length);
    for (var i = 0; i < input.length; i++) {
      if (!_stream.moveNext()) {
        throw StateError('El flujo SHAKE256 terminó inesperadamente');
      }
      output[i] = input[i] ^ _stream.current;
    }
    _started = true;
    _nextChunkIndex++;
    return output;
  }

  void seekToChunk(int chunkIndex, int chunkSize) {
    if (_started || chunkIndex < 0 || chunkSize <= 0) {
      throw StateError('No se puede posicionar el flujo SHAKE');
    }
    var remaining = chunkIndex * chunkSize;
    while (remaining > 0) {
      if (!_stream.moveNext()) {
        throw StateError('El flujo SHAKE256 terminó inesperadamente');
      }
      remaining--;
    }
    _nextChunkIndex = chunkIndex;
  }
}

class MldxHeader {
  const MldxHeader({
    required this.version,
    required this.salt,
    required this.manifestOffset,
    required this.manifestLength,
  });

  final int version;
  final Uint8List salt;
  final int? manifestOffset;
  final int? manifestLength;
}
