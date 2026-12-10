import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../db/caja_sql.dart';
import '../media_server/media_server.dart';

class CuentaNube {
  final String id;
  final String proveedor;
  final String nombre;
  final String destino;
  final String token;

  const CuentaNube({
    required this.id,
    required this.proveedor,
    required this.nombre,
    required this.destino,
    required this.token,
  });

  factory CuentaNube.fromRow(Map<String, Object?> row) => CuentaNube(
        id: '${row['account_id'] ?? ''}',
        proveedor: '${row['provider'] ?? ''}',
        nombre: '${row['name'] ?? ''}',
        destino: '${row['destination'] ?? ''}',
        token: '${row['secret'] ?? ''}',
      );
}

/// ÍNDICE en SQL de verdad (`indice.db` en Download) con SU PROPIA
/// CLAVE: el archivo va cifrado entero con sqlite3mc ChaCha20 y el
/// cifrado es transparente por página — jamás hay nada descifrado
/// en disco, sin temporales. Clave mala = no abre.
/// (El formato viejo de GCM entero se migra solo, una vez.)
///
/// Liviana: por molde solo QUÉ sql + SU pass + dónde está el .mld.
class Indice {
  static const archivo = 'indice.db';
  static const _viejoDb = 'catalogo.db';
  static const _viejoMlc = 'catalogo.mlc';

  /// Sumidero de avisos (lo viejo y lo automático se loguea siempre).
  static void Function(String s)? log;

  /// Pass del índice de ESTA sesión: se pone una vez al desbloquearlo y
  /// queda en memoria (nunca en disco). Las demás pantallas operan con
  /// `pass: ''` y reutilizan esta. No confundir con la master del server.
  static String _passSesion = '';

  /// true si el índice ya se desbloqueó en este proceso.
  static bool get desbloqueado => _passSesion.isNotEmpty;

  /// La pass de la sesión ('' si todavía no se desbloqueó).
  static String get passSesion => _passSesion;

  static Future<File> _file() async {
    final carpeta = await MediaBase.carpetaMoldes();
    return File('${carpeta.path}/$archivo');
  }

  /// Si existe la vieja `catalogo.db` y la nueva no, se adopta
  /// (se lee de ahí; el primer guardado ya escribe `indice.db`).
  static Future<File> _origen() async {
    final nuevo = await _file();
    if (await nuevo.exists()) return nuevo;
    final carpeta = await MediaBase.carpetaMoldes();
    final viejo = File('${carpeta.path}/$_viejoDb');
    if (await viejo.exists()) return viejo;
    return nuevo;
  }

  static Future<File> _tmp() async {
    final t = await getTemporaryDirectory();
    return File('${t.path}/catalogo_tmp.db');
  }

  static String _salHex(Uint8List sal) {
    return sal.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
  }

  static Future<Uint8List> _clave(String pass, String salHex) {
    return Duro.claveArchivoHilo(
      clave: pass,
      molde: 'catalogo',
      nombre: 'indice',
      salHex: salHex,
    );
  }

  static void _tabla(Database db) {
    db.execute('CREATE TABLE IF NOT EXISTS indice('
        'nombre TEXT PRIMARY KEY, sql TEXT, pass TEXT, pass_sql TEXT, '
        'mld TEXT, '
        'n INTEGER, total INTEGER, fecha INTEGER, sal TEXT, '
        'hf_repo TEXT, hf_token TEXT, version INTEGER, '
        'hash_mld TEXT, hash_sql TEXT, carpeta TEXT, alias TEXT);');
    // Índices viejos: agregar la pass del SQL sin perder lo que ya hay.
    final indiceCols = {
      for (final row in db.select('PRAGMA table_info(indice);'))
        '${row['name']}': true,
    };
    if (!indiceCols.containsKey('pass_sql')) {
      db.execute('ALTER TABLE indice ADD COLUMN pass_sql TEXT;');
    }
    if (!indiceCols.containsKey('alias')) {
      db.execute('ALTER TABLE indice ADD COLUMN alias TEXT;');
    }
    // Repo+token PROPIOS del índice (aparte de los moldes). Una sola fila.
    db.execute('CREATE TABLE IF NOT EXISTS indice_hf(repo TEXT, token TEXT);');
    db.execute(
        'CREATE TABLE IF NOT EXISTS telegram_bot_config(token TEXT, chat_id TEXT);');
    db.execute(
        'CREATE TABLE IF NOT EXISTS kaggle_config(username TEXT, key TEXT);');
    // Qué moldes ya se subieron a Kaggle (y con qué slug).
    db.execute('CREATE TABLE IF NOT EXISTS kaggle_subidos('
        'molde TEXT PRIMARY KEY, slug TEXT NOT NULL, espacio TEXT, '
        'updated_at INTEGER);');
    // Servidores del enchufe P2P: URL + passes para reconectar solo al
    // reiniciar. index.db ya va cifrado con la pass del índice.
    db.execute('CREATE TABLE IF NOT EXISTS p2p_servers('
        'nombre TEXT PRIMARY KEY, url TEXT NOT NULL, master TEXT, '
        'acceso TEXT, pub TEXT, npub TEXT, updated_at INTEGER);');
    final p2pCols = {
      for (final row in db.select('PRAGMA table_info(p2p_servers);'))
        '${row['name']}': true,
    };
    if (!p2pCols.containsKey('npub')) {
      db.execute('ALTER TABLE p2p_servers ADD COLUMN npub TEXT;');
    }
    // Respaldos en servers P2P (tabla aparte, como kaggle_subidos):
    // una fila por molde + nombre de server.
    db.execute('CREATE TABLE IF NOT EXISTS p2p_destinos('
        'nombre TEXT NOT NULL, server TEXT NOT NULL, '
        'mld_size INTEGER, sql_size INTEGER, updated_at INTEGER, '
        'PRIMARY KEY(nombre, server));');
    final kaggleCols = {
      for (final row in db.select('PRAGMA table_info(kaggle_subidos);'))
        '${row['name']}': true,
    };
    if (!kaggleCols.containsKey('espacio')) {
      db.execute('ALTER TABLE kaggle_subidos ADD COLUMN espacio TEXT;');
    }
    db.execute('CREATE TABLE IF NOT EXISTS cloud_accounts('
        'account_id TEXT PRIMARY KEY, provider TEXT NOT NULL, name TEXT NOT NULL, '
        'destination TEXT NOT NULL, secret TEXT NOT NULL);');
    db.execute('CREATE TABLE IF NOT EXISTS config_migrations('
        'migration TEXT PRIMARY KEY);');
    db.execute('CREATE TABLE IF NOT EXISTS telegram_user_config('
        'api_id TEXT, api_hash TEXT, database_key TEXT);');
    db.execute('CREATE TABLE IF NOT EXISTS indice_telegram('
        'nombre TEXT PRIMARY KEY, modo TEXT NOT NULL, chat_id TEXT, '
        'manifest_file_id TEXT, manifest_message_id INTEGER, '
        'mld_size INTEGER, sql_file_id TEXT, sql_message_id INTEGER, '
        'sql_size INTEGER, updated_at INTEGER, message_thread_id INTEGER);');
    final telegramCols = {
      for (final row in db.select('PRAGMA table_info(indice_telegram);'))
        '${row['name']}': true,
    };
    for (final col in {
      'account_id': 'TEXT',
      'sql_file_id': 'TEXT',
      'sql_message_id': 'INTEGER',
      'sql_size': 'INTEGER',
      'message_thread_id': 'INTEGER',
    }.entries) {
      if (!telegramCols.containsKey(col.key)) {
        db.execute(
          'ALTER TABLE indice_telegram ADD COLUMN ${col.key} ${col.value};',
        );
      }
    }
    // Destinos por molde: una fila por molde + cuenta (varias cuentas).
    // `prioridad` 0 = de ahí se baja primero.
    db.execute('CREATE TABLE IF NOT EXISTS indice_destinos('
        'nombre TEXT NOT NULL, provider TEXT NOT NULL, '
        "account_id TEXT NOT NULL DEFAULT '', "
        'prioridad INTEGER NOT NULL DEFAULT 0, '
        'repo TEXT, token TEXT, chat_id TEXT, '
        'manifest_file_id TEXT, manifest_message_id INTEGER, '
        'mld_size INTEGER, sql_file_id TEXT, sql_message_id INTEGER, '
        'sql_size INTEGER, updated_at INTEGER, message_thread_id INTEGER, '
        'PRIMARY KEY(nombre, provider, account_id));');
    final destinoCols = {
      for (final row in db.select('PRAGMA table_info(indice_destinos);'))
        '${row['name']}': true,
    };
    if (!destinoCols.containsKey('message_thread_id')) {
      db.execute(
        'ALTER TABLE indice_destinos ADD COLUMN message_thread_id INTEGER;',
      );
    }
    // Migración única: lo que ya había (1 HF + 1 Telegram por molde)
    // pasa a ser el destino prioridad 0. No se pierde nada.
    final yaMigrado = db.select(
      'SELECT migration FROM config_migrations WHERE migration = ?;',
      ['destinos_v1'],
    );
    if (yaMigrado.isEmpty) {
      for (final r in db.select(
          "SELECT nombre, hf_repo, hf_token FROM indice "
          "WHERE COALESCE(hf_repo, '') != '' AND COALESCE(hf_token, '') != '';")) {
        final repo = '${r['hf_repo']}';
        db.execute(
          'INSERT OR IGNORE INTO indice_destinos'
          '(nombre, provider, account_id, prioridad, repo, token, updated_at) '
          'VALUES (?, ?, ?, 0, ?, ?, ?);',
          [
            r['nombre'],
            'huggingface',
            'hf_legacy_${base64Url.encode(utf8.encode(repo))}',
            repo,
            '${r['hf_token']}',
            DateTime.now().millisecondsSinceEpoch,
          ],
        );
      }
      for (final r in db.select(
          'SELECT nombre, account_id, chat_id, manifest_file_id, '
          'manifest_message_id, mld_size, sql_file_id, sql_message_id, '
          'sql_size, message_thread_id FROM indice_telegram;')) {
        db.execute(
          'INSERT OR IGNORE INTO indice_destinos'
          '(nombre, provider, account_id, prioridad, chat_id, '
          'manifest_file_id, manifest_message_id, mld_size, sql_file_id, '
          'sql_message_id, sql_size, updated_at, message_thread_id) '
          'VALUES (?, ?, ?, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?);',
          [
            r['nombre'],
            'telegram_bot',
            '${r['account_id'] ?? ''}',
            '${r['chat_id'] ?? ''}',
            '${r['manifest_file_id'] ?? ''}',
            (r['manifest_message_id'] as int?) ?? 0,
            (r['mld_size'] as int?) ?? 0,
            '${r['sql_file_id'] ?? ''}',
            (r['sql_message_id'] as int?) ?? 0,
            (r['sql_size'] as int?) ?? 0,
            DateTime.now().millisecondsSinceEpoch,
            r['message_thread_id'],
          ],
        );
      }
      db.execute(
        'INSERT OR IGNORE INTO config_migrations(migration) VALUES (?);',
        ['destinos_v1'],
      );
    }
    // Migración: índices viejos sin columnas nuevas.
    final cols = {
      for (final r in db.select('PRAGMA table_info(indice);'))
        '${r['name']}': true
    };
    for (final c in [
      'hf_repo',
      'hf_token',
      'version',
      'hash_mld',
      'hash_sql',
      'carpeta'
    ]) {
      if (!cols.containsKey(c)) {
        db.execute(
            'ALTER TABLE indice ADD COLUMN $c ${c == 'version' ? 'INTEGER' : 'TEXT'};');
      }
    }
  }

  /// Descifra el índice a un temporal privado (lo crea vacío si no hay).
  static Future<File> _materializar(String pass) async {
    if (pass.isEmpty) {
      throw ArgumentError('índice: poné su propia clave');
    }
    final f = await _origen();
    final tmp = await _tmp();
    try {
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {}
    if (!await f.exists()) {
      final db = sqlite3.open(tmp.path);
      try {
        _tabla(db);
      } finally {
        db.dispose();
      }
      return tmp;
    }
    final raw = await f.readAsBytes();
    if (raw.length < 16 + 12 + 16) {
      throw StateError('índice: archivo corrupto o truncado');
    }
    final sal = raw.sublist(0, 16);
    final nonce = raw.sublist(16, 28);
    final resto = raw.sublist(28);
    final key = await _clave(pass, _salHex(sal));
    try {
      final mac = Mac(resto.sublist(resto.length - 16));
      final cipher = resto.sublist(12, resto.length - 16);
      final claro = await AesGcm.with256bits().decrypt(
        SecretBox(cipher, nonce: nonce, mac: mac),
        secretKey: SecretKey(key),
      );
      await tmp.writeAsBytes(claro, flush: true);
      return tmp;
    } catch (_) {
      throw StateError('índice: clave mal (no autentica)');
    }
  }

  /// Abre el índice: SQLite cifrado con sqlite3mc (clave = pass).
  /// Sin temporales descifrados en disco: el cifrado es transparente
  /// por página, nunca hay nada en claro fuera del proceso.
  /// Crea o migra del formato viejo (GCM entero) una sola vez.
  static Future<CajaSql> _caja(String pass) async {
    // Sin pass explícita se usa la del índice ya desbloqueado en esta
    // sesión: así el server/moldes no vuelven a pedirla.
    final clave = pass.isNotEmpty ? pass : _passSesion;
    if (clave.isEmpty) {
      throw ArgumentError('índice: poné su propia clave');
    }
    final f = await _file();
    final carpeta = await MediaBase.carpetaMoldes();
    final caja = CajaSql();
    if (await f.exists()) {
      try {
        await caja.abrirRuta(f.path, clave: clave);
        _tabla(caja.db);

        return caja;
      } catch (_) {
        caja.cerrar();
      }
      // No abrió con clave: formato viejo GCM → se migra una vez.
      await _migrarLegacy(clave, f);
    }
    await caja.abrir('indice', carpeta: carpeta.path, clave: clave);
    _tabla(caja.db);

    return caja;
  }

  static Object? _col(Row r, String c) {
    try {
      return r[c];
    } catch (_) {
      return null;
    }
  }

  /// Migra el índice viejo (AES-GCM entero) al SQLite cifrado.
  /// Lee todo en memoria, pisa el archivo y escribe el nuevo.
  static Future<void> _migrarLegacy(String pass, File f) async {
    log?.call('⚠ índice viejo (GCM entero) → migrando a SQL cifrada…');
    // _materializar lanza si la clave es mala: no se toca nada.
    final tmp = await _materializar(pass);
    final leidas = <Map<String, Object?>>[];
    final origen = sqlite3.open(tmp.path);
    try {
      for (final r in origen.select('SELECT * FROM indice;')) {
        leidas.add({
          'nombre': '${_col(r, 'nombre') ?? ''}',
          'sql': '${_col(r, 'sql') ?? ''}',
          'pass': '${_col(r, 'pass') ?? ''}',
          'mld': '${_col(r, 'mld') ?? ''}',
          'n': (_col(r, 'n') as int?) ?? 0,
          'total': (_col(r, 'total') as int?) ?? 0,
          'fecha': (_col(r, 'fecha') as int?) ?? 0,
          'sal': '${_col(r, 'sal') ?? ''}',
          'hf_repo': '${_col(r, 'hf_repo') ?? ''}',
          'hf_token': '${_col(r, 'hf_token') ?? ''}',
          'version': (_col(r, 'version') as int?) ?? 0,
        });
      }
    } finally {
      origen.dispose();
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
    final carpeta = await MediaBase.carpetaMoldes();
    final caja = CajaSql();
    await caja.abrir('indice', carpeta: carpeta.path, clave: pass);
    try {
      _tabla(caja.db);
      for (final m in leidas) {
        caja.db.execute(
          'INSERT OR REPLACE INTO indice(nombre, sql, pass, mld, n, '
          'total, fecha, sal, hf_repo, hf_token, version, hash_mld, '
          'hash_sql, carpeta, alias) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);',
          [
            m['nombre'],
            m['sql'],
            m['pass'],
            m['mld'],
            m['n'],
            m['total'],
            m['fecha'],
            m['sal'],
            m['hf_repo'],
            m['hf_token'],
            m['version'],
            '',
            '',
            '',
            '',
          ],
        );
      }
    } finally {
      caja.cerrar();
    }
    log?.call('✓ índice migrado a SQL cifrada (${leidas.length} molde(s))');
  }

  /// Asegura que el índice propio existe (vacío cifrado si es nuevo).
  /// Borra el `.mlc` viejo si quedó (la `catalogo.db` vieja se adopta
  /// en `_origen`, no se borra: el primer guardado ya escribe nuevo).
  static Future<void> asegurar(String pass) async {
    // Desbloqueo de sesión: la pass se recuerda en memoria y el resto de
    // la app (server incluido) opera sin volver a pedirla.
    final clave = pass.isNotEmpty ? pass : _passSesion;
    if (clave.isEmpty) return;
    try {
      final carpeta = await MediaBase.carpetaMoldes();
      final mlc = File('${carpeta.path}/$_viejoMlc');
      if (await mlc.exists()) await mlc.delete();
    } catch (_) {}
    final caja = await _caja(clave);
    caja.cerrar();
    // Recién con el archivo abierto queda como pass de la sesión: una
    // clave mala no deja el índice "desbloqueado" de mentira.
    _passSesion = clave;
  }

  /// El índice guarda las rutas como pista, pero el .mld/.db puede estar en
  /// cualquier lado (lo movés a mano o cambiás de carpeta). Si la ruta
  /// guardada no existe, se busca por nombre en las carpetas candidatas.
  static Future<String> _resolverRuta(
    String guardada,
    String nombre,
    String ext,
  ) async {
    if (guardada.isNotEmpty && await File(guardada).exists()) return guardada;

    final nombres = <String>{};
    if (guardada.isNotEmpty) nombres.add(guardada.split(RegExp(r'[/\\]')).last);
    if (nombre.isNotEmpty) nombres.add('$nombre.$ext');

    final raices = <String>{};
    if (guardada.isNotEmpty) raices.add(File(guardada).parent.path);
    try {
      raices.add((await MediaBase.carpetaMoldes()).path);
    } catch (_) {}
    if (Platform.isAndroid) {
      raices.add('/storage/emulated/0/Download');
    }
    try {
      raices.add('${(await getApplicationSupportDirectory()).path}/db');
      raices.add((await getApplicationSupportDirectory()).path);
    } catch (_) {}

    for (final raiz in raices) {
      for (final n in nombres) {
        final directo = File('$raiz${Platform.pathSeparator}$n');
        if (await directo.exists()) return directo.path;
      }
      final dir = Directory(raiz);
      if (!await dir.exists()) continue;
      try {
        await for (final e in dir.list(followLinks: false)) {
          if (e is! Directory) continue;
          for (final n in nombres) {
            final f = File('${e.path}${Platform.pathSeparator}$n');
            if (await f.exists()) return f.path;
          }
        }
      } catch (_) {}
    }
    return guardada;
  }

  /// Índice liviano: solo QUÉ sql + SU pass (+ .mld y números).
  static Future<List<Map<String, Object?>>> listarRaw(String pass) async {
    final caja = await _caja(pass);
    try {
      final rs = caja.db.select('SELECT * FROM indice ORDER BY nombre;');
      final out = <Map<String, Object?>>[];
      for (final r in rs) {
        final nombre = '${r['nombre'] ?? ''}';
        // Rutas resueltas: si el archivo ya no está donde decía el índice,
        // se muestra la ruta real (el índice es solo una pista).
        final sql = await _resolverRuta('${r['sql'] ?? ''}', nombre, 'db');
        final mld = await _resolverRuta('${r['mld'] ?? ''}', nombre, 'mld');
        // El destino con prioridad 0 manda para abrir/bajar de la nube.
        var hfRepo = '${r['hf_repo'] ?? ''}';
        var hfToken = '${r['hf_token'] ?? ''}';
        try {
          final dest = caja.db.select(
            'SELECT repo, token FROM indice_destinos '
            'WHERE nombre = ? AND provider = ? '
            "AND COALESCE(repo, '') != '' "
            'ORDER BY prioridad ASC, updated_at ASC LIMIT 1;',
            [nombre, 'huggingface'],
          );
          if (dest.isNotEmpty) {
            hfRepo = '${dest.first['repo'] ?? ''}';
            hfToken = '${dest.first['token'] ?? ''}';
          }
        } catch (_) {}
        // Server P2P: nombre/etiqueta del server con el respaldo más
        // reciente (el id de la cuenta destino ES ese nombre).
        var serverNombre = '';
        try {
          final destSrv = caja.db.select(
            'SELECT server FROM p2p_destinos '
            'WHERE nombre = ? '
            'ORDER BY updated_at DESC LIMIT 1;',
            [nombre],
          );
          if (destSrv.isNotEmpty) {
            serverNombre = '${destSrv.first['server'] ?? ''}';
          }
        } catch (_) {}
        var kaggleSlug = '';
        var kaggleEspacio = '';
        try {
          final kg = caja.db.select(
            'SELECT slug, espacio FROM kaggle_subidos '
            'WHERE molde = ? LIMIT 1;',
            [nombre],
          );
          if (kg.isNotEmpty) {
            kaggleSlug = '${kg.first['slug'] ?? ''}';
            kaggleEspacio = '${kg.first['espacio'] ?? ''}';
          }
        } catch (_) {}
        out.add({
          'nombre': nombre,
          'db': sql,
          'db_ruta': sql,
          'pass': '${r['pass'] ?? ''}',
          'pass_sql': '${r['pass_sql'] ?? ''}',
          'mld_ruta': mld,
          'n': (r['n'] as int?) ?? 0,
          'total': (r['total'] as int?) ?? 0,
          'fecha': (r['fecha'] as int?) ?? 0,
          'sal': '${r['sal'] ?? ''}',
          'cifrado': 'sql-chacha20',
          // HF: dónde vive remoto (repo_id = dir/user), con qué
          // token entrar y qué versión se subió por última vez.
          // hash_*: con QUÉ nombre (hash256) vive cada archivo en HF.
          // carpeta: anidado SOLO del índice ('' = raíz).
          'hf_repo': '${r['hf_repo'] ?? ''}',
          'hf_token': '${r['hf_token'] ?? ''}',
          'version': (r['version'] as int?) ?? 0,
          'hash_mld': '${r['hash_mld'] ?? ''}',
          'hash_sql': '${r['hash_sql'] ?? ''}',
          'carpeta': '${r['carpeta'] ?? ''}',
          'alias': '${r['alias'] ?? ''}',
          'server_nombre': serverNombre,
          'kaggle_slug': kaggleSlug,
          'kaggle_espacio': kaggleEspacio,
        });
      }
      return out;
    } finally {
      caja.cerrar();
    }
  }

  /// Una entrada del índice (relación: qué sql + su pass + rutas).
  static Future<Map<String, Object?>?> entrada({
    required String pass,
    required String nombre,
  }) async {
    final lista = await listarRaw(pass);
    for (final m in lista) {
      if ('${m['nombre']}' == nombre) return m;
    }
    return null;
  }

  /// Historial rápido (MoldeInfo listos para abrir).
  static Future<List<MoldeInfo>> listar(String pass) async {
    final lista = await listarRaw(pass);
    return [
      for (final m in lista)
        MoldeInfo(
          nombre: '${m['nombre'] ?? ''}',
          ruta: '${m['mld_ruta'] ?? ''}',
          fecha: (m['fecha'] as int?) ?? 0,
          total: (m['total'] as int?) ?? 0,
          sal: '${m['sal'] ?? ''}',
          cifrado: '${m['cifrado'] ?? ''}',
        )
    ];
  }

  static Future<void> registrar({
    required String pass,
    required String nombre,
    required String dbRuta,
    required String mldRuta,
    required int n,
    required int total,
    required String sal,
    String passMolde = '',
    String passSql = '',
    String hfRepo = '',
    String hfToken = '',
    int version = 0,
    // null = conserva lo que había (igual que HF con vacío).
    String? hashMld,
    String? hashSql,
    String? carpeta,
    String? alias,
  }) async {
    final caja = await _caja(pass);
    try {
      // Preserva HF si esta llamada no trae (registros viejos).
      var repo = hfRepo;
      var tok = hfToken;
      var ver = version;
      String? hm = hashMld;
      String? hs = hashSql;
      String? cp = carpeta;
      String? al = alias;
      try {
        final prev = caja.db.select(
            'SELECT hf_repo, hf_token, version, hash_mld, hash_sql, '
            'carpeta, alias FROM indice WHERE nombre = ?;',
            [nombre]);
        if (prev.isNotEmpty) {
          final p = prev.first;
          if (hfRepo.isEmpty && hfToken.isEmpty) {
            repo = '${p['hf_repo'] ?? ''}';
            tok = '${p['hf_token'] ?? ''}';
            ver = (p['version'] as int?) ?? 0;
          }
          hm ??= '${p['hash_mld'] ?? ''}';
          hs ??= '${p['hash_sql'] ?? ''}';
          cp ??= '${p['carpeta'] ?? ''}';
          al ??= '${p['alias'] ?? ''}';
        }
      } catch (_) {}
      caja.db.execute(
        'INSERT OR REPLACE INTO indice'
        '(nombre, sql, pass, pass_sql, mld, n, total, fecha, sal, '
        'hf_repo, hf_token, version, hash_mld, hash_sql, carpeta, alias) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);',
        [
          nombre,
          dbRuta,
          passMolde,
          passSql,
          mldRuta,
          n,
          total,
          DateTime.now().millisecondsSinceEpoch,
          sal,
          repo,
          tok,
          ver,
          hm ?? '',
          hs ?? '',
          cp ?? '',
          al ?? '',
        ],
      );
    } finally {
      caja.cerrar();
    }
  }

  /// Guarda/actualiza los datos HF de un molde (dir/user = repo_id,
  /// pass del molde y token de acceso). No toca lo demás.
  static Future<void> guardarHf({
    required String pass,
    required String nombre,
    required String hfRepo,
    required String hfToken,
  }) async {
    final ent = await entrada(pass: pass, nombre: nombre);
    if (ent == null) {
      throw StateError('índice: "$nombre" no existe');
    }
    await registrar(
      pass: pass,
      nombre: nombre,
      dbRuta: '${ent['db_ruta'] ?? ''}',
      mldRuta: '${ent['mld_ruta'] ?? ''}',
      n: (ent['n'] as int?) ?? 0,
      total: (ent['total'] as int?) ?? 0,
      sal: '${ent['sal'] ?? ''}',
      passMolde: '${ent['pass'] ?? ''}',
      hfRepo: hfRepo,
      hfToken: hfToken,
      version: (ent['version'] as int?) ?? 0,
      hashMld: '${ent['hash_mld'] ?? ''}',
      hashSql: '${ent['hash_sql'] ?? ''}',
      carpeta: '${ent['carpeta'] ?? ''}',
    );
    // Queda registrado como destino de ESE molde (varias cuentas).
    await guardarDestino(
      pass: pass,
      nombre: nombre,
      provider: 'huggingface',
      accountId: await cuentaIdDeRepo(pass, hfRepo),
      repo: hfRepo,
      token: hfToken,
    );
  }

  /// account_id de la cuenta HF que apunta a [repo] (o uno propio).
  static Future<String> cuentaIdDeRepo(String pass, String repo) async {
    final caja = await _caja(pass);
    try {
      final r = caja.db.select(
        'SELECT account_id FROM cloud_accounts '
        "WHERE provider = 'huggingface' AND destination = ? LIMIT 1;",
        [repo],
      );
      if (r.isNotEmpty && '${r.first['account_id'] ?? ''}'.isNotEmpty) {
        return '${r.first['account_id']}';
      }
    } catch (_) {
      // sin cuentas todavía: se usa un id propio del repo.
    } finally {
      caja.cerrar();
    }
    return 'hf_manual_${base64Url.encode(utf8.encode(repo))}';
  }

  /// Destinos (cuentas) de un molde, en orden de prioridad.
  static Future<List<Map<String, Object?>>> destinosMolde({
    required String pass,
    required String nombre,
    String? provider,
  }) async {
    final caja = await _caja(pass);
    try {
      final rows = caja.db.select(
        'SELECT nombre, provider, account_id, prioridad, repo, token, '
        'chat_id, manifest_file_id, manifest_message_id, mld_size, '
        'sql_file_id, sql_message_id, sql_size, updated_at, message_thread_id '
        'FROM indice_destinos WHERE nombre = ?'
        "${provider == null ? '' : ' AND provider = ?'} "
        'ORDER BY prioridad ASC, updated_at ASC;',
        [nombre, if (provider != null) provider],
      );
      return [
        for (final r in rows)
          {
            'nombre': '${r['nombre'] ?? ''}',
            'provider': '${r['provider'] ?? ''}',
            'account_id': '${r['account_id'] ?? ''}',
            'prioridad': (r['prioridad'] as int?) ?? 0,
            'repo': '${r['repo'] ?? ''}',
            'token': '${r['token'] ?? ''}',
            'chat_id': '${r['chat_id'] ?? ''}',
            'manifest_file_id': '${r['manifest_file_id'] ?? ''}',
            'manifest_message_id': (r['manifest_message_id'] as int?) ?? 0,
            'mld_size': (r['mld_size'] as int?) ?? 0,
            'sql_file_id': '${r['sql_file_id'] ?? ''}',
            'sql_message_id': (r['sql_message_id'] as int?) ?? 0,
            'sql_size': (r['sql_size'] as int?) ?? 0,
            'message_thread_id': (r['message_thread_id'] as int?),
            'updated_at': (r['updated_at'] as int?) ?? 0,
          },
      ];
    } finally {
      caja.cerrar();
    }
  }

  /// Agrega/actualiza un destino del molde. Si es nuevo, va al final
  /// (prioridad = último + 1); si ya existía, conserva su prioridad.
  static Future<void> guardarDestino({
    required String pass,
    required String nombre,
    required String provider,
    String accountId = '',
    int? prioridad,
    String repo = '',
    String token = '',
    String chatId = '',
    String manifestFileId = '',
    int manifestMessageId = 0,
    int mldSize = 0,
    String sqlFileId = '',
    int sqlMessageId = 0,
    int sqlSize = 0,
    int? messageThreadId,
  }) async {
    final caja = await _caja(pass);
    try {
      var p = prioridad;
      final ex = caja.db.select(
        'SELECT prioridad FROM indice_destinos '
        'WHERE nombre = ? AND provider = ? AND account_id = ?;',
        [nombre, provider, accountId],
      );
      if (p == null) {
        if (ex.isNotEmpty) {
          p = (ex.first['prioridad'] as int?) ?? 0;
        } else {
          final mx = caja.db.select(
            'SELECT COALESCE(MAX(prioridad), -1) + 1 AS p '
            'FROM indice_destinos WHERE nombre = ? AND provider = ?;',
            [nombre, provider],
          );
          p = (mx.first['p'] as int?) ?? 0;
        }
      }
      caja.db.execute(
        'INSERT OR REPLACE INTO indice_destinos'
        '(nombre, provider, account_id, prioridad, repo, token, chat_id, '
        'manifest_file_id, manifest_message_id, mld_size, sql_file_id, '
        'sql_message_id, sql_size, updated_at, message_thread_id) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);',
        [
          nombre,
          provider,
          accountId,
          p,
          repo,
          token,
          chatId,
          manifestFileId,
          manifestMessageId,
          mldSize,
          sqlFileId,
          sqlMessageId,
          sqlSize,
          DateTime.now().millisecondsSinceEpoch,
          messageThreadId,
        ],
      );
    } finally {
      caja.cerrar();
    }
  }

  static Future<void> quitarDestino({
    required String pass,
    required String nombre,
    required String provider,
    required String accountId,
  }) async {
    final caja = await _caja(pass);
    try {
      caja.db.execute(
        'DELETE FROM indice_destinos '
        'WHERE nombre = ? AND provider = ? AND account_id = ?;',
        [nombre, provider, accountId],
      );
    } finally {
      caja.cerrar();
    }
  }

  /// Reordena: el primero de [accountIds] queda con prioridad 0.
  static Future<void> reordenarDestinos({
    required String pass,
    required String nombre,
    required String provider,
    required List<String> accountIds,
  }) async {
    final caja = await _caja(pass);
    try {
      for (var i = 0; i < accountIds.length; i++) {
        caja.db.execute(
          'UPDATE indice_destinos SET prioridad = ? '
          'WHERE nombre = ? AND provider = ? AND account_id = ?;',
          [i, nombre, provider, accountIds[i]],
        );
      }
    } finally {
      caja.cerrar();
    }
  }

  /// Guarda el repo+token PROPIOS del índice (aparte de los moldes).
  /// No toca ningún molde: es para subir el índice solo, sin mezclar.
  static Future<void> guardarHfIndice({
    required String pass,
    required String hfRepo,
    required String hfToken,
  }) async {
    final caja = await _caja(pass);
    try {
      _tabla(caja.db);
      caja.db.execute('DELETE FROM indice_hf;');
      caja.db.execute('INSERT INTO indice_hf(repo, token) VALUES (?, ?);',
          [hfRepo, hfToken]);
    } finally {
      caja.cerrar();
    }
  }

  /// Repo+token propios del índice ('' si no se guardaron).
  static Future<({String repo, String token})> hfIndice(String pass) async {
    final caja = await _caja(pass);
    try {
      _tabla(caja.db);
      final r = caja.db.select('SELECT repo, token FROM indice_hf LIMIT 1;');
      if (r.isEmpty) return (repo: '', token: '');
      return (
        repo: '${r.first['repo'] ?? ''}',
        token: '${r.first['token'] ?? ''}'
      );
    } finally {
      caja.cerrar();
    }
  }

  static Future<void> guardarBotTelegram({
    required String pass,
    required String token,
    required String chatId,
  }) async {
    final caja = await _caja(pass);
    try {
      caja.db.execute('DELETE FROM telegram_bot_config;');
      caja.db.execute(
        'INSERT INTO telegram_bot_config(token, chat_id) VALUES (?, ?);',
        [token.trim(), chatId.trim()],
      );
    } finally {
      caja.cerrar();
    }
  }

  static Future<List<CuentaNube>> cuentasNube(String pass) async {
    final caja = await _caja(pass);
    try {
      _tabla(caja.db);
      final migrated = caja.db.select(
        'SELECT migration FROM config_migrations WHERE migration = ?;',
        ['cloud_accounts_v1'],
      );
      if (migrated.isEmpty) {
        final bot = caja.db.select(
          'SELECT token, chat_id FROM telegram_bot_config LIMIT 1;',
        );
        if (bot.isNotEmpty &&
            '${bot.first['token'] ?? ''}'.isNotEmpty &&
            '${bot.first['chat_id'] ?? ''}'.isNotEmpty) {
          caja.db.execute(
            'INSERT OR IGNORE INTO cloud_accounts'
            '(account_id, provider, name, destination, secret) '
            'VALUES (?, ?, ?, ?, ?);',
            [
              'telegram_bot_legacy',
              'telegram_bot',
              'Bot Telegram anterior',
              '${bot.first['chat_id']}',
              '${bot.first['token']}',
            ],
          );
        }
        final hf = caja.db.select(
          'SELECT DISTINCT hf_repo, hf_token FROM indice '
          "WHERE COALESCE(hf_repo, '') != '' "
          "AND COALESCE(hf_token, '') != '';",
        );
        for (final row in hf) {
          final repo = '${row['hf_repo']}';
          final token = '${row['hf_token']}';
          final id = 'hf_legacy_${base64Url.encode(utf8.encode(repo))}';
          caja.db.execute(
            'INSERT OR IGNORE INTO cloud_accounts'
            '(account_id, provider, name, destination, secret) '
            'VALUES (?, ?, ?, ?, ?);',
            [id, 'huggingface', repo, repo, token],
          );
        }
        caja.db.execute(
          'INSERT INTO config_migrations(migration) VALUES (?);',
          ['cloud_accounts_v1'],
        );
      }
      return [
        for (final row in caja.db.select(
          'SELECT account_id, provider, name, destination, secret '
          'FROM cloud_accounts ORDER BY provider, name;',
        ))
          CuentaNube.fromRow(row)
      ];
    } finally {
      caja.cerrar();
    }
  }

  static Future<String> guardarCuentaNube({
    required String pass,
    required String provider,
    required String name,
    required String destination,
    required String secret,
    String? id,
  }) async {
    if (!{'telegram_bot', 'huggingface', 'kaggle'}.contains(provider)) {
      throw ArgumentError.value(provider, 'provider', 'Proveedor inválido');
    }
    if (name.trim().isEmpty ||
        destination.trim().isEmpty ||
        secret.trim().isEmpty) {
      throw ArgumentError('Nombre, destino y credencial son obligatorios');
    }
    final accountId = id ??
        '${provider}_${DateTime.now().microsecondsSinceEpoch}_'
            '${Random.secure().nextInt(1 << 32).toRadixString(16)}';
    final caja = await _caja(pass);
    try {
      _tabla(caja.db);
      caja.db.execute(
        'INSERT OR REPLACE INTO cloud_accounts'
        '(account_id, provider, name, destination, secret) VALUES (?, ?, ?, ?, ?);',
        [
          accountId,
          provider,
          name.trim(),
          destination.trim(),
          secret.trim(),
        ],
      );
    } finally {
      caja.cerrar();
    }
    return accountId;
  }

  static Future<void> quitarCuentaNube({
    required String pass,
    required String id,
  }) async {
    final caja = await _caja(pass);
    try {
      _tabla(caja.db);
      final referencias = caja.db.select(
        'SELECT nombre FROM indice_telegram WHERE account_id = ? LIMIT 1;',
        [id],
      );
      if (referencias.isNotEmpty) {
        throw StateError(
          'La cuenta está asociada al molde "${referencias.first['nombre']}". '
          'No se puede quitar mientras ese respaldo dependa de ella.',
        );
      }
      caja.db.execute(
        'DELETE FROM cloud_accounts WHERE account_id = ?;',
        [id],
      );
    } finally {
      caja.cerrar();
    }
  }

  static Future<CuentaNube?> cuentaNube({
    required String pass,
    required String id,
  }) async {
    final cuentas = await cuentasNube(pass);
    for (final cuenta in cuentas) {
      if (cuenta.id == id) return cuenta;
    }
    return null;
  }

  static Future<({String token, String chatId})> botTelegram(
      String pass) async {
    final caja = await _caja(pass);
    try {
      final rows = caja.db.select(
        'SELECT token, chat_id FROM telegram_bot_config LIMIT 1;',
      );
      if (rows.isEmpty) return (token: '', chatId: '');
      return (
        token: '${rows.first['token'] ?? ''}',
        chatId: '${rows.first['chat_id'] ?? ''}',
      );
    } finally {
      caja.cerrar();
    }
  }

  static Future<void> guardarManifiestoTelegram({
    required String pass,
    required String nombre,
    String accountId = '',
    required String chatId,
    required String fileId,
    int? messageThreadId,
  }) async {
    await guardarDestino(
      pass: pass,
      nombre: nombre,
      provider: 'telegram_bot',
      accountId: accountId,
      chatId: chatId,
      manifestFileId: fileId,
      messageThreadId: messageThreadId,
    );
    final caja = await _caja(pass);
    try {
      caja.db.execute(
        'DELETE FROM indice_telegram WHERE nombre = ?;',
        [nombre],
      );
    } finally {
      caja.cerrar();
    }
  }

  static Future<Map<String, Object?>?> manifiestoTelegram({
    required String pass,
    required String nombre,
  }) async {
    final caja = await _caja(pass);
    try {
      // Prioridad 0 = de esa cuenta se baja primero.
      final destinos = caja.db.select(
        'SELECT account_id, chat_id, manifest_file_id, manifest_message_id, '
        'mld_size, sql_file_id, sql_message_id, sql_size, updated_at, '
        'message_thread_id '
        'FROM indice_destinos WHERE nombre = ? AND provider = ? '
        'ORDER BY prioridad ASC, updated_at ASC LIMIT 1;',
        [nombre, 'telegram_bot'],
      );
      if (destinos.isNotEmpty) {
        final row = destinos.first;
        return {
          'modo': 'bot',
          'account_id': '${row['account_id'] ?? ''}',
          'chat_id': '${row['chat_id'] ?? ''}',
          'manifest_file_id': '${row['manifest_file_id'] ?? ''}',
          'manifest_message_id': (row['manifest_message_id'] as int?) ?? 0,
          'mld_size': (row['mld_size'] as int?) ?? 0,
          'sql_file_id': '${row['sql_file_id'] ?? ''}',
          'sql_message_id': (row['sql_message_id'] as int?) ?? 0,
          'sql_size': (row['sql_size'] as int?) ?? 0,
          'message_thread_id': row['message_thread_id'] as int?,
          'updated_at': (row['updated_at'] as int?) ?? 0,
        };
      }
      final rows = caja.db.select(
        'SELECT modo, account_id, chat_id, manifest_file_id, manifest_message_id, '
        'mld_size, sql_file_id, sql_message_id, sql_size, updated_at, '
        'message_thread_id '
        'FROM indice_telegram WHERE nombre = ?;',
        [nombre],
      );
      if (rows.isEmpty) return null;
      final row = rows.first;
      return {
        'modo': '${row['modo'] ?? ''}',
        'account_id': '${row['account_id'] ?? ''}',
        'chat_id': '${row['chat_id'] ?? ''}',
        'manifest_file_id': '${row['manifest_file_id'] ?? ''}',
        'manifest_message_id': (row['manifest_message_id'] as int?) ?? 0,
        'mld_size': (row['mld_size'] as int?) ?? 0,
        'sql_file_id': '${row['sql_file_id'] ?? ''}',
        'sql_message_id': (row['sql_message_id'] as int?) ?? 0,
        'sql_size': (row['sql_size'] as int?) ?? 0,
        'message_thread_id': row['message_thread_id'] as int?,
        'updated_at': (row['updated_at'] as int?) ?? 0,
      };
    } finally {
      caja.cerrar();
    }
  }

  static Future<Set<String>> moldesTelegram(String pass) async {
    final caja = await _caja(pass);
    try {
      final rows = caja.db.select(
        'SELECT nombre FROM indice_destinos WHERE provider = ? '
        'UNION SELECT nombre FROM indice_telegram WHERE modo = ?;',
        ['telegram_bot', 'bot'],
      );
      return {
        for (final row in rows)
          if ('${row['nombre'] ?? ''}'.isNotEmpty) '${row['nombre']}',
      };
    } finally {
      caja.cerrar();
    }
  }

  /// Token de API de Kaggle (username + key), guardado en index.db cifrado.
  static Future<void> guardarCredencialesKaggle({
    required String pass,
    required String username,
    required String key,
  }) async {
    if (username.trim().isEmpty || key.trim().isEmpty) {
      throw ArgumentError('username y key de Kaggle son obligatorios');
    }
    final caja = await _caja(pass);
    try {
      caja.db.execute('DELETE FROM kaggle_config;');
      caja.db.execute(
        'INSERT INTO kaggle_config(username, key) VALUES (?, ?);',
        [username.trim(), key.trim()],
      );
    } finally {
      caja.cerrar();
    }
  }

  static Future<({String username, String key})> credencialesKaggle(
      String pass) async {
    final caja = await _caja(pass);
    try {
      // Primero las cuentas nuevas (cloud_accounts), después el token
      // único viejo (kaggle_config) para no perder lo ya guardado.
      final r = caja.db.select(
          "SELECT destination, secret FROM cloud_accounts "
          "WHERE provider = 'kaggle' ORDER BY name LIMIT 1;");
      if (r.isNotEmpty) {
        return (
          username: '${r.first['destination'] ?? ''}',
          key: '${r.first['secret'] ?? ''}',
        );
      }
      final viejo =
          caja.db.select('SELECT username, key FROM kaggle_config LIMIT 1;');
      if (viejo.isEmpty) return (username: '', key: '');
      return (
        username: '${viejo.first['username'] ?? ''}',
        key: '${viejo.first['key'] ?? ''}',
      );
    } finally {
      caja.cerrar();
    }
  }

  /// Guarda (o pisa) el respaldo de un molde en un server P2P.
  static Future<void> guardarDestinoServer({
    required String pass,
    required String nombre,
    required String server,
    int mldSize = 0,
    int sqlSize = 0,
  }) async {
    final caja = await _caja(pass);
    try {
      caja.db.execute(
        'INSERT OR REPLACE INTO p2p_destinos'
        '(nombre, server, mld_size, sql_size, updated_at) '
        'VALUES (?, ?, ?, ?, ?);',
        [
          nombre,
          server,
          mldSize,
          sqlSize,
          DateTime.now().millisecondsSinceEpoch,
        ],
      );
    } finally {
      caja.cerrar();
    }
  }

  /// Servers que tienen respaldo de un molde (más reciente primero).
  static Future<List<Map<String, Object?>>> destinosServer({
    required String pass,
    required String nombre,
  }) async {
    final caja = await _caja(pass);
    try {
      return [
        for (final r in caja.db.select(
          'SELECT nombre, server, mld_size, sql_size, updated_at '
          'FROM p2p_destinos WHERE nombre = ? '
          'ORDER BY updated_at DESC;',
          [nombre],
        ))
          {
            'nombre': '${r['nombre'] ?? ''}',
            'server': '${r['server'] ?? ''}',
            'mld_size': (r['mld_size'] as int?) ?? 0,
            'sql_size': (r['sql_size'] as int?) ?? 0,
            'updated_at': (r['updated_at'] as int?) ?? 0,
          },
      ];
    } finally {
      caja.cerrar();
    }
  }

  /// Guarda (o pisa) un servidor P2P para reconectar y autenticar solo.
  static Future<void> guardarServidorP2P({
    String pass = '',
    required String nombre,
    required String master,
    required String acceso,
    String pub = '',
    String npub = '',
  }) async {
    final caja = await _caja(pass);
    try {
      caja.db.execute(
        'INSERT OR REPLACE INTO p2p_servers'
        '(nombre, url, master, acceso, pub, npub, updated_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?);',
        [
          nombre,
          // La URL cambia (la IP no es identidad): no se guarda.
          '',
          master,
          acceso,
          pub,
          npub,
          DateTime.now().millisecondsSinceEpoch,
        ],
      );
    } finally {
      caja.cerrar();
    }
  }

  static Future<List<Map<String, Object?>>> servidoresP2P(
      [String pass = '']) async {
    final caja = await _caja(pass);
    try {
      return caja.db.select(
          'SELECT nombre, master, acceso, pub, npub FROM p2p_servers '
          'ORDER BY nombre;');
    } finally {
      caja.cerrar();
    }
  }

  static Future<void> quitarServidorP2P({
    String pass = '',
    required String nombre,
  }) async {
    final caja = await _caja(pass);
    try {
      caja.db.execute(
          'DELETE FROM p2p_servers WHERE nombre = ?;', [nombre]);
    } finally {
      caja.cerrar();
    }
  }

  /// Anota que un molde ya se subió a Kaggle (slug del dataset).
  static Future<void> guardarKaggleSubido({
    required String pass,
    required String molde,
    required String slug,
    String espacio = 'dataset',
  }) async {
    final caja = await _caja(pass);
    try {
      caja.db.execute(
        'INSERT OR REPLACE INTO kaggle_subidos'
        '(molde, slug, espacio, updated_at) VALUES (?, ?, ?, ?);',
        [molde, slug, espacio, DateTime.now().millisecondsSinceEpoch],
      );
    } finally {
      caja.cerrar();
    }
  }

  /// Moldes ya subidos a Kaggle: molde -> (slug, espacio).
  /// El espacio ('dataset' o 'model') dice de dónde recuperarlo.
  static Future<Map<String, ({String slug, String espacio})>>
      kaggleSubidos(String pass) async {
    final caja = await _caja(pass);
    try {
      final filas = caja.db.select(
          "SELECT molde, slug, COALESCE(espacio, 'dataset') AS espacio "
          'FROM kaggle_subidos;');
      return {
        for (final f in filas)
          '${f['molde']}': (
            slug: '${f['slug']}',
            espacio: '${f['espacio']}',
          ),
      };
    } finally {
      caja.cerrar();
    }
  }

  static Future<void> guardarCredencialesTelegram({
    required String pass,
    required String apiId,
    required String apiHash,
  }) async {
    final id = int.tryParse(apiId.trim());
    if (id == null || id <= 0 || apiHash.trim().isEmpty) {
      throw ArgumentError('API ID y API Hash de Telegram son obligatorios');
    }
    final caja = await _caja(pass);
    try {
      final previous = caja.db.select(
        'SELECT database_key FROM telegram_user_config LIMIT 1;',
      );
      final databaseKey = previous.isEmpty
          ? base64Encode(
              List<int>.generate(32, (_) => Random.secure().nextInt(256)))
          : '${previous.first['database_key'] ?? ''}';
      caja.db.execute('DELETE FROM telegram_user_config;');
      caja.db.execute(
        'INSERT INTO telegram_user_config(api_id, api_hash, database_key) '
        'VALUES (?, ?, ?);',
        [id.toString(), apiHash.trim(), databaseKey],
      );
    } finally {
      caja.cerrar();
    }
  }

  static Future<({String apiId, String apiHash, String databaseKey})>
      credencialesTelegram(String pass) async {
    final caja = await _caja(pass);
    try {
      final rows = caja.db.select(
        'SELECT api_id, api_hash, database_key '
        'FROM telegram_user_config LIMIT 1;',
      );
      if (rows.isEmpty) {
        return (apiId: '', apiHash: '', databaseKey: '');
      }
      return (
        apiId: '${rows.first['api_id'] ?? ''}',
        apiHash: '${rows.first['api_hash'] ?? ''}',
        databaseKey: '${rows.first['database_key'] ?? ''}',
      );
    } finally {
      caja.cerrar();
    }
  }

  /// Guarda los hash256 con que viven .mld/.sql en HF. No toca lo demás.
  static Future<void> guardarHash({
    required String pass,
    required String nombre,
    required String hashMld,
    required String hashSql,
  }) async {
    final ent = await entrada(pass: pass, nombre: nombre);
    if (ent == null) {
      throw StateError('índice: "$nombre" no existe');
    }
    await registrar(
      pass: pass,
      nombre: nombre,
      dbRuta: '${ent['db_ruta'] ?? ''}',
      mldRuta: '${ent['mld_ruta'] ?? ''}',
      n: (ent['n'] as int?) ?? 0,
      total: (ent['total'] as int?) ?? 0,
      sal: '${ent['sal'] ?? ''}',
      passMolde: '${ent['pass'] ?? ''}',
      hfRepo: '${ent['hf_repo'] ?? ''}',
      hfToken: '${ent['hf_token'] ?? ''}',
      version: (ent['version'] as int?) ?? 0,
      hashMld: hashMld,
      hashSql: hashSql,
    );
  }

  /// Mueve un molde a otra carpeta DEL ÍNDICE (anidar, solo índice:
  /// ni SQL ni .mld se tocan). '' = raíz.
  /// Normaliza una carpeta del índice: sin `/` inicial ni final,
  /// sin dobles, `\` → `/`. Un `/` suelto o vacío = raíz ('').
  /// Sin esto, `/a` y `a` son grupos distintos y el molde "desaparece".
  static String sanearCarpeta(String carpeta) {
    var cp = carpeta.trim().replaceAll('\\', '/');
    cp = cp.replaceAll(RegExp(r'/+'), '/');
    cp = cp.replaceAll(RegExp(r'^/|/$'), '');
    return cp;
  }

  static Future<void> mover({
    required String pass,
    required String nombre,
    required String carpeta,
  }) async {
    final ent = await entrada(pass: pass, nombre: nombre);
    if (ent == null) {
      throw StateError('índice: "$nombre" no existe');
    }
    final cp = sanearCarpeta(carpeta);
    if (cp.contains('..')) {
      throw ArgumentError('índice: carpeta inválida "$carpeta"');
    }
    await registrar(
      pass: pass,
      nombre: nombre,
      dbRuta: '${ent['db_ruta'] ?? ''}',
      mldRuta: '${ent['mld_ruta'] ?? ''}',
      n: (ent['n'] as int?) ?? 0,
      total: (ent['total'] as int?) ?? 0,
      sal: '${ent['sal'] ?? ''}',
      passMolde: '${ent['pass'] ?? ''}',
      hfRepo: '${ent['hf_repo'] ?? ''}',
      hfToken: '${ent['hf_token'] ?? ''}',
      version: (ent['version'] as int?) ?? 0,
      hashMld: '${ent['hash_mld'] ?? ''}',
      hashSql: '${ent['hash_sql'] ?? ''}',
      carpeta: cp,
    );
  }

  /// Marca la versión remota recién subida de un molde.
  static Future<void> marcarVersion({
    required String pass,
    required String nombre,
    required int version,
  }) async {
    final ent = await entrada(pass: pass, nombre: nombre);
    if (ent == null) return;
    await registrar(
      pass: pass,
      nombre: nombre,
      dbRuta: '${ent['db_ruta'] ?? ''}',
      mldRuta: '${ent['mld_ruta'] ?? ''}',
      n: (ent['n'] as int?) ?? 0,
      total: (ent['total'] as int?) ?? 0,
      sal: '${ent['sal'] ?? ''}',
      passMolde: '${ent['pass'] ?? ''}',
      hfRepo: '${ent['hf_repo'] ?? ''}',
      hfToken: '${ent['hf_token'] ?? ''}',
      version: version,
    );
  }

  /// Edita a mano las rutas de una entrada (por si el archivo está
  /// en un lugar no físico: URL, IP, etc.). No valida nada: si la
  /// ruta no abre, el error sale al abrir el molde.
  static Future<void> actualizarRutas({
    required String pass,
    required String nombre,
    required String dbRuta,
    required String mldRuta,
    String? passMolde,
    String? passSql,
    String? alias,
  }) async {
    final ent = await entrada(pass: pass, nombre: nombre);
    if (ent == null) {
      throw StateError('índice: "$nombre" no existe');
    }
    await registrar(
      pass: pass,
      nombre: nombre,
      dbRuta: dbRuta.isEmpty ? '${ent['db_ruta'] ?? ''}' : dbRuta,
      mldRuta: mldRuta.isEmpty ? '${ent['mld_ruta'] ?? ''}' : mldRuta,
      n: (ent['n'] as int?) ?? 0,
      total: (ent['total'] as int?) ?? 0,
      sal: '${ent['sal'] ?? ''}',
      passMolde: passMolde ?? '${ent['pass'] ?? ''}',
      passSql: passSql ?? '${ent['pass_sql'] ?? ''}',
      hfRepo: '${ent['hf_repo'] ?? ''}',
      hfToken: '${ent['hf_token'] ?? ''}',
      version: (ent['version'] as int?) ?? 0,
      alias: alias ?? '${ent['alias'] ?? ''}',
    );
  }

  /// Renombra una carpeta del índice (solo `carpeta`, no toca .mld/SQL).
  static Future<void> renombrarCarpeta(
    String pass,
    String de,
    String a,
  ) async {
    final caja = await _caja(pass);
    try {
      final filas = caja.db.select('SELECT nombre, carpeta FROM indice;');
      for (final r in filas) {
        final c = '${r['carpeta'] ?? ''}';
        if (c != de && !c.startsWith('$de/')) continue;
        final nuevo = a.isEmpty ? '' : '$a${c.substring(de.length)}';
        caja.db.execute('UPDATE indice SET carpeta = ? WHERE nombre = ?;', [
          nuevo,
          '${r['nombre']}',
        ]);
      }
    } finally {
      caja.cerrar();
    }
  }

  static Future<void> quitar({
    required String pass,
    required String nombre,
  }) async {
    final caja = await _caja(pass);
    try {
      caja.db.execute('DELETE FROM indice WHERE nombre = ?;', [nombre]);
      caja.db
          .execute('DELETE FROM indice_telegram WHERE nombre = ?;', [nombre]);
    } finally {
      caja.cerrar();
    }
  }

  /// Escaneo inverso: "esta SQL, ¿tiene algún molde?"
  /// Abre la SQL, lee su tabla de moldes (la SQL sabe dónde está
  /// cada .mld) y registra cada hallazgo con dbRuta = esta SQL.
  /// El índice aprende dónde está cada SQL. Retorna los nombres.
  static Future<List<String>> escanearSql({
    required String pass,
    required String sqlPath,
    String claveSql = '',
  }) async {
    final caja = CajaSql();
    await caja.abrirRuta(sqlPath, clave: claveSql);
    try {
      late final List<Map<String, Object?>> filas;
      try {
        filas = caja.listar(MediaBase.tablaMoldes, por: 'nombre');
      } catch (_) {
        return [];
      }
      final nombres = <String>[];
      for (final f in filas) {
        final nombre = '${f['nombre'] ?? ''}';
        if (nombre.isEmpty || nombres.contains(nombre)) continue;
        final legacy = '${f['nombre_c'] ?? ''}'.isNotEmpty;
        await registrar(
          pass: pass,
          nombre: nombre,
          dbRuta: sqlPath,
          mldRuta: '${f['ruta'] ?? ''}',
          n: 0,
          total: (f['total'] as int?) ?? 0,
          sal: '${f['sal'] ?? ''}',
        );
        nombres.add(nombre);
        if (legacy) {
          log?.call('⚠ "$nombre": SQL legacy (nombres/tags cifrados '
              'a mano) en $sqlPath');
        } else {
          log?.call('· "$nombre": SQL nueva (bruto) en $sqlPath');
        }
      }
      return nombres;
    } finally {
      caja.cerrar();
    }
  }
}
