import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Abre un puerto TCP en el router por UPnP (IGD) y devuelve la IP
/// externa. Sin dependencias: SSDP con dart:io y SOAP con http.
///
/// Requiere que el router tenga UPnP activado; si no, devuelve null.
class Upnp {
  Upnp._();

  static const _multicast = '239.255.255.250';
  static const _puertoSsdp = 1900;

  /// Pide un mapeo puerto externo -> puerto interno de este dispositivo.
  /// Devuelve (ip externa, puerto) o null si el router no lo permite.
  static Future<({String ip, int puerto})?> abrirPuerto(int puerto) async {
    final locations = await _buscar();
    Map<String, String>? servicio;
    for (final location in locations) {
      try {
        servicio = await _servicio(location);
      } catch (_) {
        servicio = null;
      }
      if (servicio != null) break;
    }
    if (servicio == null) return null;
    final local = await ipLocal();
    await _soap(servicio['control']!, servicio['tipo']!, 'AddPortMapping', {
      'NewRemoteHost': '',
      'NewExternalPort': '$puerto',
      'NewProtocol': 'TCP',
      'NewInternalPort': '$puerto',
      'NewInternalClient': local,
      'NewEnabled': '1',
      'NewPortMappingDescription': 'MPV MediaBlock',
      'NewLeaseDuration': '0',
    });
    final respuesta =
        await _soap(servicio['control']!, servicio['tipo']!,
            'GetExternalIPAddress', {});
    final ip = RegExp(r'<NewExternalIPAddress>(.*?)</NewExternalIPAddress>',
            dotAll: true)
        .firstMatch(respuesta)
        ?.group(1)
        ?.trim() ??
        '';
    return (ip: ip, puerto: puerto);
  }

  /// SSDP M-SEARCH con varios ST (algunos routers contestan a uno solo):
  /// junta todas las LOCATION durante 3 s.
  static Future<List<Uri>> _buscar() async {
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;
    for (final st in const [
      'urn:schemas-upnp-org:device:InternetGatewayDevice:1',
      'urn:schemas-upnp-org:service:WANIPConnection:1',
      'urn:schemas-upnp-org:service:WANPPPConnection:1',
      'ssdp:all',
    ]) {
      final pedido = 'M-SEARCH * HTTP/1.1\r\n'
          'HOST: $_multicast:$_puertoSsdp\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 2\r\n'
          'ST: $st\r\n'
          '\r\n';
      socket.send(
          utf8.encode(pedido), InternetAddress(_multicast), _puertoSsdp);
    }
    final vistos = <Uri>[];
    final suscripcion = socket.listen((evento) {
      if (evento != RawSocketEvent.read) return;
      final datagrama = socket.receive();
      if (datagrama == null) return;
      final texto = latin1.decode(datagrama.data);
      final m = RegExp(r'(?im)^location:\s*(\S+)\s*$').firstMatch(texto);
      if (m != null) {
        final u = Uri.parse(m.group(1)!.trim());
        if (!vistos.contains(u)) vistos.add(u);
      }
    });
    await Future<void>.delayed(const Duration(seconds: 3));
    await suscripcion.cancel();
    socket.close();
    return vistos;
  }

  /// Lee el XML del dispositivo y ubica el servicio WANIPConnection.
  static Future<Map<String, String>?> _servicio(Uri location) async {
    final r = await http.get(location).timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) return null;
    final xml = latin1.decode(r.bodyBytes);
    final bloques = RegExp(r'<service>(.*?)</service>', dotAll: true)
        .allMatches(xml)
        .map((m) => m.group(1)!);
    for (final bloque in bloques) {
      if (!bloque.contains('WANIPConnection') &&
          !bloque.contains('WANPPPConnection')) {
        continue;
      }
      final tipo = RegExp(r'<serviceType>(.*?)</serviceType>', dotAll: true)
              .firstMatch(bloque)
              ?.group(1)
              ?.trim() ??
          '';
      final control = RegExp(r'<controlURL>(.*?)</controlURL>', dotAll: true)
              .firstMatch(bloque)
              ?.group(1)
              ?.trim() ??
          '';
      if (tipo.isEmpty || control.isEmpty) continue;
      final ruta = control.startsWith('/') ? control : '/$control';
      return {'tipo': tipo, 'control': location.replace(path: ruta).toString()};
    }
    return null;
  }

  static Future<String> _soap(String url, String tipo, String accion,
      Map<String, String> args) async {
    final body = '<?xml version="1.0"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body><u:$accion xmlns:u="$tipo">'
        '${args.entries.map((e) => '<${e.key}>${_esc(e.value)}</${e.key}>').join()}'
        '</u:$accion></s:Body></s:Envelope>';
    final r = await http
        .post(Uri.parse(url),
            headers: {
              'Content-Type': 'text/xml; charset="utf-8"',
              'SOAPAction': '"$tipo#$accion"',
            },
            body: body)
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) {
      throw StateError('UPnP ${r.statusCode}: ${r.body}');
    }
    return r.body;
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

  static String _esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}
