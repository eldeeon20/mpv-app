part of 'indice.dart';

/// Dominio moldes del indice (ver indice.dart).
/// Los metodos viven aca; Indice conserva wrappers con la misma firma.
class IndiceMoldes {
  /// Índice liviano: solo QUÉ sql + SU pass (+ .mld y números).
  static Future<List<Map<String, Object?>>> listarRaw(String pass) async {
    final caja = await Indice._caja(pass);
    try {
      final rs = caja.db.select('SELECT * FROM indice ORDER BY nombre;');
      final out = <Map<String, Object?>>[];
      for (final r in rs) {
        out.add(await _filaDe(caja, r));
      }
      return out;
    } finally {
      caja.cerrar();
    }
  }


  /// Nombres + pass_sql de todos los moldes, liviano (sin resolver
  /// rutas ni destinos fila por fila): para recorridos que necesitan
  /// la lista entera sin cargar el indice en mapas.
  static Future<List<({String nombre, String passSql})>> resumenesBusqueda(
      String pass) async {
    final caja = await Indice._caja(pass);
    try {
      final rs = caja.db.select(
        'SELECT nombre, pass_sql FROM indice ORDER BY nombre;',
      );
      return [
        for (final r in rs)
          (
            nombre: '${r['nombre'] ?? ''}',
            passSql: '${r['pass_sql'] ?? ''}',
          ),
      ];
    } finally {
      caja.cerrar();
    }
  }

  /// Una fila del índice ya mapeada (misma vista que listarRaw).
  static Future<Map<String, Object?>> _filaDe(CajaSql caja, Row r) async {
    final nombre = '${r['nombre'] ?? ''}';
    // Rutas resueltas: si el Indice.archivo ya no está donde decía el índice,
    // se muestra la ruta real (el índice es solo una pista).
    final sql = await Indice._resolverRuta('${r['sql'] ?? ''}', nombre, 'db');
    final mld = await Indice._resolverRuta('${r['mld'] ?? ''}', nombre, 'mld');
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
    return {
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
      // hash_*: con QUÉ nombre (hash256) vive cada Indice.archivo en HF.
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
    };
  }

  /// Una entrada del índice (relación: qué sql + su pass + rutas).
  static Future<Map<String, Object?>?> entrada({
    required String pass,
    required String nombre,
  }) async {
    // Una sola fila por nombre (antes: listarRaw = todo el indice
    // fila por fila, con sus rutas resueltas y consultas extra).
    final caja = await Indice._caja(pass);
    try {
      final rs = caja.db.select(
        'SELECT * FROM indice WHERE nombre = ?;',
        [nombre],
      );
      if (rs.isEmpty) return null;
      return await _filaDe(caja, rs.first);
    } finally {
      caja.cerrar();
    }
  }

  /// Historial rápido (MoldeInfo listos para abrir).
  static Future<List<MoldeInfo>> listar(String pass) async {
    final lista = await Indice.listarRaw(pass);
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
    final caja = await Indice._caja(pass);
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

  /// Guarda los hash256 con que viven .mld/.sql en HF. No toca lo demás.
  static Future<void> guardarHash({
    required String pass,
    required String nombre,
    required String hashMld,
    required String hashSql,
  }) async {
    final ent = await Indice.entrada(pass: pass, nombre: nombre);
    if (ent == null) {
      throw StateError('índice: "$nombre" no existe');
    }
    await Indice.registrar(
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
    final ent = await Indice.entrada(pass: pass, nombre: nombre);
    if (ent == null) {
      throw StateError('índice: "$nombre" no existe');
    }
    final cp = Indice.sanearCarpeta(carpeta);
    if (cp.contains('..')) {
      throw ArgumentError('índice: carpeta inválida "$carpeta"');
    }
    await Indice.registrar(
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
    final ent = await Indice.entrada(pass: pass, nombre: nombre);
    if (ent == null) return;
    await Indice.registrar(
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
    final ent = await Indice.entrada(pass: pass, nombre: nombre);
    if (ent == null) {
      throw StateError('índice: "$nombre" no existe');
    }
    await Indice.registrar(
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
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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
        await Indice.registrar(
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
          Indice.log?.call('⚠ "$nombre": SQL legacy (nombres/tags cifrados '
              'a mano) en $sqlPath');
        } else {
          Indice.log?.call('· "$nombre": SQL nueva (bruto) en $sqlPath');
        }
      }
      return nombres;
    } finally {
      caja.cerrar();
    }
  }

}
