import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'notificaciones.dart';
import 'settings.dart';

/// Una conexión WebSocket con un servidor ciego MediaBlock.
///
/// Mismo protocolo que el servidor: texto = JSON de control,
/// binario = datos. El PIN se manda como primer mensaje.
class ConexionP2P {
  ConexionP2P({required this.clave, this.onLog});

  /// Identificador local: URL, `escuchar:<puerto>` o el nombre del server.
  String clave;
  final void Function(String)? onLog;

  void _log(String linea) => onLog?.call('$clave: $linea');

  WebSocket? _ws;
  HttpServer? _http;
  final _mensajes = StreamController<dynamic>.broadcast();
  final _estados = StreamController<Map<String, String>>.broadcast();
  String _estado = 'desconectado';
  bool autenticado = false;
  String pub = '';
  String npub = '';
  String nombre = '';
  bool certificado = false;
  Completer<String>? _proof;
  Completer<int>? _statPendiente;
  Future<String>? _certificando;

  final _pendientes = <String, Completer<void>>{};
  IOSink? _bajada;
  int _bajadaFalta = -1;
  Completer<void>? _bajadaFin;

  Stream<dynamic> get mensajes => _mensajes.stream;
  Stream<Map<String, String>> get estados => _estados.stream;
  Map<String, String> get estadosActuales => {
        'ws': _estado,
        if (nombre.isNotEmpty) 'server': nombre,
      };
  bool get conectado => _ws != null;
  bool get escuchando => _http != null;

  void _emitir(String estado) {
    _estado = estado;
    _log('estado: $estado');
    if (!_estados.isClosed) _estados.add(estadosActuales);
  }

  Future<void> conectar(String url) async {
    await cerrar();
    _emitir('conectando');
    final ws = await WebSocket.connect(url.trim());
    _escucharSocket(ws);
  }

  /// Modo inverso: escucha en [puerto] y el servidor se conecta en `/ws`.
  Future<int> escuchar(int puerto) async {
    await cerrar();
    final server = await HttpServer.bind(InternetAddress.anyIPv4, puerto);
    _http = server;
    _emitir('escuchando en ${server.port}');
    server.listen((req) async {
      if (req.uri.path != '/ws' ||
          !WebSocketTransformer.isUpgradeRequest(req)) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      _escucharSocket(await WebSocketTransformer.upgrade(req));
    });
    return server.port;
  }

  void _escucharSocket(WebSocket ws) {
    _ws = ws;
    ws.pingInterval = const Duration(seconds: 20);
    _emitir('conectado');
    ws.listen(
      (m) {
        if (m is List<int>) {
          _alBinario(Uint8List.fromList(m));
          return;
        }
        final texto = '$m';
        try {
          final json = jsonDecode(texto) as Map<String, dynamic>;
          final op = '${json['op'] ?? ''}';
          if (_statPendiente != null && json['size'] is num) {
            _statPendiente!.complete((json['size'] as num).toInt());
            _statPendiente = null;
          }
          if (op == 'hello') {
            pub = '${json['pub'] ?? ''}';
            npub = '${json['npub'] ?? npub}';
            nombre = '${json['server'] ?? nombre}';
            _log('hello server=$nombre pub=$pub npub=$npub');
            // Aviso al sistema: entró un servidor (una vez por conexión).
            unawaited(Notificaciones.mostrar(
                'Servidor conectado',
                '$nombre${npub.isEmpty ? '' : ' · $npub'}'));
            if (!_estados.isClosed) _estados.add(estadosActuales);
          }
          if (json['error'] != null) _log('error del server: ${json['error']}');
          if (json['ok'] == true && json['server'] != null) {
            // El server confirmó el auth: el estado vale para toda la app,
            // no solo para la pantalla que esté abierta.
            autenticado = true;
            _log('autenticado con $nombre');
          }
          if (op == 'proof') {
            final sig = '${json['sig'] ?? ''}';
            final c = _proof;
            if (c != null && !c.isCompleted) c.complete(sig);
          }
          if (op == 'get_ready') {
            _bajadaFalta = (json['length'] as num?)?.toInt() ?? 0;
            if (_bajadaFalta == 0) unawaited(_terminarBajada());
          }
          if (op == 'put_error') {
            // Sin esto la subida quedaba colgada esperando put_ok.
            _pendientes
                .remove('put_ok')
                ?.completeError(StateError('el server rechazó la subida'));
          }
          _pendientes.remove(op)?.complete();
        } catch (_) {}
        _mensajes.add(texto);
      },
      onDone: () {
        _ws = null;
        autenticado = false;
        certificado = false;
        if (_bajadaFin != null && !_bajadaFin!.isCompleted) {
          _bajadaFin!.completeError(StateError('conexión cerrada'));
        }
        unawaited(_bajada?.close());
        _bajada = null;
        for (final c in _pendientes.values) {
          if (!c.isCompleted) c.completeError(StateError('conexión cerrada'));
        }
        _pendientes.clear();
        // Si seguimos escuchando, el estado no es "desconectado": el
        // HttpServer sigue aceptando otra conexión del peer.
        _emitir(_http != null
            ? 'escuchando en ${_http!.port}'
            : 'cerrado (código ${ws.closeCode ?? '?'})');
      },
      onError: (e) {
        _log('error de socket: $e');
        _emitir('error: $e');
      },
    );
  }

  void _alBinario(Uint8List datos) {
    final bajada = _bajada;
    if (bajada != null) {
      bajada.add(datos);
      if (_bajadaFalta > 0) {
        _bajadaFalta -= datos.length;
        if (_bajadaFalta <= 0) unawaited(_terminarBajada());
      }
      return;
    }
    _mensajes.add(datos);
  }

  Future<void> _terminarBajada() async {
    // Cerrar (y vaciar) el sink ANTES de completar: quien espera
    // _bajadaFin lee el destino enseguida y en Windows el archivo
    // sigue ocupado/incompleto si el close va en segundo plano.
    final bajada = _bajada;
    _bajada = null;
    try {
      await bajada?.close();
    } catch (_) {}
    if (_bajadaFin != null && !_bajadaFin!.isCompleted) {
      _bajadaFin!.complete();
    }
  }

  /// Autentica al server: le pide firmar un nonce y verifica la firma
  /// Ed25519 contra la clave fijada ([pubEsperada]). Devuelve su pub.
  Future<String> certificar({String? pubEsperada}) {
    final enCurso = _certificando;
    if (enCurso != null) return enCurso;
    late final Future<String> f;
    f = _certificarInterno(pubEsperada: pubEsperada).whenComplete(() {
      if (identical(_certificando, f)) _certificando = null;
    });
    _certificando = f;
    return f;
  }

  Future<String> _certificarInterno({String? pubEsperada}) async {
    for (var i = 0; i < 50 && pub.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (pub.isEmpty) {
      throw StateError('el server no anunció su clave pública');
    }
    if (pubEsperada != null &&
        pubEsperada.isNotEmpty &&
        pubEsperada != pub) {
      throw StateError('la clave del server cambió (posible suplantación)');
    }
    final rnd = Random.secure();
    final nonce = Uint8List.fromList(
        List<int>.generate(32, (_) => rnd.nextInt(256)));
    _proof = Completer<String>();
    enviar({
      'op': 'challenge',
      'nonce': nonce.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
    });
    final sigHex = await _proof!.future.timeout(const Duration(seconds: 15));

    Uint8List hexBytes(String h) => Uint8List.fromList([
          for (var i = 0; i + 1 < h.length; i += 2)
            int.parse(h.substring(i, i + 2), radix: 16),
        ]);
    final firma = Signature(
      hexBytes(sigHex),
      publicKey:
          SimplePublicKey(hexBytes(pub), type: KeyPairType.ed25519),
    );
    if (!await Ed25519().verify(nonce, signature: firma)) {
      throw StateError('la firma del server no es válida');
    }
    certificado = true;
    return pub;
  }

  void enviar(Map<String, Object?> comando) {
    _ws?.add(jsonEncode(comando));
  }

  void enviarBinario(Uint8List datos) {
    _ws?.add(datos);
  }

  /// Sube un archivo con el protocolo put (streaming).
  Future<void> subirArchivo(String nombre, File archivo) async {
    final tam = await archivo.length();
    final listo = Completer<void>();
    final fin = Completer<void>();
    _pendientes['put_ready'] = listo;
    _pendientes['put_ok'] = fin;
    enviar({'op': 'put', 'name': nombre, 'size': tam});
    await listo.future.timeout(const Duration(seconds: 30));
    await for (final trozo in archivo.openRead()) {
      enviarBinario(
          trozo is Uint8List ? trozo : Uint8List.fromList(trozo));
    }
    await fin.future.timeout(const Duration(minutes: 10));
  }

  /// Tamaño remoto vía `stat` (para pedir por rangos).
  Future<int> tamanoRemoto(String nombre) async {
    final c = Completer<int>();
    _statPendiente = c;
    enviar({'op': 'stat', 'name': nombre});
    try {
      return await c.future.timeout(const Duration(seconds: 15));
    } finally {
      if (identical(_statPendiente, c)) _statPendiente = null;
    }
  }

  /// Baja [largo] bytes desde [inicio] del archivo remoto a [destino],
  /// por rangos de 8 MiB (nunca todo de una).
  Future<void> bajarArchivo(String nombre, File destino,
      {int inicio = 0, int? largo}) async {
    final total = largo ?? await tamanoRemoto(nombre);
    if (total <= 0) {
      await destino.writeAsBytes(const <int>[]);
      return;
    }
    const tamRango = 8 * 1024 * 1024;
    final fin = inicio + total;
    var pos = inicio;
    while (pos < fin) {
      final pedir = fin - pos > tamRango ? tamRango : fin - pos;
      await _bajarRango(nombre, destino, pos, pedir, anexar: pos > inicio);
      pos += pedir;
    }
  }

  Future<void> _bajarRango(
      String nombre, File destino, int inicio, int largo,
      {required bool anexar}) async {
    final listo = Completer<void>();
    _bajadaFin = Completer<void>();
    _bajada = destino.openWrite(
        mode: anexar ? FileMode.append : FileMode.write);
    _bajadaFalta = -1;
    _pendientes['get_ready'] = listo;
    enviar({
      'op': 'get',
      'name': nombre,
      'start': inicio,
      'length': largo,
    });
    await listo.future.timeout(const Duration(seconds: 30));
    await _bajadaFin!.future.timeout(const Duration(minutes: 10));
  }

  /// Corta solo el peer (WebSocket); el listener queda escuchando.
  Future<void> cortarPeer() async {
    final ws = _ws;
    _ws = null;
    autenticado = false;
    try {
      await ws?.close();
    } catch (_) {}
    _emitir(_http != null
        ? 'escuchando en ${_http!.port}'
        : 'desconectado');
  }

  Future<void> cerrar() async {
    final ws = _ws;
    final http = _http;
    _ws = null;
    _http = null;
    autenticado = false;
    try {
      await ws?.close();
    } catch (_) {}
    try {
      await http?.close(force: true);
    } catch (_) {}
    _emitir('desconectado');
  }

  void disponer() {
    unawaited(cerrar());
    unawaited(_mensajes.close());
    unawaited(_estados.close());
  }
}

/// Pool de conexiones al servidor ciego MediaBlock: varias a la vez con
/// una "activa" (la que usan la pantalla y las subidas).
class MediaBlockP2P {
  MediaBlockP2P._();
  static final instancia = MediaBlockP2P._();

  final Map<String, ConexionP2P> conexiones = {};
  String? activaId;

  /// Tope de SERVIDORES simultáneos (por pub): varias conexiones al mismo
  /// server cuentan como uno. El server admite menos: MAX_CONEXIONES en
  /// servidor_mediablock.py.
  static const maxServidores = 512;

  /// Servidores distintos conectados (los de pub desconocida cuentan uno).
  int get servidoresConectados {
    final pubs = <String>{};
    var sinPub = 0;
    for (final c in conexiones.values) {
      if (c.pub.isEmpty) {
        sinPub++;
      } else {
        pubs.add(c.pub);
      }
    }
    return pubs.length + sinPub;
  }

  final _estados = StreamController<Map<String, String>>.broadcast();
  final _mensajes = StreamController<dynamic>.broadcast();

  /// Últimos eventos de todas las conexiones (copiable desde la pantalla).
  final List<String> log = [];

  /// Anota una línea en el log visible/copiable.
  void registrar(String linea) => _registrar(linea);

  void _registrar(String linea) {
    final t = DateTime.now().toIso8601String().substring(11, 19);
    log.add('$t $linea');
    while (log.length > 300) {
      log.removeAt(0);
    }
  }

  ConexionP2P? get activa => activaId == null ? null : conexiones[activaId];

  /// Crea (o reusa) la conexión para [clave] y la deja activa.
  ConexionP2P usar(String clave) {
    if (!conexiones.containsKey(clave) &&
        servidoresConectados >= maxServidores) {
      // Tope de servidores (no de conexiones): se suelta el server más
      // viejo entero, prefiriendo uno que no tenga otros frentes.
      String? vieja;
      for (final k in conexiones.keys) {
        if (k == activaId) continue;
        final c = conexiones[k]!;
        final otrosFrentes = conexiones.values.any((o) =>
            o != c && c.pub.isNotEmpty && o.pub == c.pub);
        if (!otrosFrentes) {
          vieja = k;
          break;
        }
      }
      vieja ??= conexiones.keys.firstWhere((k) => k != activaId,
          orElse: () => conexiones.keys.first);
      final c = conexiones.remove(vieja);
      if (c != null) unawaited(c.cerrar());
    }
    final c = conexiones.putIfAbsent(clave, () {
      _registrar('conexión creada: $clave');
      final nueva = ConexionP2P(clave: clave, onLog: _registrar);
      nueva.estados.listen((e) {
        if (!_estados.isClosed) _estados.add(e);
        // Al conectar un peer: certifica y autentica solo con la master
        // guardada (no hay que abrir la ventana ni tocar Entrar).
        if (e['ws'] == 'conectado') unawaited(_autoAuth(nueva));
      });
      nueva.mensajes.listen((m) {
        if (!_mensajes.isClosed) _mensajes.add(m);
      });
      return nueva;
    });
    activaId = clave;
    return c;
  }

  Future<ConexionP2P> conectar(String url) async {
    final c = usar(url.trim());
    await c.conectar(url);
    return c;
  }

  Future<ConexionP2P> escuchar(int puerto) async {
    final c = usar('escuchar:$puerto');
    await c.escuchar(puerto);
    return c;
  }

  Future<void> cerrar() => activa?.cerrar() ?? Future.value();

  /// Corta el peer de la conexión activa sin cerrar el listener.
  Future<void> cortarPeer() => activa?.cortarPeer() ?? Future.value();

  Future<void> cerrarConexion(String clave) async {
    await conexiones[clave]?.cerrar();
  }

  Stream<Map<String, String>> get estados => _estados.stream;
  Map<String, String> get estadosActuales =>
      activa?.estadosActuales ?? {'ws': 'desconectado'};
  Stream<dynamic> get mensajes => _mensajes.stream;
  bool get conectado => activa?.conectado ?? false;
  bool get escuchando => activa?.escuchando ?? false;
  /// ¿Alguna conexión está conectada / escuchando? (no solo la activa).
  /// Sirve para no volver a abrir el listener al entrar a una pantalla:
  /// reabrir cerraba el peer que ya estaba conectado.
  bool get hayConexion => conexiones.values.any((c) => c.conectado);
  bool get hayEscucha => conexiones.values.any((c) => c.escuchando);
  bool get autenticado => activa?.autenticado ?? false;
  set autenticado(bool v) => activa?.autenticado = v;
  String get serverPub => activa?.pub ?? '';
  String get serverNpub => activa?.npub ?? '';
  bool get serverCertificado => activa?.certificado ?? false;
  String get nombreServidor => activa?.nombre ?? '';
  set nombreServidor(String v) => activa?.nombre = v;

  void enviar(Map<String, Object?> comando) => activa?.enviar(comando);
  void enviarBinario(Uint8List datos) => activa?.enviarBinario(datos);
  /// Certifica y autentica solo al conectar, con la master guardada
  /// (por pub; si todavía no tiene pub fijada, por la única sin pub).
  Future<void> _autoAuth(ConexionP2P c) async {
    if (c.autenticado) return;
    for (var i = 0; i < 50 && c.pub.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (c.pub.isEmpty || c.autenticado) return;
    Map<String, dynamic>? guardado;
    Map<String, dynamic>? sinPub;
    for (final s in Settings.instance.p2pServers) {
      final sp = '${s['pub'] ?? ''}';
      if (sp == c.pub) {
        guardado = s;
        break;
      }
      if (sp.isEmpty && '${s['pin'] ?? ''}'.isNotEmpty) sinPub ??= s;
    }
    guardado ??= sinPub;
    final master = '${guardado?['pin'] ?? ''}';
    if (master.isEmpty) return;
    final acceso = master;
    try {
      final pub = await c.certificar(pubEsperada: '${guardado?['pub'] ?? ''}');
      if ('${guardado?['pub'] ?? ''}'.isEmpty) {
        // TOFU: se fija la pub en la entrada que tenía la master.
        Settings.instance.p2pServers = [
          for (final s in Settings.instance.p2pServers)
            if (identical(s, guardado))
              {
                ...s,
                'nombre': '${s['nombre'] ?? ''}'.isNotEmpty
                    ? '${s['nombre']}'
                    : c.nombre,
                'pin': master,
                'pub': pub,
              }
            else
              s,
        ];
        unawaited(Settings.instance.save());
      }
      _registrar('certificado: autenticando con ${c.nombre}');
      c.enviar({'op': 'auth', 'pin': master, 'acceso': acceso});
    } catch (e) {
      _registrar('auto-auth ERROR: $e');
    }
  }

  Future<String> certificar({String? pubEsperada}) =>
      activa!.certificar(pubEsperada: pubEsperada);
  Future<void> subirArchivo(String nombre, File archivo) =>
      activa!.subirArchivo(nombre, archivo);
  Future<void> bajarArchivo(String nombre, File destino,
          {int inicio = 0, int? largo}) =>
      activa!.bajarArchivo(nombre, destino, inicio: inicio, largo: largo);
}
