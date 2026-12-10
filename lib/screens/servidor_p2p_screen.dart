import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../app/paleta.dart';
import '../modo_sql/indice/indice.dart';
import '../services/identidad_p2p.dart';
import '../services/mediablock_p2p.dart';
import '../services/nube_tokens.dart';
import '../services/settings.dart';
import '../services/upnp.dart';

/// Enchufe: conecta por WebRTC con el servidor ciego de bloques.
class ServidorP2PScreen extends StatefulWidget {
  const ServidorP2PScreen({super.key});

  @override
  State<ServidorP2PScreen> createState() => _ServidorP2PScreenState();
}

class _ServidorP2PScreenState extends State<ServidorP2PScreen> {
  final _p2p = MediaBlockP2P.instancia;
  final _urlCtrl = TextEditingController();
  final _puertoCtrl = TextEditingController(text: '9999');
  final _pinCtrl = TextEditingController();
  final _accesoCtrl = TextEditingController();
  final _nombreCtrl = TextEditingController();
  Timer? _guardarTimer;
  List<Map<String, dynamic>> _servidores = [];
  bool _anunciando = false;
  bool _certificando = false;
  /// false = lista de servidores conectados; true = menú con todo lo demás.
  bool _menu = false;
  /// Moldes del server elegido (sin ajustes).
  bool _detalle = false;
  int? _servidorSel;
  String _pkarrPub = '';
  String _npub = '';
  String _serverName = '';
  StreamSubscription<dynamic>? _sub;
  StreamSubscription<Map<String, String>>? _subEstados;
  Map<String, String> _estados = {'ws': 'desconectado'};

  String? _aviso;
  /// Estado visible del guardado de "master srv" (junto al campo).
  String _estadoMasterSvr = '';
  /// Master con la que está corriendo la identidad (para detectar cambios).
  String _masterAplicada = '';
  String _masterPersistidaSrv = '';
  bool _conectado = false;
  bool _autenticado = false;
  bool _esperandoAuth = false;
  bool _ocupado = false;
  List<Map<String, dynamic>> _archivos = [];
  DateTime? _ultimaLista;

  @override
  void initState() {
    super.initState();
    _servidores = [...Settings.instance.p2pServers];
    // La conexión vive en el singleton del proceso: al volver a esta
    // pantalla se restaura, no se muestra "desconectado" ni se cierra.
    _conectado = _p2p.hayConexion || _p2p.hayEscucha;
    _autenticado = _p2p.autenticado;
    _estados = _p2p.estadosActuales;
    // La identidad también vive en el proceso: si ya corre, se muestra.
    _anunciando = IdentidadP2P.instancia.activo;
    _pkarrPub = IdentidadP2P.instancia.pkarrPub;
    _npub = IdentidadP2P.instancia.npub;
    // Las pub son públicas: se muestran aunque todavía no haya master.
    unawaited(IdentidadP2P.instancia.cargarPublicas().then((_) {
      if (!mounted) return;
      setState(() {
        if (_pkarrPub.isEmpty) {
          _pkarrPub = IdentidadP2P.instancia.pkarrPub;
        }
        if (_npub.isEmpty) _npub = IdentidadP2P.instancia.npub;
      });
    }));
    // Con un server guardado: arranca la identidad (Nostr) y, si no hay
    // conexión viva, se queda escuchando. Sin volver a pedir la master.
    // Siempre (aunque al abrir todavía no haya lista cargada): espera
    // Settings y recién ahí decide.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // Primero escuchar (sin esperar carga ni índice): que el server
      // pueda entrar siempre, aunque la lista todavía no cargó.
      if (!_conectado && !_p2p.hayEscucha && !_p2p.hayConexion) {
        unawaited(_escuchar());
      }
      await Settings.instance.load();
      if (!mounted) return;
      if (_servidores.isEmpty && Settings.instance.p2pServers.isNotEmpty) {
        setState(() => _servidores = [...Settings.instance.p2pServers]);
      }
      // Sin pedir la pass acá: si el índice ya se desbloqueó (Moldes),
      // se refresca desde su sesión y arrancan identidad/WS.
      // Solo se relee si no hay lista en memoria: abrir `indice.db` cifrado
      // deriva la clave de sqlite3mc en el hilo de UI y en cada entrada
      // producía el tirón/congelamiento.
      // Si el índice se desbloquea con esta pantalla ya abierta (venís
      // de Moldes), la lista se completa sola sin reabrir la pantalla.
      for (var i = 0; i < 30 && _servidores.isEmpty && mounted; i++) {
        if (Settings.instance.p2pServers.isNotEmpty) {
          setState(() => _servidores = [...Settings.instance.p2pServers]);
          break;
        }
        if (Indice.desbloqueado &&
            !IdentidadP2P.instancia.activo &&
            !_p2p.hayEscucha &&
            !_p2p.hayConexion) {
          await _cargarDelIndice(silencioso: true);
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (!mounted) return;
      if (_servidores.isNotEmpty) {
        // Primer guardado CON master (el primero puede no tenerla).
        Map<String, dynamic>? conPin;
        for (final x in _servidores) {
          if ('${x['pin'] ?? ''}'.isNotEmpty) {
            conPin = x;
            break;
          }
        }
        final elegido = conPin ?? _servidores.first;
        if (_pinCtrl.text.isEmpty) _pinCtrl.text = '${elegido['pin'] ?? ''}';
        if (_accesoCtrl.text.isEmpty) _accesoCtrl.text = '${elegido['pin'] ?? ''}';
        unawaited(_asegurarIdentidad());
      }
      // LAN/WAN copiables aunque ya estuviera escuchando (chips como antes).
      try {
        final lan = await Upnp.ipLocal();
        if (!mounted) return;
        final puerto = int.tryParse(_puertoCtrl.text.trim()) ?? 9999;
        final lanUrl = 'ws://$lan:$puerto/ws';
        final wan = Settings.instance.p2pUltimaWan;
        setState(() {
          _estados = {
            ..._estados,
            'lan': lanUrl,
            if (wan.isNotEmpty && wan != lanUrl) 'wan': wan,
          };
        });
      } catch (_) {}
    });
    _sub = _p2p.mensajes.listen(_alMensaje);
    _subEstados = _p2p.estados.listen((e) {
      if (mounted) {
        setState(() {
          // Merge: no perder lan/wan (la conexión solo manda ws/server).
          _estados = {..._estados, ...e};
          // El nombre llega con hello/auth del server.
          if (_p2p.nombreServidor.isNotEmpty) {
            _serverName = _p2p.nombreServidor;
          }
          _conectado = _p2p.hayConexion || _p2p.hayEscucha;
          _autenticado = _p2p.autenticado;
        });
      }
      // Al conectarse el peer, se certifica la identidad del server.
      if (e['ws'] == 'conectado' &&
          !_p2p.serverCertificado &&
          !_certificando) {
        _certificando = true;
        unawaited(_certificar(_claveServidor())
            .whenComplete(() => _certificando = false));
      }
    });
  }

  @override
  void dispose() {
    _guardarTimer?.cancel();
    _sub?.cancel();
    _subEstados?.cancel();
    _urlCtrl.dispose();
    _puertoCtrl.dispose();
    _pinCtrl.dispose();
    _accesoCtrl.dispose();
    _nombreCtrl.dispose();
    super.dispose();
  }

  void _alMensaje(dynamic msg) {
    if (msg is! String) return;
    try {
      final m = jsonDecode(msg) as Map<String, dynamic>;
      if (m['op'] == 'id') {
        final ok = IdentidadP2P.instancia.consumirId('${m['id'] ?? ''}');
        setState(() => _aviso = ok
            ? 'id del DM verificado: conexión acordada'
            : 'id desconocido: se ignora');
        // El id solo lo tiene el server que acordó el DM con la master:
        // no hace falta volver a pedirla ni que el usuario toque Entrar.
        if (ok && !_autenticado) {
          var master = _pinCtrl.text.trim();
          var acceso = _accesoCtrl.text.trim();
          if (master.isEmpty) {
            final pub = _p2p.serverPub;
            for (final s in _servidores) {
              if ('${s['pub'] ?? ''}' == pub) {
                master = '${s['pin'] ?? ''}';
                if (acceso.isEmpty) acceso = '${s['acceso'] ?? ''}';
                break;
              }
            }
          }
          if (master.isNotEmpty) {
            _pinCtrl.text = master;
            if (acceso.isNotEmpty) _accesoCtrl.text = acceso;
            _autenticar();
          }
        }
        return;
      }
      // Ojo: la respuesta de `list` también trae ok:true. Sin este corte,
      // cada lista disparaba otra lista (loop que congela la pantalla).
      if (m['op'] == 'changed') {
        // Otra app cambió algo en el server: refrescar sí o sí
        // (manual = salta el tope de 30 s; la lista no trae ok, no hay loop).
        _listar(manual: true);
        return;
      }
      if (m['ok'] == true && m['files'] == null) {
        final eraEsperando = _esperandoAuth;
        _p2p.autenticado = true;
        if (m['server'] != null) {
          _serverName = '${m['server']}';
          _p2p.nombreServidor = _serverName;
        }
        // Recordar master/acceso de esta conexión: la próxima reconecta
        // sola, sin volver a pedirlas. (Sin pisar lo guardado con vacío.)
        final pub = _p2p.serverPub;
        if (pub.isNotEmpty) {
          var cambio = false;
          final servidores = <Map<String, dynamic>>[];
          for (final s in Settings.instance.p2pServers) {
            if ('${s['pub'] ?? ''}' == pub) {
              final pinNuevo = _pinCtrl.text.trim().isNotEmpty
                  ? _pinCtrl.text.trim()
                  : '${s['pin'] ?? ''}';
              if (pinNuevo != '${s['pin'] ?? ''}') cambio = true;
              servidores.add({...s, 'pin': pinNuevo});
            } else {
              servidores.add(s);
            }
          }
          _servidores = servidores;
          if (cambio) {
            Settings.instance.p2pServers = servidores;
            unawaited(Settings.instance.save());
          }
        }
        setState(() {
          _esperandoAuth = false;
          _autenticado = true;
          _aviso = null;
        });
        if (eraEsperando) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('PIN correcto: autenticado')));
        }
        // Ya autenticado: trae la lista sin que el usuario toque nada.
        _listar();
        unawaited(_asegurarIdentidad());
      }
      if (m['op'] == 'migrar_log') {
        _p2p.registrar('nube: ${m['linea']}');
        setState(() => _aviso = 'nube: ${m['linea']}');
      }
      if (m['op'] == 'migrar_ok') {
        _p2p.registrar('nube: migración terminada');
        setState(() => _aviso = 'nube: migración terminada');
      }
      if (m['op'] == 'migrar_error') {
        _p2p.registrar('nube ERROR: ${m['error']}');
        setState(() => _aviso = 'nube ERROR: ${m['error']}');
      }
      if (m['files'] is List) {
        setState(() => _archivos = [
              for (final f in m['files'] as List)
                Map<String, dynamic>.from(f as Map),
            ]);
      }
      if (m['error'] != null) {
        setState(() {
          _esperandoAuth = false;
          _aviso = '${m['error']}';
        });
      }
    } catch (_) {}
  }

  Future<void> _conectar() async {
    final texto = _urlCtrl.text.trim();
    // Un servidor guardado puede tener `escuchar:<puerto>` como dirección:
    // no es una URL de WebSocket, hay que escuchar en ese puerto.
    if (texto.startsWith('escuchar:')) {
      final puerto = int.tryParse(texto.split(':').last);
      if (puerto != null) {
        _puertoCtrl.text = '$puerto';
        await _escuchar();
        return;
      }
    }
    setState(() {
      _ocupado = true;
      _aviso = null;
    });
    try {
      await _p2p.conectar(texto).timeout(const Duration(seconds: 15));
      if (mounted) setState(() => _conectado = true);
    } catch (e) {
      if (mounted) setState(() => _aviso = 'ERROR: $e');
      // La IP pudo cambiar: en vez de insistir con la URL vieja,
      // quedamos escuchando para que el server reconecte (Nostr le
      // pasa la dirección nueva).
      try {
        final puerto = int.tryParse(_puertoCtrl.text.trim()) ?? 9999;
        await _p2p.escuchar(puerto);
        if (mounted) {
          setState(() {
            _conectado = true;
            _aviso = 'La URL no responde: escuchando en $puerto '
                'para que el server reconecte';
          });
        }
      } catch (_) {}
    }
    if (mounted) setState(() => _ocupado = false);
  }

  /// Modo inverso: la app escucha y la VM (con salida TCP) se conecta.
  Future<void> _escuchar() async {
    setState(() {
      _ocupado = true;
      _aviso = null;
    });
    try {
      final puerto = int.tryParse(_puertoCtrl.text.trim());
      if (puerto == null || puerto <= 0 || puerto > 65535) {
        throw 'puerto inválido';
      }
      await _p2p.escuchar(puerto);
      final local = await Upnp.ipLocal();
      if (!mounted) return;
      setState(() {
        _conectado = true;
        _estados = {..._estados, 'lan': 'ws://$local:$puerto/ws'};
      });
      // Si el router soporta UPnP, abre el puerto solo. En segundo plano:
      // esperarlo acá dejaba la pantalla ocupada/congelada (red lenta,
      // CPU baja) sin responder ni atrás.
      unawaited(() async {
        try {
          final ext = await Upnp.abrirPuerto(puerto)
              .timeout(const Duration(seconds: 10));
          if (!mounted) return;
          if (ext == null) {
            setState(() => _aviso =
                'UPnP no disponible: usá la IP local o abrí el puerto $puerto a mano');
          } else {
            final wan = 'ws://${ext.ip}:${ext.puerto}/ws';
            setState(() => _estados = {..._estados, 'wan': wan});
            // Queda guardada para que la identidad pueda responderla.
            Settings.instance.p2pUltimaWan = wan;
            await Settings.instance.save();
          }
        } catch (e) {
          if (mounted) {
            setState(() => _aviso = 'UPnP falló ($e): abrí el puerto a mano');
          }
        }
      }());
    } catch (e) {
      if (mounted) setState(() => _aviso = 'ERROR: $e');
    }
    if (mounted) setState(() => _ocupado = false);
  }

  /// Manda archivos locales al servidor (put por nombre remoto).
  Future<void> _enviarArchivos() async {
    final res = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (res == null || res.files.isEmpty) return;
    final base = _nombreCtrl.text.trim();
    for (final f in res.files) {
      final ruta = f.path;
      if (ruta == null) continue;
      final nombre = base.isEmpty ? f.name : base;
      setState(() => _aviso = 'Enviando ${f.name} como $nombre…');
      try {
        await _p2p.subirArchivo(nombre, File(ruta));
        if (mounted) setState(() => _aviso = 'Enviado: $nombre');
      } catch (e) {
        if (mounted) setState(() => _aviso = 'ERROR enviando: $e');
      }
    }
    _listar(manual: true);
  }

  /// Trae un archivo remoto a Documentos ([nombreFijo] = desde la lista).
  Future<void> _traerArchivo([String? nombreFijo]) async {
    final nombre = (nombreFijo ?? _nombreCtrl.text).trim();
    if (nombre.isEmpty) {
      setState(() => _aviso = 'escribí el nombre remoto a traer');
      return;
    }
    try {
      final dir = await getApplicationDocumentsDirectory();
      final destino = File('${dir.path}/$nombre');
      setState(() => _aviso = 'Trayendo $nombre…');
      await _p2p.bajarArchivo(nombre, destino);
      if (mounted) setState(() => _aviso = 'Guardado en ${destino.path}');
    } catch (e) {
      if (mounted) setState(() => _aviso = 'ERROR trayendo: $e');
    }
  }

  /// Guarda nombre + passes + pub para reconectar (sin URL: la IP cambia).
  Future<void> _guardarServidor() async {
    final pub = _p2p.serverPub;
    // La identidad es la pub, no la dirección.
    final servidores = <Map<String, dynamic>>[
      for (final s in Settings.instance.p2pServers)
        if (pub.isNotEmpty && '${s['pub'] ?? ''}' == pub)
          {
            ...s,
            'pin': _pinCtrl.text.trim(),
          }
        else
          s,
      if (pub.isEmpty ||
          !Settings.instance.p2pServers
              .any((s) => '${s['pub'] ?? ''}' == pub))
        {
          'nombre': _serverName,
          'pin': _pinCtrl.text.trim(),
          'pub': pub,
        },
    ];
    Settings.instance.p2pServers = servidores;
    if (mounted) setState(() => _servidores = servidores);
    final masterSvr = _pinCtrl.text.trim();
    if (masterSvr.isNotEmpty) {
      await _persistirMasterSvr(
        masterSvr: masterSvr,
        pub: pub,
        npub: _p2p.serverNpub,
      );
      unawaited(_asegurarIdentidad());
    }
  }

  /// Identificador para fijar la clave del server: la URL, o el puerto
  /// cuando la app escucha.
  String _claveServidor() {
    final url = _urlCtrl.text.trim();
    return url.isNotEmpty ? url : 'escuchar:${_puertoCtrl.text.trim()}';
  }

  /// Verifica la firma del server y fija su clave (primera vez pregunta).
  Future<void> _certificar(String clave) async {
    // La identidad manda, no la URL: la IP cambia.
    final pubHello = _p2p.serverPub;
    var guardada = '';
    for (final s in _servidores) {
      if (pubHello.isNotEmpty && '${s['pub'] ?? ''}' == pubHello) {
        guardada = pubHello;
      }
    }
    try {
      final pub = await _p2p.certificar(pubEsperada: guardada);
      // Un server = un id: si el mismo server abre otra conexión, la
      // anterior se cierra (solo la última es válida).
      for (final c in _p2p.conexiones.values.toList()) {
        if (c.clave != _p2p.activa?.clave && c.pub == pub) {
          await _p2p.cerrarConexion(c.clave);
        }
      }
      if (guardada.isEmpty) {
        // TOFU silencioso: la primera vez se confía; si después la clave
        // cambia, `certificar` la rechaza.
        Map<String, dynamic>? previo;
        for (final s in Settings.instance.p2pServers) {
          if ('${s['pub'] ?? ''}' == pub) {
            previo = s;
            break;
          }
        }
        final pinGuardar = _pinCtrl.text.trim().isNotEmpty
            ? _pinCtrl.text.trim()
            : '${previo?['pin'] ?? ''}';
        final servidores = <Map<String, dynamic>>[
          for (final s in Settings.instance.p2pServers)
            if ('${s['pub'] ?? ''}' != pub) s,
          {
            'nombre': _p2p.nombreServidor.isNotEmpty
                ? _p2p.nombreServidor
                : (_serverName.isNotEmpty
                    ? _serverName
                    : (_p2p.serverNpub.isNotEmpty
                        ? _p2p.serverNpub
                        : 'server')),
            'pin': pinGuardar,
            'pub': pub,
          },
        ];
        Settings.instance.p2pServers = servidores;
        await Settings.instance.save();
        if (mounted) setState(() => _servidores = servidores);
      }
      if (mounted) setState(() => _aviso = 'servidor certificado ✓');
      // Ya conocido: entra solo con la master y el acceso guardados.
      if (!_p2p.autenticado) {
        for (final s in Settings.instance.p2pServers) {
          if ('${s['pub'] ?? ''}' != pub) continue;
          final master = '${s['pin'] ?? ''}'.isNotEmpty
              ? '${s['pin']}'
              : _pinCtrl.text.trim();
          // Sin acceso guardado, el server usa la master (su default).
          final acceso = '${s['acceso'] ?? ''}'.isNotEmpty
              ? '${s['acceso']}'
              : master;
          if (master.isNotEmpty) {
            _pinCtrl.text = master;
            _accesoCtrl.text = acceso;
            _autenticar();
          }
          break;
        }
      }
    } catch (e) {
      // Solo se corta si la clave cambió (posible suplantación); un
      // timeout o error de red no debe tirar la conexión.
      if ('$e'.contains('cambió')) {
        await _p2p.cerrar();
        if (mounted) setState(() => _conectado = false);
      }
      if (mounted) setState(() => _aviso = 'ERROR certificación: $e');
    }
  }

  /// Persiste el server actual en index.db. La pass del índice ya quedó
  /// en memoria al desbloquearlo: acá NO se pide ni se guarda de nuevo.
  /// "master srv" es la del servidor, distinta de la master del anillo.
  Future<void> _persistirMasterSvr({
    required String masterSvr,
    required String pub,
    required String npub,
    String nombre = '',
  }) async {
    final nombreFinal = nombre.isNotEmpty
        ? nombre
        : (_serverName.isNotEmpty
            ? _serverName
            : (pub.isNotEmpty ? pub : 'server'));
    if (!Indice.desbloqueado) {
      if (mounted) {
        setState(() => _estadoMasterSvr =
            'NO se guardó: el índice está cerrado (poné su clave al iniciar)');
      }
      return;
    }
    final clavePersistida = '$masterSvr|$pub|$npub|$nombreFinal';
    if (clavePersistida == _masterPersistidaSrv) return;
    try {
      await Indice.guardarServidorP2P(
        nombre: nombreFinal,
        master: masterSvr,
        acceso: masterSvr,
        pub: pub,
        npub: npub,
      );
      // Verificación real: releer indice.db y comparar la master guardada.
      final filas = await Indice.servidoresP2P();
      Map<String, Object?>? fila;
      for (final f in filas) {
        if ('${f['nombre'] ?? ''}' == nombreFinal) {
          fila = f;
          break;
        }
      }
      final guardada = '${fila?['master'] ?? ''}';
      if (fila == null || guardada != masterSvr) {
        if (mounted) {
          setState(() => _estadoMasterSvr =
              'NO se guardó: releí el índice y no coincide ($nombreFinal)');
        }
        return;
      }
      _masterPersistidaSrv = clavePersistida;
      if (mounted) {
        setState(() => _estadoMasterSvr =
            'guardado y verificado en el índice ($nombreFinal)');
      }
    } catch (e) {
      if (mounted) setState(() => _estadoMasterSvr = 'ERROR índice: $e');
    }
  }

  /// Botón Guardar: no espera el debounce del tecleo.
  Future<void> _guardarMasterSvrAhora() async {
    _guardarTimer?.cancel();
    final m = _pinCtrl.text.trim();
    if (m.isEmpty) {
      if (mounted) {
        setState(() => _estadoMasterSvr = 'escribí la master srv para guardarla');
      }
      return;
    }
    if (mounted) setState(() => _estadoMasterSvr = 'guardando master srv…');
    await _guardarMasterAuto();
  }

  /// Botón Cargar: relee el índice y rellena el campo con la master srv.
  Future<void> _recargarMasterSvr() async {
    if (!Indice.desbloqueado) {
      if (mounted) {
        setState(() => _estadoMasterSvr =
            'índice cerrado: poné su clave al iniciar para leer la master srv');
      }
      return;
    }
    if (mounted) setState(() => _estadoMasterSvr = 'leyendo master srv del índice…');
    await _cargarDelIndice(silencioso: false, forzar: true);
  }

  /// Lee los servidores de index.db con la sesión ya abierta (sin pedir
  /// la pass otra vez) y, si hay master srv, arranca Pkarr/Nostr y el WS.
  Future<void> _cargarDelIndice({bool silencioso = false, bool forzar = false}) async {
    if (!Indice.desbloqueado) {
      if (!silencioso && mounted) {
        setState(() => _estadoMasterSvr =
            'índice cerrado: poné su clave al iniciar para leer la master srv');
      }
      return;
    }
    try {
      final filas = await Indice.servidoresP2P();
      final servidores = [
        for (final f in filas)
          {
            'nombre': '${f['nombre']}',
            'pin': '${f['master'] ?? ''}',
            'pub': '${f['pub'] ?? ''}',
            'npub': '${f['npub'] ?? ''}',
          },
        ..._servidores.where((s) => !filas.any((f) =>
            '${f['pub']}' == '${s['pub']}' && '${f['pub']}'.isNotEmpty)),
      ];
      // Primer server CON master: el índice es la fuente de la pass.
      Map<String, dynamic>? conPin;
      for (final s in servidores) {
        if ('${s['pin'] ?? ''}'.isNotEmpty) {
          conPin = s;
          break;
        }
      }
      final elegido =
          conPin ?? (servidores.isEmpty ? null : servidores.first);
      // El índice manda también para el resto del proceso (auto-auth y
      // verificación de DMs). Solo memoria: app.db no se toca.
      Settings.instance.p2pServers = servidores;
      if (!mounted) return;
      setState(() {
        _servidores = servidores;
        if (elegido != null) {
          final m = '${elegido['pin'] ?? ''}';
          if (forzar || _pinCtrl.text.trim().isEmpty) {
            _pinCtrl.text = m;
          }
          if (forzar || _accesoCtrl.text.trim().isEmpty) {
            _accesoCtrl.text = m;
          }
        }
        if (filas.isEmpty) {
          _estadoMasterSvr = 'sin master srv guardada en el índice';
        } else if (elegido != null && '${elegido['pin'] ?? ''}'.isNotEmpty) {
          _estadoMasterSvr = 'master srv cargada del índice';
        } else {
          _estadoMasterSvr = 'el índice tiene servidores pero sin master srv';
        }
        _aviso = silencioso
            ? null
            : '${filas.length} servidor(es) cargados del índice';
      });
      // Con master en memoria: identidad Pkarr/Nostr (sus pub se ven acá).
      if (_pinCtrl.text.trim().isNotEmpty) {
        unawaited(_asegurarIdentidad());
      }
      // Y el WS escuchando, igual que al abrir el índice en Moldes.
      if (!_p2p.hayEscucha && !_p2p.hayConexion) unawaited(_escuchar());
    } catch (e) {
      if (mounted && !silencioso) {
        setState(() => _aviso = 'ERROR índice: $e');
      }
    }
  }

  Future<void> _revocarServidor() async {
    final i = _servidorSel;
    if (i == null || i >= _servidores.length) return;
    final quitado = _servidores[i];
    final servidores = [..._servidores]..removeAt(i);
    Settings.instance.p2pServers = servidores;
    // La copia persistente está en index.db: se borra de ahí también,
    // con la sesión ya abierta (sin volver a pedir la pass).
    if (Indice.desbloqueado) {
      try {
        await Indice.quitarServidorP2P(
          nombre: '${quitado['nombre'] ?? ''}',
        );
      } catch (e) {
        if (mounted) setState(() => _aviso = 'ERROR índice: $e');
      }
    }
    if (mounted) {
      setState(() {
        _servidores = servidores;
        _servidorSel = null;
      });
    }
  }

  /// Arranca la identidad si hay master en algún lado (campo, server por
  /// pub o cualquier guardado): sin esto Pkarr/Nostr quedan en "—".
  Future<void> _asegurarIdentidad() async {
    if (IdentidadP2P.instancia.activo) {
      // Ya corre: refrescar pub en pantalla (pudo arrancarla Moldes).
      if (_masterAplicada.isEmpty) _masterAplicada = _pinCtrl.text.trim();
      if (mounted) {
        setState(() {
          _anunciando = true;
          _pkarrPub = IdentidadP2P.instancia.pkarrPub;
          _npub = IdentidadP2P.instancia.npub;
        });
      }
      return;
    }
    var master = _pinCtrl.text.trim();
    if (master.isEmpty) {
      final pub = _p2p.serverPub;
      if (pub.isNotEmpty) {
        for (final s in Settings.instance.p2pServers) {
          if ('${s['pub'] ?? ''}' == pub) {
            master = '${s['pin'] ?? ''}';
            break;
          }
        }
      }
    }
    if (master.isEmpty) {
      for (final s in Settings.instance.p2pServers) {
        final p = '${s['pin'] ?? ''}';
        if (p.isNotEmpty) {
          master = p;
          break;
        }
      }
    }
    if (master.isEmpty) {
      // Los cargados del índice pueden no estar todavía en Settings.
      for (final s in _servidores) {
        final p = '${s['pin'] ?? ''}';
        if (p.isNotEmpty) {
          master = p;
          break;
        }
      }
    }
    if (master.isEmpty) return;
    _pinCtrl.text = master;
    // Deriva las claves ya para que Pkarr/Nostr se vean sin esperar a los
    // relays: si el server entró por WS directo, esto es lo que faltaba.
    try {
      await IdentidadP2P.instancia.asegurar(master);
      if (mounted) {
        setState(() {
          _pkarrPub = IdentidadP2P.instancia.pkarrPub;
          _npub = IdentidadP2P.instancia.npub;
          _anunciando = true;
        });
      }
    } catch (_) {}
    await _toggleAnuncio(true);
  }

  /// Crea/carga claves con la master y publica la IP / escucha DMs.
  Future<void> _toggleAnuncio(bool on) async {
    final master = _pinCtrl.text.trim();
    if (master.isEmpty) {
      setState(() => _aviso = 'poné la pass master primero');
      return;
    }
    try {
      _p2p.registrar('identidad: ${on ? 'iniciando' : 'deteniendo'}');
      if (on) {
        await IdentidadP2P.instancia.iniciar(master, () {
          final w = Settings.instance.p2pUltimaWan;
          return w.isNotEmpty
              ? w
              : (_estados['wan'] ?? _estados['lan'] ?? '');
        });
      } else {
        await IdentidadP2P.instancia.detener();
      }
      if (!mounted) return;
      setState(() {
        _anunciando = on;
        _pkarrPub = IdentidadP2P.instancia.pkarrPub;
        _npub = IdentidadP2P.instancia.npub;
        if (on) _masterAplicada = master;
        _aviso = on
            ? 'identidad activa: escuchando DMs (la IP se publica a mano)'
            : null;
      });
      _p2p.registrar('identidad: ${on ? 'OK' : 'detenida'}');
    } catch (e) {
      _p2p.registrar('identidad ERROR: $e');
      if (mounted) {
        setState(() {
          _aviso = 'ERROR identidad: $e';
          _anunciando = IdentidadP2P.instancia.activo;
          _pkarrPub = IdentidadP2P.instancia.pkarrPub;
          _npub = IdentidadP2P.instancia.npub;
        });
      }
    }
  }

  Widget _publica(String nombre, String valor) {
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
          onPressed: () => _copiar(valor),
        ),
      ]),
    );
  }

  Future<void> _copiar(String texto) async {
    await Clipboard.setData(ClipboardData(text: texto));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Copiado: $texto')));
  }

  Future<void> _desconectar() async {
    await _p2p.cerrar();
    if (!mounted) return;
    setState(() {
      _conectado = false;
      _autenticado = false;
      _archivos = [];
    });
  }

  void _autenticar() {
    setState(() => _esperandoAuth = true);
    // Una sola pass: el server usa la master como acceso por defecto.
    final master = _pinCtrl.text.trim();
    _accesoCtrl.text = master;
    _guardarTimer?.cancel();
    unawaited(_guardarMasterAuto());
    _p2p.enviar({
      'op': 'auth',
      'pin': master,        // master
      'acceso': master,
    });
    unawaited(_asegurarIdentidad());
  }

  /// Al tipear no se escribe en cada tecla: se espera 800 ms.
  void _programarGuardadoMaster() {
    _guardarTimer?.cancel();
    if (mounted) {
      setState(() => _estadoMasterSvr = 'guardando master srv…');
    }
    _guardarTimer = Timer(const Duration(milliseconds: 800), () {
      unawaited(_guardarMasterAuto());
    });
  }

  /// Guarda la master del servidor ("master srv") en index.db
  /// (tabla p2p_servers). La pass del índice ya está en memoria.
  Future<void> _guardarMasterAuto() async {
    final masterSvr = _pinCtrl.text.trim();
    if (masterSvr.isEmpty) return;
    final pub = _p2p.serverPub;
    final sel = (_servidorSel != null &&
            _servidorSel! >= 0 &&
            _servidorSel! < _servidores.length)
        ? _servidorSel
        : null;
    var hay = false;
    String? nombreGuardar;
    final servidores = <Map<String, dynamic>>[];
    for (var i = 0; i < _servidores.length; i++) {
      final s = _servidores[i];
      final spub = '${s['pub'] ?? ''}';
      final esEste = !hay &&
          (i == sel ||
              (pub.isNotEmpty && spub == pub) ||
              (pub.isEmpty && spub.isEmpty) ||
              (pub.isNotEmpty &&
                  spub.isEmpty &&
                  '${s['pin'] ?? ''}' == masterSvr));
      if (esEste) {
        hay = true;
        // Se conserva el nombre guardado: es la clave de la fila.
        final n = '${s['nombre'] ?? ''}';
        nombreGuardar = n.isNotEmpty
            ? n
            : (_serverName.isNotEmpty ? _serverName : 'server');
        servidores.add({
          ...s,
          'nombre': nombreGuardar,
          'pin': masterSvr,
          if (pub.isNotEmpty) 'pub': pub,
        });
      } else if (pub.isEmpty && spub.isEmpty) {
        // Duplicadas sin pub (de tecleos viejos): se descartan.
        continue;
      } else {
        servidores.add(s);
      }
    }
    if (!hay) {
      nombreGuardar = _serverName.isNotEmpty ? _serverName : 'server';
      servidores.add({
        'nombre': nombreGuardar,
        'pin': masterSvr,
        'pub': pub,
      });
    }
    // Memoria del proceso: auto-auth y verificación de DMs usan esto.
    Settings.instance.p2pServers = servidores;
    if (mounted) setState(() => _servidores = servidores);
    await _persistirMasterSvr(
      masterSvr: masterSvr,
      pub: pub,
      npub: _p2p.serverNpub,
      nombre: nombreGuardar ?? 'server',
    );
    // Con la master srv ya cargada, arranca Pkarr/Nostr para que las pub
    // se vean aunque el server haya entrado por WS directo.
    // Si cambió la master, la identidad vieja se detiene: las claves
    // (y sus pub) se derivan de nuevo con la nueva.
    if (IdentidadP2P.instancia.activo &&
        _masterAplicada.isNotEmpty &&
        _masterAplicada != masterSvr) {
      await IdentidadP2P.instancia.detener();
      _masterAplicada = '';
      _p2p.autenticado = false;
      if (mounted) setState(() => _autenticado = false);
    }
    unawaited(_asegurarIdentidad());
  }

  void _listar({bool manual = false}) {
    // Tope de refresco: automático máx. cada 30 s (el botón siempre).
    // Sin esto, cada ok disparaba otra lista y la UI quedaba en loop.
    final ahora = DateTime.now();
    if (!manual &&
        _ultimaLista != null &&
        ahora.difference(_ultimaLista!) < const Duration(seconds: 30)) {
      return;
    }
    _ultimaLista = ahora;
    _p2p.enviar({'op': 'list'});
  }

  void _borrar(String nombre) {
    _p2p.enviar({'op': 'del', 'name': nombre});
    Future<void>.delayed(
        const Duration(milliseconds: 400), () => _listar(manual: true));
  }

  /// Sube los moldes+SQL del server a HF/Kaggle: los tokens se cifran con
  /// la master y el server los usa sin que la app baje nada.
  Future<void> _abrirNube() async {
    final hfToken = TextEditingController();
    final hfRepo = TextEditingController();
    final kOwner = TextEditingController();
    final kSlug = TextEditingController();
    final kUser = TextEditingController();
    final kKey = TextEditingController();
    var destino = 'hf';
    var enviando = false;
    final listo = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Subir moldes del server a la nube'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'hf', label: Text('HF')),
                  ButtonSegment(value: 'kaggle', label: Text('Kaggle')),
                ],
                selected: {destino},
                onSelectionChanged: (s) => setD(() => destino = s.first),
              ),
              const SizedBox(height: 8),
              if (destino == 'hf') ...[
                TextField(
                    controller: hfRepo,
                    decoration: const InputDecoration(
                        labelText: 'repo HF (usuario/repo)',
                        border: OutlineInputBorder(),
                        isDense: true)),
                const SizedBox(height: 8),
                TextField(
                    controller: hfToken,
                    obscureText: true,
                    decoration: const InputDecoration(
                        labelText: 'token HF',
                        border: OutlineInputBorder(),
                        isDense: true)),
              ] else ...[
                TextField(
                    controller: kOwner,
                    decoration: const InputDecoration(
                        labelText: 'owner Kaggle',
                        border: OutlineInputBorder(),
                        isDense: true)),
                const SizedBox(height: 8),
                TextField(
                    controller: kSlug,
                    decoration: const InputDecoration(
                        labelText: 'dataset / slug',
                        border: OutlineInputBorder(),
                        isDense: true)),
                const SizedBox(height: 8),
                TextField(
                    controller: kUser,
                    decoration: const InputDecoration(
                        labelText: 'usuario Kaggle',
                        border: OutlineInputBorder(),
                        isDense: true)),
                const SizedBox(height: 8),
                TextField(
                    controller: kKey,
                    obscureText: true,
                    decoration: const InputDecoration(
                        labelText: 'token/clave Kaggle',
                        border: OutlineInputBorder(),
                        isDense: true)),
              ],
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancelar')),
            FilledButton(
              onPressed: enviando
                  ? null
                  : () async {
                      final master = _pinCtrl.text.trim();
                      if (master.isEmpty) {
                        setState(() =>
                            _aviso = 'poné la master para cifrar los tokens');
                        return;
                      }
                      final tokens = <String, dynamic>{
                        if (hfToken.text.trim().isNotEmpty)
                          'hf': hfToken.text.trim(),
                        if (kUser.text.trim().isNotEmpty)
                          'kaggle_user': kUser.text.trim(),
                        if (kKey.text.trim().isNotEmpty)
                          'kaggle_key': kKey.text.trim(),
                      };
                      setD(() => enviando = true);
                      final blob = await Isolate.run(
                          () => cifrarTokensNube(master, tokens));
                      _p2p.enviar({
                        'op': 'migrar',
                        'desde': 'local',
                        'hacia': destino,
                        'tokens': blob,
                        if (destino == 'hf') 'hf_repo': hfRepo.text.trim(),
                        if (destino == 'hf') 'hf_tipo': 'dataset',
                        if (destino == 'kaggle')
                          'kaggle_owner': kOwner.text.trim(),
                        if (destino == 'kaggle')
                          'kaggle_dataset': kSlug.text.trim(),
                      });
                      if (ctx.mounted) Navigator.pop(ctx, true);
                    },
              child: enviando
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Subir'),
            ),
          ],
        ),
      ),
    );
    hfToken.dispose();
    hfRepo.dispose();
    kOwner.dispose();
    kSlug.dispose();
    kUser.dispose();
    kKey.dispose();
    if (listo == true && mounted) {
      setState(() => _aviso = 'nube: pedido enviado al server');
    }
  }

  /// Ventana principal: solo los servidores conectados, como moldes.
  /// Al tocar uno se entra a su menú (archivos, envío, ajustes).
  Widget _vistaServidores() {
    final vivas = _p2p.conexiones.values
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
                onPressed: () => setState(() => _menu = true),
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
                setState(() {
                  _p2p.activaId = c.clave;
                  _conectado = c.conectado;
                  _autenticado = c.autenticado;
                  _estados = c.estadosActuales;
                  _serverName = c.nombre;
                  _archivos = [];
                  _detalle = true;
                  _menu = false;
                });
                if (c.autenticado) _listar(manual: true);
              },
            ),
          ),
      if (_aviso != null) ...[
        const SizedBox(height: 10),
        Text(_aviso!, style: const TextStyle(color: Colors.red)),
      ],
    ]);
  }

  /// Moldes del server elegido: nada de ajustes acá (eso va en el menú).
  Widget _vistaDetalle() {
    return ListView(padding: const EdgeInsets.all(14), children: [
      Row(children: [
        Icon(_conectado ? Icons.dns_rounded : Icons.hourglass_top_rounded,
            color: _conectado ? Colors.green : Colors.orange),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
              _serverName.isNotEmpty ? _serverName : _estados['ws'] ?? '',
              style: const TextStyle(fontWeight: FontWeight.w700),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
        ),
        TextButton(onPressed: _desconectar, child: const Text('Desconectar')),
      ]),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final e in _estados.entries)
          if (e.key == 'lan' || e.key == 'wan')
            ActionChip(
              avatar: const Icon(Icons.copy_rounded, size: 14),
              label: Text('${e.key}: ${e.value}',
                  style: const TextStyle(fontSize: 10)),
              visualDensity: VisualDensity.compact,
              onPressed: () => _copiar('${e.value}'),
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
          onPressed: _autenticado ? () => _listar(manual: true) : null,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Listar moldes'),
        ),
        const Spacer(),
        Text('${_archivos.length} archivo(s)',
            style: TextStyle(fontSize: 11, color: Paleta.suave(context))),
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
            subtitle: Text('${((f['size'] as num?) ?? 0) ~/ 1024} KB',
                style: const TextStyle(fontSize: 10)),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                icon: const Icon(Icons.download_rounded, size: 20),
                tooltip: 'Traer este archivo',
                onPressed: () => _traerArchivo('${f['name']}'),
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline_rounded,
                    color: Colors.redAccent, size: 20),
                tooltip: 'Borrar del servidor',
                onPressed: () => _borrar('${f['name']}'),
              ),
            ]),
          ),
        ),
      const SizedBox(height: 10),
      TextField(
        controller: _nombreCtrl,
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
          onPressed: _autenticado ? _enviarArchivos : null,
          icon: const Icon(Icons.upload_file_rounded, size: 18),
          label: const Text('Enviar archivo(s)'),
        ),
        FilledButton.tonalIcon(
          onPressed: _autenticado ? _traerArchivo : null,
          icon: const Icon(Icons.download_rounded, size: 18),
          label: const Text('Traer'),
        ),
        FilledButton.tonalIcon(
          onPressed: _autenticado ? _abrirNube : null,
          icon: const Icon(Icons.cloud_upload_rounded, size: 18),
          label: const Text('Nube'),
        ),
      ]),
      if (!_autenticado) ...[
        const SizedBox(height: 8),
        Text('Sin autenticar: entrá a ajustes (engranaje) con la master.',
            style: TextStyle(fontSize: 11, color: Paleta.suave(context))),
      ],
      if (_aviso != null) ...[
        const SizedBox(height: 10),
        Text(_aviso!, style: const TextStyle(color: Colors.red)),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: (_menu || _detalle)
            ? IconButton(
                tooltip: 'Volver a servidores',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => setState(() {
                  _menu = false;
                  _detalle = false;
                }),
              )
            : null,
        title: Text(_menu
            ? 'Ajustes del servidor'
            : (_detalle
                ? 'Server · ${_serverName.isNotEmpty ? _serverName : _estados['ws'] ?? ''}'
                : 'Mi servidor')),
        actions: [
          if (!_menu)
            IconButton(
              tooltip: 'Ajustes, conexiones y log',
              icon: const Icon(Icons.settings_rounded),
              onPressed: () => setState(() {
                _menu = true;
                _detalle = false;
              }),
            ),
        ],
      ),
      body: _menu
          ? _vistaMenu()
          : (_detalle ? _vistaDetalle() : _vistaServidores()),
    );
  }

  /// Ajustes del servidor: identidad, conexiones, configuración y log.
  Widget _vistaMenu() {
    return ListView(padding: const EdgeInsets.all(14), children: [
        Text(
          'Servidor ciego propio por WebSocket (TCP). No tiene llave: solo '
          'guarda, lista y borra bloques. Se autentica con el PIN del servidor.',
          style: TextStyle(fontSize: 12, color: Paleta.suave(context)),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final e in _estados.entries)
            if (e.key == 'lan' || e.key == 'wan')
              ActionChip(
                avatar: const Icon(Icons.copy_rounded, size: 14),
                label: Text('${e.key}: ${e.value}',
                    style: const TextStyle(fontSize: 10)),
                visualDensity: VisualDensity.compact,
                onPressed: () => _copiar('${e.value}'),
              )
            else
              Chip(
                label: Text('${e.key}: ${e.value}',
                    style: const TextStyle(fontSize: 10)),
                visualDensity: VisualDensity.compact,
              ),
        ]),
        if (_p2p.conexiones.isNotEmpty || _servidores.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text('Conexiones',
              style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          // Guardados pero sin conexión: se listan igual.
          for (final s in _servidores.where((s) =>
              !_p2p.conexiones.values.any((c) =>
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
                    _pinCtrl.text = '${s['pin'] ?? ''}';
                    _accesoCtrl.text = '${s['acceso'] ?? ''}';
                    // Sin URL: se escucha y el server conecta.
                    _escuchar();
                  },
                ),
              ),
            ),
          for (final c in _p2p.conexiones.values)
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
                  if (_p2p.activaId != c.clave)
                    IconButton(
                      tooltip: 'Usar esta conexión',
                      icon: const Icon(Icons.check_circle_outline_rounded),
                      onPressed: () => setState(() {
                        _p2p.activaId = c.clave;
                        _conectado = c.conectado;
                        _autenticado = c.autenticado;
                        _estados = c.estadosActuales;
                      }),
                    ),
                  IconButton(
                    tooltip: 'Desconectar',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () async {
                      await _p2p.cerrarConexion(c.clave);
                      if (mounted) setState(() {});
                    },
                  ),
                ]),
              ),
            ),
        ],
        const SizedBox(height: 12),
        ...[
          if (_servidores.isNotEmpty) ...[
            Row(children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  decoration: const InputDecoration(
                    labelText: 'Servidores guardados',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (var i = 0; i < _servidores.length; i++)
                      DropdownMenuItem(
                        value: i,
                        child: Text(
                            '${('${_servidores[i]['nombre'] ?? ''}').isNotEmpty ? _servidores[i]['nombre'] : _servidores[i]['pub'] ?? 'server'}'
                            '${('${_servidores[i]['pub'] ?? ''}').isEmpty ? '' : ' ✓'}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12)),
                      ),
                  ],
                  onChanged: (i) {
                    if (i == null) return;
                    setState(() {
                      _servidorSel = i;
                      _pinCtrl.text = '${_servidores[i]['pin'] ?? ''}';
                      _accesoCtrl.text = '${_servidores[i]['acceso'] ?? ''}';
                    });
                  },
                ),
              ),
              IconButton(
                tooltip: 'Revocar / olvidar servidor',
                onPressed: _servidorSel == null ? null : _revocarServidor,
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
            controller: _urlCtrl,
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
                onPressed: _ocupado ? null : _conectar,
                icon: const Icon(Icons.wifi_rounded),
                label: const Text('Conectar'),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: 'Guardar este servidor (URL + PIN)',
              onPressed: _ocupado ? null : _guardarServidor,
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
                controller: _puertoCtrl,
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
              onPressed: _ocupado ? null : _escuchar,
              icon: const Icon(Icons.sensors_rounded),
              label: const Text('Escuchar'),
            ),
          ]),
        ],
        if (_conectado) ...[
          Row(children: [
            Icon(
                _p2p.conectado
                    ? Icons.check_circle
                    : Icons.hourglass_top_rounded,
                color: _p2p.conectado ? Colors.green : Colors.orange,
                size: 18),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                  _p2p.conectado
                      ? 'Servidor conectado'
                      : 'Esperando que el servidor se conecte…',
                  style: TextStyle(color: Paleta.suave(context))),
            ),
            TextButton(
              onPressed: _desconectar,
              child: const Text('Desconectar'),
            ),
          ]),
          const SizedBox(height: 10),
          if (_autenticado)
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
                    controller: _pinCtrl,
                    obscureText: true,
                    onChanged: (_) => _programarGuardadoMaster(),
                    decoration: const InputDecoration(
                      labelText: 'Master srv',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: !_p2p.conectado ? null : _autenticar,
                  icon: const Icon(Icons.login_rounded, size: 18),
                  label: const Text('Entrar'),
                ),
              ]),
              const SizedBox(height: 6),
              Text(
                _estadoMasterSvr.isNotEmpty
                    ? _estadoMasterSvr
                    : (Indice.desbloqueado
                        ? 'tocá Cargar para leer la master srv del índice'
                        : 'índice cerrado: poné su clave al iniciar'),
                style: TextStyle(
                  fontSize: 11,
                  color:
                      _estadoMasterSvr.startsWith('NO') ||
                              _estadoMasterSvr.startsWith('ERROR')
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
                      onPressed: _recargarMasterSvr,
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: const Text('Cargar'),
                    ),
                    TextButton.icon(
                      onPressed: _guardarMasterSvrAhora,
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
                      _pkarrPub.isEmpty &&
                      _npub.isEmpty)
                    Text(
                        'Sin pub guardadas: poné la master una vez para '
                        'crearlas. Después se ven sin master.',
                        style: TextStyle(
                            fontSize: 11, color: Paleta.suave(context))),
                  _publica(
                      'Pkarr',
                      _pkarrPub.isNotEmpty
                          ? _pkarrPub
                          : (IdentidadP2P.instancia.pkarrPub.isEmpty
                              ? '—'
                              : IdentidadP2P.instancia.pkarrPub)),
                  _publica(
                      'Nostr',
                      _npub.isNotEmpty
                          ? _npub
                          : (IdentidadP2P.instancia.npub.isEmpty
                              ? '—'
                              : IdentidadP2P.instancia.npub)),
                  if (IdentidadP2P.instancia.activo)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () async {
                          final url =
                              _estados['wan'] ?? _estados['lan'] ?? '';
                          try {
                            await IdentidadP2P.instancia.publicarIp(
                                _pinCtrl.text.trim(), url);
                            if (mounted) {
                              setState(() => _aviso =
                                  'IP publicada en Pkarr: $url');
                            }
                          } catch (e) {
                            if (mounted) {
                              setState(() =>
                                  _aviso = 'ERROR Pkarr: $e');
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
                        _copiar(_p2p.log.join('\n')),
                  ),
                  IconButton(
                    tooltip: 'Limpiar log',
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    onPressed: () => setState(_p2p.log.clear),
                  ),
                ]),
                SelectableText(
                  _p2p.log.isEmpty
                      ? 'Sin eventos.'
                      : _p2p.log.reversed.take(40).toList().reversed
                          .join('\n'),
                  style: const TextStyle(
                      fontSize: 10, fontFamily: 'monospace'),
                ),
              ],
            ),
          ),
        ),
        if (_aviso != null) ...[
          const SizedBox(height: 10),
          Text(_aviso!, style: const TextStyle(color: Colors.red)),
        ],
      ]);
  }
}
