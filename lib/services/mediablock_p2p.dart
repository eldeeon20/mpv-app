import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

  Stream<dynamic> get mensajes => _mensajes.stream;
  Stream<Map<String, String>> get estados => _estados.stream;
  Map<String, String> get estadosActuales => {'ws': _estado};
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
    _emitir('conectado');
    ws.listen(
      (m) {
        if (m is List<int>) {
          _mensajes.add(Uint8List.fromList(m));
        } else {
          _mensajes.add('$m');
        }
      },
      onDone: () {
        _ws = null;
        _emitir('cerrado');
      },
      onError: (e) => _emitir('error: $e'),
    );
  }

  void enviar(Map<String, Object?> comando) {
    _ws?.add(jsonEncode(comando));
  }

  void enviarBinario(Uint8List datos) {
    _ws?.add(datos);
  }

  Future<void> cerrar() async {
    final ws = _ws;
    final http = _http;
    _ws = null;
    _http = null;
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
