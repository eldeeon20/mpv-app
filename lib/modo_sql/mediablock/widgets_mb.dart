part of '../mediablock_screen.dart';

/// Widgets propios de MediaBlockScreen (antes metodos _xxx del State).
/// Cada clase recibe el State como [host] y reutiliza su estado/logica
/// sin cambiarla: el cuerpo del build es el mismo codigo de antes.

/// Título de sección de Ajustes (ícono + label + línea).
class MbSeccionTitulo extends StatelessWidget {
  final String texto;
  final IconData icono;
  const MbSeccionTitulo(this.texto, this.icono, {super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Row(children: [
        Icon(icono, size: 17, color: Paleta.acento(context)),
        const SizedBox(width: 8),
        Text(texto,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: .3,
                color: Paleta.acento(context))),
        const SizedBox(width: 10),
        Expanded(child: Divider(color: Paleta.borde(context), height: 1)),
      ]),
    );
  }
}

/// Ajustes: ventana con PESTAÑAS. Antes era un scroll larguísimo con
/// todo apilado; ahora cada zona va en su pestaña para llegar más
/// rápido sin scrollear de punta a punta.
class MbTabAdmin extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbTabAdmin(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    final lista = host._entradas.values.toList()
      ..sort((a, b) => '${a['nombre']}'.compareTo('${b['nombre']}'));
    return DefaultTabController(
      length: 5,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 8, 4),
            child: Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Ajustes',
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4)),
                    Text('Tema, caché, índice, admin y master',
                        style: TextStyle(
                            fontSize: 11, color: Paleta.suave(context))),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Cerrar',
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ]),
          ),
          // Sin deslizar: el dedo horizontal ya es de sliders y listas.
          TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: const [
              Tab(text: 'Apariencia'),
              Tab(text: 'Caché'),
              Tab(text: 'Índice'),
              Tab(text: 'Admin'),
              Tab(text: 'Master'),
            ],
          ),
          Expanded(
            child: TabBarView(
              physics: const NeverScrollableScrollPhysics(),
              children: [
                MbAjustesApariencia(host),
                MbAjustesCache(host),
                MbAjustesIndice(host),
                MbAjustesAdmin(host, lista),
                const MbAjustesMaster(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Pestaña Apariencia: tema del sistema, claro u oscuro.
class MbAjustesApariencia extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbAjustesApariencia(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        MbSeccionTitulo('Apariencia', Icons.palette_outlined),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (valor, texto, icono) in const [
            (0, 'Auto', Icons.brightness_auto_rounded),
            (1, 'Claro', Icons.light_mode_rounded),
            (2, 'Oscuro', Icons.dark_mode_rounded),
          ])
            ChoiceChip(
              avatar: Icon(icono, size: 16),
              label: Text(texto),
              selected: Settings.instance.themeMode == valor,
              onSelected: (_) => host._cambiarTema(valor),
            ),
        ]),
      ],
    );
  }
}

/// Pestaña Caché: modo, límites por molde/global y uso actual.
class MbAjustesCache extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbAjustesCache(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        MbSeccionTitulo('Modo de caché', Icons.bolt_rounded),
        DropdownButton<ModoCache>(
          value: host._modoCache,
          isExpanded: true,
          items: const [
            DropdownMenuItem(
              value: ModoCache.sql,
              child: Text('SQL cifrada (predeterminada)'),
            ),
            DropdownMenuItem(
              value: ModoCache.shake,
              child: Text('SHAKE por bloques'),
            ),
          ],
          onChanged: (modo) {
            if (modo != null) {
              unawaited(host._seleccionarModoCache(modo));
            }
          },
        ),
        Text(
          'Guarda solo los rangos y metadatos solicitados; no '
          'descarga el .mld completo. Se aplica al desbloquear '
          'el índice.',
          style: TextStyle(fontSize: 12, color: Paleta.suave(context)),
        ),
        MbSeccionTitulo('Límites de caché', Icons.tune_rounded),
        Text('Trozos por molde: ${fmtBytes(host._limiteTrozosKb * 1024)} '
            '(tope: memoria libre ${fmtBytes(host._memLibreMb * 1024 * 1024)})'),
        Slider(
          min: 1024,
          max: (host._memLibreMb * 1024).toDouble(),
          divisions: 40,
          value: host._limiteTrozosKb
              .toDouble()
              .clamp(1024, (host._memLibreMb * 1024).toDouble()),
          label: fmtBytes(host._limiteTrozosKb * 1024),
          onChanged: (v) {
            final tope = host._memLibreMb * 1024;
            host.mbSetState(() => host._limiteTrozosKb = v.toInt().clamp(1024, tope));
            final c = host._cache;
            if (c != null) c.limiteBytes = host._limiteTrozosKb * 1024;
            host._guardarAjustes();
          },
        ),
        Text('Partes Telegram en disco: '
            '${Settings.instance.tgPartesCacheMax} '
            '(${fmtBytes(Settings.instance.tgPartesCacheMax * 19 * 1024 * 1024)})'),
        Slider(
          min: 0,
          max: 300,
          divisions: 30,
          value: Settings.instance.tgPartesCacheMax.toDouble().clamp(0, 300),
          label: '${Settings.instance.tgPartesCacheMax}',
          onChanged: (v) async {
            final n = v.round();
            host.mbSetState(() => Settings.instance.tgPartesCacheMax = n);
            TgParteCache.instance.limitePartes = n;
            await TgParteCache.instance.evictar(hasta: n);
            await Settings.instance.save();
          },
        ),
        Text(
            'Previas por molde: ${fmtBytes(host._limitePreviasMb * 1024 * 1024)} '
            '(libres: miles de previas mínimas)'),
        Slider(
          min: 50,
          max: 8192,
          divisions: 80,
          value: host._limitePreviasMb.toDouble().clamp(50, 8192),
          label: fmtBytes(host._limitePreviasMb * 1024 * 1024),
          onChanged: (v) {
            host.mbSetState(() => host._limitePreviasMb = v.toInt().clamp(50, 8192));
            final p = host._previaCache;
            if (p != null) {
              p.limiteBytes = host._limitePreviasMb * 1024 * 1024;
            }
            host._guardarAjustes();
          },
        ),
        Text(
            'Límite global: ${fmtBytes(host._limiteGlobalMb * 1024 * 1024)} '
            '(evicta lo más viejo entre moldes al pasarlo)'),
        Slider(
          min: 100,
          max: 16384,
          divisions: 80,
          value: host._limiteGlobalMb.toDouble().clamp(100, 16384),
          label: fmtBytes(host._limiteGlobalMb * 1024 * 1024),
          onChanged: (v) {
            host.mbSetState(() => host._limiteGlobalMb = v.toInt().clamp(100, 16384));
            host._guardarAjustes();
            host._chequearGlobal();
          },
        ),
        MbSeccionTitulo('Uso actual', Icons.storage_rounded),
        Row(children: [
          Expanded(
            child: Text(
              host._cacheTotalStr.isEmpty
                  ? 'Total caché: sin medir'
                  : host._cacheTotalStr,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          IconButton(
            tooltip: 'Medir ahora',
            onPressed: () => host._medirCache(),
            icon: const Icon(Icons.refresh_rounded, size: 18),
          ),
        ]),
        Text(host._cacheResumen.isEmpty ? 'Sin medición todavía' : host._cacheResumen),
      ],
    );
  }
}

/// Pestaña Índice: claves, indexar carpeta y rutas SQL extra.
class MbAjustesIndice extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbAjustesIndice(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        MbSeccionTitulo('Índice', Icons.folder_open_rounded),
        campoTexto(host._indiceCtrl, 'clave del ÍNDICE (propia)', oculto: true),
        const SizedBox(height: 6),
        campoTexto(host._claveCtrl, 'pass para indexar SQL', oculto: true),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          onPressed: host._indexarCarpeta,
          icon: const Icon(Icons.folder_open_rounded, size: 18),
          label: const Text('Indexar carpeta…'),
        ),
        MbSeccionTitulo('SQL a escanear', Icons.search_rounded),
        const Text('Misma pass de moldes, sin pass por ruta',
            style: TextStyle(fontWeight: FontWeight.bold)),
        Row(children: [
          Expanded(
            child: Text(
                host._sqlRutas.isEmpty
                    ? 'Sin rutas extra (se escanean temp + carpeta de moldes)'
                    : '${host._sqlRutas.length} ruta(s): ${host._sqlRutas.take(2).join(' · ')}${host._sqlRutas.length > 2 ? ' …' : ''}',
                style: const TextStyle(fontSize: 12)),
          ),
          TextButton(onPressed: host._editarSqlRutas, child: const Text('Editar')),
        ]),
      ],
    );
  }
}

/// Pestaña Admin: rutas de cada molde + modo suave + caché.
class MbAjustesAdmin extends StatelessWidget {
  final _MediaBlockScreenState host;
  final List<Map<String, Object?>> lista;
  const MbAjustesAdmin(this.host, this.lista, {super.key});

  @override
  Widget build(BuildContext context) {
    return Scrollbar(
      controller: host._adminScrollCtrl,
      thumbVisibility: true,
      interactive: true,
      child: ListView(
        controller: host._adminScrollCtrl,
        children: [
          // ListenableBuilder: este panel vive en un dialogo y el
          // setState de la pantalla de atras no lo reconstruye; el
          // bump de _cacheVersion (al vaciar) si lo repinta.
          ListenableBuilder(
            listenable: host._cacheVersion,
            builder: (context, _) => PanelAdmin(
              entradas: lista,
              onMover: host._moverMolde,
              onEditarRutas: host._editarRutas,
              cacheBytes: host._cacheBytes,
              cacheResumen: host._cacheResumen,
              cacheLimiteKb: host._limiteTrozosKb,
              onVaciarCache: host._vaciarCache,
              suave: host._suave,
              onSuave: (v) => host.mbSetState(() {
                host._suave = v;
                host._minis.maxEnVuelo = v ? 2 : 6;
                // El tope RAM lo pone la memoria libre (suave recorta).
                host._aplicarTopeRam();
                host._minis.limpiar();
              }),
              hilosEnUso: host._minis.enVuelo,
              maxHilos: host._minis.maxEnVuelo,
              scrollable: false,
            ),
          ),
        ],
      ),
    );
  }
}

/// Pestaña Master: anillo de moldes (global_mold.key).
class MbAjustesMaster extends StatelessWidget {
  const MbAjustesMaster({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: const [PanelMaster()],
    );
  }
}

/// Principal: visor en cuadrícula con scroll LIBRE (un solo
/// scroll sliver, sin caja anidada que trabe el dedo).
/// Carpetas de moldes (para grid y lista cuando no hay abierto).
class MbCampoBusquedaMoldes extends StatelessWidget {
  final TextEditingController controller;
  final VoidCallback? onChanged;
  const MbCampoBusquedaMoldes({super.key, required this.controller, this.onChanged});

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      style: const TextStyle(fontSize: 12),
      decoration: const InputDecoration(
        hintText: 'Buscar molde o carpeta…',
        prefixIcon: Icon(Icons.search_rounded, size: 20),
        prefixIconConstraints: BoxConstraints(minWidth: 38, minHeight: 40),
        isDense: true,
        border: OutlineInputBorder(),
      ),
      onChanged: (_) => onChanged?.call(),
    );
  }
}

class MbCarpetasMoldes extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbCarpetasMoldes(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    final f = host._filtroMoldesCtrl.text.trim().toLowerCase();
    final vistos = f.isEmpty
        ? host._moldes
        : [
            for (final m in host._moldes)
              if (m.nombre.toLowerCase().contains(f) ||
                  (host._carpetaPorMolde[m.nombre] ?? '').toLowerCase().contains(f))
                m
          ];
    return ListaMoldes(
      moldes: vistos,
      abierta: host._infoAbierta?.nombre,
      cargando: host._cargando,
      onRecargar: host._refrescarMoldes,
      onAbrir: host._abrirMolde,
      onBorrar: host._borrarMolde,
      hfInfo: host._hfInfo,
      serverInfo: host._serverInfoPorMolde,
      kaggleInfo: host._kaggleInfoPorMolde,
      telegramBotMoldes: host._telegramBotMoldes,
      // Grid/lista no borran: eso es de la pestaña Moldes.
      conBorrar: false,
      // Pero SÍ muestran el árbol del índice (mover solo en Moldes).
      carpetas: host._carpetaPorMolde,
      aliasPorMolde: host._aliasPorMolde,
    );
  }
}

class MbCampoBusquedaTags extends StatelessWidget {
  final TextEditingController controller;
  const MbCampoBusquedaTags({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      style: const TextStyle(fontSize: 12),
      decoration: const InputDecoration(
        hintText: 'Buscar archivo o tag…',
        prefixIcon: Icon(Icons.search_rounded, size: 20),
        prefixIconConstraints: BoxConstraints(minWidth: 38, minHeight: 40),
        isDense: true,
        border: OutlineInputBorder(),
      ),
    );
  }
}

/// Botones para bajar el molde completo y su SQL a disco cuando el
/// `.mld` local no existe: Telegram o el server que lo tiene registrado.
class MbBotonBajarMoldeLocal extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbBotonBajarMoldeLocal(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    final info = host._infoAbierta;
    if (info == null || info.ruta.startsWith('hf://')) {
      return const SizedBox.shrink();
    }
    return FutureBuilder<bool>(
      future: File(info.ruta).exists(),
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done ||
            snap.data == true) {
          return const SizedBox.shrink();
        }
        return Column(children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: FilledButton.tonalIcon(
              onPressed: () async {
                try {
                  await host._telegramBajarTodoLocal(nombre: info.nombre);
                  if (host.mbMounted) host.mbSetState(() {});
                } catch (e) {
                  host._add('✗ bajar molde local: $e');
                }
              },
              icon: const Icon(Icons.cloud_download_rounded, size: 16),
              label: const Text('Descargar molde a local',
                  style: TextStyle(fontSize: 11)),
            ),
          ),
          FutureBuilder<List<Map<String, Object?>>>(
            future: host._destinosServerDe(info.nombre),
            builder: (context, snapSrv) {
              final ds = snapSrv.data;
              if (ds == null || ds.isEmpty) return const SizedBox.shrink();
              final repoSrv = '${ds.first['server'] ?? ''}';
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: FilledButton.tonalIcon(
                  onPressed: () => host._bajarDeServidorLocal(info.nombre),
                  icon: const Icon(Icons.dns_rounded, size: 16),
                  label: Text(
                      'Bajar de server $repoSrv${ds.length > 1 ? ' (+${ds.length - 1})' : ''}',
                      style: const TextStyle(fontSize: 11)),
                ),
              );
            },
          ),
        ]);
      },
    );
  }
}

class MbBarraBoton extends StatelessWidget {
  final int indice;
  final IconData icono;
  final String texto;
  final bool activo;
  final VoidCallback onTap;
  const MbBarraBoton({super.key, required this.indice, required this.icono, required this.texto, required this.activo, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => onTap(),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icono,
                  size: 20,
                  color: activo ? Paleta.acento(context) : Paleta.suave(context)),
              const SizedBox(height: 2),
              Text(texto,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight:
                        activo ? FontWeight.w600 : FontWeight.w500,
                    color: activo ? Paleta.acento(context) : Paleta.suave(context),
                  )),
            ],
          ),
        ),
      ),
    );
  }
}

/// Entrada azul tipo molde que abre la ventana de servidores P2P.
class MbEntradaMisServidores extends StatelessWidget {
  const MbEntradaMisServidores({super.key});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      color: Colors.blue.withValues(alpha: 0.16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.blue.withValues(alpha: 0.5)),
      ),
      child: ListTile(
        leading: const Icon(Icons.dns_rounded, color: Colors.lightBlueAccent),
        title: const Text('Mis servidores',
            style: TextStyle(fontWeight: FontWeight.w700)),
        subtitle: const Text('conectados · archivos · ajustes',
            style: TextStyle(fontSize: 11)),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => const ServidorP2PScreen())),
      ),
    );
  }
}

class MbTabCuadricula extends StatelessWidget {
  final _MediaBlockScreenState host;
  final List<FichaArchivo> archivos;
  const MbTabCuadricula(this.host, this.archivos, {super.key});

  @override
  Widget build(BuildContext context) {
    if (host._infoAbierta == null) {
      // Grid y lista también muestran los moldes como carpetas.
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          const MbEntradaMisServidores(),
          if (host._moldes.isEmpty)
            VacioConMas(
              texto: 'No hay moldes cargados',
              boton: 'Crear molde',
              onMas: () => host._tabs.animateTo(2),
            )
          else ...[
            MbCampoBusquedaMoldes(controller: host._filtroMoldesCtrl, onChanged: () => host.mbSetState(() {})),
            const SizedBox(height: 6),
            MbCarpetasMoldes(host),
          ],
        ],
      );
    }
    // Explorador también en grid: carpetas + imágenes de la ruta.
    final hijos = hijosDe(archivos, host._rutaExp);
    return MiniGrid(
      imagenes: ArchivosMbExt._soloImgs(hijos.directos),
      otros: [
        for (final f in hijos.directos)
          if (!ArchivosMbExt._imgs.contains(f.formato.toLowerCase())) f
      ],
      minis: host._minis.minis,
      // Previas en RAM (lo que el grid muestra sin tocar original).
      minisEnRam: host._previas.length + host._uno.length,
      selNombre: host._selArchivo,
      previas: host._previas,
      previasDe: host._previasDe,
      previaUno: host._uno,
      previaUnoDe: host._previaUnoDe,
      esVideo: (f) => PreviewMolde.esVideo(f.formato),
      dirs: hijos.subdirs,
      onEntrarDir: (d) => host._entrarDir([...host._rutaExp, d]),
      encabezado: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Visor (tocá para pantalla completa)',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          MbCampoBusquedaTags(controller: host._tagFiltroCtrl),
          const SizedBox(height: 6),
          MbBotonBajarMoldeLocal(host),
          migasRuta(
            molde: host._infoAbierta!.nombre,
            ruta: host._rutaExp,
            onRuta: host._entrarDir,
            onSalir: host._cerrarMolde,
          ),
        ],
      ),
      onTap: (f) {
        host.mbSetState(() {
          host._selArchivo = f.nombre;
          host._hastaCtrl.text = '${f.tamano}';
          host._rangoInfo = '';
        });
        // Videos: visor de sus 17 previas + reproducir/guardar.
        // El resto: flujo normal (visor o recuperar).
        if (PreviewMolde.esVideo(f.formato)) {
          host._verVideo(f);
        } else {
          host._recuperar(f);
        }
      },
    );
  }
}

/// Explorador del molde (sus carpetas nativas, se entra y sale).
class MbTabLista extends StatelessWidget {
  final _MediaBlockScreenState host;
  final List<FichaArchivo> archivos;
  const MbTabLista(this.host, this.archivos, {super.key});

  @override
  Widget build(BuildContext context) {
    if (host._infoAbierta == null) {
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          const MbEntradaMisServidores(),
          if (host._moldes.isEmpty)
            VacioConMas(
              texto: 'No hay moldes cargados',
              boton: 'Crear molde',
              onMas: () => host._tabs.animateTo(2),
            )
          else ...[
            MbCampoBusquedaMoldes(controller: host._filtroMoldesCtrl, onChanged: () => host.mbSetState(() {})),
            const SizedBox(height: 6),
            MbCarpetasMoldes(host),
          ],
        ],
      );
    }
    // Un solo scroll libre + filas perezosas (solo lo visible).
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(
                    child: Text('Lista de "${host._infoAbierta!.nombre}"',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  IconButton(
                    tooltip: 'Papelera y restauración',
                    onPressed: host._mostrarPapelera,
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
                  TextButton(
                    onPressed: host._quitarDuplicados,
                    child: const Text('Quitar duplicados',
                        style: TextStyle(fontSize: 11)),
                  ),
                ]),
                const SizedBox(height: 6),
                MbBotonBajarMoldeLocal(host),
                MbCampoBusquedaTags(controller: host._tagFiltroCtrl),
              ],
            ),
          ),
        ),
        ...sliversExplorador(
          molde: host._infoAbierta!.nombre,
          archivos: archivos,
          ruta: host._rutaExp,
          onRuta: host._entrarDir,
          sel: host._selArchivo,
          onSel: (f) {
            host.mbSetState(() {
              host._selArchivo = f.nombre;
              host._hastaCtrl.text = '${f.tamano}';
              host._rangoInfo = '';
            });
            // Tap = preview directo (visor si es imagen, video si es
            // video, si no abre).
            if (PreviewMolde.esVideo(f.formato)) {
              host._verVideo(f);
            } else {
              host._recuperar(f);
            }
          },
          onTags: host._editarTags,
          onRecuperar: host._descargarArchivo,
          onBorrar: host._borrarEntrada,
          onSalir: host._cerrarMolde,
        ),
        if (host._selArchivo != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: PedirRango(
                desde: host._desdeCtrl,
                hasta: host._hastaCtrl,
                info: host._rangoInfo,
                onRango: host._pedirRango,
                onEntero: host._pedirArchivo,
              ),
            ),
          ),
      ],
    );
  }
}

/// Crear: solo el formulario.
class MbTabCrear extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbTabCrear(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    return FormCrear(
      nombre: host._nombreCtrl,
      carpeta: host._carpetaCtrl,
      clave: host._claveCtrl,
      passMolde: host._passMoldeCtrl,
      tags: host._tagsCtrl,
      modoCifrado: host._modoCifradoCrear,
      onModoCifradoChanged: (value) =>
          host.mbSetState(() => host._modoCifradoCrear = value),
      carpetaIndice: host._carpetaIndiceCtrl,
      creando: host._creando,
      estado: host._crearEstado,
      progresoHechos: host._crearHechos,
      progresoTotal: host._crearTotal,
      archivoActual: host._crearArchivo,
      inicio: host._crearInicio,
      onElegir: host._elegirCarpeta,
      onCrear: host._crear,
    );
  }
}

/// Moldes: pestañas internas (lista, Telegram, HF/índice y bitácora)
/// para no scrollear media pantalla antes de llegar a la lista.
class MbTabMoldes extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbTabMoldes(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    // Buscador por nombre/carpeta (filtra la lista, no toca nada).
    final f = host._filtroMoldesCtrl.text.trim().toLowerCase();
    final vistos = f.isEmpty
        ? host._moldes
        : [
            for (final m in host._moldes)
              if (m.nombre.toLowerCase().contains(f) ||
                  (host._carpetaPorMolde[m.nombre] ?? '').toLowerCase().contains(f))
                m
          ];
    // La selección muerta (molde filtrado/borrado) se limpia sola.
    host._selSubir.removeWhere((n) => !host._moldes.any((m) => m.nombre == n));
    return DefaultTabController(
      length: 4,
      child: Column(
        children: [
          TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: const [
              Tab(text: 'Moldes'),
              Tab(text: 'Telegram'),
              Tab(text: 'HF / Índice'),
              Tab(text: 'Bitácora'),
            ],
          ),
          Expanded(
            child: TabBarView(
              physics: const NeverScrollableScrollPhysics(),
              children: [
                MbMoldesLista(host, vistos),
                MbMoldesTelegram(host),
                MbMoldesHfIndice(host),
                MbMoldesBitacora(host),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Pestaña Moldes: servidores + buscador + selección + lista (siempre
/// la primera pestaña).
class MbMoldesLista extends StatelessWidget {
  final _MediaBlockScreenState host;
  final List<MoldeInfo> vistos;
  const MbMoldesLista(this.host, this.vistos, {super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const MbEntradaMisServidores(),
        MbBusquedaGlobalTags(host),
        campoTexto(host._filtroMoldesCtrl, 'buscar molde o carpeta…',
            onChanged: (_) {
          if (host.mbMounted) host.mbSetState(() {});
        }),
        // Selección para subir (tap largo en un molde): por hash
        // salta lo que ya está arriba.
        if (host._selSubir.isNotEmpty) ...[
          const SizedBox(height: 6),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${host._selSubir.length} elegido(s)',
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold)),
              Wrap(
                spacing: 6,
                children: [
                  TextButton(
                    onPressed: () => host.mbSetState(() => host._selSubir.clear()),
                    child: const Text('Limpiar'),
                  ),
                  FilledButton.icon(
                    onPressed: host._hfOcupado ? null : host._subirSeleccionados,
                    icon: const Icon(Icons.cloud_upload_rounded, size: 18),
                    label: const Text('Subir a HF'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed:
                        host._telegramBotOcupado ? null : host._telegramBotSubirMolde,
                    icon: const Icon(Icons.send_rounded, size: 18),
                    label: const Text('Subir a Telegram'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: host._hfOcupado ? null : host._kaggleSubirMolde,
                    icon: const Icon(Icons.science_outlined, size: 18),
                    label: const Text('Subir a Kaggle'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: host._telegramBotOcupado
                        ? null
                        : host._telegramBotRestaurarSeleccion,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label:
                        const Text('Recuperar automáticamente (SQL + molde)'),
                  ),
                ],
              ),
            ],
          ),
        ],
        const SizedBox(height: 6),
        ListaMoldes(
          moldes: vistos,
          abierta: host._infoAbierta?.nombre,
          cargando: host._cargando,
          onRecargar: host._refrescarMoldes,
          onAbrir: host._abrirMolde,
          onBorrar: host._borrarMolde,
          hfInfo: host._hfInfo,
      serverInfo: host._serverInfoPorMolde,
      kaggleInfo: host._kaggleInfoPorMolde,
          telegramBotMoldes: host._telegramBotMoldes,
          carpetas: host._carpetaPorMolde,
          aliasPorMolde: host._aliasPorMolde,
          onMover: host._moverMoldeCarpeta,
          onRenombrarCarpeta: host._renombrarCarpeta,
          onNube: host._nubeDeMolde,
          seleccion: host._selSubir,
          onToggleSel: (n) => host.mbSetState(() {
            if (!host._selSubir.remove(n)) host._selSubir.add(n);
          }),
          onToggleCarpeta: (dentro) => host.mbSetState(() {
            if (dentro.every(host._selSubir.contains)) {
              host._selSubir.removeAll(dentro);
            } else {
              host._selSubir.addAll(dentro);
            }
          }),
        ),
      ],
    );
  }
}

/// Pestaña Telegram: respaldo manual del index.db global.
class MbMoldesTelegram extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbMoldesTelegram(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const Text('index.db global',
            style: TextStyle(fontWeight: FontWeight.bold)),
        Text(
          'Respaldo manual por Telegram Bot o TDLib (Mensajes guardados).',
          style: TextStyle(fontSize: 12, color: Paleta.suave(context)),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: host._telegramBotOcupado ? null : host._telegramBotSubirIndice,
              icon: const Icon(Icons.send_rounded, size: 18),
              label: const Text('Subir índice a Telegram Bot'),
            ),
            FilledButton.tonalIcon(
              onPressed:
                  host._telegramBotOcupado ? null : host._telegramBotRestaurarIndice,
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: const Text('Restaurar índice de Telegram Bot'),
            ),
            FilledButton.tonalIcon(
              onPressed: host._telegramUser.isReady ? host._telegramBajarIndice : null,
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: const Text('Restaurar desde Mensajes guardados (TDLib)'),
            ),
          ],
        ),
      ],
    );
  }
}

/// Pestaña HF / Índice: subida a Hugging Face, índice propio y SQL suelta.
class MbMoldesHfIndice extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbMoldesHfIndice(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        FilledButton.tonalIcon(
          onPressed: host._hfOcupado ? null : host._hfBajarIndice,
          icon: const Icon(Icons.cloud_download_rounded, size: 18),
          label: const Text('Bajar índice de Hugging Face'),
        ),
        const Divider(height: 20),
        const Text('Subida a Hugging Face',
            style: TextStyle(fontWeight: FontWeight.bold)),
        Wrap(spacing: 8, children: [
          FilledButton.tonalIcon(
            onPressed: host._hfOcupado ? null : host._hfSubir,
            icon: const Icon(Icons.cloud_upload_rounded, size: 18),
            label: const Text('Subir a Hugging Face'),
          ),
          FilledButton.tonalIcon(
            onPressed: host._hfOcupado ? null : host._hfBajarSql,
            icon: const Icon(Icons.cloud_download_rounded, size: 18),
            label: const Text('Bajar SQL'),
          ),
        ]),
        const Divider(height: 20),
        const Text('Índice (repo propio, independiente del molde)',
            style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        campoTexto(host._hfIndiceRepoCtrl,
            'repo del ÍNDICE dir/user (ej. miuser/mi-indice)'),
        const SizedBox(height: 6),
        campoTexto(host._hfIndiceTokenCtrl, 'token del ÍNDICE (write para subir)',
            oculto: true),
        const SizedBox(height: 6),
        Wrap(spacing: 8, children: [
          FilledButton.tonalIcon(
            onPressed: host._hfOcupado ? null : host._hfGuardarIndice,
            icon: const Icon(Icons.save_rounded, size: 18),
            label: const Text('Guardar HF índice'),
          ),
          FilledButton.tonalIcon(
            onPressed: host._hfOcupado ? null : host._hfSubirIndice,
            icon: const Icon(Icons.cloud_upload_rounded, size: 18),
            label: const Text('Subir índice'),
          ),
        ]),
        const Divider(height: 20),
        const Text('SQL suelta',
            style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        campoTexto(host._hfSqlCtrl, 'ruta .db suelta para escanear'),
        const SizedBox(height: 6),
        Wrap(spacing: 8, children: [
          FilledButton.tonalIcon(
            onPressed: host._hfEscanearSql,
            icon: const Icon(Icons.find_in_page_rounded, size: 18),
            label: const Text('Escanear SQL'),
          ),
        ]),
      ],
    );
  }
}

/// Pestaña Bitácora: avisos y errores (copiar / limpiar).
class MbMoldesBitacora extends StatelessWidget {
  final _MediaBlockScreenState host;
  const MbMoldesBitacora(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(children: [
          const Text('Bitácora', style: TextStyle(fontWeight: FontWeight.bold)),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.copy_rounded, size: 18),
            tooltip: 'Copiar toda (para pegar el error)',
            onPressed: () async {
              final todo = host._log.join('\n');
              if (todo.isEmpty) return;
              await Clipboard.setData(ClipboardData(text: todo));
              host._add('· bitácora copiada (${host._log.length} líneas)');
            },
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            tooltip: 'Limpiar bitácora',
            onPressed: () => host.mbSetState(host._log.clear),
          ),
        ]),
        for (final l in host._log)
          if (l.startsWith('⚠'))
            Container(
              width: double.infinity,
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.red.shade900,
                border: Border.all(color: Colors.redAccent, width: 2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.warning_amber_rounded,
                      color: Colors.yellowAccent, size: 32),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(
                      l,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            SelectableText(l, style: const TextStyle(fontSize: 11)),
      ],
    );
  }
}

