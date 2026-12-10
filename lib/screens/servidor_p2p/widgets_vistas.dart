part of '../servidor_p2p_screen.dart';

/// Vistas de ServidorP2PScreen como widgets propios (antes metodos
/// _vista* / build del State). Reciben el State como [host] y
/// reutilizan su estado/logica sin cambiarla.

/// Tamaño legible en rangos binarios: B / KB / MB / GB / TB.
String _tamanoLegible(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const unidades = ['KB', 'MB', 'GB', 'TB'];
  var valor = bytes / 1024;
  var i = 0;
  while (valor >= 1024 && i < unidades.length - 1) {
    valor /= 1024;
    i++;
  }
  return '${valor.toStringAsFixed(valor >= 100 ? 0 : 1)} ${unidades[i]}';
}

String _dos(int n) => n.toString().padLeft(2, '0');

/// Fecha y hora local de subida (epoch en segundos).
String _fechaLegible(int segundos) {
  final d = DateTime.fromMillisecondsSinceEpoch(segundos * 1000);
  return '${_dos(d.day)}/${_dos(d.month)}/${d.year} '
      '${_dos(d.hour)}:${_dos(d.minute)}';
}

String _fechaCorta(DateTime d) =>
    '${_dos(d.day)}/${_dos(d.month)}/${d.year}';

class SrvPublica extends StatelessWidget {
  final _ServidorP2PScreenState host;
  final String nombre;
  final String valor;
  const SrvPublica(this.host, this.nombre, this.valor, {super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(children: [
        SizedBox(
            width: 44,
            child: Text(nombre, style: const TextStyle(fontSize: 11))),
        Expanded(
          child: SelectableText(valor,
              maxLines: 1,
              style:
                  const TextStyle(fontSize: 11, fontFamily: 'monospace')),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Copiar $nombre',
          icon: const Icon(Icons.copy_rounded, size: 16),
          onPressed: () => host._copiar(valor),
        ),
      ]),
    );
    }
}

  /// Ventana principal: solo los servidores conectados, como moldes.
  /// Al tocar uno se entra a su menú (archivos, envío, ajustes).
class SrvVistaServidores extends StatelessWidget {
  final _ServidorP2PScreenState host;
  const SrvVistaServidores(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    final vivas = host._p2p.conexiones.values
        .where((c) => c.conectado || c.autenticado)
        .toList();
    return ListView(padding: const EdgeInsets.all(14), children: [
      Row(children: [
        const Expanded(
          child: Text('Servidores conectados',
              style: TextStyle(fontWeight: FontWeight.w700)),
        ),
        Text('${vivas.length}',
            style: TextStyle(color: Paleta.suave(context))),
      ]),
      const SizedBox(height: 8),
      if (vivas.isEmpty)
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Icon(Icons.dns_outlined, size: 40, color: Paleta.suave(context)),
              const SizedBox(height: 8),
              const Text('No hay servidores conectados'),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: () => host.mbSetState(() => host._menu = true),
                icon: const Icon(Icons.settings_rounded, size: 18),
                label: const Text('Conectar / ajustes'),
              ),
            ]),
          ),
        )
      else
        for (final c in vivas)
          Card(
            margin: const EdgeInsets.symmetric(vertical: 3),
            child: ListTile(
              leading: Icon(
                  c.conectado
                      ? Icons.dns_rounded
                      : Icons.hourglass_top_rounded,
                  color: c.conectado ? Colors.green : Colors.orange),
              title: Text(c.nombre.isNotEmpty ? c.nombre : c.clave,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                  '${c.estadosActuales['ws'] ?? ''}'
                  '${c.autenticado ? ' · autenticado' : ''}',
                  style: const TextStyle(fontSize: 11)),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () {
                host.mbSetState(() {
                  host._p2p.activaId = c.clave;
                  host._conectado = c.conectado;
                  host._autenticado = c.autenticado;
                  host._estados = c.estadosActuales;
                  host._serverName = c.nombre;
                  host._archivos = [];
                  host._detalle = true;
                  host._menu = false;
                });
                if (c.autenticado) host._listar(manual: true);
              },
            ),
          ),
      if (host._aviso != null) ...[
        const SizedBox(height: 10),
        Text(host._aviso!, style: const TextStyle(color: Colors.red)),
      ],
    ]);
    }
}

  /// Moldes del server elegido: nada de ajustes acá (eso va en el menú).
class SrvVistaDetalle extends StatelessWidget {
  final _ServidorP2PScreenState host;
  const SrvVistaDetalle(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    void aplicar() {
      if (host._autenticado) host._listar(manual: true);
    }

    void setTipo(String tipo) {
      host.mbSetState(() => host._filtroTipo = tipo);
      aplicar();
    }

    void setOrden(String orden) {
      host.mbSetState(() => host._ordenLista = orden);
      aplicar();
    }

    void alternarDir() {
      host.mbSetState(() => host._ordenDesc = !host._ordenDesc);
      aplicar();
    }

    return ListView(padding: const EdgeInsets.all(14), children: [
      Row(children: [
        Icon(host._conectado ? Icons.dns_rounded : Icons.hourglass_top_rounded,
            color: host._conectado ? Colors.green : Colors.orange),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
              host._serverName.isNotEmpty ? host._serverName : host._estados['ws'] ?? '',
              style: const TextStyle(fontWeight: FontWeight.w700),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
        ),
        TextButton(onPressed: host._desconectar, child: const Text('Desconectar')),
      ]),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final e in host._estados.entries)
          if (e.key == 'lan' || e.key == 'wan')
            ActionChip(
              avatar: const Icon(Icons.copy_rounded, size: 14),
              label: Text('${e.key}: ${e.value}',
                  style: const TextStyle(fontSize: 10)),
              visualDensity: VisualDensity.compact,
              onPressed: () => host._copiar('${e.value}'),
            )
          else
            Chip(
              label: Text('${e.key}: ${e.value}',
                  style: const TextStyle(fontSize: 10)),
              visualDensity: VisualDensity.compact,
            ),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        FilledButton.tonalIcon(
          onPressed: host._autenticado ? () => host._listar(manual: true) : null,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Listar moldes'),
        ),
        const Spacer(),
        Text('${host._archivos.length} archivo(s)',
            style: TextStyle(fontSize: 11, color: Paleta.suave(context))),
      ]),
      const SizedBox(height: 8),
      // Filtros: viajan al server en la op `list` (tipo, tamaño, fecha).
      Wrap(spacing: 6, runSpacing: 6, children: [
        ChoiceChip(
          avatar: const Icon(Icons.all_inbox_rounded, size: 16),
          label: const Text('Todo'),
          selected: host._filtroTipo == 'todo',
          onSelected: (_) => setTipo('todo'),
        ),
        ChoiceChip(
          avatar: const Icon(Icons.inventory_2_outlined, size: 16),
          label: const Text('Moldes'),
          selected: host._filtroTipo == 'mld',
          onSelected: (_) => setTipo('mld'),
        ),
        ChoiceChip(
          avatar: const Icon(Icons.storage_rounded, size: 16),
          label: const Text('SQL'),
          selected: host._filtroTipo == 'db',
          onSelected: (_) => setTipo('db'),
        ),
      ]),
      const SizedBox(height: 6),
      Row(children: [
        const Text('Ordenar:', style: TextStyle(fontSize: 12)),
        const SizedBox(width: 8),
        Expanded(
          child: DropdownButton<String>(
            value: host._ordenLista,
            isExpanded: true,
            isDense: true,
            items: const [
              DropdownMenuItem(value: 'fecha', child: Text('Fecha')),
              DropdownMenuItem(value: 'tamano', child: Text('Tamaño')),
              DropdownMenuItem(value: 'nombre', child: Text('Nombre')),
            ],
            onChanged: (v) {
              if (v != null) setOrden(v);
            },
          ),
        ),
        IconButton(
          tooltip: host._ordenDesc ? 'Descendente' : 'Ascendente',
          icon: Icon(
              host._ordenDesc ? Icons.south_rounded : Icons.north_rounded),
          onPressed: alternarDir,
        ),
      ]),
      Row(children: [
        Expanded(
          child: TextField(
            controller: host._minMbCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
                labelText: 'Mín MB',
                isDense: true,
                border: OutlineInputBorder()),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: TextField(
            controller: host._maxMbCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
                labelText: 'Máx MB',
                isDense: true,
                border: OutlineInputBorder()),
          ),
        ),
        IconButton(
          tooltip: 'Aplicar rango de tamaño',
          icon: const Icon(Icons.filter_alt_rounded),
          onPressed: host._autenticado ? () => host._listar(manual: true) : null,
        ),
      ]),
      Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            icon: const Icon(Icons.date_range_rounded, size: 16),
            label: Text(host._rangoFechas == null
                ? 'Rango de fechas'
                : '${_fechaCorta(host._rangoFechas!.start)} - '
                    '${_fechaCorta(host._rangoFechas!.end)}'),
            onPressed: () async {
              final r = await showDateRangePicker(
                context: context,
                firstDate: DateTime(2020),
                lastDate: DateTime.now().add(const Duration(days: 1)),
              );
              if (r == null) return;
              if (!host.mbMounted) return;
              host.mbSetState(() => host._rangoFechas = r);
              aplicar();
            },
          ),
        ),
        if (host._rangoFechas != null)
          IconButton(
            tooltip: 'Quitar fechas',
            icon: const Icon(Icons.close_rounded),
            onPressed: () {
              host.mbSetState(() => host._rangoFechas = null);
              aplicar();
            },
          ),
      ]),
      const SizedBox(height: 8),
      for (final f in host._archivos)
        Card(
          margin: const EdgeInsets.symmetric(vertical: 3),
          child: ListTile(
            dense: true,
            leading: Icon('${f['name']}'.toLowerCase().endsWith('.mld')
                ? Icons.inventory_2_outlined
                : Icons.storage_rounded),
            title: Text('${f['name']}',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
                '${_tamanoLegible(((f['size'] as num?) ?? 0).toInt())}'
                '${f['mtime'] == null ? '' : ' · ${_fechaLegible((f['mtime'] as num).toInt())}'}',
                style: const TextStyle(fontSize: 10)),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                icon: const Icon(Icons.download_rounded, size: 20),
                tooltip: 'Traer este archivo',
                onPressed: () => host._traerArchivo('${f['name']}'),
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline_rounded,
                    color: Colors.redAccent, size: 20),
                tooltip: 'Borrar del servidor',
                onPressed: () => host._borrar('${f['name']}'),
              ),
            ]),
          ),
        ),
      const SizedBox(height: 10),
      TextField(
        controller: host._nombreCtrl,
        style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
        decoration: const InputDecoration(
          labelText: 'Nombre remoto (ej. hash.mld)',
          border: OutlineInputBorder(),
          isDense: true,
        ),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.tonalIcon(
          onPressed: host._autenticado ? host._enviarArchivos : null,
          icon: const Icon(Icons.upload_file_rounded, size: 18),
          label: const Text('Enviar archivo(s)'),
        ),
        FilledButton.tonalIcon(
          onPressed: host._autenticado ? host._traerArchivo : null,
          icon: const Icon(Icons.download_rounded, size: 18),
          label: const Text('Traer'),
        ),
        FilledButton.tonalIcon(
          onPressed: host._autenticado ? host._abrirNube : null,
          icon: const Icon(Icons.cloud_upload_rounded, size: 18),
          label: const Text('Nube'),
        ),
      ]),
      if (!host._autenticado) ...[
        const SizedBox(height: 8),
        Text('Sin autenticar: entrá a ajustes (engranaje) con la master.',
            style: TextStyle(fontSize: 11, color: Paleta.suave(context))),
      ],
      if (host._aviso != null) ...[
        const SizedBox(height: 10),
        Text(host._aviso!, style: const TextStyle(color: Colors.red)),
      ],
    ]);
    }
}

  @override
class SrvPantalla extends StatelessWidget {
  final _ServidorP2PScreenState host;
  const SrvPantalla(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: (host._menu || host._detalle)
            ? IconButton(
                tooltip: 'Volver a servidores',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => host.mbSetState(() {
                  host._menu = false;
                  host._detalle = false;
                }),
              )
            : null,
        title: Text(host._menu
            ? 'Ajustes del servidor'
            : (host._detalle
                ? 'Server · ${host._serverName.isNotEmpty ? host._serverName : host._estados['ws'] ?? ''}'
                : 'Mi servidor')),
        actions: [
          if (!host._menu)
            IconButton(
              tooltip: 'Ajustes, conexiones y log',
              icon: const Icon(Icons.settings_rounded),
              onPressed: () => host.mbSetState(() {
                host._menu = true;
                host._detalle = false;
              }),
            ),
        ],
      ),
      body: host._menu
          ? SrvVistaMenu(host)
          : (host._detalle ? SrvVistaDetalle(host) : SrvVistaServidores(host)),
    );
    }
}

  /// Ajustes del servidor: identidad, conexiones, configuración y log.
class SrvVistaMenu extends StatelessWidget {
  final _ServidorP2PScreenState host;
  const SrvVistaMenu(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(14), children: [
        Text(
          'Servidor ciego propio por WebSocket (TCP). No tiene llave: solo '
          'guarda, lista y borra bloques. Se autentica con el PIN del servidor.',
          style: TextStyle(fontSize: 12, color: Paleta.suave(context)),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final e in host._estados.entries)
            if (e.key == 'lan' || e.key == 'wan')
              ActionChip(
                avatar: const Icon(Icons.copy_rounded, size: 14),
                label: Text('${e.key}: ${e.value}',
                    style: const TextStyle(fontSize: 10)),
                visualDensity: VisualDensity.compact,
                onPressed: () => host._copiar('${e.value}'),
              )
            else
              Chip(
                label: Text('${e.key}: ${e.value}',
                    style: const TextStyle(fontSize: 10)),
                visualDensity: VisualDensity.compact,
              ),
        ]),
        if (host._p2p.conexiones.isNotEmpty || host._servidores.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text('Conexiones',
              style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          // Guardados pero sin conexión: se listan igual.
          for (final s in host._servidores.where((s) =>
              !host._p2p.conexiones.values.any((c) =>
                  c.pub.isNotEmpty && c.pub == '${s['pub'] ?? ''}')))
            Card(
              margin: const EdgeInsets.symmetric(vertical: 3),
              child: ListTile(
                dense: true,
                leading:
                    const Icon(Icons.cloud_off_rounded, color: Colors.grey),
                title: Text('${s['nombre'] ?? s['pub'] ?? 'server'}',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: const Text('guardado · desconectado',
                    style: TextStyle(fontSize: 11)),
                trailing: IconButton(
                  tooltip: 'Conectar',
                  icon: const Icon(Icons.play_arrow_rounded),
                  onPressed: () {
                    host._pinCtrl.text = '${s['pin'] ?? ''}';
                    host._accesoCtrl.text = '${s['acceso'] ?? ''}';
                    // Sin URL: se escucha y el server conecta.
                    host._escuchar();
                  },
                ),
              ),
            ),
          for (final c in host._p2p.conexiones.values)
            Card(
              margin: const EdgeInsets.symmetric(vertical: 3),
              child: ListTile(
                dense: true,
                leading: Icon(
                    c.conectado
                        ? Icons.link_rounded
                        : Icons.link_off_rounded,
                    color: c.conectado ? Colors.green : Colors.grey),
                title: Text(c.nombre.isNotEmpty ? c.nombre : c.clave,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                    '${c.estadosActuales['ws'] ?? ''}'
                    '${c.autenticado ? ' · autenticado' : ''}',
                    style: const TextStyle(fontSize: 11)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (host._p2p.activaId != c.clave)
                    IconButton(
                      tooltip: 'Usar esta conexión',
                      icon: const Icon(Icons.check_circle_outline_rounded),
                      onPressed: () => host.mbSetState(() {
                        host._p2p.activaId = c.clave;
                        host._conectado = c.conectado;
                        host._autenticado = c.autenticado;
                        host._estados = c.estadosActuales;
                      }),
                    ),
                  IconButton(
                    tooltip: 'Desconectar',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () async {
                      await host._p2p.cerrarConexion(c.clave);
                      if (host.mbMounted) host.mbSetState(() {});
                    },
                  ),
                ]),
              ),
            ),
        ],
        const SizedBox(height: 12),
        ...[
          if (host._servidores.isNotEmpty) ...[
            Row(children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  decoration: const InputDecoration(
                    labelText: 'Servidores guardados',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (var i = 0; i < host._servidores.length; i++)
                      DropdownMenuItem(
                        value: i,
                        child: Text(
                            '${('${host._servidores[i]['nombre'] ?? ''}').isNotEmpty ? host._servidores[i]['nombre'] : host._servidores[i]['pub'] ?? 'server'}'
                            '${('${host._servidores[i]['pub'] ?? ''}').isEmpty ? '' : ' ✓'}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12)),
                      ),
                  ],
                  onChanged: (i) {
                    if (i == null) return;
                    host.mbSetState(() {
                      host._servidorSel = i;
                      host._pinCtrl.text = '${host._servidores[i]['pin'] ?? ''}';
                      host._accesoCtrl.text = '${host._servidores[i]['acceso'] ?? ''}';
                    });
                  },
                ),
              ),
              IconButton(
                tooltip: 'Revocar / olvidar servidor',
                onPressed: host._servidorSel == null ? null : host._revocarServidor,
                icon: const Icon(Icons.link_off_rounded),
              ),
            ]),
            const SizedBox(height: 6),
          ],
          const SizedBox(height: 6),
          const Text('Conectar a una URL (la app inicia):',
              style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          TextField(
            controller: host._urlCtrl,
            keyboardType: TextInputType.url,
            style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
            decoration: const InputDecoration(
              hintText: 'ws://192.168.1.50:9999/ws',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: host._ocupado ? null : host._conectar,
                icon: const Icon(Icons.wifi_rounded),
                label: const Text('Conectar'),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: 'Guardar este servidor (URL + PIN)',
              onPressed: host._ocupado ? null : host._guardarServidor,
              icon: const Icon(Icons.bookmark_add_outlined),
            ),
          ]),
          const SizedBox(height: 14),
          const Text('O escuchar y que la VM se conecte:',
              style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: TextField(
                controller: host._puertoCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Puerto para escuchar',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonalIcon(
              onPressed: host._ocupado ? null : host._escuchar,
              icon: const Icon(Icons.sensors_rounded),
              label: const Text('Escuchar'),
            ),
          ]),
        ],
        if (host._conectado) ...[
          Row(children: [
            Icon(
                host._p2p.conectado
                    ? Icons.check_circle
                    : Icons.hourglass_top_rounded,
                color: host._p2p.conectado ? Colors.green : Colors.orange,
                size: 18),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                  host._p2p.conectado
                      ? 'Servidor conectado'
                      : 'Esperando que el servidor se conecte…',
                  style: TextStyle(color: Paleta.suave(context))),
            ),
            TextButton(
              onPressed: host._desconectar,
              child: const Text('Desconectar'),
            ),
          ]),
          const SizedBox(height: 10),
          if (host._autenticado)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(children: [
                const Icon(Icons.verified_user_rounded,
                    color: Colors.green, size: 18),
                const SizedBox(width: 6),
                Text('Autenticado',
                    style: TextStyle(color: Paleta.suave(context))),
              ]),
            ),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: host._pinCtrl,
                    obscureText: true,
                    onChanged: (_) => host._programarGuardadoMaster(),
                    decoration: const InputDecoration(
                      labelText: 'Master srv',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: !host._p2p.conectado ? null : host._autenticar,
                  icon: const Icon(Icons.login_rounded, size: 18),
                  label: const Text('Entrar'),
                ),
              ]),
              const SizedBox(height: 6),
              Text(
                host._estadoMasterSvr.isNotEmpty
                    ? host._estadoMasterSvr
                    : (Indice.desbloqueado
                        ? 'tocá Cargar para leer la master srv del índice'
                        : 'índice cerrado: poné su clave al iniciar'),
                style: TextStyle(
                  fontSize: 11,
                  color:
                      host._estadoMasterSvr.startsWith('NO') ||
                              host._estadoMasterSvr.startsWith('ERROR')
                          ? Colors.red
                          : Paleta.suave(context),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton.icon(
                      onPressed: host._recargarMasterSvr,
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: const Text('Cargar'),
                    ),
                    TextButton.icon(
                      onPressed: host._guardarMasterSvrAhora,
                      icon: const Icon(Icons.save_rounded, size: 16),
                      label: const Text('Guardar'),
                    ),
                  ],
                ),
              ),
            ]),
          const SizedBox(height: 10),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    const Expanded(
                      child: Text('Identidad P2P (Pkarr + Nostr)',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                    if (IdentidadP2P.instancia.activo)
                      const Icon(Icons.verified_rounded,
                          color: Colors.green, size: 18),
                  ]),
                  if (!IdentidadP2P.instancia.activo &&
                      host._pkarrPub.isEmpty &&
                      host._npub.isEmpty)
                    Text(
                        'Sin pub guardadas: poné la master una vez para '
                        'crearlas. Después se ven sin master.',
                        style: TextStyle(
                            fontSize: 11, color: Paleta.suave(context))),
                  SrvPublica(host, 
                      'Pkarr',
                      host._pkarrPub.isNotEmpty
                          ? host._pkarrPub
                          : (IdentidadP2P.instancia.pkarrPub.isEmpty
                              ? '—'
                              : IdentidadP2P.instancia.pkarrPub)),
                  SrvPublica(host, 
                      'Nostr',
                      host._npub.isNotEmpty
                          ? host._npub
                          : (IdentidadP2P.instancia.npub.isEmpty
                              ? '—'
                              : IdentidadP2P.instancia.npub)),
                  if (IdentidadP2P.instancia.activo)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () async {
                          final url =
                              host._estados['wan'] ?? host._estados['lan'] ?? '';
                          try {
                            await IdentidadP2P.instancia.publicarIp(
                                host._pinCtrl.text.trim(), url);
                            if (host.mbMounted) {
                              host.mbSetState(() => host._aviso =
                                  'IP publicada en Pkarr: $url');
                            }
                          } catch (e) {
                            if (host.mbMounted) {
                              host.mbSetState(() =>
                                  host._aviso = 'ERROR Pkarr: $e');
                            }
                          }
                        },
                        icon: const Icon(Icons.public_rounded, size: 16),
                        label: const Text('Publicar IP en Pkarr'),
                      ),
                    ),
                  if (IdentidadP2P.instancia.ultimoAviso.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: SelectableText(
                          IdentidadP2P.instancia.ultimoAviso,
                          style: const TextStyle(
                              fontSize: 10, fontFamily: 'monospace')),
                    ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 14),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 4, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  const Expanded(
                    child: Text('Log de conexiones',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                  IconButton(
                    tooltip: 'Copiar log',
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    onPressed: () =>
                        host._copiar(host._p2p.log.join('\n')),
                  ),
                  IconButton(
                    tooltip: 'Limpiar log',
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    onPressed: () => host.mbSetState(host._p2p.log.clear),
                  ),
                ]),
                SelectableText(
                  host._p2p.log.isEmpty
                      ? 'Sin eventos.'
                      : host._p2p.log.reversed.take(40).toList().reversed
                          .join('\n'),
                  style: const TextStyle(
                      fontSize: 10, fontFamily: 'monospace'),
                ),
              ],
            ),
          ),
        ),
        if (host._aviso != null) ...[
          const SizedBox(height: 10),
          Text(host._aviso!, style: const TextStyle(color: Colors.red)),
        ],
      ]);
    }
}

