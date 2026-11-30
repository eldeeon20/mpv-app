import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../../services/shake_argon.dart';

/// Anillo (master) de los moldes: un solo archivo, creado a mano desde
/// Ajustes → Master de moldes. No hay llave aleatoria de app ni pass
/// recordadas: las pass viven en indice.db.
class ClavesApp {
  Future<Uint8List> llaveGlobalMolde({int? bits}) async {
    final requestedBits = bits ?? 512;
    if (requestedBits < ShakeArgon.minBits ||
        requestedBits > ShakeArgon.maxBits ||
        requestedBits % 8 != 0) {
      throw ArgumentError.value(bits, 'bits', 'rango de anillo inválido');
    }
    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/global_mold.key');
    if (!await file.exists()) {
      throw StateError(
          'No hay anillo: crealo en Ajustes → Master de moldes');
    }
    final bytes = await file.readAsBytes();
    if (bytes.length < ShakeArgon.minBits ~/ 8 ||
        bytes.length > ShakeArgon.maxBits ~/ 8) {
      throw StateError('La llave global local está dañada');
    }
    if (bits != null && bytes.length * 8 != bits) {
      throw StateError(
        'El anillo guardado tiene ${bytes.length * 8} bits, no $bits bits',
      );
    }
    return Uint8List.fromList(bytes);
  }
}
