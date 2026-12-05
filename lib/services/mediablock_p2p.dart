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
    _ws = null;
    try {
      await ws?.close();
    } catch (_) {}
    _emitir('desconectado');
  }

  void disponer() {
    unawaited(cerrar());
    unawaited(_mensajes.close());
    unawaited(_estados.close());
  }
}
