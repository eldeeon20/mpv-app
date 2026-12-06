import 'package:flutter/material.dart';

import 'paleta.dart';
import '../modo_sql/mediablock_screen.dart';
import '../screens/servidor_p2p_screen.dart';
import '../services/mediablock_p2p.dart';

/// Inicio de la app: almacenamiento de MediaBlock y sus previas.
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _navigationRequest = ValueNotifier<int>(-1);

  void _navigate(int tab) {
    Navigator.of(context).pop();
    _navigationRequest.value = -1;
    _navigationRequest.value = tab;
  }

  @override
  void dispose() {
    _navigationRequest.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final oscuro = Paleta.oscuro(context);
    return Scaffold(
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 14),
                child: Row(children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Paleta.acentoSuave(context),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(Icons.lock_outline_rounded,
                        color: Paleta.acento(context), size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('MPV Storage',
                            style: TextStyle(
                                fontSize: 17, fontWeight: FontWeight.w800)),
                        Text('almacenamiento cifrado',
                            style: TextStyle(
                                fontSize: 11,
                                color: Paleta.suave(context))),
                      ],
                    ),
                  ),
                ]),
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                leading: const Icon(Icons.grid_view_rounded),
                title: const Text('Previas'),
                onTap: () => _navigate(0),
              ),
              ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                leading: const Icon(Icons.folder_open_rounded),
                title: const Text('Archivos'),
                onTap: () => _navigate(1),
              ),
              ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                leading: const Icon(Icons.inventory_2_outlined),
                title: const Text('Moldes'),
                onTap: () => _navigate(3),
              ),
              ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                leading: const Icon(Icons.cloud_rounded),
                title: const Text('Cuentas y servidores'),
                subtitle: const Text('Telegram Bot · Hugging Face · TDLib'),
                onTap: () => _navigate(5),
              ),
              ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                leading: const Icon(Icons.dns_rounded),
                title: const Text('Mi servidor de bloques'),
                subtitle: const Text('WebRTC · PIN · sin llave'),
                onTap: () {
                  final nav = Navigator.of(context);
                  nav.pop();
                  nav.push(MaterialPageRoute(
                      builder: (_) => const ServidorP2PScreen()));
                },
              ),
              const Divider(indent: 16, endIndent: 16),
              ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                leading: const Icon(Icons.tune_rounded),
                title: const Text('Ajustes'),
                onTap: () => _navigate(4),
              ),
            ],
          ),
        ),
      ),
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: oscuro
                ? const [
                    Color(0xFF10243A),
                    Color(0xFF07111F),
                    Color(0xFF050B14),
                  ]
                : const [
                    Color(0xFFE7F2FA),
                    Color(0xFFF4F8FC),
                    Color(0xFFFFFFFF),
                  ],
            stops: const [0, 0.42, 1],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              _DriveHeader(
                onCrear: () {
                  _navigationRequest.value = -1;
                  _navigationRequest.value = 2;
                },
              ),
              Expanded(
                child: MediaBlockScreen(
                  navigationRequest: _navigationRequest,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Resumen del estado del servidor de bloques (nube verde del encabezado).
void _infoServidor(BuildContext context) {
  final p2p = MediaBlockP2P.instancia;
  final pub = p2p.serverPub;
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Servidor de bloques'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Estado: ${p2p.estadosActuales['ws'] ?? ''}'),
          if (p2p.nombreServidor.isNotEmpty)
            Text('Servidor: ${p2p.nombreServidor}'),
          Text('Certificado: ${p2p.serverCertificado ? 'sí' : 'no'}'),
          Text('PIN: ${p2p.autenticado ? 'autenticado' : 'pendiente'}'),
          if (pub.isNotEmpty)
            Text('Clave: ${pub.length > 16 ? pub.substring(0, 16) : pub}…',
                style: const TextStyle(fontSize: 11)),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cerrar')),
        FilledButton(
          onPressed: () {
            Navigator.pop(ctx);
            Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const ServidorP2PScreen()));
          },
          child: const Text('Abrir servidor'),
        ),
      ],
    ),
  );
}

class _DriveHeader extends StatelessWidget {
  final VoidCallback onCrear;
  const _DriveHeader({required this.onCrear});

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          width < 420 ? 16 : 24, 10, width < 420 ? 16 : 24, 12),
      child: Row(
        children: [
          Builder(
            builder: (context) => IconButton(
              tooltip: 'Abrir menú',
              onPressed: () => Scaffold.of(context).openDrawer(),
              icon: const Icon(Icons.menu_rounded),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Mi almacenamiento',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Archivos cifrados y vistas previas',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Paleta.suave(context),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          // Estado del servidor P2P: vive en el proceso, así que se ve
          // desde cualquier pantalla mientras la conexión siga viva.
          StreamBuilder<Map<String, String>>(
            stream: MediaBlockP2P.instancia.estados,
            initialData: MediaBlockP2P.instancia.estadosActuales,
            builder: (context, snap) {
              final estado = snap.data?['ws'] ?? 'desconectado';
              final activo = estado == 'conectado' ||
                  estado.startsWith('escuchando');
              if (!activo) return const SizedBox.shrink();
              return Tooltip(
                message: 'Servidor de bloques: $estado',
                child: IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Estado del servidor de bloques',
                  onPressed: () => _infoServidor(context),
                  icon: const Icon(Icons.cloud_queue_rounded,
                      size: 18, color: Colors.green),
                ),
              );
            },
          ),
          IconButton(
            tooltip: 'Crear molde',
            onPressed: onCrear,
            icon: const Icon(Icons.add_circle_outline_rounded),
          ),
        ],
      ),
    );
  }
}
