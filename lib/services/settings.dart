import 'dart:convert';
import 'dart:typed_data';

import '../toolsec/toolsec.dart';
import 'app_db.dart';
import 'crypto_vault.dart';

/// Estado persistente del usuario, guardado en `app.db`
/// (tabla `kv`, clave `ajustes`, JSON directo).
///
/// El archivo completo ya va cifrado con ChaCha20 en AppDb; por eso
/// Settings no usa AES por valor. Solo se conserva AES/XOR para leer
/// y migrar blobs viejos.
class Settings {
  static final Settings instance = Settings._();
  Settings._();

  /// Toggle funcional del menú: mostrar la ruta/URI completa en media.
  bool mediaShowUri = false;

  /// Tema: 0 = sistema, 1 = claro, 2 = oscuro.
  int themeMode = 0;

  /// Partes crudas de Telegram a conservar en disco (0 = sin caché).
  int tgPartesCacheMax = 100;

  /// Llamadas acumuladas por fuente de rango sin .mld local
  /// ('huggingface', 'telegram', 'kaggle', 'servidor'). El pool de
  /// fuentes elige la menos llamada (ver mediablock/fuente_rango.dart).
  Map<String, int> fuenteRangoLlamadas = {};

  /// Servidores del enchufe P2P SOLO en memoria: [{nombre, pin, pub, npub}].
  /// La única copia persistente está en `indice.db` (tabla `p2p_servers`,
  /// cifrada). app.db no guarda servidores, claves P2P ni ningún pass.
  List<Map<String, dynamic>> p2pServers = [];

  /// Última URL WAN alcanzable del WS (para responder por Nostr).
  /// Solo en memoria: se recalcula al escuchar, no va a app.db.
  String p2pUltimaWan = '';

  /// Clave del archivo `app.db`. Ya no cifra valores nuevos de Settings;
  /// solo sirve para migrar blobs viejos.
  String get masterKey => AppDb.claveDb;

  bool _loaded = false;

  /// El load en curso (bootstrap lo dispara al arrancar). Los save()
  /// lo ESPERAN: guardar antes de cargar pisaba el archivo bueno con
  /// la memoria en defaults (vacía) → al reabrir, todo borrado.
  Future<void>? _cargando;

  /// Cola de guardados: los save() se EJECUTAN DE A UNO.
  static Future<void> _cola = Future.value();

  Future<void> save() {
    final t = _cola.then((_) async {
      try {
        await _cargando;
      } catch (_) {}
      await _guardarAhora();
    });
    _cola = t.catchError((_) {});
    return t;
  }

  Future<void> load() async {
    if (_loaded) return;
    _cargando ??= _cargar();
    try {
      await _cargando;
    } finally {
      _loaded = true;
    }
  }

  Future<void> _cargar() async {
    try {
      final kv = await AppDb.leer('ajustes');
      if (kv != null) await _cargarBytes(kv);
    } catch (e) {
      print('Settings.load error: $e');
    }
    await AppDb.tachar('config.pr');
    await AppDb.tachar('config.pr.bak');
    await AppDb.tachar('config.pr.tmp');
  }

  /// Vuelca los bytes guardados en memoria. true = ok.
  /// Acepta JSON directo (formato actual), envelope AES viejo y
  /// legado XOR. Los dos últimos se migran a JSON directo al guardar.
  Future<bool> _cargarBytes(Uint8List enc) async {
    try {
      Uint8List? plain;
      bool needsMigration = false;
      if (CryptoVault.isEnvelope(enc)) {
        plain = await CryptoVault.decrypt(enc, masterKey);
        needsMigration = true;
      } else {
        try {
          jsonDecode(utf8.decode(enc));
          plain = enc;
        } catch (_) {
          plain = ToolSec(masterKey).processBytes(enc);
          needsMigration = true;
        }
      }
      if (plain == null) {
        print('Settings.load: blob viejo no autenticado, defaults');
        return false;
      }
      final map = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
      mediaShowUri = map['mediaShowUri'] as bool? ?? false;
      themeMode = (map['themeMode'] as int?) ?? 0;
      tgPartesCacheMax = (map['tgPartesCacheMax'] as num?)?.toInt() ?? 100;
      final fr = map['fuenteRangoLlamadas'];
      if (fr is Map) {
        fuenteRangoLlamadas = {
          for (final e in fr.entries) '${e.key}': (e.value as num?)?.toInt() ?? 0,
        };
      }
      // app.db solo guarda configuración de la app. Nada de servidores,
      // claves P2P ni passes: si quedó alguna clave vieja, se ignora y se
      // borra al reescribir el ajuste.
      if (map.containsKey('p2pServers') ||
          map.containsKey('p2pUltimaWan') ||
          map.containsKey('pkarrKeys') ||
          map.containsKey('nostrKeys')) {
        needsMigration = true;
      }
      if (needsMigration) save();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _guardarAhora() async {
    try {
      final map = {
        'mediaShowUri': mediaShowUri,
        'themeMode': themeMode,
        'tgPartesCacheMax': tgPartesCacheMax,
        'fuenteRangoLlamadas': fuenteRangoLlamadas,
      };
      final plain = utf8.encode(jsonEncode(map));
      await AppDb.guardar('ajustes', Uint8List.fromList(plain));
    } catch (e) {
      print('Settings.save error: $e');
    }
  }
}
