part of 'indice.dart';

/// Dominio hf del indice (ver indice.dart).
/// Los metodos viven aca; Indice conserva wrappers con la misma firma.
class IndiceHf {
  /// Guarda/actualiza los datos HF de un molde (dir/user = repo_id,
  /// pass del molde y token de acceso). No toca lo demás.
  static Future<void> guardarHf({
    required String pass,
    required String nombre,
    required String hfRepo,
    required String hfToken,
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
      hfRepo: hfRepo,
      hfToken: hfToken,
      version: (ent['version'] as int?) ?? 0,
      hashMld: '${ent['hash_mld'] ?? ''}',
      hashSql: '${ent['hash_sql'] ?? ''}',
      carpeta: '${ent['carpeta'] ?? ''}',
    );
    // Queda registrado como destino de ESE molde (varias cuentas).
    await Indice.guardarDestino(
      pass: pass,
      nombre: nombre,
      provider: 'huggingface',
      accountId: await Indice.cuentaIdDeRepo(pass, hfRepo),
      repo: hfRepo,
      token: hfToken,
    );
  }

  /// account_id de la cuenta HF que apunta a [repo] (o uno propio).
  static Future<String> cuentaIdDeRepo(String pass, String repo) async {
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
    try {
      Indice._tabla(caja.db);
      caja.db.execute('DELETE FROM indice_hf;');
      caja.db.execute('INSERT INTO indice_hf(repo, token) VALUES (?, ?);',
          [hfRepo, hfToken]);
    } finally {
      caja.cerrar();
    }
  }

  /// Repo+token propios del índice ('' si no se guardaron).
  static Future<({String repo, String token})> hfIndice(String pass) async {
    final caja = await Indice._caja(pass);
    try {
      Indice._tabla(caja.db);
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

}
