import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../services/shake_argon.dart';
import '../../app/paleta.dart';

/// Panel para crear la master (anillo) de los moldes.
/// pass + palabra clave + bits -> ShakeArgon.deriveKey -> global_mold.key.
/// Los moldes leen ese archivo como `anillo`; no se deriva nada mas.
class PanelMaster extends StatefulWidget {
  const PanelMaster({super.key});

  @override
  State<PanelMaster> createState() => _PanelMasterState();
}

class _PanelMasterState extends State<PanelMaster> {
  final _pass = TextEditingController();
  final _palabra = TextEditingController();
  final _bits = TextEditingController(text: '512');
  String? _estado;
  bool _trabajando = false;

  @override
  void dispose() {
    _pass.dispose();
    _palabra.dispose();
    _bits.dispose();
    super.dispose();
  }

  Future<void> _crear() async {
    final bits = int.tryParse(_bits.text.trim());
    if (bits == null ||
        bits < ShakeArgon.minBits ||
        bits > ShakeArgon.maxBits ||
        bits % 8 != 0) {
      setState(() => _estado =
          'Bits inválidos: 512 a 8192, múltiplo de 8');
      return;
    }
    if (_pass.text.isEmpty || _palabra.text.isEmpty) {
      setState(() => _estado = 'Faltan pass o palabra clave');
      return;
    }
    setState(() => _trabajando = true);
    try {
      final llave = await ShakeArgon.deriveKey(
        passphrase: _pass.text,
        palabraClave: _palabra.text,
        bits: bits,
      );
      final dir = await getApplicationSupportDirectory();
      final archivo = File('${dir.path}/global_mold.key');
      await archivo.writeAsBytes(llave, flush: true);
      if (!mounted) return;
      setState(() => _estado =
          '✓ Master guardada: ${llave.length} bytes en ${archivo.path}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _estado = 'Error: $e');
    } finally {
      if (mounted) setState(() => _trabajando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Master de moldes (anillo)',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(
              'pass + palabra clave + bits → SHAKE256 → Argon2id. '
              'La salida se guarda en global_mold.key y es la que usan los moldes.',
              style: TextStyle(fontSize: 11, color: Paleta.suave(context)),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _pass,
              obscureText: true,
              decoration: const InputDecoration(
                  labelText: 'Pass', isDense: true, border: OutlineInputBorder()),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _palabra,
              decoration: const InputDecoration(
                  labelText: 'Palabra clave',
                  isDense: true,
                  border: OutlineInputBorder()),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _bits,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                  labelText: 'Bits (512..8192)',
                  isDense: true,
                  border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: _trabajando ? null : _crear,
              icon: const Icon(Icons.key_rounded),
              label: Text(_trabajando ? 'Generando…' : 'Crear y guardar master'),
            ),
            if (_estado != null) ...[
              const SizedBox(height: 8),
              Text(_estado!, style: const TextStyle(fontSize: 11)),
            ],
          ],
        ),
      ),
    );
  }
}
