import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:hashlib/hashlib.dart' as hashlib;
import 'package:path_provider/path_provider.dart';

import '../src/rust/api/nostrn_gestion.dart' as nostr;
import '../src/rust/api/pkarr.dart' as pkarr;
import 'mediablock_p2p.dart';
import 'settings.dart';

/// Identidad del servidor P2P: claves Pkarr y Nostr, anuncio de la IP del
/// WebSocket en Pkarr y respuesta a DMs que traigan la pass master.
///
/// Las claves se guardan CIFRADAS con la pass master (Pkarr en su archivo,
/// Nostr en su cuenta); la master es la que el usuario define en la
/// pantalla del servidor. Nada se guarda en claro.
class IdentidadP2P {
  IdentidadP2P._();
  static final instancia = IdentidadP2P._();

  static const relaysPkarr = ['https://relay.pkarr.org', 'https://d.pkarr.org'];
  static const relaysNostr = [
    'wss://relay.damus.io',
    'wss://nos.lol',
    'wss://relay.nostr.band',
  ];
  static const ttlAnuncio = 1800; // 30 min: se renueva con la IP

  String _pkarrPublica = '';
  String _nostrPublica = '';

  String get pkarrPub => _pkarrPublica;
  String get npub => _nostrPublica;

  nostr.GestionViva? _viva;
  Timer? _timerDm;
  String _ultimaIp = '';

  /// Último evento del camino Nostr (para diagnosticar en pantalla).
  String ultimoAviso = '';

  /// Ids de un solo uso: se mandan por DM y el server los presenta en el
  /// WS para probar que es el mismo que acordó la conexión.
  final List<String> _idsValidos = [];

  /// DMs ya procesados (el relay puede repetir el mismo evento).
  final Set<String> _procesados = {};

  /// Backlog de relays al arrancar: la suscripción va sin `since`
  /// (NIP-59 randomiza la hora del envoltorio) y trae los últimos
  /// DMs aunque sean viejos. Todo rumor anterior a este instante
  /// (arranque menos gracia para relojes/en vuelo) se ignora.
  int _dmDesdeMs = 0;
  static const _dmGraciaMs = 2 * 60 * 1000;
  static const _dmAntiguoMs = 5 * 60 * 1000;

  String nuevoId() {
    final r = Random.secure();
    final id = List.generate(16, (_) => r.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    _idsValidos.add(id);
    while (_idsValidos.length > 20) {
      _idsValidos.removeAt(0);
    }
    return id;
  }

  /// Consume el id: válido una sola vez.
  bool consumirId(String id) => _idsValidos.remove(id);

  bool get activo => _viva != null;

  Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/p2p_identidad');
    await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> _dirNostr() async {
    final dir = Directory('${(await _dir()).path}/nostr');
    await dir.create(recursive: true);
    return dir;
  }

  /// Pub públicas guardadas en claro (no son secretas): permiten mostrar
  /// Pkarr/Nostr aunque todavía no se haya puesto la master del server.
  Future<void> cargarPublicas() async {
    try {
      final f = File('${(await _dir()).path}/publicas.txt');
      if (!await f.exists()) return;
      for (final l in await f.readAsLines()) {
        final i = l.indexOf('=');
        if (i <= 0) continue;
        final k = l.substring(0, i).trim();
        final v = l.substring(i + 1).trim();
        if (k == 'pkarr' && v.isNotEmpty) _pkarrPublica = v;
        if (k == 'nostr' && v.isNotEmpty) _nostrPublica = v;
      }
    } catch (_) {}
  }

  Future<void> _guardarPublicas() async {
    try {
      final f = File('${(await _dir()).path}/publicas.txt');
      await f.writeAsString(
          'pkarr=$_pkarrPublica\nnostr=$_nostrPublica\n');
    } catch (_) {}
  }

  /// Carga las claves con [master]; si no existen, las crea.
  Future<void> asegurar(String master) async {
    if (master.isEmpty) {
      throw ArgumentError('falta la pass master');
    }
    final dir = await _dir();
    _pkarrPublica = await pkarr.pkarrHasSavedKey(dir: dir.path)
        ? (await pkarr.pkarrLoadEncrypted(pin: master, dir: dir.path)).pubkey
        : (await pkarr.pkarrGenerateEncrypted(pin: master, dir: dir.path))
            .pubkey;
    final dirN = await _dirNostr();
    _nostrPublica = await nostr.gestionHayCuenta(dir: dirN.path)
        ? (await nostr.gestionCargarCuenta(pin: master, dir: dirN.path)).npub
        : (await nostr.gestionCrearCuenta(
                pin: master, dir: dirN.path, nombre: 'p2p'))
            .npub;
    await _guardarPublicas();
  }

  /// Publica [url] como TXT `ws` en Pkarr (si cambió desde la última vez).
  Future<void> publicarIp(String master, String url) async {
    if (url.isEmpty || url == _ultimaIp) return;
    final dir = await _dir();
    await pkarr.pkarrPublish(
      pin: master,
      dir: dir.path,
      name: 'ws',
      value: url,
      ttl: ttlAnuncio,
      mode: 'both',
      relays: relaysPkarr,
    );
    _ultimaIp = url;
  }

  /// Lee el TXT `ws` de un pkarr público (zbase32).
  Future<List<String>> resolver(String pkarrPub) => pkarr.pkarrResolve(
        pubkeyZbase32: pkarrPub,
        mode: 'both',
        relays: relaysPkarr,
        policy: 'network_only',
      );

  /// Arranca: publica la IP y escucha DMs. [urlActual] devuelve la URL del
  /// WS vigente. Si un DM trae `{"pass": master}`, responde `{"ws": url}`.
  Future<void> iniciar(String master, String Function() urlActual) async {
    // Las públicas quedan conocidas apenas se descifran las claves.
    await asegurar(master);
    if (_viva != null) return; // ya corre (índice o pantalla)
    _dmDesdeMs =
        DateTime.now().millisecondsSinceEpoch - _dmGraciaMs;
    // La IP NO se publica sola: se publica a mano desde la pantalla.
    final cuenta =
        await nostr.gestionCargarCuenta(pin: master, dir: (await _dirNostr()).path);
    final viva = await nostr.gestionNew(nsec: cuenta.nsec);
    _viva = viva;
    try {
      await viva
          .addRelays(dmRelays: relaysNostr, readRelays: relaysNostr)
          .timeout(const Duration(seconds: 8));
      await viva
          .subscribe(nSeconds: 0, nLimit: 50)
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      // Sin relays igual quedan las públicas; el poll reintenta.
    }

    _timerDm?.cancel();
    _timerDm = Timer.periodic(const Duration(seconds: 15),
        (_) => _procesarDms(master, urlActual));
  }

  Future<void> _procesarDms(
      String master, String Function() urlActual) async {
    final viva = _viva;
    if (viva == null) return;
    List<nostr.BandejaItem> items;
    try {
      items = await viva.pollBandeja();
    } catch (_) {
      return;
    }
    // Claves WS fijadas: el hash ata npub del que pregunta + pub del WS
    // + pass master, así no alcanza con conocer la master.
    final pubs = [
      for (final s in Settings.instance.p2pServers)
        if ('${s['pub'] ?? ''}'.isNotEmpty) '${s['pub']}',
    ];
    for (final item in items) {
      final clave =
          '${item.senderNpub}|${item.timestampMs}|${item.content}';
      if (!_procesados.add(clave)) continue;
      while (_procesados.length > 200) {
        _procesados.remove(_procesados.first);
      }
      // Lectura vieja: backlog de relays o replay tras reconectar.
      // El timestampMs es el del rumor (hora real de envío), no el
      // del giftwrap. Sin esto se respondía cada reenvío acumulado.
      if (item.timestampMs > 0 &&
          (item.timestampMs < _dmDesdeMs ||
              item.timestampMs <
                  DateTime.now().millisecondsSinceEpoch - _dmAntiguoMs)) {
        continue;
      }
      try {
        ultimoAviso = 'DM de ${item.senderNpub}: ${item.content}';
        final j = jsonDecode(item.content) as Map<String, dynamic>;
        if ('${j['pass'] ?? ''}' != master) {
          ultimoAviso += ' | pass NO coincide';
          continue;
        }
        final hash = '${j['hash'] ?? ''}';
        if (hash.isNotEmpty) {
          // Mismo orden que el server:
          // sha256(npub_app | npub_server | pub_ws | master)
          final esperado = pubs.map((pub) => hashlib.sha256
              .convert(utf8.encode(
                  '$_nostrPublica|${item.senderNpub}|$pub|$master'))
              .hex());
          if (!esperado.contains(hash)) {
            ultimoAviso += ' | hash NO coincide '
                '(mío=$_nostrPublica pub=${pubs.join(",")})';
            continue;
          }
        }
        final url = urlActual();
        if (url.isEmpty) {
          ultimoAviso += ' | sin URL de WS';
          continue;
        }
        final id = nuevoId();
        await viva.setPeer(npub: item.senderNpub);
        await viva.send(content: jsonEncode({'ws': url, 'id': id}));
        ultimoAviso += ' | RESPONDIDO $url id=$id';
      } catch (e) {
        ultimoAviso += ' | ERROR: $e';
      } finally {
        // Todo el camino Nostr queda en el log copiable de la pantalla.
        MediaBlockP2P.instancia.registrar('nostr: $ultimoAviso');
      }
    }
  }

  Future<void> detener() async {
    _timerDm?.cancel();
    _timerDm = null;
    final viva = _viva;
    _viva = null;
    try {
      await viva?.disconnect();
    } catch (_) {}
  }
}
