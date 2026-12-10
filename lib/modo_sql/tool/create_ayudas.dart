part of 'create_molde_sql.dart';

/// Helpers de crear() y pedirRango() de CreateMoldeSql, sacados
/// para achicar esos dos metodos. Mismo codigo de antes, tal cual.

class _SaltsArchivo {
  final Set<String> usados;

  _SaltsArchivo(String salInicial) : usados = <String>{salInicial.toLowerCase()};

  String nuevo() {
    while (true) {
      final value = ShakeXorMolde.nuevaSal()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      if (usados.add(value)) return value;
    }
  }
}

class _AyudasCrear {
  static Future<({String pass, Directory origen})> validar({
    required String nombre,
    required String clave,
    required String? passMolde,
    required int trozoClaro,
    required String origenDir,
  }) async {
    MediaBase.exigirNombre('molde', nombre);
    if (clave.isEmpty) {
      throw ArgumentError('mediablock: la clave no puede vacía');
    }
    final pass = passMolde ?? clave;
    if (pass.isEmpty) {
      throw ArgumentError('mediablock: la pass del molde no puede estar vacía');
    }
    if (trozoClaro <= 0 || trozoClaro > 16 * 1024 * 1024) {
      throw ArgumentError(
        'mediablock: trozoClaro debe estar entre 1 byte y 16 MiB',
      );
    }
    final origen = Directory(origenDir);
    if (!await origen.exists()) {
      throw ArgumentError('mediablock: no existe la carpeta "$origenDir"');
    }
    return (pass: pass, origen: origen);
  }

  static Future<({List<String> comunes, Map<String, List<String>> porArchivo, List<File> fuentes, String Function(File) rel, int totalBytes})> escanearFuentes({
    required Directory origen,
    required String origenDir,
    required List<String> tags,
    required Map<String, List<String>>? tagsPorArchivo,
  }) async {
    final comunes = MediaBase.sanearTags(tags);
    final porArchivo = <String, List<String>>{};
    tagsPorArchivo?.forEach((k, v) {
      porArchivo[k] = MediaBase.sanearTags(v);
    });

    final base = origen.uri.toFilePath();
    final fuentes = <File>[];
    await for (final e in origen.list(recursive: true, followLinks: false)) {
      if (e is File) fuentes.add(e);
    }
    String rel(File f) {
      var r = f.uri.toFilePath();
      if (r.startsWith(base)) r = r.substring(base.length);
      return r.replaceAll('\\', '/');
    }

    fuentes.sort((a, b) => rel(a).compareTo(rel(b)));
    if (fuentes.isEmpty) {
      throw StateError('mediablock: "$origenDir" no trae archivos');
    }
    // Total de bytes para la barra de progreso (solo metadata).
    var totalBytes = 0;
    for (final f in fuentes) {
      totalBytes += await f.length();
    }
    return (comunes: comunes, porArchivo: porArchivo, fuentes: fuentes, rel: rel, totalBytes: totalBytes);
  }

  static Future<File> verificarDestinoLibre({
    required String clave,
    required String nombre,
  }) async {
    final destino = await MediaBase.archivoMolde(nombre);
    if (await destino.exists()) {
      throw StateError(
        'mediablock: ya existe el archivo del molde "${destino.path}"',
      );
    }
    final cajaInicial = await CreateMoldeSql.abrirIndice(claveSql: clave, molde: nombre);
    try {
      if (cajaInicial.uno(MediaBase.tablaMoldes, 'nombre = ?', [nombre]) !=
          null) {
        throw StateError(
          'mediablock: el molde "$nombre" ya existe (borralo)',
        );
      }
    } finally {
      cajaInicial.cerrar();
    }
    return destino;
  }

  static int trozoReal(int tamanoBytes, int trozoClaro) =>
      tamanoBytes > 0 && tamanoBytes < trozoClaro ? tamanoBytes : trozoClaro;

  static Future<void> registrarCreado({
    required String clave,
    required String nombre,
    required File destino,
    required List<Map<String, Object?>> etiquetasV4,
    required int totalMolde,
    required String sal,
    required String cifrado,
  }) async {
    final caja = await CreateMoldeSql.abrirIndice(claveSql: clave, molde: nombre);
    var movido = false;
    try {
      caja.db.execute('BEGIN IMMEDIATE;');
      try {
        if (caja.uno(MediaBase.tablaMoldes, 'nombre = ?', [nombre]) != null) {
          throw StateError(
            'mediablock: el molde "$nombre" ya existe (borralo)',
          );
        }
        for (final etiqueta in etiquetasV4) {
          caja.agregar('etiquetas_archivo', etiqueta);
        }
        caja.agregar(MediaBase.tablaMoldes, {
          'nombre': nombre,
          'ruta': destino.path,
          'semilla': '',
          'fecha': DateTime.now().millisecondsSinceEpoch,
          'total': totalMolde,
          'sal': sal,
          'cifrado': cifrado,
        });
        movido = true;
        caja.db.execute('COMMIT;');
      } catch (_) {
        caja.db.execute('ROLLBACK;');
        rethrow;
      }
    } catch (_) {
      if (movido && await destino.exists()) await destino.delete();
      rethrow;
    } finally {
      caja.cerrar();
    }
  }

}

class _AyudasRango {
  static Future<({String pass, MoldeInfo info, FichaArchivo ficha})> resolverFicha({
    required String claveSql,
    String? passMolde,
    required String molde,
    required String archivo,
    MoldeInfo? info,
    List<FichaArchivo>? filas,
    void Function(String s)? log,
  }) async {
    var pass = passMolde ?? CreateMoldeSql._passMoldesSesion[molde];
    if (pass == null) {
      pass = claveSql;
      log?.call('· molde "$molde" sin pass en sesión: uso la pass SQL '
          '(si el molde usa otra, el descifrado va a fallar)');
    }
    final k = CreateMoldeSql._k(claveSql, molde);
    var infoOk = info ?? CreateMoldeSql._memoInfo[k];
    infoOk ??= await CreateMoldeSql.moldeInfo(claveSql: claveSql, molde: molde);
    if (infoOk == null) {
      throw StateError('mediablock: no existe el molde "$molde"');
    }
    CreateMoldeSql._memoPoner(CreateMoldeSql._memoInfo, k, infoOk);
    var filasOk = filas ?? CreateMoldeSql._memoFilas[k];
    filasOk ??= await CreateMoldeSql.filasDe(claveSql: claveSql, molde: molde);
    CreateMoldeSql._memoPoner(CreateMoldeSql._memoFilas, k, filasOk);
    FichaArchivo? ficha;
    for (final x in filasOk) {
      if (x.nombre == archivo) {
        ficha = x;
        break;
      }
    }
    if (ficha == null) {
      throw StateError('mediablock: "$archivo" no está en "$molde"');
    }
    final f = ficha;
    if (f.inicio < 0 ||
        f.tamano < 0 ||
        f.inicio > infoOk.total ||
        f.tamano > infoOk.total - f.inicio) {
      throw StateError(
        'mediablock: el rango de "$archivo" '
        '[${f.inicio}, ${f.inicio + f.tamano}) excede el molde '
        '(${infoOk.total} bytes)',
      );
    }
    log?.call(
      '· rango "$archivo": ${f.tamano} bytes del archivo '
      '(${infoOk.total} bytes el molde)',
    );
    return (pass: pass, info: infoOk, ficha: f);
  }

  static Future<({Map<String, Object?>? entry, int fileIndex, String? salArchivoHex})> entradaManifiesto({
    required String pass,
    required MoldeInfo infoOk,
    required FichaArchivo f,
    required String archivo,
  }) async {
    Map<String, Object?>? manifestEntry;
    var fileIndex = 0;
    String? salArchivoHex;
    {
      final files = await CreateMoldeSql._manifiestoDe(
        passMolde: pass,
        info: infoOk,
      );
      final matches = files.where((item) => item['name'] == archivo);
      if (matches.isEmpty) {
        throw StateError('mediablock: "$archivo" no figura en el manifiesto');
      }
      manifestEntry = matches.first;
      if (manifestEntry['offset'] != f.inicio ||
          manifestEntry['length'] != f.tamano) {
        throw StateError(
          'mediablock: los rangos de "$archivo" no coinciden con el manifiesto',
        );
      }
      fileIndex = manifestEntry['index'] as int;
      if (infoOk.cifrado == ShakeXorMolde.marker) {
        salArchivoHex = manifestEntry['salt'] as String;
      }
    }
    return (entry: manifestEntry, fileIndex: fileIndex, salArchivoHex: salArchivoHex);
  }

  static Future<bool> validarRangoPedido({
    required FichaArchivo f,
    required String archivo,
    required int desde,
    required int hasta,
    required Map<String, Object?>? manifestEntry,
  }) async {
    if (f.tamano == 0) {
      if (desde != 0 || hasta != 0) {
        throw ArgumentError('mediablock: rango inválido para "$archivo" vacío');
      }
      if (manifestEntry != null &&
          manifestEntry['sha256'] !=
              await ShakeXorMolde.sha256Bytes(Uint8List(0))) {
        throw StateError(
            'mediablock: hash SHA-256 no coincide para "$archivo"');
      }
      return true;
    }
    if (desde < 0 || hasta < 0 || desde >= hasta || hasta > f.tamano) {
      throw ArgumentError('mediablock: rango [$desde, $hasta) '
          'fuera de "$archivo" (0..${f.tamano})');
    }
    return false;
  }

  static Future<List<Uint8List>> leerFaltantes({
    required FichaArchivo f,
    required String archivo,
    required MoldeInfo infoOk,
    required String molde,
    required List<int> faltan,
    required MoldeAbierto? server,
    void Function(String s)? log,
  }) async {
    final leidos = <Uint8List>[];
    if (server != null) {
      final rangos = [
        for (final i in faltan)
          [
            Duro.offsetDe(f.inicio, i, f.trozo),
            Duro.largoDe(i, f.tamano, f.trozo)
          ]
      ];
      for (final rango in rangos) {
        log?.call(
          '· leyendo "$archivo" [${rango[0]}, ${rango[0] + rango[1]}) '
          '(${rango[1]} bytes)',
        );
      }
      leidos.addAll(await server.leerVarios(rangos));
    } else {
      final rem = CreateMoldeSql.remoto;
      if (rem == null) {
        throw StateError('mediablock: no existe el bloque '
            '"${infoOk.ruta}" ni hay CreateMoldeSql.remoto para "$molde"');
      }
      // UNA llamada por tramo contiguo, pero nunca más de 16 MiB
      // por pedido: 40 MB = 16 + 16 + 8, no un GET de 40 MB.
      const maxSpan = 16 * 1024 * 1024;
      var i = 0;
      while (i < faltan.length) {
        final ini = faltan[i];
        var fin = ini;
        var iniOff = Duro.offsetDe(f.inicio, ini, f.trozo);
        var span = Duro.largoDe(ini, f.tamano, f.trozo);
        while (i + 1 < faltan.length && faltan[i + 1] == fin + 1) {
          final siguiente = Duro.largoDe(faltan[i + 1], f.tamano, f.trozo);
          if (span + siguiente > maxSpan) break;
          fin++;
          i++;
          span += siguiente;
        }
        log?.call(
          '· CreateMoldeSql.remoto "$archivo" [${iniOff}, ${iniOff + span}) '
          '($span bytes)',
        );
        final b = await rem(molde, iniOff, span);
        if (b == null || b.length != span) {
          throw StateError('mediablock: CreateMoldeSql.remoto incompleto '
              '(trozos $ini..$fin de "$archivo")');
        }
        var o = 0;
        for (var k = ini; k <= fin; k++) {
          final len = Duro.largoDe(k, f.tamano, f.trozo);
          leidos.add(Uint8List.sublistView(b, o, o + len));
          o += len;
        }
        i++;
      }
    }
    return leidos;
  }

  static Future<void> verificarHashSiCompleto({
    required Uint8List clear,
    required Map<String, Object?>? manifestEntry,
    required String archivo,
    required int desde,
    required int hasta,
    required int tamano,
  }) async {
    if (desde == 0 && hasta == tamano && manifestEntry != null) {
      final actualHash = await ShakeXorMolde.sha256Bytes(clear);
      if (manifestEntry['sha256'] != actualHash) {
        throw StateError(
          'mediablock: hash SHA-256 incorrecto para "$archivo"',
        );
      }
    }
  }

}
