import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Enchufe WebSocket (TCP) al servidor ciego MediaBlock (Python).
///
/// Mismo protocolo que el servidor: texto = JSON de control,
/// binario = datos. El PIN se manda como primer mensaje.
/// Sin WebRTC ni UDP: funciona donde solo hay TCP.
class MediaBlockP2P {
  MediaBlockP2P._();
  static final instancia = MediaBlockP2P._();

  WebSocket? _ws;
  HttpServer? _http;
  final _mensajes = StreamController<dynamic>.broadcast();
  final _estados = StreamController<Map<String, String>>.broadcast();
  String _estado = 'desconectado';
  bool autenticado = false;
  String nombreServidor = '';
  String serverPub = '';
  String serverNpub = '';
  bool serverCertificado = false;
  Completer<String>? _proof;

  // Respuestas del protocolo que esperan un Future (put/get).
  final _pendientes = <String, Completer<void>>{};
  IOSink? _bajada;
  int _bajadaFalta = -1;
  Completer<void>? _bajadaFin;

  Stream<dynamic> get mensajes => _mensajes.stream;
  Stream<Map<String, String>> get estados => _estados.stream;
  Map<String, String> get estadosActuales => {
        'ws': _estado,
        if (nombreServidor.isNotEmpty) 'server': nombreServidor,
      };
  bool get conectado => _ws != null;

  void _emitir(String estado) {
    _estado = estado;
    if (!_estados.isClosed) _estados.add(estadosActuales);
  }

  /// Se conecta a `ws://host:puerto/ws`.
  Future<void> conectar(String url) async {
    await cerrar();
    _emitir('conectando');
    final ws = await WebSocket.connect(url.trim());
    _escucharSocket(ws);
  }

  /// Modo inverso: la app escucha en [puerto] y el servidor (VM) se
  /// conecta acá en `/ws`. Sirve cuando el servidor solo tiene salida.
  /// Devuelve el puerto real.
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
      final ws = await WebSocketTransformer.upgrade(req);
      _escucharSocket(ws);
    });
    return server.port;
  }

  void _escucharSocket(WebSocket ws) {
    _ws = ws;
    // Ping periódico: mantiene vivo el TCP y detecta un peer muerto
    // (sin esto la conexión queda "abierta" pero no responde).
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
          if (op == 'hello') {
            serverPub = '${json['pub'] ?? ''}';
            serverNpub = '${json['npub'] ?? serverNpub}';
            nombreServidor = '${json['server'] ?? nombreServidor}';
            // Avisa a la UI sin cambiar el estado del socket.
            if (!_estados.isClosed) _estados.add(estadosActuales);
          }
          if (op == 'proof') {
            final sig = '${json['sig'] ?? ''}';
            final c = _proof;
            if (c != null && !c.isCompleted) c.complete(sig);
          }
          if (op == 'get_ready') {
            _bajadaFalta = (json['length'] as num?)?.toInt() ?? 0;
            if (_bajadaFalta == 0) _terminarBajada();
          }
          final pendiente = _pendientes.remove(op);
          pendiente?.complete();
        } catch (_) {}
        _mensajes.add(texto);
      },
      onDone: () {
        _ws = null;
        autenticado = false;
        serverCertificado = false;
        if (_bajadaFin != null && !_bajadaFin!.isCompleted) {
          _bajadaFin!.completeError(StateError('conexión cerrada'));
        }
        unawaited(_bajada?.close());
        _bajada = null;
        for (final c in _pendientes.values) {
          if (!c.isCompleted) c.completeError(StateError('conexión cerrada'));
        }
        _pendientes.clear();
        _emitir('cerrado (código ${ws.closeCode ?? '?'})');
      },
      onError: (e) => _emitir('error: $e'),
    );
  }

  void _alBinario(Uint8List datos) {
    final bajada = _bajada;
    if (bajada != null) {
      bajada.add(datos);
      if (_bajadaFalta > 0) {
        _bajadaFalta -= datos.length;
        if (_bajadaFalta <= 0) _terminarBajada();
      }
      return;
    }
    _mensajes.add(datos);
  }

  void _terminarBajada() {
    unawaited(_bajada?.close());
    _bajada = null;
    if (_bajadaFin != null && !_bajadaFin!.isCompleted) {
      _bajadaFin!.complete();
    }
  }

  /// Autentica al server: le pide firmar un nonce y verifica la firma
  /// Ed25519 contra la clave fijada ([pubEsperada]). Devuelve su pub.
  Future<String> certificar({String? pubEsperada}) async {
    // En modo escuchar el hello llega cuando la VM se conecta.
    for (var i = 0; i < 50 && serverPub.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (serverPub.isEmpty) {
      throw StateError('el server no anunció su clave pública');
    }
    if (pubEsperada != null &&
        pubEsperada.isNotEmpty &&
        pubEsperada != serverPub) {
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
          SimplePublicKey(hexBytes(serverPub), type: KeyPairType.ed25519),
    );
    if (!await Ed25519().verify(nonce, signature: firma)) {
      throw StateError('la firma del server no es válida');
    }
    serverCertificado = true;
    return serverPub;
  }

  void enviar(Map<String, Object?> comando) {
    _ws?.add(jsonEncode(comando));
  }

  void enviarBinario(Uint8List datos) {
    _ws?.add(datos);
  }

  /// Sube un archivo con el protocolo put (nombre remoto + contenido
  /// en streaming). Espera put_ready y put_ok del servidor.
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

  /// Baja [largo] bytes desde [inicio] del archivo remoto a [destino].
  /// largo null = hasta el final (lo decide el servidor).
  Future<void> bajarArchivo(String nombre, File destino,
      {int inicio = 0, int? largo}) async {
    final listo = Completer<void>();
    _bajadaFin = Completer<void>();
    _bajada = destino.openWrite();
    _bajadaFalta = -1;
    _pendientes['get_ready'] = listo;
    enviar({
      'op': 'get',
      'name': nombre,
      'start': inicio,
      'length': largo ?? 0,
    });
    await listo.future.timeout(const Duration(seconds: 30));
    await _bajadaFin!.future.timeout(const Duration(minutes: 10));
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
