import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:hashlib/hashlib.dart' as hashlib;
import 'package:path_provider/path_provider.dart';

import '../app/claves_app.dart';
import '../cache/trozo_cache.dart';
import '../indice/indice.dart';
import '../db/caja_sql.dart';
import '../media_server/claves_molde_v3.dart';
import '../media_server/media_server.dart';
import '../media_server/shake_xor_molde.dart';
import '../preview_molde.dart';

/// HERRAMIENTA (una vez): crea `.mld` + índice en TU sql.
/// SQL pass opens the local database; mold pass derives the MLDX keys.
class CreateMoldeSql {
  CreateMoldeSql._();

  static const baseDatos = 'media_server';

  /// Ruta del archivo SQL propio de un molde (para el índice).
  static Future<String> rutaDbPropia(String molde) async {
    final db = 'm_${molde.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}.db';
    final dir = await dirSql();
    if (dir != null) return '$dir/$db';
    final sup = await getApplicationSupportDirectory();
    return '${sup.path}/db/$db';
  }

  /// SQL por defecto en Download/mediablock (visible); si no se puede,
  /// soporte. Migra la vieja copiándola una vez (no se borra).
  static Future<String?> dirSql() async {
    try {
      final down = await MediaBase.carpetaDescargas();
      if (down == null) return null;
      final dest = File('${down.path}/$baseDatos.db');
      if (!await dest.exists()) {
        final sup = await getApplicationSupportDirectory();
        final vieja = File('${sup.path}/db/$baseDatos.db');
        if (await vieja.exists()) await vieja.copy(dest.path);
      }
      return down.path;
    } catch (_) {
      return null;
    }
  }

  /// Memos RAM de sesión para evitar repetir el KDF y releer la SQL.
  static final Map<String, MoldeInfo> _memoInfo = {};
  static final Map<String, List<FichaArchivo>> _memoFilas = {};
  static final Map<String, Uint8List> _memoClaves = {};
  static final Map<String, Uint8List> _memoClavesMaestrasV3 = {};
  static final Map<String, List<Map<String, Object?>>> _memoManifiestos = {};
  static final Map<String, String> _passMoldesSesion = {};

  /// Tope de los memos por molde (los abiertos a la vez son pocos).
  static const _maxMemo = 20;

  /// Guarda con tope LRU: al mapa no le crece sin límite en sesiones
  /// largas. El orden de inserción de Map es el orden de llegada.
  static void _memoPoner<K, V>(Map<K, V> memo, K clave, V valor) {
    memo.remove(clave);
    memo[clave] = valor;
    while (memo.length > _maxMemo) {
      memo.remove(memo.keys.first);
    }
  }

  static void recordarPassMolde(String molde, String pass) {
    if (pass.isEmpty) {
      _passMoldesSesion.remove(molde);
    } else {
      _passMoldesSesion[molde] = pass;
    }
  }

  static String _k(String claveSql, String molde) => '$claveSql\x00$molde';

  static bool _sameBytes(List<int> left, List<int> right) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (left[i] != right[i]) return false;
    }
    return true;
  }

  static Future<Uint8List> _derivarMaestraMolde(String pass, String salHex,
      {int? bitsAnillo, bool version4 = false, Uint8List? anillo}) async {
    final appKey =
        anillo ?? await ClavesApp().llaveGlobalMolde(bits: bitsAnillo);
    if (version4) {
      // Aquí se usan appKey + pass + salt del molde para la clave de metadatos.
      return ClavesMoldeV3.derivarClaveMetadatosV4(
        claveMolde: pass,
        anillo: appKey,
        salMoldeHex: salHex,
      );
    }
    return ClavesMoldeV3.derivarMaestra(
      clave: pass,
      anillo: appKey,
      salHex: salHex,
    );
  }

  static Future<Uint8List> _derivarClaveArchivoV4(
    String pass,
    String salHex, {
    Uint8List? anillo,
    int? bitsAnillo,
  }) async {
    // Aquí se usan anillo + pass del molde + salt propio para la clave del archivo.
    return ClavesMoldeV3.derivarClaveArchivoV4(
      anillo: anillo ?? await ClavesApp().llaveGlobalMolde(bits: bitsAnillo),
      claveMolde: pass,
      salArchivo: ShakeXorMolde.salDesdeHex(salHex),
    );
  }

  /// Olvida un molde (llamar tras editar tags/borrar, para no servir
  /// filas viejas desde el memo).
  static void olvidarMolde(String molde) {
    _memoInfo.removeWhere((k, _) => k.endsWith('\x00$molde'));
    _memoFilas.removeWhere((k, _) => k.endsWith('\x00$molde'));
    _memoClaves.removeWhere((k, _) => k.contains('\x00$molde\x00'));
    _memoClavesMaestrasV3.removeWhere((k, _) => k.contains('\x00$molde\x00'));
    _memoManifiestos.removeWhere((k, _) => k.contains('\x00$molde\x00'));
    _passMoldesSesion.remove(molde);
  }

  /// Clave de archivo memoizada según el KDF versionado del molde.
  static Future<Uint8List> claveDe({
    required String claveSql,
    String? passMolde,
    required String molde,
    required String archivo,
    required String salHex,
    String? salArchivoHex,
    Uint8List? anilloV4,
    String cifrado = Duro.modoV4,
  }) async {
    final pass = passMolde ?? _passMoldesSesion[molde] ?? claveSql;
    final k = '${_k(claveSql, molde)}\x00$pass\x00$archivo\x00$salHex'
        '\x00$salArchivoHex\x00$cifrado';
    final ya = _memoClaves[k];
    if (ya != null) return ya;
    late final Uint8List c;
    if (cifrado == ShakeXorMolde.marker) {
      if (salArchivoHex == null) {
        throw ArgumentError('Falta el salt propio del archivo MLDX v4');
      }
      c = await _derivarClaveArchivoV4(
        pass,
        salArchivoHex,
        anillo: anilloV4,
      );
    } else if (cifrado == ClavesMoldeV3.marker) {
      final masterKey = '${_k(pass, molde)}\x00$salHex';
      var master = _memoClavesMaestrasV3[masterKey];
      if (master == null) {
        master = await _derivarMaestraMolde(pass, salHex);
        if (_memoClavesMaestrasV3.length >= 16) {
          _memoClavesMaestrasV3.clear();
        }
        _memoClavesMaestrasV3[masterKey] = master;
      }
      c = await ClavesMoldeV3.derivarArchivo(
        claveMaestra: master,
        molde: molde,
        nombre: archivo,
        salHex: salHex,
      );
    } else {
      c = await Duro.claveArchivoHilo(
        clave: pass,
        molde: molde,
        nombre: archivo,
        salHex: salHex,
      );
    }
    if (_memoClaves.length > 100) _memoClaves.clear();
    _memoClaves[k] = c;
    return c;
  }

  static Future<List<Map<String, Object?>>> _manifiestoDe({
    required String passMolde,
    required MoldeInfo info,
  }) async {
    final isV4 = info.cifrado == ShakeXorMolde.marker;
    final anillo = await ClavesApp().llaveGlobalMolde();
    final huellaAnillo = hashlib.sha256.convert(anillo).hex();
    final memoKey =
        '${_k(passMolde, info.nombre)}\x00${info.sal}\x00$huellaAnillo';
    final cached = _memoManifiestos[memoKey];
    if (cached != null) return cached;

    final master = await _derivarMaestraMolde(
      passMolde,
      info.sal,
      version4: isV4,
      anillo: anillo,
    );
    late final List<Map<String, Object?>> files;
    if (!info.ruta.startsWith('hf://') && await File(info.ruta).exists()) {
      files = await ShakeXorMolde.leerManifiestoArchivo(
        path: info.ruta,
        key: master,
        expectedSalt: ShakeXorMolde.salDesdeHex(info.sal),
      );
    } else {
      final readRange = remoto;
      if (readRange == null) {
        throw StateError(
          'mediablock: sin copia remota configurada para "$info.nombre" '
          '(index.db no tiene file_id del hash.db o no se pudo bajar)',
        );
      }
      if (info.total <
          ShakeXorMolde.legacyHeaderLength + ShakeXorMolde.footerLength) {
        throw StateError(
          'mediablock: total de molde inválido (${info.total} bytes) '
          'para leer el manifiesto de "${info.nombre}"',
        );
      }
      final cache = cacheManifiesto?.call(info.nombre);
      final cacheIdentidad = '${info.sal}:${info.total}:${info.cifrado}';
      Future<Uint8List?> leerRango(int inicio, int largo) async {
        if (cache != null) {
          final guardado = await cache.leerRangoMetadata(
            archivo: info.nombre,
            identidad: cacheIdentidad,
            inicio: inicio,
            largo: largo,
          );
          if (guardado != null && guardado.length == largo) return guardado;
        }
        final bytes = await readRange(info.nombre, inicio, largo);
        if (cache != null && bytes != null && bytes.length == largo) {
          await cache.guardarRangoMetadata(
            archivo: info.nombre,
            identidad: cacheIdentidad,
            inicio: inicio,
            largo: largo,
            datos: bytes,
          );
        }
        return bytes;
      }

      final prefix = await leerRango(
        0,
        ShakeXorMolde.magic.length + 1,
      );
      if (prefix == null || prefix.length != ShakeXorMolde.magic.length + 1) {
        throw StateError('mediablock: prefijo MLDX incompleto');
      }
      final salt = ShakeXorMolde.salDesdeHex(info.sal);
      final formatVersion = ShakeXorMolde.versionDesdePrefijo(prefix);
      final headerLength = ShakeXorMolde.longitudCabecera(formatVersion);
      final headerBytes = await leerRango(0, headerLength);
      if (headerBytes == null || headerBytes.length != headerLength) {
        throw StateError('mediablock: cabecera MLDX incompleta');
      }
      final header = ShakeXorMolde.leerCabecera(headerBytes);
      if (!_sameBytes(header.salt, salt)) {
        throw FormatException('El salt MLDX no coincide con el índice');
      }

      late final int manifestStart;
      late final int manifestLength;
      if (formatVersion == ShakeXorMolde.legacyVersion) {
        final footer = await leerRango(
          info.total - ShakeXorMolde.footerLength,
          ShakeXorMolde.footerLength,
        );
        if (footer == null || footer.length != ShakeXorMolde.footerLength) {
          throw StateError('mediablock: footer MLDX incompleto');
        }
        manifestLength = ShakeXorMolde.leerLongitudDesdeFooter(
          key: master,
          salt: salt,
          footer: footer,
        );
        manifestStart =
            info.total - ShakeXorMolde.footerLength - manifestLength;
      } else {
        manifestStart = header.manifestOffset!;
        manifestLength = header.manifestLength!;
      }
      if (manifestLength <= 0 ||
          manifestStart < headerLength ||
          manifestStart + manifestLength > info.total ||
          (formatVersion == ShakeXorMolde.version &&
              manifestStart + manifestLength != info.total)) {
        throw FormatException('Rango de manifiesto MLDX inválido');
      }
      final encrypted = await leerRango(
        manifestStart,
        manifestLength,
      );
      if (encrypted == null || encrypted.length != manifestLength) {
        throw StateError('mediablock: manifiesto MLDX incompleto');
      }
      final clear = ShakeXorMolde.xorManifest(
        key: master,
        salt: salt,
        input: encrypted,
      );
      final decoded = ShakeXorMolde.decodificarManifiesto(clear);
      files = decoded;
      final manifestVersion =
          (jsonDecode(utf8.decode(clear)) as Map<String, dynamic>)['version'];
      if (manifestVersion != formatVersion) {
        throw FormatException('Versión del manifiesto MLDX no coincide');
      }
      ShakeXorMolde.validarRangosManifiesto(
        files,
        manifestStart,
        formatVersion: formatVersion,
      );
      if (formatVersion == ShakeXorMolde.version) {
        ShakeXorMolde.validarSaltsArchivos(files, salt);
      }
    }

    if (_memoManifiestos.length >= 16) _memoManifiestos.clear();
    _memoManifiestos[memoKey] = files;
    return files;
  }

  /// Índice de UN molde: cada molde arma su propia SQL (`m_<molde>`).
  /// Sin [molde] = la SQL vieja compartida (`media_server`, legacy).
  static Future<CajaSql> abrirIndice(
      {required String claveSql, String? molde}) async {
    if (claveSql.isEmpty) {
      throw ArgumentError('mediablock: la clave no puede vacía');
    }
    final db = molde == null
        ? baseDatos
        : 'm_${molde.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}';
    final caja = CajaSql();
    // La SQL va cifrada entera (sqlite3mc ChaCha20) con su propia
    // clave; adentro nombres+tags van en bruto (sin cifrado manual).
    await caja.abrir(db, carpeta: await dirSql(), clave: claveSql);
    caja.crearTabla(MediaBase.tablaMoldes, {
      'nombre': 'TEXT UNIQUE',
      'ruta': 'TEXT',
      'semilla': 'TEXT',
      'fecha': 'INTEGER',
      'total': 'INTEGER',
      'sal': 'TEXT',
      'cifrado': 'TEXT',
      // Gemelo en HF (ruta `hf://repo/molde.mld`): la ruta local
      // queda, esto dice dónde está subido. Vacío = no subido.
      'hf': 'TEXT',
    });
    if (!caja.campos(MediaBase.tablaMoldes).contains('sal')) {
      caja.agregarCampo(MediaBase.tablaMoldes, 'sal', 'TEXT');
    }
    if (!caja.campos(MediaBase.tablaMoldes).contains('cifrado')) {
      caja.agregarCampo(MediaBase.tablaMoldes, 'cifrado', 'TEXT');
    }
    if (!caja.campos(MediaBase.tablaMoldes).contains('hf')) {
      caja.agregarCampo(MediaBase.tablaMoldes, 'hf', 'TEXT');
    }
    caja.crearTabla(MediaBase.tablaArchivos, {
      'molde': 'TEXT',
      'nombre': 'TEXT',
      'formato': 'TEXT',
      'tamano': 'INTEGER',
      'inicio': 'INTEGER',
      'fin': 'INTEGER',
      'fecha': 'INTEGER',
      'tag1': 'TEXT',
      'tag2': 'TEXT',
      'tag3': 'TEXT',
      'tag4': 'TEXT',
      'tag5': 'TEXT',
      'tag6': 'TEXT',
      'tag7': 'TEXT',
      'tag8': 'TEXT',
      'trozo': 'INTEGER',
    });
    if (!caja.campos(MediaBase.tablaArchivos).contains('trozo')) {
      caja.agregarCampo(MediaBase.tablaArchivos, 'trozo', 'INTEGER');
    }
    // La SQL va cifrada entera (sqlite3mc); adentro nombres+tags
    // van en bruto. `*_c` solo se lee (moldes viejos), no se escribe.
    if (!caja.campos(MediaBase.tablaArchivos).contains('nombre_c')) {
      caja.agregarCampo(MediaBase.tablaArchivos, 'nombre_c', 'TEXT');
    }
    if (!caja.campos(MediaBase.tablaArchivos).contains('tags_c')) {
      caja.agregarCampo(MediaBase.tablaArchivos, 'tags_c', 'TEXT');
    }
    caja.crearTabla('papelera', {
      'molde': 'TEXT',
      'nombre': 'TEXT',
      'fila': 'TEXT',
      'borrado': 'INTEGER',
    });
    caja.crearIndice(MediaBase.tablaArchivos, 'molde');
    caja.crearTabla('etiquetas_archivo', {
      'id': 'INTEGER',
      'tag': 'TEXT',
    });
    caja.db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_etiquetas_archivo_id_tag '
      'ON etiquetas_archivo (id, tag);',
    );
    return caja;
  }

  /// Clave del molde (para su índice) desde su fila `moldes`.
  static Future<Uint8List> _claveMoldeDe(
      CajaSql caja, String claveSql, String molde) async {
    final m = caja.uno(MediaBase.tablaMoldes, 'nombre = ?', [molde]);
    return Duro.claveMoldeHilo(
      clave: claveSql,
      molde: molde,
      salHex: '${m?['sal'] ?? ''}',
    );
  }

  /// Fila con nombre+tags reales (descifra en hilo si hay `*_c`).
  static Future<Map<String, Object?>> _filaReal(
      Uint8List moldeKey, Map<String, Object?> r) async {
    final nc = '${r['nombre_c'] ?? ''}';
    if (nc.isEmpty) return r; // legacy en plano
    final m = Map<String, Object?>.from(r);
    final nombre = await Duro.descifrarTexto(claveMolde: moldeKey, dato: nc);
    m['nombre'] = nombre;
    m['formato'] = _formato(nombre);
    final tc = '${r['tags_c'] ?? ''}';
    final tags = tc.isEmpty
        ? <String>[]
        : (await Duro.descifrarTexto(claveMolde: moldeKey, dato: tc))
            .split('\n')
            .where((t) => t.isNotEmpty)
            .toList();
    for (var i = 0; i < MediaBase.maxTags; i++) {
      m['tag${i + 1}'] = i < tags.length ? tags[i] : '';
    }
    return m;
  }

  /// Crea `<nombre>.mld` desde [origenDir] (recursivo) + índice.
  /// [passIndice]: si viene, registra el molde en el catálogo cifrado.
  static Future<int> crear({
    required String nombre,
    required String origenDir,
    required String clave,
    String? passMolde,
    int? bitsAnillo,
    List<String> tags = const [],
    Map<String, List<String>>? tagsPorArchivo,
    int trozoClaro = Duro.trozoClaro,
    String cifrado = Duro.modoV4,
    String? passIndice,
    // Captura de video (surface oculta del creador). Sin captura,
    // los videos quedan sin previas (icono+formato).
    CapturaVideo? captura,
    void Function(String s)? log,
    // Progreso real por bytes: (hechos, total, archivo actual).
    void Function(int hechos, int total, String archivo)? progreso,
  }) async {
    MediaBase.exigirNombre('molde', nombre);
    if (clave.isEmpty) {
      throw ArgumentError('mediablock: la clave no puede vacía');
    }
    final pass = passMolde ?? clave;
    if (pass.isEmpty) {
      throw ArgumentError('mediablock: la pass del molde no puede estar vacía');
    }
    if (trozoClaro <= 0 ||
        (cifrado == Duro.modoV4 && trozoClaro > 16 * 1024 * 1024)) {
      throw ArgumentError(
        'mediablock: trozoClaro debe estar entre 1 byte y 16 MiB',
      );
    }
    if (cifrado != Duro.modoV3 && cifrado != Duro.modoV4) {
      throw ArgumentError.value(cifrado, 'cifrado', 'modo no soportado');
    }
    final origen = Directory(origenDir);
    if (!await origen.exists()) {
      throw ArgumentError('mediablock: no existe la carpeta "$origenDir"');
    }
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

    final destino = await MediaBase.archivoMolde(nombre);
    if (await destino.exists()) {
      throw StateError(
        'mediablock: ya existe el archivo del molde "${destino.path}"',
      );
    }
    final cajaInicial = await abrirIndice(claveSql: clave, molde: nombre);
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
    final sal = Duro.nuevaSal();
    final salBytes = ShakeXorMolde.salDesdeHex(sal);
    final esV4 = cifrado == Duro.modoV4;
    // Load the ring before creating the destination, and reuse these exact
    // bytes for metadata and every file in this mold.
    final anilloV4 =
        esV4 ? await ClavesApp().llaveGlobalMolde(bits: bitsAnillo) : null;
    // V4 metadata key: master ring + mold pass + mold salt.
    final claveManifiesto = cifrado == Duro.modoV3 || esV4
        ? await _derivarMaestraMolde(
            pass,
            sal,
            bitsAnillo: bitsAnillo,
            version4: esV4,
            anillo: anilloV4,
          )
        : null;
    if (claveManifiesto != null) {
      if (_memoClavesMaestrasV3.length >= 16) {
        _memoClavesMaestrasV3.clear();
      }
      _memoClavesMaestrasV3['${_k(pass, nombre)}\x00$sal'] = claveManifiesto;
    }
    // Escritura directa: un solo archivo .mld, los hilos escriben en
    // sus rangos. No hay .building, .finalizing ni archivos parciales.
    await destino.parent.create(recursive: true);
    final rafFinal = File(destino.path).openSync(mode: FileMode.write);
    final iniciado = DateTime.now();
    final reloj = Stopwatch()..start();
    log?.call('⏱ inicio ${iniciado.toIso8601String()} · cifrado $cifrado');
    var offset = ShakeXorMolde.longitudCabecera(
      esV4 ? ShakeXorMolde.version : ShakeXorMolde.legacyVersion,
    );
    final filas = <Map<String, Object?>>[];
    final etiquetasV4 = <Map<String, Object?>>[];
    final archivosManifiesto = <Map<String, Object?>>[];
    final saltsUsados = <String>{sal.toLowerCase()};
    String nuevoSaltArchivo() {
      while (true) {
        final value = ShakeXorMolde.nuevaSal()
            .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
            .join();
        if (saltsUsados.add(value)) return value;
      }
    }

    var conPrevias = 0;
    var fileId = 0;
    // Cada trabajo conoce su offset y tamaño antes de empezar: dos
    // hilos cifran y escriben rangos distintos del MISMO .mld.
    final trabajos = <Map<String, Object?>>[];
    final temporalesPrevias = <File>[];
    try {
      var idx = 0;
      for (final f in fuentes) {
        final nombreRel = rel(f);
        idx++;
        if (nombreRel.isEmpty) continue;
        final fileIndex = archivosManifiesto.length;
        final tam = await f.length();
        // Bloque real del archivo: si pesa menos de 16 MiB, el bloque
        // mide exactamente el archivo (3 KB -> 3 KB, 6 MB -> 6 MB).
        final trozoArchivo =
            tam > 0 && tam < trozoClaro ? tam : trozoClaro;
        // Progreso real: el cifrado por trozos no avisa solo.
        // Sin esto la bitácora se queda en "cifrando…" horas.
        log?.call('· [$idx/${fuentes.length}] $nombreRel '
            '(${(tam / 1048576).toStringAsFixed(1)}MB)');
        final fecha = (await f.lastModified()).millisecondsSinceEpoch;
        final idOriginal = fileId++;
        final salArchivoHex = esV4 ? nuevoSaltArchivo() : null;
        final salArchivoBytes = salArchivoHex == null
            ? null
            : ShakeXorMolde.salDesdeHex(salArchivoHex);
        final claveArchivo = esV4
            ? await _derivarClaveArchivoV4(
                pass,
                salArchivoHex!,
                anillo: anilloV4,
              )
            : cifrado == Duro.modoV3
                ? await ClavesMoldeV3.derivarArchivo(
                    claveMaestra: claveManifiesto!,
                    molde: nombre,
                    nombre: nombreRel,
                    salHex: sal,
                  )
                : await Duro.claveArchivoHilo(
                    clave: pass,
                    molde: nombre,
                    nombre: nombreRel,
                    salHex: sal,
                  );
        final tagsF = porArchivo[nombreRel] ?? comunes;
        final entradaIdx = archivosManifiesto.length;
        final payloadOffset = offset;
        offset += _largoGuardado(tam, trozoArchivo);
        archivosManifiesto.add({
          'index': entradaIdx,
          if (esV4) 'fileId': idOriginal,
          'name': nombreRel,
          'offset': payloadOffset,
          'length': tam,
          if (esV4) 'chunkSize': trozoArchivo,
          'sha256': '',
          'format': _formato(nombreRel),
          'modified': fecha,
          if (!esV4) 'tags': tagsF,
          if (salArchivoHex != null) 'salt': salArchivoHex,
        });
        Map<String, Object?>? fila;
        if (!esV4) {
          fila = MediaBase.filaArchivo(
            molde: nombre,
            nombre: nombreRel,
            formato: _formato(nombreRel),
            tamano: tam,
            inicio: payloadOffset,
            fin: offset,
            fecha: fecha,
            tags: tagsF,
            trozo: trozoArchivo,
          );
          filas.add(fila);
        }
        if (esV4) {
          for (final tag in tagsF) {
            etiquetasV4.add({'id': idOriginal, 'tag': tag});
          }
        }
        trabajos.add({
          'clave': claveArchivo,
          'passphrase': pass,
          'sal': salBytes,
          'fileIndex': fileIndex,
          'trozo': trozoArchivo,
          'origen': f.path,
          'tam': tam,
          'modo': cifrado,
          'salArchivo': salArchivoBytes,
          'nombre': nombreRel,
          'entrada': entradaIdx,
          'offsetBase': payloadOffset,
          'fila': fila,
        });
        try {
          final resultado = await PreviewMolde.generar(
            ruta: f.path,
            formato: _formato(nombreRel),
            captura: captura,
          );
          final previas = <Uint8List>[
            if (resultado.collage != null) resultado.collage!,
            ...resultado.frames,
          ];
          for (var i = 0; i < previas.length; i++) {
            final bytes = previas[i];
            final esCollage =
                resultado.collage != null && i == 0;
            final indiceFrame =
                i - (resultado.collage == null ? 0 : 1);
            // La previa también usa su tamaño real como bloque.
            final trozoPrevia =
                bytes.isNotEmpty && bytes.length < trozoClaro
                    ? bytes.length
                    : trozoClaro;
            final nombrePrevia = esCollage
                ? PreviewMolde.entradaCollage(nombreRel)
                : PreviewMolde.entrada(nombreRel, indiceFrame);
            final formatoPrevia =
                esCollage ? PreviewMolde.formatoCollageVideo : 'prev';
            final fileIndexPrevia = archivosManifiesto.length;
            final salPreviaHex = esV4 ? nuevoSaltArchivo() : null;
            final salPrevia = salPreviaHex == null
                ? null
                : ShakeXorMolde.salDesdeHex(salPreviaHex);
            final clavePrevia = esV4
                ? await _derivarClaveArchivoV4(
                    pass,
                    salPreviaHex!,
                    anillo: anilloV4,
                  )
                : claveArchivo;
            final tmpP = File(
              '${Directory.systemTemp.path}/prev_'
              '${DateTime.now().microsecondsSinceEpoch}_$i.tmp',
            );
            await tmpP.writeAsBytes(bytes, flush: true);
            temporalesPrevias.add(tmpP);
            final entradaIdx = archivosManifiesto.length;
            final payloadOffsetP = offset;
            offset += _largoGuardado(bytes.length, trozoPrevia);
            archivosManifiesto.add({
              'index': entradaIdx,
              if (esV4) 'parentId': idOriginal,
              'name': nombrePrevia,
              'offset': payloadOffsetP,
              'length': bytes.length,
              if (esV4) 'chunkSize': trozoPrevia,
              'sha256': '',
              'format': formatoPrevia,
              'modified': fecha,
              if (!esV4) 'tags': const <String>[],
              if (salPreviaHex != null) 'salt': salPreviaHex,
            });
            Map<String, Object?>? filaPrevia;
            if (!esV4) {
              filaPrevia = MediaBase.filaArchivo(
                molde: nombre,
                nombre: nombrePrevia,
                formato: formatoPrevia,
                tamano: bytes.length,
                inicio: payloadOffsetP,
                fin: offset,
                fecha: fecha,
                tags: const [],
                trozo: trozoPrevia,
              );
              filas.add(filaPrevia);
            }
            trabajos.add({
              'clave': clavePrevia,
              'passphrase': pass,
              'sal': salBytes,
              'fileIndex': fileIndexPrevia,
              'trozo': trozoPrevia,
              'origen': tmpP.path,
              'tam': bytes.length,
              'modo': cifrado,
              'salArchivo': salPrevia,
              'nombre': nombrePrevia,
              'entrada': entradaIdx,
              'offsetBase': payloadOffsetP,
              'fila': filaPrevia,
            });
            conPrevias++;
          }
          if (previas.isEmpty && PreviewMolde.esVideo(_formato(nombreRel))) {
            log?.call('⚠ sin previas de video: $nombreRel');
          }
        } catch (e) {
          log?.call('✗ previa "$nombreRel": $e');
        }
      }
      // 2 hilos. Cada trabajo ya sabe su offset base y su tamaño; los
      // paquetes cifrados se escriben DIRECTO en ese rango del .mld.
      final avances = List<int>.filled(trabajos.length, 0);
      var siguiente = 0;
      Future<void> worker() async {
        while (true) {
          final i = siguiente++;
          if (i >= trabajos.length) return;
          final j = trabajos[i];
          final base = j['offsetBase'] as int;
          final puerto = ReceivePort();
          final sub = puerto.listen((v) {
            if (v is int) {
              avances[i] = v;
              var suma = 0;
              for (final a in avances) {
                suma += a;
              }
              progreso?.call(
                suma > totalBytes ? totalBytes : suma,
                totalBytes,
                '${j['nombre']}',
              );
            }
          });
          final crudo = ReceivePort();
          final finCrudo = Completer<void>();
          final subCrudo = crudo.listen((v) {
            if (v is List && v.isNotEmpty && v[0] == 'fin') {
              if (!finCrudo.isCompleted) finCrudo.complete();
              return;
            }
            if (v is List && v.length == 2 && v[1] is Uint8List) {
              rafFinal.setPositionSync(base + (v[0] as int));
              rafFinal.writeFromSync(v[1] as Uint8List);
            }
          });
          try {
            final r = await Duro.cifrarArchivoADiscoHilo(
              claveArchivo: j['clave'] as Uint8List,
              passphrase: j['passphrase'] as String,
              sal: j['sal'] as Uint8List,
              fileIndex: j['fileIndex'] as int,
              trozoClaro: j['trozo'] as int,
              origen: j['origen'] as String,
              destino: destino.path,
              tamanoEsperado: j['tam'] as int,
              modo: j['modo'] as String,
              salArchivo: j['salArchivo'] as Uint8List?,
              progreso: puerto.sendPort,
              escribirSal: false,
              soloMemoria: true,
              salidaCrudo: crudo.sendPort,
            );
            archivosManifiesto[j['entrada'] as int]['sha256'] = r.sha256;
            // Esperar la marca 'fin': los paquetes llegan por mensaje
            // y si se cierra el puerto antes se pierden rangos.
            await finCrudo.future;
          } finally {
            await sub.cancel();
            puerto.close();
            await subCrudo.cancel();
            crudo.close();
          }
        }
      }
      await Future.wait([worker(), worker()]);
      for (final t in temporalesPrevias) {
        if (await t.exists()) await t.delete();
      }
      progreso?.call(totalBytes, totalBytes, '');

      final manifiestoClaro = ShakeXorMolde.codificarManifiesto(
        archivosManifiesto,
        formatVersion:
            esV4 ? ShakeXorMolde.version : ShakeXorMolde.legacyVersion,
        saltInline: !esV4,
      );
      final manifiestoCifrado = ShakeXorMolde.xorManifest(
        key: claveManifiesto!,
        salt: salBytes,
        input: manifiestoClaro,
      );
      final footer = esV4
          ? Uint8List(0)
          : ShakeXorMolde.codificarFooter(
              key: claveManifiesto!,
              salt: salBytes,
              manifestLength: manifiestoCifrado.length,
            );
      final manifestOffset = offset;
      rafFinal.setPositionSync(manifestOffset);
      rafFinal.writeFromSync(manifiestoCifrado);
      if (footer.isNotEmpty) rafFinal.writeFromSync(footer);
      final totalMolde = offset + manifiestoCifrado.length + footer.length;

      final cabecera = ShakeXorMolde.crearCabecera(
        salBytes,
        formatVersion:
            esV4 ? ShakeXorMolde.version : ShakeXorMolde.legacyVersion,
        manifestOffset: manifestOffset,
        manifestLength: manifiestoCifrado.length,
      );
      rafFinal.setPositionSync(0);
      rafFinal.writeFromSync(cabecera);
      rafFinal.closeSync();

      // El hash del molde es SOLO el del manifiesto cifrado: adentro
      // vienen los hash de cada archivo y sus rangos (cadena), así que
      // no hay que volver a leer el .mld entero al final.
      final hashMld = hashlib.sha256.convert(manifiestoCifrado).hex();
      final caja = await abrirIndice(claveSql: clave, molde: nombre);
      var movido = false;
      try {
        caja.db.execute('BEGIN IMMEDIATE;');
        try {
          if (caja.uno(MediaBase.tablaMoldes, 'nombre = ?', [nombre]) != null) {
            throw StateError(
              'mediablock: el molde "$nombre" ya existe (borralo)',
            );
          }
          if (esV4) {
            for (final etiqueta in etiquetasV4) {
              caja.agregar('etiquetas_archivo', etiqueta);
            }
          } else {
            for (final fila in filas) {
              caja.agregar(MediaBase.tablaArchivos, fila);
            }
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
      final hechoN = esV4 ? archivosManifiesto.length : filas.length;
      final hechoTotal = totalMolde;
      log?.call('· previas guardadas en $conPrevias archivo(s)');
      if (passIndice != null && passIndice.isNotEmpty) {
        await Indice.registrar(
          pass: passIndice,
          nombre: nombre,
          dbRuta: await rutaDbPropia(nombre),
          mldRuta: destino.path,
          n: hechoN,
          total: hechoTotal,
          sal: sal,
          passMolde: pass,
          passSql: clave,
          hashMld: hashMld,
        );
      }
      recordarPassMolde(nombre, pass);
      reloj.stop();
      progreso?.call(totalBytes, totalBytes, '');
      log?.call('⏱ fin ${DateTime.now().toIso8601String()} · '
          '${reloj.elapsedMilliseconds} ms · modo $cifrado');
      return hechoN;
    } finally {
      for (final t in temporalesPrevias) {
        try {
          if (await t.exists()) await t.delete();
        } catch (_) {}
      }
      try {
        rafFinal.closeSync();
      } catch (_) {}
    }
  }

  static int _largoGuardado(int tam, int trozo) {
    if (tam <= 0) return 0;
    final n = (tam + trozo - 1) ~/ trozo;
    return tam + n * Duro.overhead;
  }

  static Future<void> borrar({
    required String nombre,
    required String claveSql,
    String? passIndice,
  }) async {
    MediaBase.exigirNombre('molde', nombre);
    // Borra de la propia y de la vieja (por si nunca migró).
    for (final soloPropia in [true, false]) {
      CajaSql? caja;
      try {
        caja = soloPropia
            ? await abrirIndice(claveSql: claveSql, molde: nombre)
            : await abrirIndice(claveSql: claveSql);
        caja.quitarDonde(MediaBase.tablaArchivos, 'molde = ?', [nombre]);
        caja.quitarDonde(MediaBase.tablaMoldes, 'nombre = ?', [nombre]);
      } catch (_) {
      } finally {
        caja?.cerrar();
      }
    }
    try {
      final f = await MediaBase.archivoMolde(nombre);
      if (await f.exists()) await f.delete();
    } catch (_) {}
    olvidarMolde(nombre);
    if (passIndice != null && passIndice.isNotEmpty) {
      try {
        await Indice.quitar(pass: passIndice, nombre: nombre);
      } catch (_) {}
    }
  }

  /// Caja donde vive el molde: la propia primero, la vieja si no.
  static Future<CajaSql> _cajaMolde(String claveSql, String molde) async {
    final propia = await abrirIndice(claveSql: claveSql, molde: molde);
    final hay = propia.uno(MediaBase.tablaMoldes, 'nombre = ?', [molde]);
    if (hay != null) return propia;
    propia.cerrar();
    return abrirIndice(claveSql: claveSql);
  }

  static Future<MoldeInfo?> moldeInfo({
    required String claveSql,
    required String molde,
  }) async {
    final caja = await _cajaMolde(claveSql, molde);
    try {
      final m = caja.uno(MediaBase.tablaMoldes, 'nombre = ?', [molde]);
      if (m == null) return null;
      return MoldeInfo.deMapa(m);
    } finally {
      caja.cerrar();
    }
  }

  static Future<List<FichaArchivo>> _filasV4({
    required String claveSql,
    required String molde,
    String? tagContiene,
  }) async {
    final info = await moldeInfo(claveSql: claveSql, molde: molde);
    if (info == null) return [];
    final pass = _passMoldesSesion[molde] ?? claveSql;
    final manifest = await _manifiestoDe(passMolde: pass, info: info);
    final caja = await _cajaMolde(claveSql, molde);
    final tagsPorId = <int, List<String>>{};
    final idsEncontrados = <int>{};
    final needle = tagContiene?.trim();
    try {
      final tagRows = caja.db.select(
        'SELECT id, tag FROM etiquetas_archivo ORDER BY id, tag;',
      );
      for (final row in tagRows) {
        final id = row['id'] as int;
        final tag = row['tag'] as String;
        tagsPorId.putIfAbsent(id, () => <String>[]).add(tag);
      }
      if (needle == null || needle.isEmpty) {
        idsEncontrados.addAll(
          manifest
              .where((entry) => entry.containsKey('fileId'))
              .map((entry) => entry['fileId'] as int),
        );
      } else {
        final escaped = needle
            .replaceAll('\\', '\\\\')
            .replaceAll('%', '\\%')
            .replaceAll('_', '\\_');
        for (final row in caja.db.select(
          "SELECT DISTINCT id FROM etiquetas_archivo "
          "WHERE tag LIKE ? ESCAPE '\\';",
          ['%$escaped%'],
        )) {
          idsEncontrados.add(row['id'] as int);
        }
      }
    } finally {
      caja.cerrar();
    }

    return [
      for (final entry in manifest)
        if (entry.containsKey('fileId'))
          if (idsEncontrados.contains(entry['fileId']))
            _fichaDesdeManifest(
              entry,
              molde: molde,
              tags: tagsPorId[entry['fileId'] as int] ?? const <String>[],
            ),
    ];
  }

  static FichaArchivo _fichaDesdeManifest(
    Map<String, Object?> entry, {
    required String molde,
    List<String> tags = const [],
  }) {
    final name = entry['name']! as String;
    final offset = entry['offset']! as int;
    final length = entry['length']! as int;
    return FichaArchivo(
      id: entry['fileId'] as int? ?? entry['index']! as int,
      molde: molde,
      nombre: name,
      formato: '${entry['format'] ?? _formato(name)}',
      tamano: length,
      inicio: offset,
      fin: offset + length,
      fecha: entry['modified'] as int? ?? 0,
      tags: List<String>.unmodifiable(tags),
      trozo: entry['chunkSize'] as int? ?? Duro.trozoClaro,
    );
  }

  static Future<List<FichaArchivo>> filasDe({
    required String claveSql,
    required String molde,
  }) async {
    final info = await moldeInfo(claveSql: claveSql, molde: molde);
    if (info?.cifrado == ShakeXorMolde.marker) {
      return _filasV4(claveSql: claveSql, molde: molde);
    }
    final caja = await _cajaMolde(claveSql, molde);
    try {
      final crudas = caja.listarDonde(
        MediaBase.tablaArchivos,
        // Las previas (.prev/) no listan: van por previasDe.
        'molde = ? AND nombre NOT LIKE \'.prev/%\'',
        [molde],
        por: 'inicio',
      );
      if (crudas.isEmpty) return [];
      return await _mapearFilas(
          claveSql: claveSql, molde: molde, caja: caja, crudas: crudas);
    } finally {
      caja.cerrar();
    }
  }

  /// Filtro por tag EN SQL (LIKE sobre columnas en bruto: la SQL ya
  /// va cifrada entera, no hay cifrado manual que impida matchear).
  static Future<List<FichaArchivo>> filasPorTag({
    required String claveSql,
    required String molde,
    required String tag,
  }) async {
    final info = await moldeInfo(claveSql: claveSql, molde: molde);
    if (info?.cifrado == ShakeXorMolde.marker) {
      return _filasV4(
        claveSql: claveSql,
        molde: molde,
        tagContiene: tag,
      );
    }
    final t = tag.trim().replaceAll("'", "''");
    if (t.isEmpty) return filasDe(claveSql: claveSql, molde: molde);
    final like = '%$t%';
    final cond = 'molde = ? AND nombre NOT LIKE \'.prev/%\' '
        'AND (nombre LIKE ? '
        'OR tag1 LIKE ? OR tag2 LIKE ? OR tag3 LIKE ? OR tag4 LIKE ? '
        'OR tag5 LIKE ? OR tag6 LIKE ? OR tag7 LIKE ? OR tag8 LIKE ?)';
    final caja = await _cajaMolde(claveSql, molde);
    try {
      final crudas = caja.listarDonde(
        MediaBase.tablaArchivos,
        cond,
        [molde, like, like, like, like, like, like, like, like, like],
        por: 'inicio',
      );
      if (crudas.isEmpty) return [];
      return await _mapearFilas(
          claveSql: claveSql, molde: molde, caja: caja, crudas: crudas);
    } finally {
      caja.cerrar();
    }
  }

  /// Cuántos archivos del molde traen previa guardada (entradas
  /// `.prev/<arch>#<i>`). El log v1/v2 sale de acá porque filasDe()
  /// excluye `.prev/` a propósito (y escanear `filas` daba siempre v1).
  static Future<int> previasCuantas({
    required String claveSql,
    required String molde,
  }) async {
    final info = await moldeInfo(claveSql: claveSql, molde: molde);
    if (info?.cifrado == ShakeXorMolde.marker) {
      final manifest = await _manifiestoDe(
        passMolde: _passMoldesSesion[molde] ?? claveSql,
        info: info!,
      );
      return manifest
          .where((entry) => entry.containsKey('parentId'))
          .map((entry) => entry['parentId'] as int)
          .toSet()
          .length;
    }
    final caja = await _cajaMolde(claveSql, molde);
    try {
      final crudas = caja.listarDonde(
        MediaBase.tablaArchivos,
        'molde = ? AND nombre LIKE \'.prev/%\'',
        [molde],
      );
      final bases = <String>{};
      for (final c in crudas) {
        final n = '${c['nombre'] ?? ''}';
        if (!PreviewMolde.esPrevia(n)) continue;
        final h = n.lastIndexOf('#');
        bases.add(h < 0 ? n : n.substring(0, h));
      }
      return bases.length;
    } finally {
      caja.cerrar();
    }
  }

  /// Previas guardadas de un archivo (del .mld, descifradas con la
  /// clave del ORIGINAL, no de la entrada previa). Vacío = sin
  /// previas (moldes viejos: previa al vuelo).
  static Future<List<Uint8List>> previasDe({
    required String claveSql,
    String? passMolde,
    required String molde,
    required String archivo,
    int? fileId,
    TrozoCache? cache,
    MoldeInfo? info,
    bool soloPrimero = false,
    void Function(String s)? log,
  }) async {
    final pass = passMolde ?? _passMoldesSesion[molde] ?? claveSql;
    final infoOk = info ?? await moldeInfo(claveSql: claveSql, molde: molde);
    if (infoOk == null) return [];
    List<FichaArchivo> fichas;
    if (infoOk.cifrado == ShakeXorMolde.marker) {
      final manifest = await _manifiestoDe(passMolde: pass, info: infoOk);
      final original = manifest.firstWhere(
        (entry) =>
            entry.containsKey('fileId') &&
            (fileId == null
                ? entry['name'] == archivo
                : entry['fileId'] == fileId),
        orElse: () => throw StateError(
          'mediablock: "$archivo" no figura en el manifiesto',
        ),
      );
      final idOriginal = original['fileId'] as int;
      fichas = [
        for (final entry in manifest)
          if (entry['parentId'] == idOriginal)
            _fichaDesdeManifest(entry, molde: molde),
      ];
    } else {
      final esc = archivo
          .replaceAll('\\', '\\\\')
          .replaceAll('%', '\\%')
          .replaceAll('_', '\\_');
      final caja = await _cajaMolde(claveSql, molde);
      try {
        final crudas = caja.listarDonde(
          MediaBase.tablaArchivos,
          'molde = ? AND nombre LIKE ? ESCAPE \'\\\'',
          [molde, '${PreviewMolde.prefijo}$esc#%'],
          por: 'nombre',
        );
        if (crudas.isEmpty) return [];
        fichas = await _mapearFilas(
            claveSql: claveSql, molde: molde, caja: caja, crudas: crudas);
      } finally {
        caja.cerrar();
      }
    }
    final collages = fichas
        .where((ficha) => ficha.formato == PreviewMolde.formatoCollageVideo)
        .toList(growable: false);
    if (soloPrimero) {
      fichas = collages.isNotEmpty ? [collages.first] : fichas.take(1).toList();
    } else {
      fichas = fichas
          .where((ficha) => ficha.formato != PreviewMolde.formatoCollageVideo)
          .toList();
    }
    final claveOk = infoOk.cifrado == ShakeXorMolde.marker
        ? null
        : await claveDe(
            claveSql: claveSql,
            passMolde: pass,
            molde: molde,
            archivo: archivo,
            salHex: infoOk.sal,
            cifrado: infoOk.cifrado,
          );
    final fuera = <Uint8List>[];
    Object? primerError;
    for (final p in fichas) {
      if (p.tamano <= 0) continue;
      try {
        fuera.add(await pedirRango(
          claveSql: claveSql,
          passMolde: pass,
          molde: molde,
          archivo: p.nombre,
          desde: 0,
          hasta: p.tamano,
          cache: cache,
          info: infoOk,
          filas: fichas,
          claveArchivo: claveOk,
          log: log,
        ));
      } catch (e) {
        primerError ??= e;
      }
      // Grid lee el collage; el visor lee solo los fotogramas.
      if (soloPrimero && fuera.isNotEmpty) break;
    }
    // Todo falló: que el motivo salga (antes volvía [] en silencio y
    // el grid mostraba nada sin decir por qué).
    if (fuera.isEmpty && fichas.isNotEmpty && primerError != null) {
      throw primerError;
    }
    return fuera;
  }

  /// Collage estático para el grid; el visor carga los fotogramas.
  static Future<Uint8List?> previaUno({
    required String claveSql,
    required String molde,
    required String archivo,
    int? fileId,
    TrozoCache? cache,
    MoldeInfo? info,
    void Function(String s)? log,
  }) async {
    final l = await previasDe(
      claveSql: claveSql,
      molde: molde,
      archivo: archivo,
      fileId: fileId,
      cache: cache,
      info: info,
      soloPrimero: true,
      log: log,
    );
    return l.isEmpty ? null : l.first;
  }

  /// Fuente remota de trozos crudos (por si no hay .mld local).
  /// La pone la pantalla al abrir (repo+token del índice).
  /// null = sin remoto (como antes: error si falta el archivo).
  static Future<Uint8List?> Function(String molde, int absoluto, int largo)?
      remoto;

  /// Cache resolver for metadata ranges fetched from a remote MLDX file.
  static TrozoCache? Function(String molde)? cacheManifiesto;

  /// Mapea filas crudas a FichaArchivo (descifra en batch solo las
  /// legacy con `*_c`; las nuevas ya vienen en bruto y no tocan
  /// el hilo de descifrado).
  static Future<List<FichaArchivo>> _mapearFilas({
    required String claveSql,
    required String molde,
    required CajaSql caja,
    required List<Map<String, Object?>> crudas,
  }) async {
    final moldeKey = await _claveMoldeDe(caja, claveSql, molde);
    // Junta todo lo cifrado y lo descifra en UN solo hilo.
    final idxN = <int>[];
    final datosN = <String>[];
    final idxT = <int>[];
    final datosT = <String>[];
    for (var i = 0; i < crudas.length; i++) {
      final nc = '${crudas[i]['nombre_c'] ?? ''}';
      if (nc.isNotEmpty) {
        idxN.add(i);
        datosN.add(nc);
      }
      final tc = '${crudas[i]['tags_c'] ?? ''}';
      if (tc.isNotEmpty) {
        idxT.add(i);
        datosT.add(tc);
      }
    }
    final nomDec = <int, String>{};
    final tagDec = <int, String>{};
    if (datosN.isNotEmpty) {
      final r =
          await Duro.descifrarTextosHilo(claveMolde: moldeKey, datos: datosN);
      for (var j = 0; j < idxN.length; j++) {
        nomDec[idxN[j]] = r[j];
      }
    }
    if (datosT.isNotEmpty) {
      final r =
          await Duro.descifrarTextosHilo(claveMolde: moldeKey, datos: datosT);
      for (var j = 0; j < idxT.length; j++) {
        tagDec[idxT[j]] = r[j];
      }
    }
    final fuera = <FichaArchivo>[];
    for (var i = 0; i < crudas.length; i++) {
      final m = Map<String, Object?>.from(crudas[i]);
      if (nomDec.containsKey(i)) {
        final nombre = nomDec[i]!;
        m['nombre'] = nombre;
        m['formato'] = _formato(nombre);
        final tags =
            tagDec[i]?.split('\n').where((t) => t.isNotEmpty).toList() ??
                <String>[];
        for (var k = 0; k < MediaBase.maxTags; k++) {
          m['tag${k + 1}'] = k < tags.length ? tags[k] : '';
        }
      }
      fuera.add(FichaArchivo.deMapa(m));
    }
    return fuera;
  }

  /// Mueve un molde de la SQL vieja a su propia SQL (una vez).
  /// Devuelve true si migró. Registra en el índice si hay pass.
  static Future<bool> migrarSiHaceFalta({
    required String claveSql,
    required String molde,
    String passIndice = '',
  }) async {
    final propia = await abrirIndice(claveSql: claveSql, molde: molde);
    try {
      if (propia.uno(MediaBase.tablaMoldes, 'nombre = ?', [molde]) != null) {
        return false;
      }
      // Legado desactivado: la compartida media_server.db solo
      // demoraba (intentos con clave ajena) y ya no se usa.
      return false;
    } finally {
      propia.cerrar();
    }
  }

  /// Tu SQL → trozos → server crudo → vos descifrás. `[desde, hasta)`.
  ///
  /// [cache]: si viene, los trozos salen de la caché local cifrada
  /// (LRU) y solo los miss tocan el .mld. [info]/[filas]/[claveArchivo]
  /// evitan re-abrir la SQL y re-derivar PBKDF2 por pedido.
  static Future<Uint8List> pedirRango({
    required String claveSql,
    String? passMolde,
    required String molde,
    required String archivo,
    required int desde,
    required int hasta,
    TrozoCache? cache,
    MoldeInfo? info,
    List<FichaArchivo>? filas,
    Uint8List? claveArchivo,
    void Function(String s)? log,
  }) async {
    var pass = passMolde ?? _passMoldesSesion[molde];
    if (pass == null) {
      pass = claveSql;
      log?.call('· molde "$molde" sin pass en sesión: uso la pass SQL '
          '(si el molde usa otra, el descifrado va a fallar)');
    }
    final k = _k(claveSql, molde);
    var infoOk = info ?? _memoInfo[k];
    infoOk ??= await moldeInfo(claveSql: claveSql, molde: molde);
    if (infoOk == null) {
      throw StateError('mediablock: no existe el molde "$molde"');
    }
    _memoPoner(_memoInfo, k, infoOk);
    var filasOk = filas ?? _memoFilas[k];
    filasOk ??= await filasDe(claveSql: claveSql, molde: molde);
    _memoPoner(_memoFilas, k, filasOk);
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
    Map<String, Object?>? manifestEntry;
    var fileIndex = 0;
    String? salArchivoHex;
    if (infoOk.cifrado == ShakeXorMolde.marker ||
        infoOk.cifrado == ShakeXorMolde.legacyMarker) {
      final files = await _manifiestoDe(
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
      return Uint8List(0);
    }
    if (desde < 0 || hasta < 0 || desde >= hasta || hasta > f.tamano) {
      throw ArgumentError('mediablock: rango [$desde, $hasta) '
          'fuera de "$archivo" (0..${f.tamano})');
    }
    // Server local si hay .mld; si no, nulo (lo trae `remoto`).
    MoldeAbierto? server;
    try {
      server = await MediaServer.abrir(rutaMld: infoOk.ruta);
    } catch (_) {
      server = null;
    }
    final claveOk = claveArchivo ??
        await claveDe(
          claveSql: claveSql,
          passMolde: pass,
          molde: molde,
          archivo: archivo,
          salHex: infoOk.sal,
          salArchivoHex: salArchivoHex,
          anilloV4: infoOk.cifrado == ShakeXorMolde.marker
              ? await ClavesApp().llaveGlobalMolde()
              : null,
          cifrado: infoOk.cifrado,
        );
    final primero = desde ~/ f.trozo;
    final ultimo = (hasta - 1) ~/ f.trozo;
    // 1) caché primero, en UN solo SELECT (el scroll no espera nada:
    // el grid ya se armó con formato+nombre de la SQL).
    final crudos = <int, Uint8List>{};
    if (cache != null) {
      crudos.addAll(await cache.leerLote(
        archivo: archivo,
        indices: [for (var i = primero; i <= ultimo; i++) i],
      ));
    }
    final faltan = <int>[
      for (var i = primero; i <= ultimo; i++)
        if (!crudos.containsKey(i)) i
    ];
    // 2) lo que falta: UNA lectura del server (o remoto HF por
    // rangos si no hay .mld local) + UN guardado en lote.
    // A la caché solo se le pide una vez; al molde solo lo que
    // la caché no tenía (local o remoto, igual).
    if (faltan.isNotEmpty) {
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
        final rem = remoto;
        if (rem == null) {
          throw StateError('mediablock: no existe el bloque '
              '"${infoOk.ruta}" ni hay remoto para "$molde"');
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
            '· remoto "$archivo" [${iniOff}, ${iniOff + span}) '
            '($span bytes)',
          );
          final b = await rem(molde, iniOff, span);
          if (b == null || b.length != span) {
            throw StateError('mediablock: remoto incompleto '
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
      final lote = <int, Uint8List>{};
      for (var j = 0; j < faltan.length; j++) {
        crudos[faltan[j]] = leidos[j];
        lote[faltan[j]] = leidos[j];
      }
      if (cache != null) {
        await cache.guardarLote(archivo: archivo, paquetes: lote);
      }
    }
    final packs = <PaqueteCrudo>[
      for (var i = primero; i <= ultimo; i++) PaqueteCrudo(i, crudos[i]!)
    ];
    try {
      final clear = await _descifrarEnParalelo(
        claveArchivo: claveOk,
        passphrase: pass,
        sal: salArchivoHex == null
            ? ShakeXorMolde.salDesdeHex(infoOk.sal)
            : ShakeXorMolde.salDesdeHex(salArchivoHex),
        modo: infoOk.cifrado == ShakeXorMolde.legacyMarker
            ? ShakeXorMolde.legacyMarker
            : ShakeXorMolde.marker,
        archivo: archivo,
        fileIndex: fileIndex,
        trozo: f.trozo,
        tamano: f.tamano,
        desde: desde,
        hasta: hasta,
        paquetes: packs,
      );
      if (desde == 0 && hasta == f.tamano && manifestEntry != null) {
        final actualHash = await ShakeXorMolde.sha256Bytes(clear);
        if (manifestEntry['sha256'] != actualHash) {
          throw StateError(
            'mediablock: hash SHA-256 incorrecto para "$archivo"',
          );
        }
      }
      return clear;
    } catch (e) {
      // Un hash fallido puede indicar paquetes de otro .mld en caché.
      // (borrar/recrear con mismos nombres). Se purga el archivo
      // y se avisa; el próximo intento relee del server.
      if (('$e'.contains('no autentica') ||
              '$e'.contains('hash SHA-256 incorrecto')) &&
          cache != null) {
        await cache.limpiarArchivo(archivo);
        log?.call('⚠ caché envenenada de "$archivo" '
            '(molde "$molde"): purgada, reintentá');
      }
      rethrow;
    }
  }

  /// Descifra los trozos en DOS isolates y concatena en orden. Cada trozo
  /// es independiente (XOR indexado por bloque), así que alcanza con
  /// recortar el rango de cada grupo. Con un solo trozo no abre el segundo.
  static Future<Uint8List> _descifrarEnParalelo({
    required Uint8List claveArchivo,
    required String passphrase,
    required Uint8List sal,
    required String modo,
    required String archivo,
    required int fileIndex,
    required int trozo,
    required int tamano,
    required int desde,
    required int hasta,
    required List<PaqueteCrudo> paquetes,
  }) {
    Future<Uint8List> parte(int d, int h, List<PaqueteCrudo> p) =>
        Duro.descifrarRangoHilo(
          claveArchivo: claveArchivo,
          passphrase: passphrase,
          sal: sal,
          rango: RangoCrudo(
            modo: modo,
            archivo: archivo,
            fileIndex: fileIndex,
            desde: d,
            hasta: h,
            trozo: trozo,
            tamano: tamano,
            paquetes: p,
          ),
        );

    // v3 es UN flujo SHAKE continuo: el segundo isolate tendría que
    // regenerar desde el principio para posicionarse (más lento, no más
    // rápido). Solo v4 tiene bloques independientes y se parte.
    if (paquetes.length < 2 || modo != ShakeXorMolde.marker) {
      return parte(desde, hasta, paquetes);
    }
    // Reparto balanceado por BYTES (el último trozo puede ser corto):
    // se elige el corte que deja las dos mitades más parejas.
    var total = 0;
    for (final p in paquetes) {
      total += p.bytes.length;
    }
    var mitad = 1;
    var mejorDif = total;
    var prefijo = 0;
    for (var i = 0; i < paquetes.length - 1; i++) {
      prefijo += paquetes[i].bytes.length;
      final dif = (total - 2 * prefijo).abs();
      if (dif < mejorDif) {
        mejorDif = dif;
        mitad = i + 1;
      }
    }
    final a = paquetes.sublist(0, mitad);
    final b = paquetes.sublist(mitad);
    var hastaA = (a.last.indice + 1) * trozo;
    if (hastaA > hasta) hastaA = hasta;
    var desdeB = b.first.indice * trozo;
    if (desdeB < desde) desdeB = desde;
    return Future.wait([
      parte(desde, hastaA, a),
      parte(desdeB, hasta, b),
    ]).then((partes) {
      final fuera = Uint8List(partes[0].length + partes[1].length);
      fuera.setAll(0, partes[0]);
      fuera.setAll(partes[0].length, partes[1]);
      return fuera;
    });
  }

  static Future<List<MoldeInfo>> listarMoldes({
    required String claveSql,
  }) async {
    final caja = await abrirIndice(claveSql: claveSql);
    try {
      final filas = caja.listar(MediaBase.tablaMoldes, por: 'nombre');
      return [for (final f in filas) MoldeInfo.deMapa(f)];
    } finally {
      caja.cerrar();
    }
  }

  static Future<void> actualizarTags({
    required String claveSql,
    required String molde,
    required String archivo,
    required List<String> tags,
  }) async {
    final saneados = MediaBase.sanearTags(tags);
    final info = await moldeInfo(claveSql: claveSql, molde: molde);
    if (info?.cifrado == ShakeXorMolde.marker) {
      final files = await _filasV4(claveSql: claveSql, molde: molde);
      final file = files.where((entry) => entry.nombre == archivo);
      if (file.isEmpty) {
        throw StateError('mediablock: "$archivo" no está en "$molde"');
      }
      final id = file.first.id;
      final caja = await _cajaMolde(claveSql, molde);
      try {
        caja.db.execute('BEGIN;');
        try {
          caja.db.execute('DELETE FROM etiquetas_archivo WHERE id = ?;', [id]);
          for (final tag in saneados) {
            caja.agregar('etiquetas_archivo', {'id': id, 'tag': tag});
          }
          caja.db.execute('COMMIT;');
        } catch (_) {
          caja.db.execute('ROLLBACK;');
          rethrow;
        }
      } finally {
        caja.cerrar();
      }
      olvidarMolde(molde);
      return;
    }
    final caja = await _cajaMolde(claveSql, molde);
    try {
      final moldeKey = await _claveMoldeDe(caja, claveSql, molde);
      final todas = caja.listarDonde(
        MediaBase.tablaArchivos,
        'molde = ?',
        [molde],
      );
      Map<String, Object?>? f;
      for (final r in todas) {
        final real = await _filaReal(moldeKey, r);
        if ('${real['nombre']}' == archivo) {
          f = r;
          break;
        }
      }
      if (f == null) {
        throw StateError('mediablock: "$archivo" no está en "$molde"');
      }
      // OJO: si la fila es legacy (_c), hay que bajar el nombre real
      // a bruto; si no queda '§enc' para siempre (el _c se limpia abajo).
      final real = await _filaReal(moldeKey, f);
      final mapa = <String, Object?>{
        'nombre': real['nombre'],
        'formato': real['formato'],
        'nombre_c': '',
        'tags_c': '',
      };
      for (var i = 0; i < MediaBase.maxTags; i++) {
        mapa['tag${i + 1}'] = i < saneados.length ? saneados[i] : '';
      }
      caja.actualizar(MediaBase.tablaArchivos, (f['id'] as int?) ?? 0, mapa);
      olvidarMolde(molde);
    } finally {
      caja.cerrar();
    }
  }

  static Future<void> quitarEntrada({
    required String claveSql,
    required String molde,
    required String archivo,
  }) async {
    final caja = await _cajaMolde(claveSql, molde);
    try {
      final moldeKey = await _claveMoldeDe(caja, claveSql, molde);
      final todas = caja.listarDonde(
        MediaBase.tablaArchivos,
        'molde = ?',
        [molde],
      );
      Map<String, Object?>? f;
      for (final r in todas) {
        final real = await _filaReal(moldeKey, r);
        if ('${real['nombre']}' == archivo) {
          f = r;
          break;
        }
      }
      if (f == null) {
        throw StateError('mediablock: "$archivo" no está en "$molde"');
      }
      final id = (f['id'] as int?) ?? 0;
      caja.db.execute('BEGIN;');
      try {
        caja.agregar('papelera', {
          'molde': molde,
          'nombre': archivo,
          'fila': jsonEncode(f),
          'borrado': DateTime.now().millisecondsSinceEpoch,
        });
        caja.quitar(MediaBase.tablaArchivos, id);
        caja.db.execute('COMMIT;');
      } catch (_) {
        caja.db.execute('ROLLBACK;');
        rethrow;
      }
      olvidarMolde(molde);
    } finally {
      caja.cerrar();
    }
  }

  static Future<List<Map<String, Object?>>> papeleraDe({
    required String claveSql,
    required String molde,
  }) async {
    final caja = await _cajaMolde(claveSql, molde);
    try {
      final filas = caja.db.select(
        'SELECT id, nombre, borrado, fila FROM papelera '
        'WHERE molde = ? ORDER BY borrado DESC;',
        [molde],
      );
      return [
        for (final fila in filas)
          {
            'id': fila['id'] as int,
            'nombre': '${fila['nombre'] ?? ''}',
            'borrado': (fila['borrado'] as int?) ?? 0,
            'archivo': jsonDecode('${fila['fila']}') as Map<String, dynamic>,
          }
      ];
    } finally {
      caja.cerrar();
    }
  }

  static Future<void> restaurarPapelera({
    required String claveSql,
    required String molde,
    required int papeleraId,
  }) async {
    final caja = await _cajaMolde(claveSql, molde);
    try {
      final filas = caja.db.select(
        'SELECT fila FROM papelera WHERE id = ? AND molde = ?;',
        [papeleraId, molde],
      );
      if (filas.isEmpty) {
        throw StateError('mediablock: la entrada ya no está en la papelera');
      }
      final decoded = jsonDecode('${filas.first['fila']}');
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException(
            'mediablock: respaldo de papelera inválido');
      }
      final columnas = caja.campos(MediaBase.tablaArchivos).toSet();
      final archivo = <String, Object?>{
        for (final entry in decoded.entries)
          if (entry.key != 'id' && columnas.contains(entry.key))
            entry.key: entry.value,
      };
      if ('${archivo['molde'] ?? ''}' != molde ||
          '${archivo['nombre'] ?? ''}'.isEmpty) {
        throw const FormatException('mediablock: fila de respaldo incompleta');
      }
      final nombres = archivo.keys.map((k) => '"$k"').join(', ');
      final marcas = List.filled(archivo.length, '?').join(', ');
      caja.db.execute('BEGIN;');
      try {
        caja.db.execute(
          'INSERT INTO "${MediaBase.tablaArchivos}" ($nombres) '
          'VALUES ($marcas);',
          archivo.values.toList(),
        );
        caja.db.execute(
          'DELETE FROM papelera WHERE id = ? AND molde = ?;',
          [papeleraId, molde],
        );
        caja.db.execute('COMMIT;');
      } catch (_) {
        caja.db.execute('ROLLBACK;');
        rethrow;
      }
      olvidarMolde(molde);
    } finally {
      caja.cerrar();
    }
  }

  static Future<void> vaciarPapelera({
    required String claveSql,
    required String molde,
    int? papeleraId,
  }) async {
    final caja = await _cajaMolde(claveSql, molde);
    try {
      if (papeleraId == null) {
        caja.db.execute('DELETE FROM papelera WHERE molde = ?;', [molde]);
      } else {
        caja.db.execute(
          'DELETE FROM papelera WHERE id = ? AND molde = ?;',
          [papeleraId, molde],
        );
      }
    } finally {
      caja.cerrar();
    }
  }

  static Future<int> quitarDuplicados({
    required String claveSql,
    required String molde,
  }) async {
    // Duplicados por nombre REAL (descifrado), borra por id.
    final filas = await filasDe(claveSql: claveSql, molde: molde);
    final caja = await _cajaMolde(claveSql, molde);
    try {
      final vistos = <String>{};
      var borradas = 0;
      for (final f in filas) {
        if (!vistos.add(f.nombre)) {
          caja.quitar(MediaBase.tablaArchivos, f.id);
          borradas++;
        }
      }
      // Previas huérfanas (.prev/x#i sin archivo x): se van también.
      final previas = caja.listarDonde(
        MediaBase.tablaArchivos,
        'molde = ? AND nombre LIKE \'.prev/%\'',
        [molde],
      );
      for (final p in previas) {
        final n = '${p['nombre'] ?? ''}';
        // Base = entre el prefijo y el ÚLTIMO '#' (el nombre
        // puede traer '#' adentro; el índice va al final).
        var base = '';
        if (n.startsWith(PreviewMolde.prefijo)) {
          final resto = n.substring(PreviewMolde.prefijo.length);
          final h = resto.lastIndexOf('#');
          base = h < 0 ? resto : resto.substring(0, h);
        }
        if (base.isEmpty || !vistos.contains(base)) {
          caja.quitar(MediaBase.tablaArchivos, (p['id'] as int?) ?? 0);
          borradas++;
        }
      }
      olvidarMolde(molde);
      return borradas;
    } finally {
      caja.cerrar();
    }
  }

  /// Mueve los archivos de un molde a otro directorio (admin):
  /// .mld + su SQL, actualiza `moldes.ruta` y la entrada del índice.
  /// OJO: mueve (copia+borra), no duplica; olvida memos.
  static Future<void> moverMolde({
    required String claveSql,
    required String molde,
    required String passIndice,
    required String nuevoDir,
  }) async {
    MediaBase.exigirNombre('molde', molde);
    if (passIndice.isEmpty) {
      throw ArgumentError('mover: falta la pass del índice');
    }
    final ent = await Indice.entrada(pass: passIndice, nombre: molde);
    if (ent == null) {
      throw StateError('mover: "$molde" no está en el índice');
    }
    final dir = Directory(nuevoDir);
    await dir.create(recursive: true);
    final dbVieja = File('${ent['db_ruta'] ?? ''}');
    final mldViejo = File('${ent['mld_ruta'] ?? ''}');
    if (!await mldViejo.exists()) {
      throw StateError('mover: no existe ${ent['mld_ruta']}');
    }
    final baseDb = '${ent['db_ruta'] ?? ''}'.split('/').last;
    final dbNueva = File('${dir.path}/$baseDb');
    final mldNuevo = File('${dir.path}/$molde.mld');
    await mldViejo.copy(mldNuevo.path);
    if (await dbVieja.exists()) {
      await dbVieja.copy(dbNueva.path);
    } else {
      throw StateError('mover: no existe ${ent['db_ruta']}');
    }
    // Actualiza la ruta dentro de la SQL nueva.
    final caja = CajaSql();
    await caja.abrir(baseDb.replaceAll(RegExp(r'\.db$'), ''),
        carpeta: dir.path);
    try {
      final filas =
          caja.listarDonde(MediaBase.tablaMoldes, 'nombre = ?', [molde]);
      for (final r in filas) {
        caja.actualizar(MediaBase.tablaMoldes, (r['id'] as int?) ?? 0,
            {'ruta': mldNuevo.path});
      }
    } finally {
      caja.cerrar();
    }
    // Borra los viejos solo si los nuevos quedaron.
    await mldViejo.delete();
    await dbVieja.delete();
    await Indice.registrar(
      pass: passIndice,
      nombre: molde,
      dbRuta: dbNueva.path,
      mldRuta: mldNuevo.path,
      n: (ent['n'] as int?) ?? 0,
      total: (ent['total'] as int?) ?? 0,
      sal: '${ent['sal'] ?? ''}',
      passMolde: '${ent['pass'] ?? claveSql}',
    );
    olvidarMolde(molde);
  }

  /// Rastrea una carpeta: por cada `.mld` busca su SQL (`m_<n>.db`
  /// al lado o en Download, si no la vieja compartida) y lee sal,
  /// total y cantidad. Las SQL cifradas se abren con [claveSql];
  /// las legacy en plano se leen igual.
  static Future<List<Map<String, Object?>>> rastrearCarpeta(String dir,
      {String claveSql = ''}) async {
    final origen = Directory(dir);
    if (!await origen.exists()) {
      throw ArgumentError('rastrear: no existe "$dir"');
    }
    final moldes = <File>[];
    await for (final e in origen.list(recursive: true, followLinks: false)) {
      if (e is File && e.path.endsWith('.mld')) moldes.add(e);
    }
    moldes.sort((a, b) => a.path.compareTo(b.path));
    final fuera = <Map<String, Object?>>[];
    for (final mld in moldes) {
      final base = mld.uri.pathSegments.last;
      final nombre = base.replaceAll(RegExp(r'\.mld$'), '');
      try {
        MediaBase.exigirNombre('molde', nombre);
      } catch (_) {
        continue;
      }
      // Candidatas: m_<n>.db al lado, en Download, o vieja compartida.
      final candidatas = <String>[
        '${mld.parent.path}/m_$nombre.db',
        await rutaDbPropia(nombre),
      ];
      try {
        final sup = await getApplicationSupportDirectory();
        candidatas.add('${sup.path}/db/$baseDatos.db');
      } catch (_) {}
      final dl = await dirSql();
      if (dl != null) candidatas.add('$dl/$baseDatos.db');
      String? dbOk;
      Map<String, Object?>? fila;
      for (final c in candidatas) {
        try {
          final caja = CajaSql();
          await caja.abrirRuta(c, clave: claveSql);
          try {
            fila = caja.uno(MediaBase.tablaMoldes, 'nombre = ?', [nombre]);
            if (fila != null) {
              dbOk = c;
              break;
            }
          } finally {
            caja.cerrar();
          }
        } catch (_) {}
      }
      if (fila == null || dbOk == null) continue;
      var n = 0;
      try {
        final caja = CajaSql();
        await caja.abrirRuta(dbOk, clave: claveSql);
        try {
          n = caja.listarDonde(
              MediaBase.tablaArchivos, 'molde = ?', [nombre]).length;
        } finally {
          caja.cerrar();
        }
      } catch (_) {}
      fuera.add({
        'nombre': nombre,
        'mld_ruta': mld.path,
        'db_ruta': dbOk,
        'sal': '${fila['sal'] ?? ''}',
        'total': (fila['total'] as int?) ?? 0,
        'n': n,
      });
    }
    return fuera;
  }

  static String _formato(String nombreRel) {
    final base = nombreRel.split('/').last;
    final p = base.lastIndexOf('.');
    if (p <= 0 || p == base.length - 1) return 'sinformato';
    return base.substring(p + 1).toLowerCase();
  }
}
