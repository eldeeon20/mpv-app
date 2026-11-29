import 'package:flutter/material.dart';

/// Colores visuales que siguen el tema activo (claro/oscuro).
/// Solo estética: no guarda estado, no persiste nada y no decide lógica.
abstract final class Paleta {
  static bool oscuro(BuildContext c) =>
      Theme.of(c).brightness == Brightness.dark;

  static Color fondo(BuildContext c) => Theme.of(c).colorScheme.surface;

  static Color texto(BuildContext c) => Theme.of(c).colorScheme.onSurface;

  static Color suave(BuildContext c) => oscuro(c)
      ? const Color(0xFF9BAEC2)
      : const Color(0xFF5C6B7A);

  static Color tarjeta(BuildContext c) =>
      oscuro(c) ? const Color(0xFF111D2D) : Colors.white;

  static Color borde(BuildContext c) => oscuro(c)
      ? Colors.white.withValues(alpha: 0.09)
      : Colors.black.withValues(alpha: 0.08);

  static Color acento(BuildContext c) => Theme.of(c).colorScheme.primary;

  static Color acentoSuave(BuildContext c) => oscuro(c)
      ? const Color(0xFF67E8F9).withValues(alpha: 0.16)
      : const Color(0xFF0891B2).withValues(alpha: 0.10);

  static Color seleccion(BuildContext c) =>
      oscuro(c) ? const Color(0xFF67E8F9) : const Color(0xFF0E7490);

  /// El fondo de un visor de imagen/video siempre es negro: es parte del
  /// contenido, no del tema de la app.
  static const Color visor = Colors.black;
}
