part of 'indice.dart';

/// Dominio kaggle del indice (ver indice.dart).
/// Los metodos viven aca; Indice conserva wrappers con la misma firma.
class IndiceKaggle {
  /// Token de API de Kaggle (username + key), guardado en index.db cifrado.
  static Future<void> guardarCredencialesKaggle({
    required String pass,
    required String username,
    required String key,
  }) async {
    if (username.trim().isEmpty || key.trim().isEmpty) {
      throw ArgumentError('username y key de Kaggle son obligatorios');
    }
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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

  /// Anota que un molde ya se subió a Kaggle (slug del dataset).
  static Future<void> guardarKaggleSubido({
    required String pass,
    required String molde,
    required String slug,
    String espacio = 'dataset',
  }) async {
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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

}
