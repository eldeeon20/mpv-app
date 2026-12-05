import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/paleta.dart';
import '../services/mediablock_p2p.dart';

/// Enchufe: conecta por WebRTC con el servidor ciego de bloques.
class ServidorP2PScreen extends StatefulWidget {
  const ServidorP2PScreen({super.key});

  @override
  State<ServidorP2PScreen> createState() => _ServidorP2PScreenState();
}

class _ServidorP2PScreenState extends State<ServidorP2PScreen> {
  final _p2p = MediaBlockP2P.instancia;
  final _ofertaCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();
  StreamSubscription<dynamic>? _sub;
  StreamSubscription<Map<String, String>>? _subEstados;
  Map<String, String> _estados = {
    'ice': 'nuevo',
    'pc': 'nuevo',
    'canal': 'nuevo',
  };

  String? _respuesta;
  String? _aviso;
  bool _conectado = false;
  bool _autenticado = false;
  bool _ocupado = false;
  List<Map<String, dynamic>> _archivos = [];

  @override
  void initState() {
    super.initState();
    _sub = _p2p.mensajes.listen(_alMensaje);
    _subEstados = _p2p.estados.listen((e) {
      if (mounted) setState(() => _estados = e);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _subEstados?.cancel();
    _ofertaCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  void _alMensaje(dynamic msg) {
    if (msg is! String) return;
    try {
      final m = jsonDecode(msg) as Map<String, dynamic>;
      if (m['ok'] == true && !_autenticado) {
        setState(() => _autenticado = true);
      }
      if (m['files'] is List) {
        setState(() => _archivos = [
              for (final f in m['files'] as List)
                Map<String, dynamic>.from(f as Map),
            ]);
      }
      if (m['error'] != null) {
        setState(() => _aviso = '${m['error']}');
      }
    } catch (_) {}
  }

  Future<void> _conectar() async {
    setState(() {
      _ocupado = true;
      _aviso = null;
      _respuesta = null;
    });
    try {
      _respuesta = await _p2p.aceptarOfertaBase64(_ofertaCtrl.text);
    } catch (e) {
      _aviso = 'ERROR: $e';
    }
    if (mounted) setState(() => _ocupado = false);
  }

  Future<void> _esperarCanal() async {
    setState(() => _ocupado = true);
    final ok = await _p2p.esperarCanal();
    if (!mounted) return;
    setState(() {
      _ocupado = false;
      _conectado = ok;
      _aviso = ok ? null : 'El canal no abrió (¿pegaste la respuesta?)';
    });
  }

  void _autenticar() {
    _p2p.enviar({'op': 'auth', 'pin': _pinCtrl.text.trim()});
  }

  void _listar() {
    _p2p.enviar({'op': 'list'});
  }

  void _borrar(String nombre) {
    _p2p.enviar({'op': 'del', 'name': nombre});
    Future<void>.delayed(const Duration(milliseconds: 400), _listar);
  }

  Future<void> _copiar(String texto) async {
    await Clipboard.setData(ClipboardData(text: texto));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Respuesta copiada')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mi servidor de bloques')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        Text(
          'Servidor ciego propio por WebRTC. No tiene llave: solo guarda, '
          'lista y borra bloques. Se autentica con el PIN del servidor.',
          style: TextStyle(fontSize: 12, color: Paleta.suave(context)),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final e in _estados.entries)
            Chip(
              label: Text('${e.key}: ${e.value}',
                  style: const TextStyle(fontSize: 10)),
              visualDensity: VisualDensity.compact,
            ),
        ]),
        const SizedBox(height: 12),
        if (!_conectado) ...[
          const Text('1. Pegá la OFERTA del servidor (base64):',
              style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          TextField(
            controller: _ofertaCtrl,
            maxLines: 5,
            style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
            decoration: const InputDecoration(
              hintText: 'oferta base64…',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _ocupado ? null : _conectar,
            icon: const Icon(Icons.link_rounded),
            label: const Text('Generar respuesta'),
          ),
          if (_respuesta != null) ...[
            const SizedBox(height: 12),
            const Text('2. Pegá esta RESPUESTA en el servidor:',
                style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Paleta.acentoSuave(context),
                borderRadius: BorderRadius.circular(10),
              ),
              child: SelectableText(
                _respuesta!,
                style: const TextStyle(
                    fontSize: 10, fontFamily: 'monospace'),
              ),
            ),
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: () => _copiar(_respuesta!),
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text('Copiar respuesta'),
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: _ocupado ? null : _esperarCanal,
              icon: const Icon(Icons.wifi_tethering_rounded),
              label: const Text('Ya la pegué: conectar'),
            ),
          ],
        ] else ...[
          Row(children: [
            const Icon(Icons.check_circle, color: Colors.green, size: 18),
            const SizedBox(width: 6),
            Text('Canal WebRTC conectado',
                style: TextStyle(color: Paleta.suave(context))),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _pinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'PIN del servidor',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _autenticado ? null : _autenticar,
              child: Text(_autenticado ? 'OK' : 'Entrar'),
            ),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            FilledButton.tonalIcon(
              onPressed: _autenticado ? _listar : null,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Listar moldes'),
            ),
            const Spacer(),
            Text('${_archivos.length} archivo(s)',
                style: TextStyle(
                    fontSize: 11, color: Paleta.suave(context))),
          ]),
          const SizedBox(height: 8),
          for (final f in _archivos)
            Card(
              margin: const EdgeInsets.symmetric(vertical: 3),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.inventory_2_outlined),
                title: Text('${f['name']}',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                    '${((f['size'] as num?) ?? 0) ~/ 1024} KB',
                    style: const TextStyle(fontSize: 10)),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline_rounded,
                      color: Colors.redAccent, size: 20),
                  tooltip: 'Borrar del servidor',
                  onPressed: () => _borrar('${f['name']}'),
                ),
              ),
            ),
        ],
        if (_aviso != null) ...[
          const SizedBox(height: 10),
          Text(_aviso!, style: const TextStyle(color: Colors.red)),
        ],
      ]),
    );
  }
}
