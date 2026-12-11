part of '../mediablock_screen.dart';

/// Extensión de MediaBlockScreen (ver mediablock_screen.dart).
extension MoldesCrudExt on _MediaBlockScreenState {
  Future<void> _crear() async {
    if (_creando) return;
    if (!mounted) return;
    setState(() {
      _creando = true;
      _crearEstado = '· pidiendo permiso…';
      _crearHechos = 0;
      _crearTotal = 0;
      _crearArchivo = '';
      _crearInicio = DateTime.now();
    });
    if (!await accesoCarpeta()) {
      const m = '✗ sin permiso: dale acceso total en '
          'Ajustes → Apps → pr_app';
      _add(m);
      if (!mounted) return;
      setState(() {
        _creando = false;
        _crearEstado = m;
      });
      return;
    }
    if (!mounted) return;
    setState(() => _crearEstado = '· cifrando…');
    _crearReloj?.cancel();
    _crearReloj = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _creando) setState(() {});
    });
    try {
      final tags = _tagsCtrl.text
          .split(',')
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList();
      final nombre = _nombreCtrl.text.trim();
      final n = await CreateMoldeSql.crear(
        nombre: nombre,
        origenDir: _carpetaCtrl.text.trim(),
        clave: _clave,
        passMolde: _passMoldeCtrl.text,
        tags: tags,
        cifrado: _modoCifradoCrear,
        passIndice: await _passIndice(),
        captura: _captura,
        log: _add,
        progreso: (hechos, total, archivo) {
          if (!mounted) return;
          setState(() {
            _crearHechos = hechos;
            _crearTotal = total;
            _crearArchivo = archivo;
          });
          // Al 100% ya no sigue contando segundos: lo que queda
          // (manifiesto + índice) es instantáneo para la barra.
          if (total > 0 && hechos >= total) {
            _crearReloj?.cancel();
            _crearReloj = null;
          }
        },
      );
      _add('✓ molde "$nombre.mld" con $n archivos '
          '(uno solo, primero en 0)');
      // Carpeta destino en índice (nace anidado; solo índice).
      final cpIni = _carpetaIndiceCtrl.text.trim();
      if (cpIni.isNotEmpty) {
        try {
          await Indice.mover(
            pass: await _passIndice(),
            nombre: nombre,
            carpeta: cpIni,
          );
          _add('✓ "$nombre" → $cpIni (solo índice)');
        } catch (e) {
          _add('⚠ no se anidó: $e');
        }
      }
      await _refrescarMoldes();
      if (_telegramUser.isReady) {
        await _telegramPreguntarRespaldoIndice();
      } else {
        _add('⚠ index.db se actualizó; conectá Telegram personal y '
            'respaldalo en Mensajes guardados');
      }
      if (!mounted) return;
      setState(() {
        _crearEstado = '✓ "$nombre" con $n archivos → mirá la pestaña Moldes';
      });
      _nombreCtrl.clear();
      _tabs.animateTo(3);
    } catch (e) {
      _add('✗ crear: $e');
      if (!mounted) return;
      setState(() => _crearEstado = '✗ crear: $e');
    }
    _crearReloj?.cancel();
    _crearReloj = null;
    if (mounted) setState(() => _creando = false);
  }

  /// El índice cambió tras crear/modificar un molde: ofrece respaldarlo
  /// cifrado en Mensajes guardados del Telegram personal.
  Future<void> _telegramPreguntarRespaldoIndice() async {
    if (!mounted) return;
    final subir = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        title: const Text('Respaldar index.db'),
        content: const Text(
          'El índice se actualizó. ¿Subir el respaldo cifrado a '
          'Mensajes guardados (Telegram personal)?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Ahora no'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Respaldar'),
          ),
        ],
      ),
    );
    if (subir == true) await _telegramSubirIndice();
  }

  /// Al entrar SIEMPRE pide la pass del índice (no se guarda).
  /// Se puede saltear con "Ahora no" y ponerla en Moldes.
  Future<void> _preguntarIndice() async {
    if (!mounted) return;
    // Permiso de primera: sin "todos los archivos" no lista carpetas.
    if (!await accesoCarpeta()) {
      if (!mounted) return;
      final ir = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) => AlertDialog(
          title:
              const Text('Permiso de archivos', style: TextStyle(fontSize: 14)),
          content: const Text(
            'Sin acceso total no se listan carpetas ni moldes. '
            'Dalo en Ajustes → Apps → pr_app.',
            style: TextStyle(fontSize: 12),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Seguir igual')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Abrir ajustes')),
          ],
        ),
      );
      if (ir == true) await abrirAjustes();
      if (!mounted) return;
    }
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        title: const Text('Clave del índice', style: TextStyle(fontSize: 14)),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          style: const TextStyle(fontSize: 12),
          decoration: const InputDecoration(
            hintText: 'propia del índice (no se guarda)',
            isDense: true,
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Ahora no')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Abrir')),
        ],
      ),
    );
    try {
      ctrl.dispose();
    } catch (_) {}
    if (!mounted) return;
    if (ok == true && ctrl.text.isNotEmpty) {
      setState(() => _indiceCtrl.text = ctrl.text);
      await _identidadDesdeIndice();
    }
    await _refrescarMoldes(auto: true);
  }

  /// Con el índice desbloqueado, arranca la identidad Pkarr/Nostr con la
  /// master guardada: el server puede reconectar sin configurar nada.
  Future<void> _identidadDesdeIndice() async {
    try {
      final pass = _indiceCtrl.text;
      var filas = await Indice.servidoresP2P(pass);
      // El índice manda: replica la master de cada server guardado (por
      // pub) para que sobreviva al reinicio y no haya que volver aponerla.
      var escribio = false;
      for (final s in Settings.instance.p2pServers) {
        final master = '${s['pin'] ?? ''}';
        if (master.isEmpty) continue;
        final pub = '${s['pub'] ?? ''}';
        if (filas.any((f) => pub.isNotEmpty && '${f['pub'] ?? ''}' == pub &&
            '${f['master'] ?? ''}' == master)) {
          continue;
        }
        final nombre = '${s['nombre'] ?? ''}';
        await Indice.guardarServidorP2P(
          pass: pass,
          nombre: nombre.isNotEmpty
              ? nombre
              : (pub.isNotEmpty ? pub : 'server'),
          master: master,
          acceso: master,
          pub: pub,
          npub: '${s['npub'] ?? ''}',
        );
        escribio = true;
      }
      if (escribio) filas = await Indice.servidoresP2P(pass);
      // WS en escucha automática PRIMERO: el server se conecta solo, haya
      // o no filas en p2p_servers (sin abrir la ventana ni tocar Escuchar).
      if (!MediaBlockP2P.instancia.hayEscucha &&
          !MediaBlockP2P.instancia.hayConexion) {
        try {
          final puerto = _puertoWsGuardado();
          await MediaBlockP2P.instancia.escuchar(puerto);
          _add('· WS escuchando en $puerto (esperando al server)');
          unawaited(_publicarWanAuto(puerto));
        } catch (e) {
          _add('✗ WS escuchar: $e');
        }
      }
      if (filas.isEmpty) return;
      // El índice manda: la pantalla del server lee de acá.
      Settings.instance.p2pServers = [
        for (final f in filas)
          {
            'nombre': '${f['nombre'] ?? ''}',
            'pin': '${f['master'] ?? ''}',
            'pub': '${f['pub'] ?? ''}',
            'npub': '${f['npub'] ?? ''}',
          },
      ];
      // Sin save(): la master vive en index.db, no en app.db.
      var master = '';
      for (final f in filas) {
        final m = '${f['master'] ?? ''}';
        if (m.isNotEmpty) {
          master = m;
          break;
        }
      }
      if (master.isEmpty || IdentidadP2P.instancia.activo) return;
      await IdentidadP2P.instancia.iniciar(
          master, () => Settings.instance.p2pUltimaWan);
      _add('· identidad P2P activa (Nostr escuchando)');
    } catch (e) {
      _add('✗ identidad P2P: $e');
    }
  }

  /// Puerto WS guardado en la última WAN conocida (default 9999).
  int _puertoWsGuardado() {
    final m = RegExp(r':(\d+)/ws').firstMatch(Settings.instance.p2pUltimaWan);
    final p = m == null ? null : int.tryParse(m.group(1)!);
    return (p != null && p > 0 && p <= 65535) ? p : 9999;
  }

  /// Deja la WAN del WS en Settings (para responderla por Nostr).
  Future<void> _publicarWanAuto(int puerto) async {
    try {
      final lan = await Upnp.ipLocal();
      var wan = 'ws://$lan:$puerto/ws';
      final ext = await Upnp.abrirPuerto(puerto);
      if (ext != null) wan = 'ws://${ext.ip}:${ext.puerto}/ws';
      Settings.instance.p2pUltimaWan = wan;
      await Settings.instance.save();
    } catch (_) {}
  }

  /// Carpetas desde el ÍNDICE cifrado (sin abrir las SQL de moldes).
  /// Con [auto] y un solo molde, lo abre solo.
  Future<void> _refrescarMoldes({bool auto = false}) async {
    if (!mounted) return;
    setState(() => _cargando = true);
    try {
      await _ajustesListos;
      final p = await _passIndice();
      if (p.isEmpty) {
        _add('· poné la clave del ÍNDICE para ver el historial');
        if (mounted) setState(() {});
        return;
      }
      await Indice.asegurar(p);
      await _telegramActualizarEstadoIndice();
      final telegram = await Indice.credencialesTelegram(p);
      if (_telegramApiIdCtrl.text.isEmpty) {
        _telegramApiIdCtrl.text = telegram.apiId;
      }

      if (_telegramApiHashCtrl.text.isEmpty) {
        _telegramApiHashCtrl.text = telegram.apiHash;
      }
      // La caché comparte la pass del índice: se desbloquea acá.
      try {
        await _sesionCache.abrir(p, modo: _modoCache);
        _add('· caché desbloqueada (misma pass del índice)');
      } catch (e) {
        _add('✗ caché: $e');
      }
      final crudo = await Indice.listarRaw(p);
      final vistos = <String>{};
      _moldes = [];
      _passPorMolde.clear();
      _passSqlPorMolde.clear();
      _entradas.clear();
      _hfInfo.clear();
      _serverInfoPorMolde.clear();
      _kaggleInfoPorMolde.clear();
      _telegramBotMoldes
        ..clear()
        ..addAll(await Indice.moldesTelegram(p));
      _carpetaPorMolde.clear();
      for (final m in crudo) {
        final nombre = '${m['nombre'] ?? ''}';
        if (nombre.isEmpty || !vistos.add(nombre)) continue;
        // Auto-reparar ruta: si el .mld ya no está donde dice el índice
        // (lo moviste a mano o cambiaste el dir), se busca por nombre en la
        // carpeta actual de moldes y en el dir configurado, y se corrige el
        // índice para que la lista/log muestre la ruta real.
        var ruta = '${m['mld_ruta'] ?? ''}';
        if (ruta.isEmpty || !await File(ruta).exists()) {
          final candidatos = <String>[];
          try {
            final carpeta = await MediaBase.carpetaMoldes();
            candidatos
                .add('${carpeta.path}${Platform.pathSeparator}$nombre.mld');
          } catch (_) {}
          final dirCfg = _carpetaCtrl.text.trim();
          if (dirCfg.isNotEmpty) {
            candidatos.add('$dirCfg${Platform.pathSeparator}$nombre.mld');
          }
          for (final c in candidatos) {
            if (await File(c).exists()) {
              ruta = c;
              try {
                await Indice.actualizarRutas(
                  pass: p,
                  nombre: nombre,
                  dbRuta: '',
                  mldRuta: c,
                );
                _add('· ruta corregida: $nombre → $c');
              } catch (_) {}
              break;
            }
          }
        }
        _moldes.add(MoldeInfo(
          nombre: nombre,
          ruta: ruta,
          fecha: (m['fecha'] as int?) ?? 0,
          total: (m['total'] as int?) ?? 0,
          sal: '${m['sal'] ?? ''}',
          cifrado: '${m['cifrado'] ?? ''}',
        ));
        // En local el índice ya sabe qué hay en HF (repo+versión):
        // se muestra en la lista (☁ repo v123).
        final repo = '${m['hf_repo'] ?? ''}';
        final ver = (m['version'] as int?) ?? 0;
        if (repo.isNotEmpty && ver > 0) {
          _hfInfo[nombre] = (repo: repo, version: ver);
        }
        final srvNombre = '${m['server_nombre'] ?? ''}';
        if (srvNombre.isNotEmpty) _serverInfoPorMolde[nombre] = srvNombre;
        final kgSlug = '${m['kaggle_slug'] ?? ''}';
        if (kgSlug.isNotEmpty) _kaggleInfoPorMolde[nombre] = kgSlug;
        final pm = '${m['pass'] ?? ''}';
        if (pm.isNotEmpty) _passPorMolde[nombre] = pm;
        final ps = '${m['pass_sql'] ?? ''}';
        if (ps.isNotEmpty) _passSqlPorMolde[nombre] = ps;
        _entradas[nombre] = m;
        // Carpeta del índice (anidadas solo-índice).
        // Sanea al leer: cura entradas viejas con `/` inicial.
        _carpetaPorMolde[nombre] =
            Indice.sanearCarpeta('${m['carpeta'] ?? ''}');
        _aliasPorMolde[nombre] = '${m['alias'] ?? ''}';
      }
      // Sin escaneo a la compartida legada (media_server.db): solo
      // demoraba con clave ajena. Solo índice.
      if (mounted) setState(() {});
      _add('· ${_moldes.length} molde(s) en el índice');
      // Recién acá (moldes ya cargados): identidad/WS de esta sesión,
      // sin abrir index.db en paralelo con la carga.
      if (!IdentidadP2P.instancia.activo &&
          !MediaBlockP2P.instancia.hayEscucha &&
          !MediaBlockP2P.instancia.hayConexion) {
        unawaited(_identidadDesdeIndice());
      }
      // Un solo molde = se abre solo (sin tap).
      if (auto && _moldes.length == 1 && _infoAbierta == null && mounted) {
        await _abrirMolde(_moldes.first.nombre);
      }
    } catch (e) {
      _add('✗ índice: $e');
    } finally {
      if (mounted) setState(() => _cargando = false);
    }
  }

  Future<void> _telegramActualizarEstadoIndice() async {
    try {
      // Si el init de Rust falló al arrancar, reintentar acá.
      if (!await ensureRust()) {
        _add('✗ Rust sin inicializar: ${rustErrorTexto()}');
        return;
      }
      final directory = await MediaBase.carpetaMoldes();
      final indexFile =
          File('${directory.path}${Platform.pathSeparator}${Indice.archivo}');
      if (!await indexFile.exists()) return;
      final hash = await HuggingFace.sha256Archivo(indexFile.path);
      final saved = await AppDb.leer('telegram_index_sha256');
      final savedHash = saved == null ? '' : String.fromCharCodes(saved);
      final pending = hash != savedHash;
      if (!mounted) return;
      setState(() => _telegramIndexPendiente = pending);
      if (pending) {
        _add('⚠ index.db tiene cambios sin confirmar en Mensajes guardados');
      }
    } catch (e) {
      _add('✗ verificar respaldo de index.db: $e');
    }
  }

  Future<void> _abrir(String nombre) async {
    try {
      // La pass puede estar en el campo global, en la memorizada del
      // molde o en el índice (pass_sql). Después de reiniciar el campo
      // global está vacío: usar solo _clave daba "la clave no puede vacía".
      // La pass SQL SIEMPRE es la del molde (guardada en el índice).
      // El campo global solo sirve para escanear carpetas, nunca abre.
      // Una sola apertura del indice para todo el resto de _abrir
      // (entrada, telegram, kaggle, server): antes eran ~8.
      final datosAbrir =
          await Indice.datosParaAbrir(await _passIndice(), nombre)
              .onError((_, __) => (
                    entrada: null,
                    manifiestoTelegram: null,
                    cuentaTelegram: null,
                    botTelegramLegacy: (token: '', chatId: ''),
                    credencialesKaggle: (username: '', key: ''),
                    kaggleSubidos:
                        <String, ({String slug, String espacio})>{},
                    destinosServer: <Map<String, Object?>>[],
                  ));
      var claveSql = _passSqlPorMolde[nombre] ?? '';
      if (claveSql.isEmpty) {
        claveSql = '${datosAbrir.entrada?['pass_sql'] ?? ''}';
      }
      if (claveSql.isEmpty) claveSql = _clave;
      if (claveSql.isEmpty) {
        _add('✗ abrir: falta la pass del SQL de "$nombre"');
        return;
      }
      // NO copiar al campo global: cada molde tiene su propia pass SQL
      // y pisarla haría que el siguiente molde abra con la pass ajena.
      _passSqlPorMolde[nombre] = claveSql;
      final info =
          await CreateMoldeSql.moldeInfo(claveSql: claveSql, molde: nombre);
      if (info == null) {
        _add('✗ abrir: "$nombre" no está en tu SQL');
        return;
      }
      // USER abre su SQL (info+filas); el server solo abre el .mld.
      // Sin tu SQL el server no sabe qué trae el molde.
      // Sin .mld local no se rompe: los trozos vienen por rangos
      // de la nube/servidor con respaldo (remoto, ver pool en
      // fuente_rango.dart) y quedan en caché (solo lo pedido).
      MoldeAbierto? m;
      try {
        m = await MediaServer.abrir(rutaMld: info.ruta);
      } catch (_) {
        m = null;
      }
      // Remoto del molde (repo+token del índice, o gemelo HF que
      // trae la propia SQL en `ruta` o columna `hf`): pedirRango
      // lo usa solo para los trozos que la caché no tiene.
      // Hay archivo local? manda ese; si no, el gemelo HF.
      // Fuentes de rango candidatas: solo donde el molde tiene
      // respaldo. El pool (fuente_rango.dart) elige la menos llamada
      // y salta a la siguiente si esa fuente falla.
      final fuentesRango = <FuenteRango>[];
      try {
        var repo = '';
        var token = '';
        var archivo = '';
        for (final cand in [info.ruta, info.hf]) {
          if (!cand.startsWith('hf://')) continue;
          final resto = cand.substring(5);
          final i = resto.lastIndexOf('/');
          if (i > 0) {
            repo = resto.substring(0, i);
            // El nombre remoto sale de la propia URL (hash nuevo,
            // nombre legado): no depende del índice.
            archivo = resto.substring(i + 1);
            _add('· SQL apunta a HF ($repo/$archivo: sin .mld local)');
            break;
          }
        }
        final ent = datosAbrir.entrada;
        if (repo.isEmpty) repo = '${ent?['hf_repo'] ?? ''}';
        token = '${ent?['hf_token'] ?? ''}';
        if (archivo.isEmpty) {
          final hm = '${ent?['hash_mld'] ?? ''}';
          if (hm.isNotEmpty) archivo = '$hm.mld';
        }
        if (repo.isNotEmpty && token.isNotEmpty) {
          fuentesRango.add(FuenteRango(
            'huggingface',
            (molde, absoluto, largo) => PuenteHf.rangoMld(
              repo: repo,
              nombre: molde,
              start: absoluto,
              // HTTP Range inclusivo: [absoluto, absoluto+largo).
              end: absoluto + largo - 1,
              token: token,
              archivo: archivo,
            ),
          ));
          _add('· remoto HF listo ($repo: solo lo no cacheado)');
        }
      } catch (_) {}
      try {
        final teleMeta = datosAbrir.manifiestoTelegram;
        if ('${teleMeta?['modo'] ?? ''}' == 'bot') {
          final account = datosAbrir.cuentaTelegram;
          final legacy = account == null
              ? datosAbrir.botTelegramLegacy
              : (token: account.token, chatId: account.destino);
          if (legacy.token.isEmpty || legacy.chatId.isEmpty) {
            throw StateError('faltan token/destino del Bot API en index.db');
          }
          await _telegramBot.validarBot(legacy.token);
          await _telegramBot.validarDestino(
            token: legacy.token,
            chatId: '${teleMeta?['chat_id'] ?? legacy.chatId}',
          );
          final fileId = '${teleMeta?['manifest_file_id'] ?? ''}';
          if (fileId.isEmpty) {
            throw StateError('index.db no tiene file_id del hash.db');
          }
          final manifest = await _telegramLeerManifiesto(
            nombre: nombre,
            clave: claveSql,
            token: legacy.token,
            fileId: fileId,
          );
          final tamanoEsperado = (teleMeta?['mld_size'] as int?) ?? 0;
          if (tamanoEsperado > 0 && manifest.size != tamanoEsperado) {
            throw StateError('hash.db no coincide con index.db');
          }
          fuentesRango.add(FuenteRango(
            'telegram',
            (molde, absoluto, largo) => _telegramBot.leerRango(
              token: legacy.token,
              molde: molde,
              manifest: manifest,
              start: absoluto,
              length: largo,
            ),
          ));
          _add('· remoto Telegram Bot API validado; '
              'hash.db desencriptado en memoria para rangos');
        }
      } catch (e) {
        _add('⚠ remoto Bot API no disponible: $e');
      }
      // Kaggle como fuente de rango si el molde tiene respaldo ahi
      // (credenciales guardadas + entrada en kaggleSubidos).
      try {
        var cred = datosAbrir.credencialesKaggle;
        final subidos = datosAbrir.kaggleSubidos;
        final infoKaggle = subidos[nombre];
        // Donde se subio segun la SQL DEL MOLDE (respaldos): el
        // dataset puede convivir con el modelo aunque el indice
        // (que solo marca la subida) quedo en el ultimo espacio.
        var datasetSlug = '';
        var datasetCuenta = '';
        try {
          for (final r in await CreateMoldeSql.respaldosDe(
              claveSql: claveSql, molde: nombre)) {
            if (r.proveedor == 'kaggle' && r.espacio == 'dataset') {
              datasetSlug = r.destino;
              datasetCuenta = r.cuenta;
              break;
            }
          }
        } catch (_) {}
        if (datasetSlug.isEmpty &&
            infoKaggle != null &&
            infoKaggle.espacio == 'dataset') {
          datasetSlug = infoKaggle.slug;
        }
        if (datasetSlug.isNotEmpty) {
          if (datasetCuenta.isNotEmpty &&
              datasetCuenta != cred.username) {
            final cuentas =
                await Indice.cuentasNube(await _passIndice());
            for (final c in cuentas) {
              if (c.proveedor == 'kaggle' && c.destino == datasetCuenta) {
                cred = (username: c.destino, key: c.token);
                break;
              }
            }
          }
          if (cred.username.isNotEmpty && cred.key.isNotEmpty) {
            final slugDataset = datasetSlug;
            fuentesRango.add(FuenteRango(
              'kaggle',
              (molde, absoluto, largo) => _kaggle.leerRango(
                user: cred.username,
                key: cred.key,
                owner: cred.username,
                dataset: slugDataset,
                archivo: '$molde.mld',
                inicio: absoluto,
                largo: largo,
              ),
            ));
            _add('· remoto Kaggle listo (dataset: $slugDataset, '
                'cuenta $datasetCuenta, solo lo no cacheado)');
          }
        } else if (infoKaggle != null) {
          // Un modelo no se sirve por datasets/download (403):
          // no hay endpoint de rango cargado para ese espacio.
          _add('⚠ remoto Kaggle no disponible: "${infoKaggle.espacio}" '
              'no se lee por datasets/download');
        }
      } catch (e) {
        _add('⚠ remoto Kaggle no disponible: $e');
      }
      // Servidor de bloques como cuarta fuente: solo si el molde
      // esta registrado en un server ACTIVO (conectado y
      // autenticado) y el indice trae su hash_mld (asi se llama
      // el archivo en el server).
      String? avisoSinServer;
      try {
        final destinosSrv = datosAbrir.destinosServer;
        if (destinosSrv.isNotEmpty) {
          final nombresSrv = destinosSrv
              .map((d) => '${d['server'] ?? ''}')
              .where((s) => s.isNotEmpty)
              .toSet()
              .join(', ');
          final p2p = MediaBlockP2P.instancia;
          ConexionP2P? conexionSrv;
          for (final d in destinosSrv) {
            final repoSrv = '${d['server'] ?? ''}';
            for (final c in p2p.conexiones.values) {
              if (repoSrv.isNotEmpty &&
                  c.nombre == repoSrv &&
                  c.autenticado &&
                  c.conectado) {
                conexionSrv = c;
                break;
              }
            }
            if (conexionSrv != null) break;
          }
          if (conexionSrv != null) {
            final hashMldSrv = '${datosAbrir.entrada?['hash_mld'] ?? ''}';
            if (hashMldSrv.isNotEmpty) {
              final conexion = conexionSrv;
              final archivoSrv = '$hashMldSrv.mld';
              fuentesRango.add(FuenteRango(
                'servidor',
                (molde, absoluto, largo) =>
                    FuenteRangoPool.rangoDesdeServer(
                  conexion,
                  archivoSrv,
                  absoluto,
                  largo,
                ),
              ));
              _add('· remoto Servidor listo (${conexion.nombre}: '
                  '$archivoSrv, solo lo no cacheado)');
            } else {
              avisoSinServer = 'hay copia en el server "$nombresSrv" '
                  '(conectado), pero el índice no trae el hash_mld '
                  'de "$nombre" para pedirla';
            }
          }
          if (conexionSrv == null) {
            avisoSinServer = 'hay copia en el server "$nombresSrv" pero '
                'ningún server está conectado y autenticado ahora '
                '(el WS escucha en 9999 esperando al server)';
          }
        }
      } catch (e) {
        _add('⚠ remoto Servidor no disponible: $e');
      }
      // Pool: la menos llamada primero; si falla, la siguiente.
      CreateMoldeSql.remoto =
          FuenteRangoPool.remotoDe(nombre, fuentesRango, log: _add);
      if (m == null && CreateMoldeSql.remoto == null) {
        _add(avisoSinServer != null
            ? '⚠ "$nombre" no tiene .mld local utilizable: $avisoSinServer.'
            : '⚠ "$nombre" no tiene .mld local ni una copia remota configurada. '
                'Si la copia está en Telegram, restaurá el respaldo actualizado '
                'de indice.db desde Mensajes guardados; el Bot no puede buscar '
                'archivos sin los file_id guardados en ese índice.');
      }
      if (!mounted) return;
      // Recién acá, con el remoto ya configurado: filasDe() lee el
      // manifiesto MLDX y necesita saber de dónde pedir los rangos.
      final filas =
          await CreateMoldeSql.filasDe(claveSql: claveSql, molde: nombre);
      // Caché en bruto sobre la sesión (misma pass del índice).
      final TrozoCache? cache = _sesionCache.abierta
          ? TrozoCache(
              sesion: _sesionCache,
              molde: nombre,
              limiteBytes: _limiteTrozosKb * 1024)
          : null;
      final PreviaCache? pcache = _sesionCache.abierta
          ? PreviaCache(
              sesion: _sesionCache,
              molde: nombre,
              limiteBytes: _limitePreviasMb * 1024 * 1024)
          : null;
      if (cache == null) {
        _add('· sin caché (índice bloqueado: solo server)');
      }
      if (!mounted) return;
      // La RAM de previas sobrevive: se guarda la del molde que se
      // deja y se restaura la del que se abre (volver = instantáneo).
      _previasStashGuardar();
      _previasStashRestaurar(nombre);
      setState(() {
        _infoAbierta = info;
        _filas = filas;
        _filasTag = null;
        _selArchivo = null;
        _rangoInfo = '';
        _minis.limpiar();
        // Misma referencia: el visor reusa lo que el grid descifró.
        _completos.minis = _minis.minis;
        _rutaExp = const [];
        _cache = cache;
        _previaCache = pcache;
      });
      _add('✓ abierto "$nombre": ${filas.length} filas de tu SQL, '
          '${m == null ? 'sin .mld local (HF por rangos)' : 'server solo ve ${fmtBytes(m.total)} crudos'}, '
          'caché local 512KB lista');
      // v1 o v2 en el log: v2 = trae previas guardadas (.prev/).
      // OJO: `filas` las excluye (filasDe filtra NOT LIKE .prev/%),
      // así que se cuentan aparte (antes daba siempre v1).
      var conPrevias = 0;
      try {
        conPrevias = await CreateMoldeSql.previasCuantas(
            claveSql: _clave, molde: nombre);
      } catch (_) {}
      _add(conPrevias == 0
          ? '· molde v1 (sin previas guardadas: el grid no toca '
              'originales, muestra icono hasta que pidas)'
          : '· molde v2 ($conPrevias archivo(s) con previa '
              'guardada: el grid sale de RAM/disco, jamás del original)');
      // Diagnóstico: nombres repetidos (ej. video 4 veces).
      final vistos = <String>{};
      var dups = 0;
      for (final f in filas) {
        if (!vistos.add(f.nombre)) dups++;
      }
      if (dups > 0) {
        _add('⚠ $dups fila(s) duplicadas en "$nombre" '
            '(botón Quitar duplicados en Lista)');
      }
      // Prefetch EN ORDEN del nivel actual (los carriles las sacan
      // en orden y el grid se llena sin saltar grillas).
      _preFetchMinis(nombre, info, hijosDe(filas, _rutaExp).directos);
    } catch (e) {
      _add('✗ abrir: ${e is StateError ? e.message : e}');
    }
  }
}
