import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pr_app/services/app_db.dart';

import '../app/app.dart';
import '../app/paleta.dart';
import '../services/settings.dart';
import 'admin/panel_admin.dart';
import '../app/rust_init.dart';
import 'preview/dialogo_video.dart';
import 'cache/previa_cache.dart';
import 'cache/sesion_cache.dart';
import 'cache/trozo_cache.dart';
import 'db/caja_sql.dart';
import 'indice/indice.dart';
import 'comun/archivos_fs.dart';
import 'comun/campos.dart';
import 'lista/borrar_entrada.dart';
import 'lista/descargar_archivo.dart';
import 'lista/explorador.dart';
import 'lista/pedir_rango.dart';
import 'lista/rango_logica.dart';
import 'moldes/form_crear.dart';
import 'moldes/indexar_dialog.dart';
import 'moldes/lista_moldes.dart';
import 'moldes/panel_master.dart';
import 'moldes/tags_dialog.dart';
import 'media_server/media_server.dart';
import 'media_server/shake_xor_molde.dart';
import 'minis/mini_cache.dart';
import 'minis/mini_grid.dart';
import 'preview/cargar_completo.dart';
import 'preview/visor_preview.dart';
import 'preview/vista_archivo.dart';
import 'preview_molde.dart';
import 'puente_hf.dart';
import '../services/hf.dart';
import '../services/telegram_bot_storage.dart';
import '../services/identidad_p2p.dart';
import '../services/kaggle_service.dart';
import '../services/mediablock_p2p.dart';
import '../services/upnp.dart';
import '../services/tg_parte_cache.dart';
import '../services/telegram_mld_manifest_store.dart';
import '../services/telegram_user_account.dart';
import 'tool/create_molde_sql.dart';
import '../screens/servidor_p2p_screen.dart';

part 'mediablock/estado_previas.dart';
part 'mediablock/escaner_sql.dart';
part 'mediablock/ajustes.dart';
part 'mediablock/moldes_crud.dart';
part 'mediablock/indice_moldes.dart';
part 'mediablock/archivos.dart';
part 'mediablock/hf_flujos.dart';
part 'mediablock/hf_config.dart';
part 'mediablock/cuentas.dart';

/// MediaBlock: crear molde desde una carpeta (recursiva, todo
/// cifrado en UN solo .mld), abrirlo, listar archivos y pedir rangos.
/// Pantalla dividida en partes equilibradas (`mediablock/`): cada
/// mixin agrupa una zona (previas, ajustes, escáner, CRUD de moldes,
/// índice, archivos, flujos HF y config HF).
class MediaBlockScreen extends StatefulWidget {
  final ValueNotifier<int>? navigationRequest;

  const MediaBlockScreen({super.key, this.navigationRequest});

  @override
  State<MediaBlockScreen> createState() => _MediaBlockScreenState();
}

class _MediaBlockScreenState extends State<MediaBlockScreen>
    with SingleTickerProviderStateMixin {
  /// Controller propio (el DefaultTabController.of con el contexto del
  /// State daba null y reventaba al crear: "Null check operator…").
  late final TabController _tabs;
  // SQL and mold credentials are independent.
  final _nombreCtrl = TextEditingController();
  final _carpetaCtrl = TextEditingController();
  // Carpeta DESTINO en el índice (el molde nace anidado ahí).
  final _carpetaIndiceCtrl = TextEditingController();
  final _claveCtrl = TextEditingController();
  final _passMoldeCtrl = TextEditingController();
  final _tagsCtrl = TextEditingController();
  String _modoCifradoCrear = ShakeXorMolde.marker;
  bool _creando = false;

  // Moldes + abierto (server tonto + filas de TU sql).
  List<MoldeInfo> _moldes = [];
  MoldeInfo? _infoAbierta;
  String? _srvCacheNombre;
  Future<List<Map<String, Object?>>>? _srvCacheFut;
  List<FichaArchivo> _filas = [];

  /// Filas ya filtradas EN SQL (LIKE). null = sin filtro o fallback RAM.
  List<FichaArchivo>? _filasTag;
  final _tagFiltroCtrl = TextEditingController();

  /// Minis en RAM (clase) + caché local cifrada de trozos (LRU 512KB).
  final _minis = MiniCache();

  /// Captura de video (surface oculta mientras se crea).
  final _captura = CapturaVideo();
  TrozoCache? _cache;

  /// Caché de previas en disco (no re-abrir originales).
  PreviaCache? _previaCache;

  /// Ajustes: topes de caché (viven en app.db, clave `ajustes_modo`).
  /// Previas 50MB..8GB, trozos por molde 1MB..memoria libre,
  /// global evicta por LRU entre moldes al pasarlo.
  /// El viejo `ajustes_modo.json` no importa: se borra sin migrar.
  int _limiteTrozosKb = 512;
  int _limitePreviasMb = 256;
  int _limiteGlobalMb = 1024;
  ModoCache _modoCache = ModoCache.sql;
  int _memLibreMb = 2048;
  late Future<void> _ajustesListos;

  /// Tope RAM total (previas+stash+minis) según memoria libre.
  int _topeRamBytes = 1024 * 1024 * 1024;

  /// Bytes completos memoizados para el visor (clase).
  final _completos = CargadorCompleto();

  // Rango.
  String? _selArchivo;
  final _desdeCtrl = TextEditingController(text: '0');
  final _hastaCtrl = TextEditingController();
  String _rangoInfo = '';

  final List<String> _log = [];
  bool _cargando = false;

  /// HF: SQL suelta para escanear.
  final _hfSqlCtrl = TextEditingController();

  /// HF del ÍNDICE: repo+token propios, independientes del molde.
  final _hfIndiceRepoCtrl = TextEditingController();
  final _hfIndiceTokenCtrl = TextEditingController();
  final _telegramApiIdCtrl = TextEditingController();
  final _telegramApiHashCtrl = TextEditingController();
  final _telegramPhoneCtrl = TextEditingController();
  final _telegramCodeCtrl = TextEditingController();
  final _telegramPasswordCtrl = TextEditingController();
  final _telegramBot = TelegramBotStorage(cachePartes: TgParteCache.instance);
  final _kaggle = KaggleService();
  final _telegramUser = TelegramUserAccount();
  StreamSubscription<TelegramUserAuth>? _telegramAuthSub;
  TelegramUserAuthStep _telegramUserStep = TelegramUserAuthStep.disconnected;
  String? _telegramUserError;
  final _puenteHf = PuenteHf();
  bool _hfOcupado = false;
  bool _telegramBotOcupado = false;
  bool _telegramIndexPendiente = true;

  /// HF: si va con tilde, subir molde(s) sube el índice junto
  /// (respaldo en el repo del molde). Sin tilde, no sube.

  /// ---- estado (vive acá; la lógica está en mediablock/) ----
  /// Zona: previas/unos en RAM (ver mediablock/estado_previas.dart).
  /// Previas guardadas por archivo (memo, se llena solo).
  /// Tope RAM 1GB (512MB en suave): lo viejo sale primero.
  /// SOBREVIVE al cambio de molde: al abrir otro se guarda el mapa
  /// en el stash y se restaura al volver (máx 3 moldes; volver no
  /// re-descifra nada).
  final _previas = <String, List<Uint8List>>{};
  int _previasBytes = 0;
  int _unoBytes = 0;

  /// Stash de previas por molde (mapa + bytes).
  final _previasStash = <String, Map<String, List<Uint8List>>>{};
  final _previasBytesStash = <String, int>{};

  /// Primer frame por archivo (solo grid de videos: 1 en vez de 17).
  /// Vive en RAM con el mismo stash por molde que `_previas`.
  final _uno = <String, Uint8List>{};
  final _unoFut = <String, Future<Uint8List?>>{};
  final _unoStash = <String, Map<String, Uint8List>>{};
  final _unoBytesStash = <String, int>{};

  /// Futuros memoizados: el MISMO future por archivo (si se crea uno
  /// nuevo en cada build, el FutureBuilder reconsulta SQL y
  /// redescifra en cada rebuild: eso frenaba el grid).
  final _previasFut = <String, Future<List<Uint8List>>>{};

  /// Zona: escáner SQL (ver mediablock/escaner_sql.dart).
  /// Rutas SQL extra para el escáner (una por línea, sin pass: todas
  /// se intentan con la misma pass de moldes). Viven en `ajustes_modo`.
  List<String> _sqlRutas = [];

  /// Pass por ruta SQL pedida a mano en el escáner (solo sesión, no se
  /// guarda: en Ajustes las rutas van sin pass, por orden explícita).
  final Map<String, String> _passPorRuta = {};

  /// Zona: ajustes de caché (ver mediablock/ajustes.dart).
  /// Zona: crear moldes (ver mediablock/moldes_crud.dart).
  /// Estado visible EN Crear (antes el resultado solo iba a la
  /// bitácora de Moldes y parecía que "no hacía nada").
  String _crearEstado = '';

  /// Progreso de creación: bytes hechos/total, archivo actual y reloj.
  int _crearHechos = 0;
  int _crearTotal = 0;
  String _crearArchivo = '';
  DateTime? _crearInicio;
  Timer? _crearReloj;

  /// Zona: explorador del molde (ver mediablock/archivos.dart).
  /// Ruta dentro del molde (explorador). Se limpia al abrir.
  List<String> _rutaExp = const [];

  @override
  void dispose() {
    _crearReloj?.cancel();
    _filtroT?.cancel();
    _tagFiltroCtrl.removeListener(_filtroCambio);
    _tabs.removeListener(_alCambiarTab);
    widget.navigationRequest?.removeListener(_atenderNavegacion);
    _tabs.dispose();
    CajaSql.log = null;
    Indice.log = null;
    CreateMoldeSql.cacheManifiesto = null;
    _captura.cerrar();
    _nombreCtrl.dispose();
    _carpetaCtrl.dispose();
    _carpetaIndiceCtrl.dispose();
    _claveCtrl.dispose();
    _passMoldeCtrl.dispose();
    _tagsCtrl.dispose();
    _filtroMoldesCtrl.dispose();
    _adminScrollCtrl.dispose();
    _tagFiltroCtrl.dispose();
    _desdeCtrl.dispose();
    _hastaCtrl.dispose();
    _indiceCtrl.dispose();
    _hfSqlCtrl.dispose();
    _hfIndiceRepoCtrl.dispose();
    _hfIndiceTokenCtrl.dispose();
    _telegramBot.close();
    _kaggle.cerrar();
    _telegramApiIdCtrl.dispose();
    _telegramApiHashCtrl.dispose();
    _telegramPhoneCtrl.dispose();
    _telegramCodeCtrl.dispose();
    _telegramPasswordCtrl.dispose();
    _telegramAuthSub?.cancel();
    _telegramUser.cerrar();
    _sesionCache.cerrar();
    super.dispose();
  }

  void _add(String s) {
    if (!mounted) return;
    setState(() => _log.add(s));
  }

  String get _clave => _claveCtrl.text;

  Future<void> _elegirCarpeta() async {
    final p = await elegirCarpeta();
    if (p != null && mounted) setState(() => _carpetaCtrl.text = p);
  }

  /// Sesión de caché (se desbloquea con la pass del índice).
  final _sesionCache = SesionCache();

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
    _tabs.addListener(_alCambiarTab);
    widget.navigationRequest?.addListener(_atenderNavegacion);
    // Filtro de tag en vivo con debounce: sin esto solo filtraba
    // cuando otro rebuild lo arrastraba (ej. al abrir una imagen).
    _tagFiltroCtrl.addListener(_filtroCambio);
    // Avisos de formato (lo viejo sale en rojo en la bitácora).
    CajaSql.log = _add;
    Indice.log = _add;
    CreateMoldeSql.cacheManifiesto = (molde) => _sesionCache.abierta
        ? TrozoCache(
            sesion: _sesionCache,
            molde: molde,
            limiteBytes: _limiteTrozosKb * 1024,
          )
        : null;
    _ajustesListos = _cargarAjustes();
    _telegramAuthSub = _telegramUser.authChanges.listen((auth) {
      if (!mounted) return;
      setState(() {
        _telegramUserStep = auth.step;
        _telegramUserError = auth.error;
      });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _preguntarIndice());
  }

  void _atenderNavegacion() {
    final tab = widget.navigationRequest?.value ?? -1;
    if (tab < 0) return;
    // Ajustes y Cuentas ya no van en la barra inferior: el drawer
    // los abre como panel a pantalla casi completa.
    if (tab == 4 || tab == 5) {
      if (tab == 5) {
        // Esperar la lectura ANTES de abrir: el diálogo no se reconstruye
        // cuando el refresco termina y mostraba la lista vacía anterior.
        unawaited(_refrescarCuentasNube().then((_) {
          if (!mounted) return;
          _abrirPanel(tab);
        }));
        return;
      }
      _abrirPanel(tab);
      return;
    }
    if (tab >= _tabs.length) return;
    _tabs.animateTo(tab);
  }

  void _abrirPanel(int tab) {
    showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        insetPadding: const EdgeInsets.all(12),
        child: SizedBox(
          width: double.maxFinite,
          height: MediaQuery.sizeOf(context).height * 0.85,
          child: tab == 4 ? _tabAdmin() : _tabCuentas(),
        ),
      ),
    );
  }

  /// Debounce de búsqueda de archivos/tags sobre las filas ya cargadas.
  Timer? _filtroT;
  void _filtroCambio() {
    _filtroT?.cancel();
    _filtroT = Timer(const Duration(milliseconds: 300), () async {
      final m = _infoAbierta?.nombre;
      final t = _tagFiltroCtrl.text.trim();
      if (m == null || t.isEmpty) {
        if (mounted) setState(() => _filasTag = null);
        return;
      }
      try {
        final q = t.toLowerCase();
        final filas = _filas
            .where((f) =>
                f.nombre.toLowerCase().contains(q) ||
                f.tags.any((tag) => tag.toLowerCase().contains(q)))
            .toList(growable: false);
        if (!mounted) return;
        // El filtro cambió mientras consultaba: se descarta.
        if (_tagFiltroCtrl.text.trim() != t) return;
        setState(() => _filasTag = filas);
      } catch (e) {
        _add('✗ búsqueda: $e');
      }
    });
  }

  /// Clave del ÍNDICE (propia, se pide al iniciar, NO se guarda).
  final _indiceCtrl = TextEditingController();

  /// Clave del índice: solo la escrita (nunca recordada).
  Future<String> _passIndice() async => _indiceCtrl.text;

  /// Pass de cada molde según el índice (liviano: qué sql + su pass).
  final Map<String, String> _passPorMolde = {};

  /// Pass del SQL de cada molde, guardada en el índice.
  final Map<String, String> _passSqlPorMolde = {};

  /// Entradas crudas del índice (para el panel admin).
  /// + en HF por molde (repo+versión: lo que ya está subido).
  final Map<String, ({String repo, int version})> _hfInfo = {};
  final Map<String, String> _serverInfoPorMolde = {};
  final Map<String, String> _kaggleInfoPorMolde = {};
  final Set<String> _telegramBotMoldes = {};
  final Map<String, Map<String, Object?>> _entradas = {};
  final Map<String, String> _carpetaPorMolde = {};
  final Map<String, String> _aliasPorMolde = {};

  /// Selección múltiple para subir a HF (tap largo en un molde).
  final Set<String> _selSubir = {};

  /// Filtro por nombre/carpeta en Moldes.
  final _filtroMoldesCtrl = TextEditingController();
  List<CuentaNube> _cuentasNube = [];
  List<Map<String, Object?>> _p2pServidoresCuentas = [];
  final _adminScrollCtrl = ScrollController();

  /// Server mira el MOLDE, user mira la SQL: la SQL (tool) da info +
  /// filas y con eso se abre el server (sin pass SQL en el server).

  @override
  Widget build(BuildContext context) {
    final archivos = _filtrados();
    // Atrás del celu navega: subcarpeta → raíz del molde → moldes.
    final dentro = _infoAbierta != null || _rutaExp.isNotEmpty;
    return PopScope(
      canPop: !dentro,
      onPopInvokedWithResult: (salio, _) {
        if (salio) return;
        if (_rutaExp.isNotEmpty) {
          setState(() => _rutaExp = _rutaExp.sublist(0, _rutaExp.length - 1));
        } else if (_infoAbierta != null) {
          _cerrarMolde();
        }
      },
      child: Stack(children: [
        Column(children: [
          Expanded(
            child: TabBarView(
              controller: _tabs,
              // Sin deslizar: las pestañas solo cambian tocando arriba.
              // El dedo horizontal ya no te saca del grid/lista.
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _tabCuadricula(archivos),
                _tabLista(archivos),
                _tabCrear(),
                _tabMoldes(),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Container(
                  decoration: BoxDecoration(
                    color: Paleta.oscuro(context)
                        ? const Color(0xFF152438).withValues(alpha: 0.76)
                        : Colors.white.withValues(alpha: 0.88),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: Paleta.borde(context)),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.06),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 5),
                  // Barra inferior sin "Crear": ese botón vive arriba
                  // a la derecha. El controlador sigue con 4 páginas.
                  child: Row(
                    children: [
                      _barraBoton(0, Icons.grid_view_rounded, 'Previas'),
                      _barraBoton(1, Icons.folder_open_rounded, 'Archivos'),
                      _barraBoton(3, Icons.inventory_2_outlined, 'Moldes'),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ]),
        // Surface oculta para capturas de video al crear (1px,
        // sin esto el mpv no renderiza y no hay frames).
        Positioned(
          left: 0,
          top: 0,
          width: 1,
          height: 1,
          child: _captura.vista(),
        ),
      ]),
    );
  }

  /// Modo suave: 2 hilos de descifrado (scroll libre, en orden).
  bool _suave = false;

  /// Caché visible en Admin (bytes por molde + hits/miss).
  final Map<String, int> _cacheBytes = {};
  String _cacheResumen = '';

  /// Total SIEMPRE visible (disco trozos+previas todos los moldes +
  /// RAM previas + RAM minis). Sin esto eras adivino.
  String _cacheTotalStr = '';

  /// Al entrar a Admin se mide de verdad (antes nadie llamaba esto).
  void _alCambiarTab() {
    if (_tabs.indexIsChanging) return;
    if (_tabs.index == 4) _medirCache();
    if (_tabs.index == 5) _refrescarCuentasNube();
  }

  Future<void> _medirCache() async {
    try {
      final totalDisco = await _cacheTotal();
      final totalRam = _previasBytes + _stashBytes() + _minis.bytesEnRam;
      final total = totalDisco + totalRam;
      if (!mounted) return;
      setState(() {
        _cacheTotalStr = 'Total caché: ${fmtBytes(total)} '
            '(disco ${fmtBytes(totalDisco)} + RAM ${fmtBytes(totalRam)})';
      });
      final c = _cache;
      final molde = _infoAbierta?.nombre;
      if (c == null || molde == null) return;
      final b = await c.bytesEnCache();
      if (!mounted) return;
      setState(() {
        _cacheBytes[molde] = b;
        _cacheResumen = c.resumen();
      });
      await _chequearGlobal();
    } catch (_) {}
  }

  Future<void> _vaciarCache() async {
    try {
      await TrozoCache.limpiarTodo(_sesionCache);
      await PreviaCache.limpiarTodo(_sesionCache);
      await _sesionCache.limpiarBackendInactivo();
      if (!mounted) return;
      setState(() {
        _cacheBytes.clear();
        _cacheResumen = 'vacía';
      });
      _add(
        '✓ cachés SQL y SHAKE vaciadas (trozos + previas; se reconstruyen solas)',
      );
    } catch (e) {
      _add('✗ vaciar cachés: $e');
    }
  }

  /// Cambia el tema y lo guarda (Ajustes).
  Future<void> _cambiarTema(int m) async {
    Settings.instance.themeMode = m;
    temaMode.value = m;
    await Settings.instance.save();
    if (mounted) setState(() {});
  }

  /// Título de sección de Ajustes (ícono + label + línea).
  Widget _seccionTitulo(String texto, IconData icono) {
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

  /// Ajustes: ventana con PESTAÑAS. Antes era un scroll larguísimo con
  /// todo apilado; ahora cada zona va en su pestaña para llegar más
  /// rápido sin scrollear de punta a punta.
  Widget _tabAdmin() {
    final lista = _entradas.values.toList()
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
                _ajustesApariencia(),
                _ajustesCache(),
                _ajustesIndice(),
                _ajustesAdmin(lista),
                _ajustesMaster(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Pestaña Apariencia: tema del sistema, claro u oscuro.
  Widget _ajustesApariencia() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        _seccionTitulo('Apariencia', Icons.palette_outlined),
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
              onSelected: (_) => _cambiarTema(valor),
            ),
        ]),
      ],
    );
  }

  /// Pestaña Caché: modo, límites por molde/global y uso actual.
  Widget _ajustesCache() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        _seccionTitulo('Modo de caché', Icons.bolt_rounded),
        DropdownButton<ModoCache>(
          value: _modoCache,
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
              unawaited(_seleccionarModoCache(modo));
            }
          },
        ),
        Text(
          'Guarda solo los rangos y metadatos solicitados; no '
          'descarga el .mld completo. Se aplica al desbloquear '
          'el índice.',
          style: TextStyle(fontSize: 12, color: Paleta.suave(context)),
        ),
        _seccionTitulo('Límites de caché', Icons.tune_rounded),
        Text('Trozos por molde: ${fmtBytes(_limiteTrozosKb * 1024)} '
            '(tope: memoria libre ${fmtBytes(_memLibreMb * 1024 * 1024)})'),
        Slider(
          min: 1024,
          max: (_memLibreMb * 1024).toDouble(),
          divisions: 40,
          value: _limiteTrozosKb
              .toDouble()
              .clamp(1024, (_memLibreMb * 1024).toDouble()),
          label: fmtBytes(_limiteTrozosKb * 1024),
          onChanged: (v) {
            final tope = _memLibreMb * 1024;
            setState(() => _limiteTrozosKb = v.toInt().clamp(1024, tope));
            final c = _cache;
            if (c != null) c.limiteBytes = _limiteTrozosKb * 1024;
            _guardarAjustes();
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
            setState(() => Settings.instance.tgPartesCacheMax = n);
            TgParteCache.instance.limitePartes = n;
            await TgParteCache.instance.evictar(hasta: n);
            await Settings.instance.save();
          },
        ),
        Text(
            'Previas por molde: ${fmtBytes(_limitePreviasMb * 1024 * 1024)} '
            '(libres: miles de previas mínimas)'),
        Slider(
          min: 50,
          max: 8192,
          divisions: 80,
          value: _limitePreviasMb.toDouble().clamp(50, 8192),
          label: fmtBytes(_limitePreviasMb * 1024 * 1024),
          onChanged: (v) {
            setState(() => _limitePreviasMb = v.toInt().clamp(50, 8192));
            final p = _previaCache;
            if (p != null) {
              p.limiteBytes = _limitePreviasMb * 1024 * 1024;
            }
            _guardarAjustes();
          },
        ),
        Text(
            'Límite global: ${fmtBytes(_limiteGlobalMb * 1024 * 1024)} '
            '(evicta lo más viejo entre moldes al pasarlo)'),
        Slider(
          min: 100,
          max: 16384,
          divisions: 80,
          value: _limiteGlobalMb.toDouble().clamp(100, 16384),
          label: fmtBytes(_limiteGlobalMb * 1024 * 1024),
          onChanged: (v) {
            setState(() => _limiteGlobalMb = v.toInt().clamp(100, 16384));
            _guardarAjustes();
            _chequearGlobal();
          },
        ),
        _seccionTitulo('Uso actual', Icons.storage_rounded),
        Row(children: [
          Expanded(
            child: Text(
              _cacheTotalStr.isEmpty
                  ? 'Total caché: sin medir'
                  : _cacheTotalStr,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          IconButton(
            tooltip: 'Medir ahora',
            onPressed: () => _medirCache(),
            icon: const Icon(Icons.refresh_rounded, size: 18),
          ),
        ]),
        Text(_cacheResumen.isEmpty ? 'Sin medición todavía' : _cacheResumen),
      ],
    );
  }

  /// Pestaña Índice: claves, indexar carpeta y rutas SQL extra.
  Widget _ajustesIndice() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        _seccionTitulo('Índice', Icons.folder_open_rounded),
        campoTexto(_indiceCtrl, 'clave del ÍNDICE (propia)', oculto: true),
        const SizedBox(height: 6),
        campoTexto(_claveCtrl, 'pass para indexar SQL', oculto: true),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          onPressed: _indexarCarpeta,
          icon: const Icon(Icons.folder_open_rounded, size: 18),
          label: const Text('Indexar carpeta…'),
        ),
        _seccionTitulo('SQL a escanear', Icons.search_rounded),
        const Text('Misma pass de moldes, sin pass por ruta',
            style: TextStyle(fontWeight: FontWeight.bold)),
        Row(children: [
          Expanded(
            child: Text(
                _sqlRutas.isEmpty
                    ? 'Sin rutas extra (se escanean temp + carpeta de moldes)'
                    : '${_sqlRutas.length} ruta(s): ${_sqlRutas.take(2).join(' · ')}${_sqlRutas.length > 2 ? ' …' : ''}',
                style: const TextStyle(fontSize: 12)),
          ),
          TextButton(onPressed: _editarSqlRutas, child: const Text('Editar')),
        ]),
      ],
    );
  }

  /// Pestaña Admin: rutas de cada molde + modo suave + caché.
  Widget _ajustesAdmin(List<Map<String, Object?>> lista) {
    return Scrollbar(
      controller: _adminScrollCtrl,
      thumbVisibility: true,
      interactive: true,
      child: ListView(
        controller: _adminScrollCtrl,
        children: [
          PanelAdmin(
            entradas: lista,
            onMover: _moverMolde,
            onEditarRutas: _editarRutas,
            cacheBytes: _cacheBytes,
            cacheResumen: _cacheResumen,
            cacheLimiteKb: _limiteTrozosKb,
            onVaciarCache: _vaciarCache,
            suave: _suave,
            onSuave: (v) => setState(() {
              _suave = v;
              _minis.maxEnVuelo = v ? 2 : 6;
              // El tope RAM lo pone la memoria libre (suave recorta).
              _aplicarTopeRam();
              _minis.limpiar();
            }),
            hilosEnUso: _minis.enVuelo,
            maxHilos: _minis.maxEnVuelo,
            scrollable: false,
          ),
        ],
      ),
    );
  }

  /// Pestaña Master: anillo de moldes (global_mold.key).
  Widget _ajustesMaster() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: const [PanelMaster()],
    );
  }

  /// Principal: visor en cuadrícula con scroll LIBRE (un solo
  /// scroll sliver, sin caja anidada que trabe el dedo).
  /// Carpetas de moldes (para grid y lista cuando no hay abierto).
  Widget _campoBusquedaMoldes() {
    return TextField(
      controller: _filtroMoldesCtrl,
      style: const TextStyle(fontSize: 12),
      decoration: const InputDecoration(
        hintText: 'Buscar molde o carpeta…',
        prefixIcon: Icon(Icons.search_rounded, size: 20),
        prefixIconConstraints: BoxConstraints(minWidth: 38, minHeight: 40),
        isDense: true,
        border: OutlineInputBorder(),
      ),
      onChanged: (_) {
        if (mounted) setState(() {});
      },
    );
  }

  Widget _carpetasMoldes() {
    final f = _filtroMoldesCtrl.text.trim().toLowerCase();
    final vistos = f.isEmpty
        ? _moldes
        : [
            for (final m in _moldes)
              if (m.nombre.toLowerCase().contains(f) ||
                  (_carpetaPorMolde[m.nombre] ?? '').toLowerCase().contains(f))
                m
          ];
    return ListaMoldes(
      moldes: vistos,
      abierta: _infoAbierta?.nombre,
      cargando: _cargando,
      onRecargar: _refrescarMoldes,
      onAbrir: _abrirMolde,
      onBorrar: _borrarMolde,
      hfInfo: _hfInfo,
      serverInfo: _serverInfoPorMolde,
      kaggleInfo: _kaggleInfoPorMolde,
      telegramBotMoldes: _telegramBotMoldes,
      // Grid/lista no borran: eso es de la pestaña Moldes.
      conBorrar: false,
      // Pero SÍ muestran el árbol del índice (mover solo en Moldes).
      carpetas: _carpetaPorMolde,
      aliasPorMolde: _aliasPorMolde,
    );
  }

  Widget _campoBusquedaTags() {
    return TextField(
      controller: _tagFiltroCtrl,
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

  Future<List<Map<String, Object?>>> _destinosServerDe(String nombre) {
    if (_srvCacheNombre != nombre) {
      _srvCacheNombre = nombre;
      _srvCacheFut = Indice.destinosServer(
          pass: _indiceCtrl.text, nombre: nombre);
    }
    return _srvCacheFut!;
  }

  /// Botones para bajar el molde completo y su SQL a disco cuando el
  /// `.mld` local no existe: Telegram o el server que lo tiene registrado.
  Widget _botonBajarMoldeLocal() {
    final info = _infoAbierta;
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
                  await _telegramBajarTodoLocal(nombre: info.nombre);
                  if (mounted) setState(() {});
                } catch (e) {
                  _add('✗ bajar molde local: $e');
                }
              },
              icon: const Icon(Icons.cloud_download_rounded, size: 16),
              label: const Text('Descargar molde a local',
                  style: TextStyle(fontSize: 11)),
            ),
          ),
          FutureBuilder<List<Map<String, Object?>>>(
            future: _destinosServerDe(info.nombre),
            builder: (context, snapSrv) {
              final ds = snapSrv.data;
              if (ds == null || ds.isEmpty) return const SizedBox.shrink();
              final repoSrv = '${ds.first['server'] ?? ''}';
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: FilledButton.tonalIcon(
                  onPressed: () => _bajarDeServidorLocal(info.nombre),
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

  Widget _barraBoton(int indice, IconData icono, String texto) {
    final activo = _tabs.index == indice;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _tabs.animateTo(indice),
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

  /// Entrada azul tipo molde que abre la ventana de servidores P2P.
  Widget _entradaMisServidores() {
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

  Widget _tabCuadricula(List<FichaArchivo> archivos) {
    if (_infoAbierta == null) {
      // Grid y lista también muestran los moldes como carpetas.
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _entradaMisServidores(),
          if (_moldes.isEmpty)
            VacioConMas(
              texto: 'No hay moldes cargados',
              boton: 'Crear molde',
              onMas: () => _tabs.animateTo(2),
            )
          else ...[
            _campoBusquedaMoldes(),
            const SizedBox(height: 6),
            _carpetasMoldes(),
          ],
        ],
      );
    }
    // Explorador también en grid: carpetas + imágenes de la ruta.
    final hijos = hijosDe(archivos, _rutaExp);
    return MiniGrid(
      imagenes: ArchivosMbExt._soloImgs(hijos.directos),
      otros: [
        for (final f in hijos.directos)
          if (!ArchivosMbExt._imgs.contains(f.formato.toLowerCase())) f
      ],
      minis: _minis.minis,
      // Previas en RAM (lo que el grid muestra sin tocar original).
      minisEnRam: _previas.length + _uno.length,
      selNombre: _selArchivo,
      previas: _previas,
      previasDe: _previasDe,
      previaUno: _uno,
      previaUnoDe: _previaUnoDe,
      esVideo: (f) => PreviewMolde.esVideo(f.formato),
      dirs: hijos.subdirs,
      onEntrarDir: (d) => _entrarDir([..._rutaExp, d]),
      encabezado: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Visor (tocá para pantalla completa)',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          _campoBusquedaTags(),
          const SizedBox(height: 6),
          _botonBajarMoldeLocal(),
          migasRuta(
            molde: _infoAbierta!.nombre,
            ruta: _rutaExp,
            onRuta: _entrarDir,
            onSalir: _cerrarMolde,
          ),
        ],
      ),
      onTap: (f) {
        setState(() {
          _selArchivo = f.nombre;
          _hastaCtrl.text = '${f.tamano}';
          _rangoInfo = '';
        });
        // Videos: visor de sus 17 previas + reproducir/guardar.
        // El resto: flujo normal (visor o recuperar).
        if (PreviewMolde.esVideo(f.formato)) {
          _verVideo(f);
        } else {
          _recuperar(f);
        }
      },
    );
  }

  /// Explorador del molde (sus carpetas nativas, se entra y sale).
  Widget _tabLista(List<FichaArchivo> archivos) {
    if (_infoAbierta == null) {
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _entradaMisServidores(),
          if (_moldes.isEmpty)
            VacioConMas(
              texto: 'No hay moldes cargados',
              boton: 'Crear molde',
              onMas: () => _tabs.animateTo(2),
            )
          else ...[
            _campoBusquedaMoldes(),
            const SizedBox(height: 6),
            _carpetasMoldes(),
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
                    child: Text('Lista de "${_infoAbierta!.nombre}"',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  IconButton(
                    tooltip: 'Papelera y restauración',
                    onPressed: _mostrarPapelera,
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
                  TextButton(
                    onPressed: _quitarDuplicados,
                    child: const Text('Quitar duplicados',
                        style: TextStyle(fontSize: 11)),
                  ),
                ]),
                const SizedBox(height: 6),
                _botonBajarMoldeLocal(),
                _campoBusquedaTags(),
              ],
            ),
          ),
        ),
        ...sliversExplorador(
          molde: _infoAbierta!.nombre,
          archivos: archivos,
          ruta: _rutaExp,
          onRuta: _entrarDir,
          sel: _selArchivo,
          onSel: (f) {
            setState(() {
              _selArchivo = f.nombre;
              _hastaCtrl.text = '${f.tamano}';
              _rangoInfo = '';
            });
            // Tap = preview directo (visor si es imagen, video si es
            // video, si no abre).
            if (PreviewMolde.esVideo(f.formato)) {
              _verVideo(f);
            } else {
              _recuperar(f);
            }
          },
          onTags: _editarTags,
          onRecuperar: _descargarArchivo,
          onBorrar: _borrarEntrada,
          onSalir: _cerrarMolde,
        ),
        if (_selArchivo != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: PedirRango(
                desde: _desdeCtrl,
                hasta: _hastaCtrl,
                info: _rangoInfo,
                onRango: _pedirRango,
                onEntero: _pedirArchivo,
              ),
            ),
          ),
      ],
    );
  }

  /// Crear: solo el formulario.
  Widget _tabCrear() {
    return FormCrear(
      nombre: _nombreCtrl,
      carpeta: _carpetaCtrl,
      clave: _claveCtrl,
      passMolde: _passMoldeCtrl,
      tags: _tagsCtrl,
      modoCifrado: _modoCifradoCrear,
      onModoCifradoChanged: (value) =>
          setState(() => _modoCifradoCrear = value),
      carpetaIndice: _carpetaIndiceCtrl,
      creando: _creando,
      estado: _crearEstado,
      progresoHechos: _crearHechos,
      progresoTotal: _crearTotal,
      archivoActual: _crearArchivo,
      inicio: _crearInicio,
      onElegir: _elegirCarpeta,
      onCrear: _crear,
    );
  }

  /// Moldes: pestañas internas (lista, Telegram, HF/índice y bitácora)
  /// para no scrollear media pantalla antes de llegar a la lista.
  Widget _tabMoldes() {
    // Buscador por nombre/carpeta (filtra la lista, no toca nada).
    final f = _filtroMoldesCtrl.text.trim().toLowerCase();
    final vistos = f.isEmpty
        ? _moldes
        : [
            for (final m in _moldes)
              if (m.nombre.toLowerCase().contains(f) ||
                  (_carpetaPorMolde[m.nombre] ?? '').toLowerCase().contains(f))
                m
          ];
    // La selección muerta (molde filtrado/borrado) se limpia sola.
    _selSubir.removeWhere((n) => !_moldes.any((m) => m.nombre == n));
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
                _moldesLista(vistos),
                _moldesTelegram(),
                _moldesHfIndice(),
                _moldesBitacora(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Pestaña Moldes: servidores + buscador + selección + lista (siempre
  /// la primera pestaña).
  Widget _moldesLista(List<MoldeInfo> vistos) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _entradaMisServidores(),
        campoTexto(_filtroMoldesCtrl, 'buscar molde o carpeta…',
            onChanged: (_) {
          if (mounted) setState(() {});
        }),
        // Selección para subir (tap largo en un molde): por hash
        // salta lo que ya está arriba.
        if (_selSubir.isNotEmpty) ...[
          const SizedBox(height: 6),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${_selSubir.length} elegido(s)',
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold)),
              Wrap(
                spacing: 6,
                children: [
                  TextButton(
                    onPressed: () => setState(() => _selSubir.clear()),
                    child: const Text('Limpiar'),
                  ),
                  FilledButton.icon(
                    onPressed: _hfOcupado ? null : _subirSeleccionados,
                    icon: const Icon(Icons.cloud_upload_rounded, size: 18),
                    label: const Text('Subir a HF'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed:
                        _telegramBotOcupado ? null : _telegramBotSubirMolde,
                    icon: const Icon(Icons.send_rounded, size: 18),
                    label: const Text('Subir a Telegram'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _hfOcupado ? null : _kaggleSubirMolde,
                    icon: const Icon(Icons.science_outlined, size: 18),
                    label: const Text('Subir a Kaggle'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _telegramBotOcupado
                        ? null
                        : _telegramBotRestaurarSeleccion,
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
          abierta: _infoAbierta?.nombre,
          cargando: _cargando,
          onRecargar: _refrescarMoldes,
          onAbrir: _abrirMolde,
          onBorrar: _borrarMolde,
          hfInfo: _hfInfo,
      serverInfo: _serverInfoPorMolde,
      kaggleInfo: _kaggleInfoPorMolde,
          telegramBotMoldes: _telegramBotMoldes,
          carpetas: _carpetaPorMolde,
          aliasPorMolde: _aliasPorMolde,
          onMover: _moverMoldeCarpeta,
          onRenombrarCarpeta: _renombrarCarpeta,
          onNube: _nubeDeMolde,
          seleccion: _selSubir,
          onToggleSel: (n) => setState(() {
            if (!_selSubir.remove(n)) _selSubir.add(n);
          }),
          onToggleCarpeta: (dentro) => setState(() {
            if (dentro.every(_selSubir.contains)) {
              _selSubir.removeAll(dentro);
            } else {
              _selSubir.addAll(dentro);
            }
          }),
        ),
      ],
    );
  }

  /// Pestaña Telegram: respaldo manual del index.db global.
  Widget _moldesTelegram() {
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
              onPressed: _telegramBotOcupado ? null : _telegramBotSubirIndice,
              icon: const Icon(Icons.send_rounded, size: 18),
              label: const Text('Subir índice a Telegram Bot'),
            ),
            FilledButton.tonalIcon(
              onPressed:
                  _telegramBotOcupado ? null : _telegramBotRestaurarIndice,
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: const Text('Restaurar índice de Telegram Bot'),
            ),
            FilledButton.tonalIcon(
              onPressed: _telegramUser.isReady ? _telegramBajarIndice : null,
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: const Text('Restaurar desde Mensajes guardados (TDLib)'),
            ),
          ],
        ),
      ],
    );
  }

  /// Pestaña HF / Índice: subida a Hugging Face, índice propio y SQL suelta.
  Widget _moldesHfIndice() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        FilledButton.tonalIcon(
          onPressed: _hfOcupado ? null : _hfBajarIndice,
          icon: const Icon(Icons.cloud_download_rounded, size: 18),
          label: const Text('Bajar índice de Hugging Face'),
        ),
        const Divider(height: 20),
        const Text('Subida a Hugging Face',
            style: TextStyle(fontWeight: FontWeight.bold)),
        Wrap(spacing: 8, children: [
          FilledButton.tonalIcon(
            onPressed: _hfOcupado ? null : _hfSubir,
            icon: const Icon(Icons.cloud_upload_rounded, size: 18),
            label: const Text('Subir a Hugging Face'),
          ),
          FilledButton.tonalIcon(
            onPressed: _hfOcupado ? null : _hfBajarSql,
            icon: const Icon(Icons.cloud_download_rounded, size: 18),
            label: const Text('Bajar SQL'),
          ),
        ]),
        const Divider(height: 20),
        const Text('Índice (repo propio, independiente del molde)',
            style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        campoTexto(_hfIndiceRepoCtrl,
            'repo del ÍNDICE dir/user (ej. miuser/mi-indice)'),
        const SizedBox(height: 6),
        campoTexto(_hfIndiceTokenCtrl, 'token del ÍNDICE (write para subir)',
            oculto: true),
        const SizedBox(height: 6),
        Wrap(spacing: 8, children: [
          FilledButton.tonalIcon(
            onPressed: _hfOcupado ? null : _hfGuardarIndice,
            icon: const Icon(Icons.save_rounded, size: 18),
            label: const Text('Guardar HF índice'),
          ),
          FilledButton.tonalIcon(
            onPressed: _hfOcupado ? null : _hfSubirIndice,
            icon: const Icon(Icons.cloud_upload_rounded, size: 18),
            label: const Text('Subir índice'),
          ),
        ]),
        const Divider(height: 20),
        const Text('SQL suelta',
            style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        campoTexto(_hfSqlCtrl, 'ruta .db suelta para escanear'),
        const SizedBox(height: 6),
        Wrap(spacing: 8, children: [
          FilledButton.tonalIcon(
            onPressed: _hfEscanearSql,
            icon: const Icon(Icons.find_in_page_rounded, size: 18),
            label: const Text('Escanear SQL'),
          ),
        ]),
      ],
    );
  }

  /// Pestaña Bitácora: avisos y errores (copiar / limpiar).
  Widget _moldesBitacora() {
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
              final todo = _log.join('\n');
              if (todo.isEmpty) return;
              await Clipboard.setData(ClipboardData(text: todo));
              _add('· bitácora copiada (${_log.length} líneas)');
            },
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            tooltip: 'Limpiar bitácora',
            onPressed: () => setState(_log.clear),
          ),
        ]),
        for (final l in _log)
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
