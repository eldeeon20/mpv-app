part of 'indice.dart';

/// Dominio cuentas del indice (ver indice.dart).
/// Los metodos viven aca; Indice conserva wrappers con la misma firma.
class IndiceCuentas {
  static Future<List<CuentaNube>> cuentasNube(String pass) async {
    final caja = await Indice._caja(pass);
    try {
      Indice._tabla(caja.db);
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
      // v2: cuentas HF que viven solo como destinos (repo+token por molde),
      // nunca entraron a cloud_accounts y por eso no salían en Cuentas.
      final migrated2 = caja.db.select(
        'SELECT migration FROM config_migrations WHERE migration = ?;',
        ['cloud_accounts_v2'],
      );
      if (migrated2.isEmpty) {
        final dests = caja.db.select(
          'SELECT account_id, repo, token FROM indice_destinos '
          'WHERE provider = ? '
          "AND COALESCE(repo, '') != '' AND COALESCE(token, '') != '';",
          ['huggingface'],
        );
        for (final row in dests) {
          final repo = '${row['repo']}';
          final token = '${row['token']}';
          final aidRaw = '${row['account_id'] ?? ''}';
          final id = aidRaw.isNotEmpty
              ? aidRaw
              : 'hf_legacy_${base64Url.encode(utf8.encode(repo))}';
          caja.db.execute(
            'INSERT OR IGNORE INTO cloud_accounts'
            '(account_id, provider, name, destination, secret) '
            'VALUES (?, ?, ?, ?, ?);',
            [id, 'huggingface', repo, repo, token],
          );
        }
        caja.db.execute(
          'INSERT INTO config_migrations(migration) VALUES (?);',
          ['cloud_accounts_v2'],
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
    final caja = await Indice._caja(pass);
    try {
      Indice._tabla(caja.db);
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
    final caja = await Indice._caja(pass);
    try {
      Indice._tabla(caja.db);
      final referencias = caja.db.select(
        'SELECT nombre FROM indice_telegram WHERE account_id = ? LIMIT 1;',
        [id],
      );
      if (referencias.isNotEmpty) {
        throw StateError(
          'La cuenta está asociada al molde "${referencias.first['nombre']}". '
          'No se puede Indice.quitar mientras ese respaldo dependa de ella.',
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
    final cuentas = await Indice.cuentasNube(pass);
    for (final cuenta in cuentas) {
      if (cuenta.id == id) return cuenta;
    }
    return null;
  }

}
