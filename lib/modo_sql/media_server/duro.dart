import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:hashlib/hashlib.dart' as hashlib;

import 'shake_xor_molde.dart';

/// XOR por trozos con flujo SHAKE256; el salt es público y único por molde.
class Duro {
  Duro._();

  static const trozoClaro = 16 * 1024 * 1024;
  static const overhead = 0;
  static const modoV3 = ShakeXorMolde.legacyMarker;
  static const modoV4 = ShakeXorMolde.marker;
  static const _pbkdf2Vueltas = 20000;

  static String nuevaSal() {
    final r = Random.secure();
    final b =
        List<int>.generate(ShakeXorMolde.saltLength, (_) => r.nextInt(256));
    return b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
  }

  static List<int> _salBytes(String salHex) {
    final s = salHex.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
    final out = <int>[];
    for (var i = 0; i + 1 < s.length; i += 2) {
      out.add(int.parse(s.substring(i, i + 2), radix: 16));
    }
    if (out.isEmpty) {
      throw StateError('mediablock: sal del molde vacía o inválida');
    }
    return out;
  }

  /// Legacy PBKDF2 key from the mold pass; it is unrelated to the SQL pass.
  static Future<Uint8List> claveArchivo({
    required String clave,
    required String molde,
    required String nombre,
    required String salHex,
  }) async {
    if (clave.isEmpty) {
      throw ArgumentError('mediablock: clave vacía');
    }
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _pbkdf2Vueltas,
      bits: 256,
    );
    final derivada = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode('$clave|$molde|$nombre')),
      nonce: _salBytes(salHex),
    );
    return Uint8List.fromList(await derivada.extractBytes());
  }

  /// Igual que [claveArchivo] pero en HILO aparte (Isolate.run):
  /// el PBKDF2 (20k vueltas) no tranca el scroll ni la UI.
  static Future<Uint8List> claveArchivoHilo({
    required String clave,
    required String molde,
    required String nombre,
    required String salHex,
  }) {
    if (clave.isEmpty) {
      throw ArgumentError('mediablock: clave vacía');
    }
    return Isolate.run(() => _derivarHilo({
          'semilla': '$clave|$molde|$nombre',
          'sal': _salBytes(salHex),
        }));
  }

  /// Cifra en un isolate y agrega cada paquete al archivo de destino.
  /// La memoria usada queda limitada a un trozo claro y uno cifrado.
  static Future<({int bytes, String sha256})> cifrarArchivoADiscoHilo({
    required Uint8List claveArchivo,
    required String passphrase,
    required Uint8List sal,
    required int fileIndex,
    required int trozoClaro,
    required String origen,
    required String destino,
    required int tamanoEsperado,
    String modo = modoV3,
    Uint8List? salArchivo,
    SendPort? progreso,
    bool escribirSal = true,
    bool soloMemoria = false,
    SendPort? salidaCrudo,
  }) async {
    final origenAbs = File(origen).absolute.path;
    final destinoAbs = File(destino).absolute.path;
    final mismoArchivo = Platform.isWindows
        ? origenAbs.toLowerCase() == destinoAbs.toLowerCase()
        : origenAbs == destinoAbs;
    if (mismoArchivo) {
      throw ArgumentError('mediablock: origen y destino no pueden coincidir');
    }
    final r = await Isolate.run(() => _cifrarArchivoADisco({
          'clave': claveArchivo,
          'passphrase': passphrase,
          'sal': sal,
          'modo': modo,
          'salArchivo': salArchivo,
          'escribirSal': escribirSal,
          'fileIndex': fileIndex,
          'trozo': trozoClaro,
          'origen': origen,
          'destino': destino,
          'tamanoEsperado': tamanoEsperado,
          'progreso': progreso,
          'soloMemoria': soloMemoria,
          'salidaCrudo': salidaCrudo,
        }));
    return (bytes: r['bytes'] as int, sha256: r['sha256'] as String);
  }

  /// Descifra un rango en HILO aparte para no bloquear el hilo UI.
  static Future<Uint8List> descifrarRangoHilo({
    required Uint8List claveArchivo,
    required String passphrase,
    required Uint8List sal,
    required RangoCrudo rango,
  }) {
    return Isolate.run(() => _descifrarHilo({
          'clave': claveArchivo,
          'passphrase': passphrase,
          'sal': sal,
          'fileIndex': rango.fileIndex,
          'modo': rango.modo,
          'archivo': rango.archivo,
          'desde': rango.desde,
          'hasta': rango.hasta,
          'trozo': rango.trozo,
          'tamano': rango.tamano,
          'packs': [
            for (final p in rango.paquetes) [p.indice, p.bytes]
          ],
        }));
  }

  /// Clave del MOLDE (para cifrar el ÍNDICE: nombres+tags en plano no).
  static Future<Uint8List> claveMolde({
    required String clave,
    required String molde,
    required String salHex,
  }) async {
    if (clave.isEmpty) {
      throw ArgumentError('mediablock: clave vacía');
    }
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _pbkdf2Vueltas,
      bits: 256,
    );
    final derivada = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode('$clave|$molde|__molde__')),
      nonce: _salBytes(salHex),
    );
    return Uint8List.fromList(await derivada.extractBytes());
  }

  /// Igual en HILO aparte (no tranca al abrir/listar).
  static Future<Uint8List> claveMoldeHilo({
    required String clave,
    required String molde,
    required String salHex,
  }) {
    if (clave.isEmpty) {
      throw ArgumentError('mediablock: clave vacía');
    }
    return Isolate.run(() => _derivarHilo({
          'semilla': '$clave|$molde|__molde__',
          'sal': _salBytes(salHex),
        }));
  }

  /// Cifra un texto corto (nombre/tag) con nonce al azar.
  /// Sale `'v1:' + base64(nonce+ct+mac)`.
  static Future<String> cifrarTexto({
    required Uint8List claveMolde,
    required String texto,
  }) async {
    final r = Random.secure();
    final nonce =
        Uint8List.fromList(List<int>.generate(12, (_) => r.nextInt(256)));
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(texto),
      secretKey: SecretKey(claveMolde),
      nonce: nonce,
    );
    return 'v1:' + base64Encode(box.concatenation());
  }

  static Future<String> descifrarTexto({
    required Uint8List claveMolde,
    required String dato,
  }) async {
    if (!dato.startsWith('v1:')) return dato; // legacy en plano
    final raw = base64Decode(dato.substring(3));
    final claro = await AesGcm.with256bits().decrypt(
      SecretBox.fromConcatenation(
        Uint8List.fromList(raw),
        nonceLength: 12,
        macLength: 16,
      ),
      secretKey: SecretKey(claveMolde),
    );
    return utf8.decode(claro);
  }

  /// Descifra una tanda en HILO aparte (listar cientos no tranca).
  static Future<List<String>> descifrarTextosHilo({
    required Uint8List claveMolde,
    required List<String> datos,
  }) {
    return Isolate.run(() => _descifrarTextosHilo({
          'clave': claveMolde,
          'datos': datos,
        }));
  }

  static Future<Uint8List> cifrarTrozo({
    required Uint8List claveArchivo,
    required String passphrase,
    required Uint8List sal,
    required int indice,
    int chunkSize = trozoClaro,
    int fileIndex = 0,
    required Uint8List claro,
  }) async {
    return ShakeXorMolde.xorChunk(
      key: claveArchivo,
      passphrase: passphrase,
      salt: sal,
      fileIndex: fileIndex,
      chunkIndex: indice,
      chunkSize: chunkSize,
      input: claro,
    );
  }

  static Future<Uint8List> descifrarTrozo({
    required Uint8List claveArchivo,
    required String passphrase,
    required Uint8List sal,
    required int indice,
    int chunkSize = trozoClaro,
    int fileIndex = 0,
    required Uint8List paquete,
  }) async {
    return ShakeXorMolde.xorChunk(
      key: claveArchivo,
      passphrase: passphrase,
      salt: sal,
      fileIndex: fileIndex,
      chunkIndex: indice,
      chunkSize: chunkSize,
      input: paquete,
    );
  }

  static int claroDe(int indice, int tamano, int trozo) {
    final ini = indice * trozo;
    final resto = tamano - ini;
    if (resto <= 0) return 0;
    return resto < trozo ? resto : trozo;
  }

  static int offsetDe(int inicio, int indice, int trozo) {
    return inicio + indice * (trozo + overhead);
  }

  static int largoDe(int indice, int tamano, int trozo) {
    return claroDe(indice, tamano, trozo) + overhead;
  }

  static Future<Uint8List> descifrarRango({
    required Uint8List claveArchivo,
    required String passphrase,
    required Uint8List sal,
    required RangoCrudo rango,
  }) async {
    if (rango.modo != modoV3 && rango.modo != modoV4) {
      throw StateError('mediablock: modo ${rango.modo} no soportado');
    }
    final stream = rango.modo == modoV3
        ? ShakeXorMolde.iniciarFlujoArchivo(
            key: claveArchivo,
            salt: sal,
            fileIndex: rango.fileIndex,
            passphrase: passphrase,
          )
        : null;
    if (stream != null && rango.paquetes.isNotEmpty) {
      final firstIndex = rango.paquetes.first.indice;
      stream.seekToChunk(firstIndex, rango.trozo);
    }
    final want = rango.hasta - rango.desde;
    if (want < 0) {
      throw ArgumentError('mediablock: rango inverso');
    }
    final fuera = Uint8List(want);
    var offsetFuera = 0;
    var expectedIndex =
        rango.paquetes.isEmpty ? 0 : rango.paquetes.first.indice;
    for (final p in rango.paquetes) {
      if (p.indice != expectedIndex) {
        throw StateError('mediablock: índices de chunks discontinuos');
      }
      final claro = stream == null
          ? ShakeXorMolde.xorIndexedBlock(
              key: claveArchivo,
              salt: sal,
              fileIndex: rango.fileIndex,
              blockIndex: p.indice,
              input: p.bytes,
            )
          : stream.xorNext(p.bytes, chunkIndex: p.indice);
      expectedIndex++;
      final iniTrozo = p.indice * rango.trozo;
      final d = (rango.desde - iniTrozo).clamp(0, claro.length);
      var h = (rango.hasta - iniTrozo).clamp(0, claro.length);
      if (h < d) h = d;
      final largo = h - d;
      if (offsetFuera + largo > fuera.length) {
        throw StateError('mediablock: los bloques exceden el rango pedido');
      }
      fuera.setRange(offsetFuera, offsetFuera + largo, claro, d);
      offsetFuera += largo;
    }
    if (offsetFuera != want) {
      throw StateError('mediablock: rango con $offsetFuera bytes '
          '(esperaba $want)');
    }
    return fuera;
  }
}

/// Corre en el hilo aparte: sin capturas, solo el mensaje.
Future<Uint8List> _derivarHilo(Map<String, Object?> m) async {
  final pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: Duro._pbkdf2Vueltas,
    bits: 256,
  );
  final derivada = await pbkdf2.deriveKey(
    secretKey: SecretKey(utf8.encode(m['semilla'] as String)),
    nonce: (m['sal'] as List).cast<int>(),
  );
  return Uint8List.fromList(await derivada.extractBytes());
}

/// Procesa un archivo a la vez; nunca conserva la lista de paquetes cifrados.
Future<Map<String, Object?>> _cifrarArchivoADisco(
    Map<String, Object?> m) async {
  final tamanoEsperado = m['tamanoEsperado'] as int;
  final modo = m['modo'] as String;
  final fileSalt = m['salArchivo'] as Uint8List?;
  // SHA-256 del archivo ENTERO, calculado en la misma pasada del cifrado.
  final digest = hashlib.sha256.createSink();
  final progreso = m['progreso'] as SendPort?;
  final soloMemoria = m['soloMemoria'] as bool? ?? false;
  final salidaCrudo = m['salidaCrudo'] as SendPort?;
  if (modo != Duro.modoV3 && modo != Duro.modoV4) {
    throw ArgumentError.value(modo, 'modo', 'modo de cifrado no soportado');
  }
  if (modo == Duro.modoV4 &&
      (fileSalt == null || fileSalt.length != ShakeXorMolde.saltLength)) {
    throw ArgumentError('mediablock: falta el salt independiente del archivo');
  }
  final entrada = File(m['origen'] as String).openSync(mode: FileMode.read);
  RandomAccessFile? salida;
  var procesado = 0;
  try {
    RandomAccessFile? archivoSalida;
    if (!soloMemoria) {
      archivoSalida =
          File(m['destino'] as String).openSync(mode: FileMode.append);
      salida = archivoSalida;
      if (modo == Duro.modoV4 && (m['escribirSal'] as bool? ?? true)) {
        archivoSalida.writeFromSync(fileSalt!);
      }
    }
    final stream = modo == Duro.modoV3
        ? ShakeXorMolde.iniciarFlujoArchivo(
            key: m['clave'] as Uint8List,
            salt: m['sal'] as Uint8List,
            fileIndex: m['fileIndex'] as int,
            passphrase: m['passphrase'] as String,
          )
        : null;
    var indice = 0;
    while (true) {
      final trozo = entrada.readSync(m['trozo'] as int);
      if (trozo.isEmpty) break;
      digest.add(trozo);
      final paquete = stream == null
          ? ShakeXorMolde.xorIndexedBlock(
              key: m['clave'] as Uint8List,
              salt: fileSalt!,
              fileIndex: m['fileIndex'] as int,
              blockIndex: indice,
              input: trozo,
            )
          : stream.xorNext(trozo, chunkIndex: indice);
      if (soloMemoria) {
        // El hilo solo cifra: manda el paquete con suoffset relativo
        // y el llamador lo escribe directo en el rango del .mld.
        salidaCrudo?.send([procesado, paquete]);
      } else {
        archivoSalida!.writeFromSync(paquete);
      }
      procesado += trozo.length;
      indice++;
      progreso?.send(procesado);
    }
    if (procesado != tamanoEsperado) {
      throw StateError(
        'mediablock: archivo cambió mientras se leía '
        '($procesado bytes leídos, $tamanoEsperado esperados)',
      );
    }
    if (soloMemoria) salidaCrudo?.send(['fin', 0]);
    return {
      'bytes': procesado,
      'sha256': digest.digest().hex(),
    };
  } finally {
    try {
      entrada.closeSync();
    } finally {
      salida?.closeSync();
    }
  }
}

/// Corre en el hilo aparte: rearma el rango y descifra ahí.
Future<Uint8List> _descifrarHilo(Map<String, Object?> m) async {
  final packs = [
    for (final e in (m['packs'] as List))
      PaqueteCrudo((e as List)[0] as int, e[1] as Uint8List)
  ];
  return Duro.descifrarRango(
    claveArchivo: m['clave'] as Uint8List,
    passphrase: m['passphrase'] as String,
    sal: m['sal'] as Uint8List,
    rango: RangoCrudo(
      modo: m['modo'] as String,
      archivo: m['archivo'] as String,
      fileIndex: m['fileIndex'] as int,
      desde: m['desde'] as int,
      hasta: m['hasta'] as int,
      trozo: m['trozo'] as int,
      tamano: m['tamano'] as int,
      paquetes: packs,
    ),
  );
}

/// Corre en el hilo aparte: descifra textos del índice ahí.
Future<List<String>> _descifrarTextosHilo(Map<String, Object?> m) async {
  final clave = m['clave'] as Uint8List;
  final fuera = <String>[];
  for (final d in (m['datos'] as List).cast<String>()) {
    fuera.add(await Duro.descifrarTexto(claveMolde: clave, dato: d));
  }
  return fuera;
}

class PaqueteCrudo {
  final int indice;
  final Uint8List bytes;
  PaqueteCrudo(this.indice, this.bytes);
}

class RangoCrudo {
  final String modo;
  final String archivo;
  final int fileIndex;
  final int desde;
  final int hasta;
  final int trozo;
  final int tamano;
  final List<PaqueteCrudo> paquetes;
  RangoCrudo({
    required this.modo,
    required this.archivo,
    this.fileIndex = 0,
    required this.desde,
    required this.hasta,
    required this.trozo,
    required this.tamano,
    required this.paquetes,
  });
}
