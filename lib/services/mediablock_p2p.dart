import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Enchufe WebRTC al servidor ciego MediaBlock (Python).
///
/// Señalización manual en base64, igual que el servidor:
///   oferta  = base64({"sdp": ..., "type": "offer"})
///   respuesta = base64({"sdp": ..., "type": "answer"})
///
/// Después del data channel habla el protocolo JSON + binario del
/// servidor: auth por PIN, list, stat, put/get por rangos y del.
class MediaBlockP2P {
  MediaBlockP2P._();
  static final instancia = MediaBlockP2P._();

  RTCPeerConnection? _pc;
  RTCDataChannel? _canal;
  final _mensajes = StreamController<dynamic>.broadcast();
  final _estados = StreamController<Map<String, String>>.broadcast();
  Completer<void>? _canalListo;

  String _ice = 'nuevo';
  String _pcEstado = 'nuevo';
  String _canalEstado = 'nuevo';
  Map<String, String> get estadosActuales =>
      {'ice': _ice, 'pc': _pcEstado, 'canal': _canalEstado};

  void _emitirEstado() {
    if (!_estados.isClosed) _estados.add(estadosActuales);
  }

  Stream<dynamic> get mensajes => _mensajes.stream;

  /// Estados de ICE, de la conexión y del data channel (diagnóstico).
  Stream<Map<String, String>> get estados => _estados.stream;
  RTCDataChannel? get canal => _canal;
  bool get conectado =>
      _canal?.state == RTCDataChannelState.RTCDataChannelOpen;

  /// Acepta la oferta base64 del servidor y devuelve la respuesta base64.
  Future<String> aceptarOfertaBase64(String ofertaBase64) async {
    final oferta = jsonDecode(
      utf8.decode(base64Decode(ofertaBase64.trim())),
    ) as Map<String, dynamic>;
    await cerrar();
    _canalListo = Completer<void>();

    final pc = await createPeerConnection({
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'},
        {'urls': 'stun:stun1.l.google.com:19302'},
        {'urls': 'stun:stun.cloudflare.com:3478'},
      ],
    });
    _pc = pc;
    _ice = 'nuevo';
    _pcEstado = 'nuevo';
    _canalEstado = 'nuevo';
    pc.onIceConnectionState = (estado) {
      _ice = '$estado'.split('.').last;
      _emitirEstado();
    };
    pc.onConnectionState = (estado) {
      _pcEstado = '$estado'.split('.').last;
      _emitirEstado();
    };
    pc.onDataChannel = (canal) {
      _canal = canal;
      canal.onMessage = (mensaje) {
        if (mensaje.isBinary) {
          _mensajes.add(Uint8List.fromList(mensaje.binary));
        } else {
          _mensajes.add(mensaje.text);
        }
      };
      canal.onDataChannelState = (estado) {
        _canalEstado = '$estado'.split('.').last;
        _emitirEstado();
        if (estado == RTCDataChannelState.RTCDataChannelOpen &&
            !(_canalListo?.isCompleted ?? true)) {
          _canalListo!.complete();
        }
      };
    };
    _emitirEstado();

    final ice = Completer<void>();
    pc.onIceGatheringState = (estado) {
      if (estado == RTCIceGatheringState.RTCIceGatheringStateComplete &&
          !ice.isCompleted) {
        ice.complete();
      }
    };

    await pc.setRemoteDescription(
        RTCSessionDescription(oferta['sdp'] as String,
            oferta['type'] as String));
    final respuesta = await pc.createAnswer();
    await pc.setLocalDescription(respuesta);
    await ice.future.timeout(const Duration(seconds: 20),
        onTimeout: () {});
    final local = await pc.getLocalDescription() ?? respuesta;
    return base64Encode(utf8.encode(jsonEncode({
      'sdp': local.sdp,
      'type': local.type,
    })));
  }

  /// Espera a que el data channel abra (después de que el server aplique
  /// la respuesta).
  Future<bool> esperarCanal([Duration tope = const Duration(seconds: 45)]) async {
    final c = _canalListo;
    if (c == null) return false;
    try {
      await c.future.timeout(tope);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  void enviar(Map<String, Object?> comando) {
    _canal?.send(RTCDataChannelMessage(jsonEncode(comando)));
  }

  void enviarBinario(Uint8List datos) {
    _canal?.send(RTCDataChannelMessage.fromBinary(datos));
  }

  Future<void> cerrar() async {
    try {
      await _canal?.close();
    } catch (_) {}
    try {
      await _pc?.close();
    } catch (_) {}
    _canal = null;
    _pc = null;
  }

  void disponer() {
    unawaited(cerrar());
    unawaited(_mensajes.close());
    unawaited(_estados.close());
  }
}
