import 'package:flutter/material.dart';

import '../../app/paleta.dart';
import '../comun/campos.dart';
import '../media_server/media_server.dart';

/// Moldes como DIRECTORIOS navegables (no lista plana): se entra a
/// las carpetas y adentro están sus moldes. Las carpetas son SOLO del
/// índice (ni SQL ni .mld se tocan). Tap en molde = abrir solo ese.
class ListaMoldes extends StatefulWidget {
  final List<MoldeInfo> moldes;
  final String? abierta;
  final bool cargando;
  final VoidCallback onRecargar;
  final void Function(String nombre) onAbrir;
  final void Function(String nombre) onBorrar;

  /// Sin borrar (grid/lista): borrar es gestión de la pestaña Moldes.
  final bool conBorrar;

  /// En HF por molde (repo+versión): lo que ya está subido.
  final Map<String, ({String repo, int version})> hfInfo;

  /// En un server P2P por molde: nombre/etiqueta del server (su id).
  final Map<String, String> serverInfo;

  /// En Kaggle por molde (slug): respaldo en dataset/modelo.
  final Map<String, String> kaggleInfo;
  final Set<String> telegramBotMoldes;

  /// Carpeta del índice por molde ('' = raíz). Sin esto, todo a raíz.
  final Map<String, String> carpetas;

  /// Nombre visible (alias) por molde; el archivo .mld no se renombra.
  final Map<String, String> aliasPorMolde;

  /// Mover a otra carpeta (null = sin botón: grid/lista).
  final void Function(String nombre)? onMover;

  /// Renombrar la carpeta del índice (null = sin botón).
  final void Function(String carpeta)? onRenombrarCarpeta;

  /// Muestra destinos y nombres remotos HF + Telegram.
  final void Function(String nombre)? onNube;

  /// Selección múltiple para subir (vacío = sin modo selección).
  /// null = sin selección (grid/lista).
  final Set<String>? seleccion;
  final void Function(String nombre)? onToggleSel;

  /// Marcar/desmarcar todo lo de una carpeta (null = sin checks en carpetas).
  /// Le pasan los moldes de adentro (con todo lo anidado) y decide qué hacer.
  final void Function(List<String> dentro)? onToggleCarpeta;

  const ListaMoldes({
    super.key,
    required this.moldes,
    required this.abierta,
    required this.cargando,
    required this.onRecargar,
    required this.onAbrir,
    required this.onBorrar,
    this.conBorrar = true,
    this.hfInfo = const {},
    this.serverInfo = const {},
    this.kaggleInfo = const {},
    this.telegramBotMoldes = const {},
    this.carpetas = const {},
    this.aliasPorMolde = const {},
    this.onMover,
    this.onRenombrarCarpeta,
    this.onNube,
    this.seleccion,
    this.onToggleSel,
    this.onToggleCarpeta,
  });

  @override
  State<ListaMoldes> createState() => _ListaMoldesState();
}

class _ListaMoldesState extends State<ListaMoldes> {
  /// Carpeta vista ('' = raíz). Navegación interna del árbol.
  String _vista = '';

  String _carpetaDe(String nombre) =>
      (widget.carpetas[nombre] ?? '').replaceAll('\\', '/');

  @override
  Widget build(BuildContext context) {
    // Si la vista actual ya no existe (movieron todo afuera), a raíz.
    final hay = widget.moldes
        .any((m) => _carpetaDe(m.nombre) == _vista || _carpetaDe(m.nombre).startsWith('$_vista/'));
    final vista = (widget.moldes.isEmpty || hay || _subcarpetas(_vista).isNotEmpty) ? _vista : '';
    if (vista != _vista) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _vista = vista);
      });
    }
    final subs = _subcarpetas(vista);
    final mios = [
      for (final m in widget.moldes)
        if (_carpetaDe(m.nombre) == vista) m
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          if (vista.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              tooltip: 'Subir',
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() => _vista = _padre(vista)),
            ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(vista.isEmpty ? 'Moldes' : vista,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2)),
          ),
          if (widget.moldes.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: Paleta.acentoSuave(context),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('${widget.moldes.length}',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Paleta.acento(context))),
            ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded, size: 18),
            tooltip: 'Recargar',
            visualDensity: VisualDensity.compact,
            onPressed: widget.cargando ? null : widget.onRecargar,
          ),
        ]),
        if (widget.moldes.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('No hay moldes (tocá + para crear o indexá)',
                style:
                    TextStyle(fontSize: 12, color: Paleta.suave(context))),
          ),
        for (final s in subs)
          _tileCarpeta(vista, s),
        for (final m in mios) _tile(context, m),
      ],
    );
  }

  /// Hijos directos (un nivel) de [vista].
  List<String> _subcarpetas(String vista) {
    final fuera = <String>{};
    for (final m in widget.moldes) {
      var c = _carpetaDe(m.nombre);
      if (vista.isEmpty) {
        final i = c.indexOf('/');
        fuera.add(i < 0 ? (c.isEmpty ? '' : c) : c.substring(0, i));
      } else {
        if (!c.startsWith('$vista/')) continue;
        final resto = c.substring(vista.length + 1);
        final i = resto.indexOf('/');
        fuera.add(i < 0 ? resto : resto.substring(0, i));
      }
    }
    fuera.remove('');
    final l = fuera.toList()..sort();
    return l;
  }

  String _padre(String vista) {
    final i = vista.lastIndexOf('/');
    return i < 0 ? '' : vista.substring(0, i);
  }

  /// Nombres de los moldes dentro de una subcarpeta (con todo lo anidado).
  List<String> _dentro(String sub) {
    final base = _vista.isEmpty ? sub : '$_vista/$sub';
    return [
      for (final m in widget.moldes)
        if (_carpetaDe(m.nombre) == base ||
            _carpetaDe(m.nombre).startsWith('$base/'))
          m.nombre
    ];
  }

  int _cuantos(String sub) {
    final base = _vista.isEmpty ? sub : '$_vista/$sub';
    var n = 0;
    for (final m in widget.moldes) {
      final c = _carpetaDe(m.nombre);
      if (c == base || c.startsWith('$base/')) n++;
    }
    return n;
  }

  /// Fila de carpeta: tap entra, y con checks activos el check marca o
  /// desmarca todo lo de adentro (con lo anidado). Long-press también
  /// marca/desmarca, igual que en los moldes.
  Widget _tileCarpeta(String vista, String s) {
    final conChecks =
        widget.seleccion != null && widget.onToggleCarpeta != null;
    final dentro = conChecks ? _dentro(s) : const <String>[];
    final marcados =
        conChecks ? dentro.where(widget.seleccion!.contains).length : 0;
    final todos = dentro.isNotEmpty && marcados == dentro.length;
    final algunos = marcados > 0 && !todos;

    void alternar() {
      if (dentro.isEmpty) return;
      widget.onToggleCarpeta!(dentro);
    }

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3, horizontal: 0),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Paleta.borde(context)),
      ),
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10),
        leading: conChecks
            ? IconButton(
                constraints:
                    const BoxConstraints.tightFor(width: 36, height: 36),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  todos
                      ? Icons.check_box_rounded
                      : (algunos
                          ? Icons.indeterminate_check_box_rounded
                          : Icons.check_box_outline_blank_rounded),
                  size: 26,
                  color: todos || algunos
                      ? Paleta.acento(context)
                      : Colors.grey,
                ),
                tooltip: todos ? 'Desmarcar todo' : 'Marcar todo',
                onPressed: alternar,
              )
            : Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: .16),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(Icons.folder_rounded,
                    size: 22, color: Colors.amber),
              ),
        title: Text(s,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style:
                const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        subtitle: Text(
            '${_cuantos(s)} molde(s)'
            '${conChecks && marcados > 0 ? ' · $marcados check' : ''}',
            style: TextStyle(fontSize: 10, color: Paleta.suave(context))),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.onRenombrarCarpeta != null)
              IconButton(
                constraints:
                    const BoxConstraints.tightFor(width: 34, height: 34),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.drive_file_rename_outline, size: 18),
                tooltip: 'Renombrar carpeta (solo índice)',
                onPressed: () => widget.onRenombrarCarpeta!(
                  _vista.isEmpty ? s : '$_vista/$s',
                ),
              ),
            const Icon(Icons.chevron_right_rounded, size: 20),
          ],
        ),
        selected: todos || algunos,
        selectedTileColor: Paleta.acentoSuave(context),
        onTap: () =>
            setState(() => _vista = vista.isEmpty ? s : '$vista/$s'),
        onLongPress: conChecks ? alternar : null,
      ),
    );
  }

  Widget _tile(BuildContext context, MoldeInfo m) {
    final sel = widget.seleccion?.contains(m.nombre) ?? false;
    final abierto = widget.abierta == m.nombre;
    Widget accion(IconData icono, String tip, VoidCallback fn, Color color) {
      return IconButton(
        constraints: const BoxConstraints.tightFor(width: 34, height: 34),
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        icon: Icon(icono, size: 18, color: color),
        tooltip: tip,
        onPressed: fn,
      );
    }

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: abierto || sel
              ? Paleta.seleccion(context)
              : Paleta.borde(context),
          width: abierto || sel ? 1.4 : 1,
        ),
      ),
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10),
        leading: widget.seleccion == null
            ? Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: Paleta.acentoSuave(context),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(Icons.inventory_2_outlined,
                    size: 20, color: Paleta.acento(context)),
              )
            : IconButton(
                constraints:
                    const BoxConstraints.tightFor(width: 36, height: 36),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                tooltip:
                    sel ? 'Quitar de la selección' : 'Seleccionar molde',
                onPressed: widget.onToggleSel == null
                    ? null
                    : () => widget.onToggleSel!(m.nombre),
                icon: Icon(
                  sel
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded,
                  size: 26,
                  color: sel ? Paleta.acento(context) : Colors.grey,
                ),
              ),
        selected: abierto || sel,
        selectedTileColor: Paleta.acentoSuave(context),
        title: Row(children: [
          Expanded(
            child: Text(
              widget.aliasPorMolde[m.nombre]?.isEmpty == false
                  ? widget.aliasPorMolde[m.nombre]!
                  : m.nombre,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          if (widget.hfInfo.containsKey(m.nombre))
            const Padding(
              padding: EdgeInsets.only(left: 4),
              child: Icon(Icons.cloud_done_rounded,
                  size: 15, color: Colors.lightBlueAccent),
            ),
          if (widget.serverInfo.containsKey(m.nombre))
            const Padding(
              padding: EdgeInsets.only(left: 4),
              child: Icon(Icons.dns_rounded,
                  size: 15, color: Colors.orangeAccent),
            ),
          if (widget.kaggleInfo.containsKey(m.nombre))
            const Padding(
              padding: EdgeInsets.only(left: 4),
              child: Icon(Icons.cloud_upload_rounded,
                  size: 15, color: Color(0xFF20BEFF)),
            ),
          if (widget.telegramBotMoldes.contains(m.nombre))
            const Padding(
              padding: EdgeInsets.only(left: 4),
              child: Icon(Icons.smart_toy_outlined,
                  size: 15, color: Colors.greenAccent),
            ),
        ]),
        subtitle: Text(
            fmtBytes(m.total) +
                (widget.serverInfo[m.nombre] != null
                    ? ' · server ${widget.serverInfo[m.nombre]}'
                    : (widget.hfInfo[m.nombre] == null
                        ? ''
                        : ' · ☁ ${widget.hfInfo[m.nombre]!.repo} '
                            'v${widget.hfInfo[m.nombre]!.version}')) +
                (widget.telegramBotMoldes.contains(m.nombre)
                    ? ' · Telegram Bot'
                    : ''),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: Paleta.suave(context))),
        // Tap = abrir SOLO este molde (no todos los del SQL).
        // En selección: tap marca/desmarca. Long-press inicia selección.
        onTap: () {
          if (widget.seleccion != null &&
              widget.seleccion!.isNotEmpty &&
              widget.onToggleSel != null) {
            widget.onToggleSel!(m.nombre);
          } else {
            widget.onAbrir(m.nombre);
          }
        },
        onLongPress: widget.onToggleSel == null
            ? null
            : () => widget.onToggleSel!(m.nombre),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (widget.onNube != null)
            accion(Icons.cloud_rounded, 'Subir o configurar cuentas de nube',
                () => widget.onNube!(m.nombre), Colors.lightBlueAccent),
          if (widget.onMover != null)
            accion(Icons.folder_shared, 'Mover de carpeta (solo índice)',
                () => widget.onMover!(m.nombre), Colors.lightBlueAccent),
          if (widget.onRenombrarCarpeta != null && widget.onMover != null)
            accion(
              Icons.drive_file_rename_outline,
              _carpetaDe(m.nombre).isEmpty
                  ? 'Crear carpeta para este molde'
                  : 'Renombrar su carpeta',
              () {
                final carpeta = _carpetaDe(m.nombre);
                if (carpeta.isEmpty) {
                  widget.onMover!(m.nombre);
                } else {
                  widget.onRenombrarCarpeta!(carpeta);
                }
              },
              Colors.lightBlueAccent,
            ),
          if (widget.conBorrar)
            accion(Icons.delete_outline_rounded, 'Borrar molde',
                () => widget.onBorrar(m.nombre), Colors.redAccent),
        ]),
      ),
    );
  }
}
