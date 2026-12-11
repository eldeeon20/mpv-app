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

  /// Resumen por server sobre `p2p_destinos`: moldes movidos,
  /// bytes (mld+sql) y última actividad registrada. Incluye los
  /// servers registrados sin ningún molde (todo en 0). Ordenado
  /// por última actividad, más reciente primero.
  static Future<List<Map<String, Object?>>> resumenesServidores(
      String pass) async {
    final caja = await Indice._caja(pass);
    try {
      final porServer = <String, Map<String, Object?>>{};
      Map<String, Object?> fila(String server) =>
          porServer.putIfAbsent(
            server,
            () => <String, Object?>{
              'server': server,
              'moldes': 0,
              'total_bytes': 0,
              'promedio_bytes': 0,
              'ultima_actividad': 0,
            },
          );
      for (final r in caja.db.select('SELECT nombre FROM p2p_servers;')) {
        final s = '${r['nombre'] ?? ''}';
        if (s.isNotEmpty) fila(s);
      }
      for (final r in caja.db.select(
        'SELECT server, COUNT(*) AS moldes, '
        'COALESCE(SUM(mld_size), 0) AS mld, '
        'COALESCE(SUM(sql_size), 0) AS sql, '
        'COALESCE(MAX(updated_at), 0) AS ultima '
        'FROM p2p_destinos GROUP BY server;',
      )) {
        final s = '${r['server'] ?? ''}';
        if (s.isEmpty) continue;
        final f = fila(s);
        final moldes = (r['moldes'] as num?)?.toInt() ?? 0;
        final total = ((r['mld'] as num?) ?? 0).toInt() +
            ((r['sql'] as num?) ?? 0).toInt();
        f['moldes'] = moldes;
        f['total_bytes'] = total;
        f['promedio_bytes'] = moldes > 0 ? total ~/ moldes : 0;
        f['ultima_actividad'] = (r['ultima'] as num?)?.toInt() ?? 0;
      }
      final out = porServer.values.toList()
        ..sort((a, b) => ((b['ultima_actividad'] as num?)?.toInt() ?? 0)
            .compareTo((a['ultima_actividad'] as num?)?.toInt() ?? 0));
      return out;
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
