import 'dart:io';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

/// Notificaciones locales de Android (canal nativo, sin plugins extra).
/// En otras plataformas no hace nada.
class Notificaciones {
  Notificaciones._();

  static const _canal = MethodChannel('pr_app/notificaciones');
  static bool _permisoPedido = false;

  /// Muestra una notificación. Pide el permiso (Android 13+) la 1ª vez.
  static Future<void> mostrar(String titulo, String texto) async {
    if (!Platform.isAndroid) return;
    if (!_permisoPedido) {
      _permisoPedido = true;
      try {
        if (!await Permission.notification.isGranted) {
          await Permission.notification.request();
        }
      } catch (_) {}
    }
    try {
      await _canal.invokeMethod(
          'mostrar', {'titulo': titulo, 'texto': texto});
    } catch (_) {
      // Sin canal nativo igual funciona el resto de la app.
    }
  }
}
