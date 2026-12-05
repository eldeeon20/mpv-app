import 'dart:io';

import 'package:upnp_client/upnp_client.dart';

/// Abre un puerto TCP en el router por UPnP/NAT usando `upnp_client`
/// (IGD: WANIPConnection / WANPPPConnection).
///
/// Devuelve (ip externa, puerto) o null si no hay gateway UPnP.
class Upnp {
  Upnp._();

  /// Pide el mapeo puerto externo -> puerto interno de este dispositivo.
  static Future<({String ip, int puerto})?> abrirPuerto(int puerto) async {
    final local = await ipLocal();
    final discoverer = DeviceDiscoverer();
    await discoverer.start(addressTypes: [InternetAddressType.IPv4]);
    List<Object> devices;
    try {
      devices = await discoverer.getDevices();
    } finally {
      discoverer.stop();
    }
    InternetGatewayDevice? gateway;
    for (final d in devices) {
      if (d is InternetGatewayDevice) {
        gateway = d;
        break;
      }
    }
    if (gateway == null || gateway.connections.isEmpty) return null;
    final connection = gateway.connections.first;

    Future<void> mapear(Duration? lease) => connection.addPortMapping(
          externalPort: puerto,
          protocol: PortMappingProtocol.tcp,
          internalPort: puerto,
          internalClient: local,
          description: 'MPV MediaBlock',
          leaseDuration: lease,
        );
    try {
      await mapear(null);
    } on WanConnectionError catch (e) {
      // Muchos routers solo aceptan mapeos permanentes (725).
      if (e != WanConnectionError.onlyPermanentLeasesSupported) rethrow;
      await mapear(Duration.zero);
    }
    final ip = await connection.getExternalIpAddress();
    return (ip: ip, puerto: puerto);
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
