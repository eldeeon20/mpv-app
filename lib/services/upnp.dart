import 'dart:io';

import 'package:port_forwarder/port_forwarder.dart';

/// Abre un puerto TCP en el router con `port_forwarder`
/// (UPnP / NAT-PMP / NAT-PCP).
///
/// Devuelve (ip externa, puerto) o null si no hay gateway compatible.
class Upnp {
  Upnp._();

  /// Puertos ya abiertos en este proceso: el mapeo se pide una sola vez
  /// por puerto (el router lo conserva); re-descubrir en cada escucha
  /// dejaba la pantalla esperando la red.
  static final Map<int, ({String ip, int puerto})> _abiertos = {};

  /// Pide el mapeo puerto externo -> puerto interno de este dispositivo.
  static Future<({String ip, int puerto})?> abrirPuerto(int puerto) async {
    final previo = _abiertos[puerto];
    if (previo != null) return previo;
    final gateway = await Gateway.discover(protocols: {GatewayType.upnp})
        .timeout(const Duration(seconds: 8));
    if (gateway == null) return null;
    await gateway
        .openPort(protocol: PortType.tcp, externalPort: puerto)
        .timeout(const Duration(seconds: 8));
    final externa =
        await gateway.externalAddress.timeout(const Duration(seconds: 8));
    final res = (ip: externa.address, puerto: puerto);
    _abiertos[puerto] = res;
    return res;
  }

  /// IP IPv4 del dispositivo en la red local.
  static Future<String> ipLocal() async {
    final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4, includeLoopback: false);
    for (final i in interfaces) {
      for (final a in i.addresses) {
        if (!a.isLoopback) return a.address;
      }
    }
    return '127.0.0.1';
  }
}
