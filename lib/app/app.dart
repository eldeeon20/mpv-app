import 'package:flutter/material.dart';

import '../services/settings.dart';
import 'home_page.dart';
import 'rust_init.dart';

/// 0 = sistema, 1 = claro, 2 = oscuro. Ajustes lo cambia y guarda.
final ValueNotifier<int> temaMode = ValueNotifier<int>(
  Settings.instance.themeMode,
);

/// Tema visual para cada brightness. Solo define colores/formas: el modo
/// lo elige el sistema (ThemeMode.system), sin estado ni persistencia nueva.
ThemeData _tema(Brightness brightness) {
  final oscuro = brightness == Brightness.dark;
  final borde = oscuro
      ? Colors.white.withValues(alpha: 0.08)
      : Colors.black.withValues(alpha: 0.07);
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: ColorScheme.fromSeed(
      seedColor: oscuro ? const Color(0xFF67E8F9) : const Color(0xFF0891B2),
      brightness: brightness,
      surface: oscuro ? const Color(0xFF0B1422) : const Color(0xFFF7F9FC),
    ),
    scaffoldBackgroundColor:
        oscuro ? const Color(0xFF07111F) : const Color(0xFFF2F6FA),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      foregroundColor: oscuro ? Colors.white : const Color(0xFF0F172A),
    ),
    cardTheme: CardThemeData(
      color: oscuro ? const Color(0xFF111D2D) : Colors.white,
      elevation: oscuro ? 0 : 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: borde),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: oscuro ? const Color(0xFF111D2D) : Colors.white,
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: borde),
      ),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      isDense: true,
      border: OutlineInputBorder(),
    ),
    dividerTheme: DividerThemeData(color: borde, space: 16, thickness: 1),
    sliderTheme: const SliderThemeData(trackHeight: 4),
    visualDensity: VisualDensity.compact,
  );
}

/// App principal: tema claro/oscuro según el sistema + HomePage.
class PrApp extends StatelessWidget {
  const PrApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: temaMode,
      builder: (context, modo, _) => MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'MPV Storage',
      theme: _tema(Brightness.light),
      darkTheme: _tema(Brightness.dark),
      themeMode: modo == 1
          ? ThemeMode.light
          : modo == 2
              ? ThemeMode.dark
              : ThemeMode.system,
      // Si Rust no inicializó, se ve el motivo real (antes solo iba a
      // debugPrint y todo fallaba después con "has not been initialized").
      builder: (context, child) => rustListo
          ? (child ?? const SizedBox.shrink())
          : Column(
              children: [
                MaterialBanner(
                  backgroundColor: const Color(0xFF7F1D1D),
                  content: Text(
                    'Rust no inicializó: ${rustErrorTexto()}',
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () async {
                        await ensureRust();
                      },
                      child: const Text('Reintentar',
                          style: TextStyle(color: Colors.white)),
                    ),
                  ],
                ),
                Expanded(child: child ?? const SizedBox.shrink()),
              ],
            ),
      home: const HomePage(),
      ),
    );
  }
}

