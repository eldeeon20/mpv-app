import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:pr_app/src/rust/frb_generated.dart';

bool _rustListo = false;
String _rustError = '';

/// Inicializa flutter_rust_bridge una sola vez y deja reintentar.
///
/// En Android la `.so` de Rust necesita `libc++_shared.so` (se empaqueta en
/// jniLibs/arm64-v8a): se precarga antes y, si falla, se intenta abrir la
/// propia librería con `DynamicLibrary.open` para tener el error real de
/// dlopen en vez del genérico "has not been initialized".
Future<bool> ensureRust() async {
  if (_rustListo) return true;

  if (Platform.isAndroid) {
    _precargarLibcxxGlobal();
  }

  try {
    await RustLib.init();
    _rustListo = true;
    _rustError = '';
    return true;
  } catch (e, s) {
    _rustError = '$e';
    debugPrint('Rust init error: $e');
    debugPrint('$s');

    // Segundo intento con apertura explícita: así el mensaje dice
    // exactamente qué falló (dlopen, símbolo, ABI, etc.).
    if (Platform.isAndroid) {
      try {
        DynamicLibrary.open('librust_lib_pr_app.so');
      } catch (e2) {
        _rustError = '$e\n$e2';
        debugPrint('dlopen librust_lib_pr_app.so: $e2');
      }
    }
    return false;
  }
}

/// Carga `libc++_shared.so` con `RTLD_GLOBAL` para que sus símbolos
/// (`_ZTISt12length_error`, etc.) queden visibles cuando después se abre
/// `librust_lib_pr_app.so`.
///
/// `DynamicLibrary.open` usa RTLD_LOCAL: carga la librería pero sus
/// símbolos no entran al ámbito global, por eso el dlopen de Rust seguía
/// fallando con "cannot locate symbol".
void _precargarLibcxxGlobal() {
  const rtldNow = 0x2;
  const rtldGlobal = 0x100;
  try {
    final libc = DynamicLibrary.open('libc.so');
    final malloc = libc.lookupFunction<Pointer<Uint8> Function(IntPtr),
        Pointer<Uint8> Function(int)>('malloc');
    final libdl = DynamicLibrary.open('libdl.so');
    final dlopen = libdl.lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Int32),
        Pointer<Void> Function(Pointer<Void>, int)>('dlopen');

    const nombre = 'libc++_shared.so';
    final buf = malloc(nombre.length + 1);
    for (var i = 0; i < nombre.length; i++) {
      buf[i] = nombre.codeUnitAt(i);
    }
    buf[nombre.length] = 0;

    final handle = dlopen(buf.cast(), rtldNow | rtldGlobal);
    if (handle == nullptr) {
      debugPrint('dlopen RTLD_GLOBAL libc++_shared.so devolvió null');
    }
  } catch (e) {
    debugPrint('precarga libc++_shared: $e');
  }
}

bool get rustListo => _rustListo;

String rustErrorTexto() => _rustError;
