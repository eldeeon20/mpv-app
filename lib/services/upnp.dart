import 'dart:io';

import 'package:port_forwarder/port_forwarder.dart';

/// Abre un puerto TCP en el router con `port_forwarder`
/// (UPnP / NAT-PMP / NAT-PCP).
///
/// Devuelve (ip externa, puerto) o null si no hay gateway compatible.
class Upnp {
  Upnp._();

  /// Pide el mapeo puerto externo -> puerto interno de este dispositivo.
  static Future<({String ip, int puerto})?> abrirPuerto(int puerto) async {
    final gateway = await Gateway.discover(protocols: {GatewayType.upnp})
        .timeout(const Duration(seconds: 8));
    if (gateway == null) return null;
    await gateway
        .openPort(protocol: PortType.tcp, externalPort: puerto)
        .timeout(const Duration(seconds: 8));
    final externa =
        await gateway.externalAddress.timeout(const Duration(seconds: 8));
    return (ip: externa.address, puerto: puerto);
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
