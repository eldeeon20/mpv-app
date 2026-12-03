import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

/// Caché en disco de PARTES crudas bajadas de Telegram Bot API.
/// Evita volver a pedir el mismo `.mldpart` al leer otros rangos.
/// El tope es por CANTIDAD de partes (configurable), no por bytes.
class TgParteCache {
  TgParteCache._();

  static final TgParteCache instance = TgParteCache._();

  Database? _db;
  int limitePartes = 100;

  Future<Database> _abrir() async {
    final d = _db;
    if (d != null) return d;
    final dir = await getApplicationSupportDirectory();
    final archivo = File('${dir.path}/tg_partes_cache.db');
    final db = sqlite3.open(archivo.path);
    db.execute('CREATE TABLE IF NOT EXISTS tg_partes('
        'molde TEXT NOT NULL, offset INTEGER NOT NULL, '
        'tamano INTEGER NOT NULL, file_id TEXT NOT NULL, '
        'datos BLOB NOT NULL, fecha INTEGER NOT NULL, '
        'PRIMARY KEY(molde, offset));');
    db.execute('CREATE INDEX IF NOT EXISTS tg_partes_fecha '
        'ON tg_partes(fecha);');
    _db = db;
    return db;
  }

  Future<List<int>?> leer(String molde, int offset) async {
    final db = await _abrir();
    final rs = db.select(
      'SELECT datos FROM tg_partes WHERE molde = ? AND offset = ?;',
      [molde, offset],
    );
    if (rs.isEmpty) return null;
    final bytes = rs.first['datos'];
    if (bytes is! List<int>) return null;
    db.execute('UPDATE tg_partes SET fecha = ? '
        'WHERE molde = ? AND offset = ?;', [
      DateTime.now().millisecondsSinceEpoch,
      molde,
      offset,
    ]);
    return bytes;
  }

  Future<void> guardar({
    required String molde,
    required int offset,
    required int tamano,
    required String fileId,
    required List<int> datos,
  }) async {
    final db = await _abrir();
    db.execute('INSERT OR REPLACE INTO tg_partes'
        '(molde, offset, tamano, file_id, datos, fecha) '
        'VALUES (?, ?, ?, ?, ?, ?);', [
      molde,
      offset,
      tamano,
      fileId,
      datos,
      DateTime.now().millisecondsSinceEpoch,
    ]);
    await _evictar(db);
  }

  Future<int> contar() async {
    final db = await _abrir();
    final rs = db.select('SELECT COUNT(*) AS n FROM tg_partes;');
    return (rs.first['n'] as int?) ?? 0;
  }

  Future<int> bytesTotales() async {
    final db = await _abrir();
    final rs = db.select('SELECT COALESCE(SUM(tamano), 0) AS n FROM tg_partes;');
    return (rs.first['n'] as int?) ?? 0;
  }

  Future<int> evictar({int? hasta}) async {
    final db = await _abrir();
    return _evictar(db, hasta: hasta);
  }

  Future<int> _evictar(Database db, {int? hasta}) async {
    final tope = hasta ?? limitePartes;
    if (tope <= 0) {
      db.execute('DELETE FROM tg_partes;');
      return 0;
    }
    final rs = db.select('SELECT COUNT(*) AS n FROM tg_partes;');
    final n = (rs.first['n'] as int?) ?? 0;
    if (n <= tope) return 0;
    final aBorrar = n - tope;
    final viejas = db.select(
      'SELECT molde, offset FROM tg_partes ORDER BY fecha ASC LIMIT ?;',
      [aBorrar],
    );
    db.execute('BEGIN IMMEDIATE;');
    try {
      for (final r in viejas) {
        db.execute('DELETE FROM tg_partes '
            'WHERE molde = ? AND offset = ?;', [
          r['molde'],
          r['offset'],
        ]);
      }
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }
    return aBorrar;
  }

  Future<void> limpiarMolde(String molde) async {
    final db = await _abrir();
    db.execute('DELETE FROM tg_partes WHERE molde = ?;', [molde]);
  }

  void cerrar() {
    _db?.close();
    _db = null;
  }
}
