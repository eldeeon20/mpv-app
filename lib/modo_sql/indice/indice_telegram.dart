part of 'indice.dart';

/// Dominio telegram del indice (ver indice.dart).
/// Los metodos viven aca; Indice conserva wrappers con la misma firma.
class IndiceTelegram {
  static Future<void> guardarBotTelegram({
    required String pass,
    required String token,
    required String chatId,
  }) async {
    final caja = await Indice._caja(pass);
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

  static Future<({String token, String chatId})> botTelegram(
      String pass) async {
    final caja = await Indice._caja(pass);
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
    await Indice.guardarDestino(
      pass: pass,
      nombre: nombre,
      provider: 'telegram_bot',
      accountId: accountId,
      chatId: chatId,
      manifestFileId: fileId,
      messageThreadId: messageThreadId,
    );
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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

  static Future<void> guardarCredencialesTelegram({
    required String pass,
    required String apiId,
    required String apiHash,
  }) async {
    final id = int.tryParse(apiId.trim());
    if (id == null || id <= 0 || apiHash.trim().isEmpty) {
      throw ArgumentError('API ID y API Hash de Telegram son obligatorios');
    }
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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

}
