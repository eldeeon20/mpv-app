part of 'indice.dart';

/// Dominio servidor del indice (ver indice.dart).
/// Los metodos viven aca; Indice conserva wrappers con la misma firma.
class IndiceServidor {
  /// Guarda (o pisa) el respaldo de un molde en un server P2P.
  static Future<void> guardarDestinoServer({
    required String pass,
    required String nombre,
    required String server,
    int mldSize = 0,
    int sqlSize = 0,
  }) async {
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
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
    final caja = await Indice._caja(pass);
    try {
      caja.db.execute(
          'DELETE FROM p2p_servers WHERE nombre = ?;', [nombre]);
    } finally {
      caja.cerrar();
    }
  }

}
