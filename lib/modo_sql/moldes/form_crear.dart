import 'package:flutter/material.dart';

import '../comun/campos.dart';
import '../media_server/shake_xor_molde.dart';

/// Solo crear molde (carpeta → un solo .mld). La clave vive en Moldes.
class FormCrear extends StatelessWidget {
  final TextEditingController nombre;
  final TextEditingController carpeta;
  final TextEditingController clave;
  final TextEditingController passMolde;
  final TextEditingController tags;
  final String modoCifrado;

  /// Carpeta DESTINO en el índice (opcional, '' = raíz). El molde
  /// nace ya anidado ahí (solo índice, no toca archivos).
  final TextEditingController carpetaIndice;
  final bool creando;
  final String estado;
  final int progresoHechos;
  final int progresoTotal;
  final String archivoActual;
  final DateTime? inicio;
  final VoidCallback onElegir;
  final VoidCallback onCrear;
  final ValueChanged<String> onModoCifradoChanged;

  const FormCrear({
    super.key,
    required this.nombre,
    required this.carpeta,
    required this.clave,
    required this.passMolde,
    required this.tags,
    required this.modoCifrado,
    required this.carpetaIndice,
    required this.creando,
    required this.estado,
    required this.progresoHechos,
    required this.progresoTotal,
    required this.archivoActual,
    required this.inicio,
    required this.onElegir,
    required this.onCrear,
    required this.onModoCifradoChanged,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const Text('Crear molde (carpeta → un solo .mld)',
            style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        campoTexto(nombre, 'nombre molde (ej. molde_test)'),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(child: campoTexto(carpeta, 'carpeta origen…')),
          const SizedBox(width: 6),
          FilledButton.tonal(onPressed: onElegir, child: const Text('Elegir…')),
        ]),
        const SizedBox(height: 6),
        campoTexto(clave, 'contraseña del SQL', oculto: true),
        const SizedBox(height: 6),
        campoTexto(passMolde, 'pass propia del molde', oculto: true),
        const SizedBox(height: 6),
        DropdownButtonFormField<String>(
          initialValue: modoCifrado,
          decoration: InputDecoration(
            labelText: 'Cifrado del molde',
            isDense: true,
            border: OutlineInputBorder(),
            helperText: modoCifrado == ShakeXorMolde.marker
                ? 'Metadatos y archivos usan salts independientes; SHAKE256 deriva bloques XOR aleatorios de hasta 8 MiB.'
                : 'Compatibilidad con SHAKE256-XOR v3.',
          ),
          items: const [
            DropdownMenuItem(
              value: ShakeXorMolde.marker,
              child: Text('SHAKE256 · salts por archivo · acceso aleatorio'),
            ),
          ],
          onChanged: creando
              ? null
              : (value) {
                  if (value != null) onModoCifradoChanged(value);
                },
        ),
        const SizedBox(height: 6),
        campoTexto(tags, 'tags separados por coma (8 máx, 16 letras)'),
        const SizedBox(height: 6),
        campoTexto(carpetaIndice,
            'carpeta en ÍNDICE (opcional, ej. a/b; vacío = raíz)'),
        const SizedBox(height: 6),
        FilledButton.icon(
          onPressed: creando ? null : onCrear,
          icon: const Icon(Icons.archive_rounded, size: 18),
          label: Text(creando ? 'cifrando…' : 'Crear molde'),
        ),
        if (creando) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: progresoTotal > 0
                ? (progresoHechos / progresoTotal).clamp(0.0, 1.0)
                : null,
          ),
          const SizedBox(height: 4),
          Text(_detalleProgreso(), style: const TextStyle(fontSize: 12)),
        ],
        if (estado.isNotEmpty) ...[
          const SizedBox(height: 6),
          SelectableText(estado, style: const TextStyle(fontSize: 12)),
        ],
      ],
    );
  }

  String _detalleProgreso() {
    final pct = progresoTotal > 0
        ? ((progresoHechos / progresoTotal) * 100)
            .clamp(0, 100)
            .toStringAsFixed(0)
        : '0';
    var seg = 0;
    if (inicio != null) {
      seg = DateTime.now().difference(inicio!).inSeconds;
      if (seg < 0) seg = 0;
    }
    final mm = (seg ~/ 60).toString().padLeft(2, '0');
    final ss = (seg % 60).toString().padLeft(2, '0');
    return '$pct% · $mm:$ss'
        '${archivoActual.isNotEmpty ? ' · $archivoActual' : ''}';
  }
}
