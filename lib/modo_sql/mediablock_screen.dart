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
part 'mediablock/hf_flujos_hf.dart';
part 'mediablock/hf_flujos_telegram.dart';
part 'mediablock/hf_flujos_kaggle.dart';
part 'mediablock/hf_flujos_servidor.dart';
part 'mediablock/hf_config.dart';
part 'mediablock/cuentas.dart';
part 'mediablock/widgets_mb.dart';
part 'mediablock/fuente_rango.dart';
part 'mediablock/busqueda_global.dart';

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

  /// Busqueda global de tags: recorre las SQL de a 3 moldes por vez
  /// y va mostrando hits a medida que aparecen (sin tags en el
  /// indice). Ver mediablock/busqueda_global.dart.
  final _busquedaGlobalCtrl = TextEditingController();
  final _busquedaGlobalResultados = <({String molde, FichaArchivo fila})>[];
  bool _busquedaGlobalCorriendo = false;
  int _busquedaGlobalProcesados = 0;
  int _busquedaGlobalTotal = 0;
  int _busquedaGlobalId = 0;
  Timer? _busquedaGlobalT;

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
    _busquedaGlobalT?.cancel();
    _busquedaGlobalCtrl.dispose();
    _cacheVersion.dispose();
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

  /// Puente para los widgets Mbxxx (mediablock/widgets_mb.dart):
  /// `setState`/`mounted` son @protected en State y no se pueden
  /// llamar sobre el host desde otra clase.
  void mbSetState(void Function() fn) => setState(fn);
  bool get mbMounted => mounted;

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
          child: tab == 4 ? MbTabAdmin(this) : _tabCuentas(),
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
  List<String> _destinosHfCuentas = [];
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
                MbTabCuadricula(this, archivos),
                MbTabLista(this, archivos),
                MbTabCrear(this),
                MbTabMoldes(this),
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
                      MbBarraBoton(indice: 0, icono: Icons.grid_view_rounded, texto: 'Previas', activo: _tabs.index == 0, onTap: () => _tabs.animateTo(0)),
                      MbBarraBoton(indice: 1, icono: Icons.folder_open_rounded, texto: 'Archivos', activo: _tabs.index == 1, onTap: () => _tabs.animateTo(1)),
                      MbBarraBoton(indice: 3, icono: Icons.inventory_2_outlined, texto: 'Moldes', activo: _tabs.index == 3, onTap: () => _tabs.animateTo(3)),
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

  /// Bump para que el diálogo de Ajustes (que no se reconstruye con
  /// el setState de la pantalla de atrás) repinte lo de caché.
  final _cacheVersion = ValueNotifier<int>(0);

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
      _cacheVersion.value++;
      _add(
        '✓ cachés SQL y SHAKE vaciadas (trozos + previas; se reconstruyen solas)',
      );
    } catch (e) {
      if (mounted) {
        setState(() => _cacheResumen = 'error al vaciar (ver bitácora)');
        _cacheVersion.value++;
      }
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











  Future<List<Map<String, Object?>>> _destinosServerDe(String nombre) {
    if (_srvCacheNombre != nombre) {
      _srvCacheNombre = nombre;
      _srvCacheFut = Indice.destinosServer(
          pass: _indiceCtrl.text, nombre: nombre);
    }
    return _srvCacheFut!;
  }











}
