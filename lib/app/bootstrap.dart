import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import '../media/media_library.dart';
import '../services/settings.dart';
import 'rust_init.dart';

/// Arranque de MPV App: Rust (pkarr/nostr/shamir/unarc), ajustes y
/// biblioteca multimedia.
Future<void> initApp() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  final rustOk = await ensureRust();
  if (!rustOk) {
    debugPrint('Rust init FALLÓ: ${rustErrorTexto()}');
  }

  try {
    await Settings.instance.load().timeout(const Duration(seconds: 15));
  } catch (e) {
    debugPrint('Settings init error: $e');
  }

  try {
    await MediaLibraryStore.instance
        .load()
        .timeout(const Duration(seconds: 15));
  } catch (e) {
    debugPrint('MediaLibrary init error: $e');
  }
}
