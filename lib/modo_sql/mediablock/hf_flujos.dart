part of '../mediablock_screen.dart';

/// Extensión de MediaBlockScreen (ver mediablock_screen.dart).
extension HfFlujosExt on _MediaBlockScreenState {
  Future<void> _nubeDeMolde(String nombre) async {
    try {
      final pass = await _passIndice();
      final ent = await Indice.entrada(pass: pass, nombre: nombre);
      if (ent == null || !mounted) return;

      final destinos =
          await Indice.destinosMolde(pass: pass, nombre: nombre);
      final manifiesto =
          await Indice.manifiestoTelegram(pass: pass, nombre: nombre);
      final repos = <String>{
        for (final d in destinos)
          if ('${d['provider']}' == 'huggingface' &&
              '${d['repo']}'.isNotEmpty)
            '${d['repo']}',
      };
      final repoAnterior = '${ent['hf_repo'] ?? ''}';
      if (repos.isEmpty && repoAnterior.isNotEmpty) repos.add(repoAnterior);

      var hashMld = '${ent['hash_mld'] ?? ''}';
      final mldRuta = '${ent['mld_ruta'] ?? ''}';
      final tieneTelegram = '${manifiesto?['modo'] ?? ''}' == 'bot';
      if (hashMld.isEmpty && tieneTelegram && await File(mldRuta).exists()) {
        hashMld = await ShakeXorMolde.hashManifiestoArchivo(mldRuta);
      }
      final hashSql = '${ent['hash_sql'] ?? ''}';

      final accountId = '${manifiesto?['account_id'] ?? ''}';
      final cuentaTelegram = accountId.isEmpty
          ? null
          : await Indice.cuentaNube(pass: pass, id: accountId);
      final chatId = '${manifiesto?['chat_id'] ?? ''}';

      if (!mounted) return;
      final accion = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Nube de "$nombre"'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Hugging Face',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  if (repos.isEmpty)
                    const Text('Sin respaldo HF registrado.')
                  else
                    for (final repo in repos)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '$repo\n'
                          'MLD: ${hashMld.isEmpty ? '(hash pendiente)' : '$hashMld.mld'}\n'
                          'SQL: ${hashSql.isEmpty ? '(hash pendiente)' : '$hashSql.sql'}',
                        ),
                      ),
                  const SizedBox(height: 14),
                  const Text('Telegram Bot',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  if (!tieneTelegram)
                    const Text('Sin respaldo Telegram registrado.')
                  else
                    Text(
                      '${cuentaTelegram?.nombre ?? 'Cuenta no disponible'}'
                      '${chatId.isEmpty ? '' : ' · chat $chatId'}\n'
                      'Archivos: ${hashMld.isEmpty ? '(hash no disponible)' : '$hashMld.mld (partes), $hashMld.hash.db, $hashMld.sql.db'}',
                    ),
                  const SizedBox(height: 14),
                  const Text('Servidor de bloques',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  if (destinos.every((d) => '${d['provider']}' != 'p2p_server'))
                    const Text('Sin copia en servidor.')
                  else
                    for (final d in destinos)
                      if ('${d['provider']}' == 'p2p_server')
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${d['repo'] ?? 'server'} · '
                            '${((d['mld_size'] as num?) ?? 0) ~/ 1024} KB mld'
                            '${((d['sql_size'] as num?) ?? 0) > 0 ? ' + sql' : ''}',
                          ),
                        ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => Navigator.pop(ctx, 'cuenta'),
                        icon: const Icon(Icons.manage_accounts_outlined),
                        label: const Text('Agregar cuenta'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => Navigator.pop(ctx, 'hf'),
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: const Text('Subir a HF'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => Navigator.pop(ctx, 'telegram'),
                        icon: const Icon(Icons.send_outlined),
                        label: const Text('Subir a Telegram'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => Navigator.pop(ctx, 'p2p'),
                        icon: const Icon(Icons.dns_outlined),
                        label: const Text('Enviar a servidor'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => Navigator.pop(ctx, 'kaggle'),
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: const Text('Kaggle'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      switch (accion) {
        case 'cuenta':
          await _crearCuentaNube();
          if (mounted) await _nubeDeMolde(nombre);
          break;
        case 'hf':
          await _subirMoldeHfDesdeNube(nombre);
          break;
        case 'telegram':
          await _subirMoldeTelegramDesdeNube(nombre);
          break;
        case 'p2p':
          await _subirMoldeP2PDesdeNube(nombre);
          break;
        case 'kaggle':
          await _kaggleElegirYSubir(nombre);
          break;
      }
    } catch (e) {
      _add('✗ consultar respaldos de "$nombre": $e');
    }
  }

  Future<void> _subirMoldeHfDesdeNube(String nombre) async {
    if (_hfOcupado) return;
    final cuenta =
        await _elegirCuentaNube('huggingface', nombres: [nombre]);
    if (cuenta == null || !mounted) return;
    setState(() => _hfOcupado = true);
    try {
      final passIndice = await _passIndice();
      final ent = await Indice.entrada(pass: passIndice, nombre: nombre);
      if (ent == null) throw StateError('"$nombre" no está en el índice');
      var claveSql = _passSqlPorMolde[nombre] ?? '${ent['pass_sql'] ?? ''}';
      if (claveSql.isEmpty && _infoAbierta?.nombre == nombre) {
        claveSql = _clave;
      }
      if (claveSql.isEmpty) {
        throw StateError('falta la clave SQL de "$nombre" guardada en el índice');
      }
      await Indice.guardarHf(
        pass: passIndice,
        nombre: nombre,
        hfRepo: cuenta.destino,
        hfToken: cuenta.token,
      );
      await _puenteHf.subirMolde(
        passIndice: passIndice,
        claveSql: claveSql,
        nombre: nombre,
        conIndice: false,
        log: _add,
      );
      _add('✓ "$nombre" subido a ${cuenta.nombre} (${cuenta.destino})');
      await _refrescarMoldes();
    } catch (e) {
      _add('✗ subir "$nombre" a HF: $e');
    } finally {
      if (mounted) setState(() => _hfOcupado = false);
    }
  }

  Future<void> _subirMoldeTelegramDesdeNube(String nombre) async {
    if (_telegramBotOcupado) return;
    final destino = await _elegirDestinoTelegram(nombres: [nombre]);
    if (destino == null || !mounted) return;
    if (destino.chatId.isEmpty) {
      _add('✗ Telegram: la cuenta elegida no tiene un chat de destino');
      return;
    }
    setState(() => _telegramBotOcupado = true);
    try {
      await _telegramBotSubirUnMolde(
        nombre: nombre,
        passIndice: await _passIndice(),
        accountId: destino.cuenta.id,
        token: destino.cuenta.token,
        chatId: destino.chatId,
        threadId: destino.threadId,
        topicTexto: destino.topicTexto,
      );
      await _refrescarMoldes();
    } catch (e) {
      _add('✗ subir "$nombre" a Telegram: $e');
    } finally {
      if (mounted) setState(() => _telegramBotOcupado = false);
    }
  }

  /// Sube los seleccionados (cada uno a SU repo; por hash salta
  /// lo que ya está arriba). Log por molde + resumen.
  Future<void> _subirSeleccionados() async {
    if (_hfOcupado || _selSubir.isEmpty) return;
    final nombres = _selSubir.toList()..sort();
    final cuenta = await _elegirCuentaNube('huggingface', nombres: nombres);
    if (cuenta == null || !mounted) return;
    setState(() => _hfOcupado = true);
    try {
      for (final nombre in nombres) {
        await Indice.guardarHf(
          pass: await _passIndice(),
          nombre: nombre,
          hfRepo: cuenta.destino,
          hfToken: cuenta.token,
        );
      }
      final r = await _puenteHf.subirSeleccionados(
        passIndice: await _passIndice(),
        claveSql: _clave,
        nombres: nombres,
        conIndice: false,
        log: _add,
      );
      _add('✓ subida selección: ${r.subidos} subido(s), '
          '${r.saltados} ya estaban');
      if (mounted && r.completados.isNotEmpty) {
        setState(() => _selSubir.removeAll(r.completados));
      }
      await _refrescarMoldes();
    } catch (e) {
      _add('✗ subir selección: $e');
    } finally {
      if (mounted) setState(() => _hfOcupado = false);
    }
  }

  /// HF de un molde SIN abrirlo (repo+token para poder bajarlo).
  /// Rompe el círculo: sin token no baja, sin abrir no había dónde
  /// ponerlo.
  Future<void> _hfDeMolde(String nombre) async {
    final ent = await Indice.entrada(pass: await _passIndice(), nombre: nombre);
    if (ent == null || !mounted) return;
    final repoCtrl = TextEditingController(text: '${ent['hf_repo'] ?? ''}');
    final tokCtrl = TextEditingController(text: '${ent['hf_token'] ?? ''}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('HF de "$nombre"'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: repoCtrl,
                decoration: const InputDecoration(
                    labelText: 'repo dir/user', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: tokCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                    labelText: 'token (write para subir)',
                    border: OutlineInputBorder()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Guardar')),
        ],
      ),
    );
    final repo = repoCtrl.text.trim();
    final tok = tokCtrl.text.trim();
    repoCtrl.dispose();
    tokCtrl.dispose();
    if (ok != true || !mounted) return;
    try {
      await Indice.guardarHf(
        pass: await _passIndice(),
        nombre: nombre,
        hfRepo: repo,
        hfToken: tok,
      );
      _add('✓ HF de "$nombre" guardado (sin abrir)');
      await _refrescarMoldes();
    } catch (e) {
      _add('✗ HF guardar: $e');
    }
  }

  /// HF: sube .mld + SQL del molde abierto. El índice se respalda
  /// por separado y solo cuando el usuario lo pide.
  Future<void> _hfSubir() async {
    if (_hfOcupado) return;
    final m = _infoAbierta?.nombre;
    if (m == null) {
      _add('· HF: abrí un molde primero');
      return;
    }
    final cuenta = await _elegirCuentaNube('huggingface');
    if (cuenta == null || !mounted) return;
    setState(() => _hfOcupado = true);
    try {
      await Indice.guardarHf(
        pass: await _passIndice(),
        nombre: m,
        hfRepo: cuenta.destino,
        hfToken: cuenta.token,
      );
      await _puenteHf.subirMolde(
        passIndice: await _passIndice(),
        claveSql: _clave,
        nombre: m,
        conIndice: false,
        log: _add,
      );
      if (mounted) setState(() {});
    } catch (e) {
      _add('✗ HF subir: $e');
    } finally {
      if (mounted) setState(() => _hfOcupado = false);
    }
  }

  /// HF: baja la SQL entera si falta y abre el molde.
  /// El .mld nunca se baja: se consulta por rangos.
  Future<void> _hfBajarSql() async {
    if (_hfOcupado) return;
    final m = _infoAbierta?.nombre;
    if (m == null) {
      _add('· abrí el molde que querés recuperar desde Hugging Face');
      return;
    }
    setState(() => _hfOcupado = true);
    try {
      final ruta = await _puenteHf.bajarSql(
        passIndice: await _passIndice(),
        nombre: m,
      );
      _add('✓ SQL en $ruta');
      if (_infoAbierta == null && mounted) {
        await _abrirMolde(m);
      }
    } catch (e) {
      _add('✗ HF bajar SQL: $e');
    } finally {
      if (mounted) setState(() => _hfOcupado = false);
    }
  }

  /// (a) Sube SOLO el índice al repo guardado con "Guardar HF índice".
  /// Usa únicamente el destino propio guardado del índice (nunca el
  /// del molde): primero Guardar, después Subir.
  Future<void> _hfSubirIndice() async {
    if (_hfOcupado) return;
    setState(() => _hfOcupado = true);
    try {
      final pass = await _passIndice();
      final propio = await Indice.hfIndice(pass);
      await _puenteHf.subirIndice(
        passIndice: pass,
        repo: propio.repo,
        token: propio.token,
        log: _add,
      );
      if (mounted) setState(() {});
    } catch (e) {
      _add('✗ HF subir índice: $e');
    } finally {
      if (mounted) setState(() => _hfOcupado = false);
    }
  }

  /// (b) Baja SOLO el índice del repo que digas (diálogo, prellena
  /// con el guardado; token vacío = público). Reemplaza el local con
  /// respaldo; el bajado abre con SU clave, no con la tuya.
  Future<void> _hfBajarIndice() async {
    if (_hfOcupado) return;
    var propio = (repo: '', token: '');
    try {
      propio = await Indice.hfIndice(await _passIndice());
    } catch (_) {}
    // Los campos propios del índice mandan; lo guardado es respaldo.
    final repoCtrl = TextEditingController(
        text: _hfIndiceRepoCtrl.text.trim().isNotEmpty
            ? _hfIndiceRepoCtrl.text.trim()
            : propio.repo);
    final tokCtrl = TextEditingController(
        text: _hfIndiceTokenCtrl.text.trim().isNotEmpty
            ? _hfIndiceTokenCtrl.text.trim()
            : propio.token);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bajar índice'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: repoCtrl,
                decoration: const InputDecoration(
                    labelText: 'repo dir/user del ÍNDICE',
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: tokCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                    labelText: 'token (vacío = público)',
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              const Text(
                  'Reemplaza tu índice local (se respalda como .bak). '
                  'El bajado abre con SU clave, no con la tuya.',
                  style: TextStyle(fontSize: 12)),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Bajar')),
        ],
      ),
    );
    final repo = repoCtrl.text.trim();
    final tok = tokCtrl.text.trim();
    repoCtrl.dispose();
    tokCtrl.dispose();
    if (ok != true || !mounted) return;
    setState(() => _hfOcupado = true);
    try {
      await _puenteHf.bajarIndice(repo: repo, token: tok, log: _add);
      // Los campos propios reflejan de dónde vino este índice.
      if (mounted) {
        setState(() {
          _hfIndiceRepoCtrl.text = repo;
          _hfIndiceTokenCtrl.text = tok;
        });
      }
      try {
        await _refrescarMoldes();
      } catch (e) {
        _add('· el índice nuevo pide SU clave: $e');
      }
      if (mounted) setState(() {});
    } catch (e) {
      _add('✗ HF bajar índice: $e');
    } finally {
      if (mounted) setState(() => _hfOcupado = false);
    }
  }

  Future<void> _telegramBotSubirMolde() async {
    final nombres = _selSubir.toList()..sort();
    if (nombres.isEmpty) {
      _add('· seleccioná los moldes que querés subir');
      return;
    }
    final seleccionados = _selSubir.toSet();
    final destino = await _elegirDestinoTelegram(nombres: nombres);
    if (destino == null || !mounted) return;
    if (destino.chatId.isEmpty) {
      _add('✗ Telegram: sin chat (poné tu chat en Cuentas o un ID de grupo)');
      return;
    }
    if (_telegramBotOcupado) return;
    setState(() => _telegramBotOcupado = true);
    try {
      final passIndice = await _passIndice();
      var exitos = 0;
      final subidos = <String>{};
      for (final nombre in nombres) {
        try {
          await _telegramBotSubirUnMolde(
            nombre: nombre,
            passIndice: passIndice,
            accountId: destino.cuenta.id,
            token: destino.cuenta.token,
            chatId: destino.chatId,
            threadId: destino.threadId,
            topicTexto: destino.topicTexto,
          );
          exitos++;
          subidos.add(nombre);
        } catch (e) {
          _add('✗ Telegram "$nombre": $e');
        }
      }
      _add('· Telegram: $exitos/${nombres.length} molde(s) subido(s)');
      if (seleccionados.isNotEmpty && subidos.isNotEmpty && mounted) {
        setState(() => _selSubir.removeAll(subidos));
      }
      if (exitos > 0) {
        await _refrescarMoldes();
        _add('· index.db local actualizado; sus respaldos en HF y Telegram '
            'siguen siendo manuales e independientes');
      }
    } catch (e) {
      _add('✗ subir molde por Bot API: $e');
    } finally {
      if (mounted) setState(() => _telegramBotOcupado = false);
    }
  }

  Future<void> _telegramBotSubirUnMolde({
    required String nombre,
    required String passIndice,
    required String accountId,
    required String token,
    required String chatId,
    int? threadId,
    String topicTexto = '',
  }) async {
    final ent = await Indice.entrada(pass: passIndice, nombre: nombre);
    if (ent == null) throw StateError('"$nombre" no está en indice.db');
    var claveSql = _passSqlPorMolde[nombre] ?? '${ent['pass_sql'] ?? ''}';
    if (claveSql.isEmpty && _infoAbierta?.nombre == nombre) {
      claveSql = _clave;
    }
    if (claveSql.isEmpty) {
      throw StateError('falta la clave SQL de "$nombre" guardada en indice.db');
    }

    final rutaMld = '${ent['mld_ruta'] ?? ''}';
    final archivoMld = File(rutaMld);
    if (!await archivoMld.exists()) {
      throw StateError('no hay .mld local para subir: $rutaMld');
    }
    // Igual que HF: el nombre remoto sale del hash del manifiesto,
    // no del nombre legado del molde.
    final hashRemoto = await ShakeXorMolde.hashManifiestoArchivo(rutaMld);
    if (hashRemoto.isEmpty) {
      throw StateError('no se pudo calcular el hash del molde');
    }
    final rutaSql = '${ent['db_ruta'] ?? ''}';
    final archivoSql = File(rutaSql);
    if (!await archivoSql.exists()) {
      throw StateError('no existe la SQL cifrada: $rutaSql');
    }
    final sqlSize = await archivoSql.length();
    if (sqlSize <= 0 || sqlSize >= 20 * 1000 * 1000) {
      throw StateError(
        'la SQL cifrada debe pesar menos de 20 MB para descargarla con Bot API',
      );
    }
    final cajaSql = CajaSql();
    try {
      await cajaSql.abrirRuta(rutaSql, clave: claveSql);
    } finally {
      cajaSql.cerrar();
    }
    final hashMld = await HuggingFace.sha256Archivo(rutaMld);
    final hashSql = await HuggingFace.sha256Archivo(rutaSql);

    _add('· subiendo "$hashRemoto.mld" en partes de 19 MB; '
        'el archivo ya está cifrado');
    var ultimoProgreso = -1;
    void progreso(int subidos, int total) {
      final porcentaje = (100 * subidos / total).floor();
      if (porcentaje ~/ 10 != ultimoProgreso ~/ 10) {
        ultimoProgreso = porcentaje;
        _add('· Bot API "$nombre": $porcentaje%');
      }
    }

    final topic = topicTexto.trim();
    final topicNumerico = int.tryParse(topic);
    var thread = threadId ?? topicNumerico;
    final nombreTopic =
        topic.isNotEmpty && topicNumerico == null ? topic : 'MediaBlock $nombre';

    late final TelegramMldManifest manifest;
    Future<TelegramMldManifest> subir(int? hilo) => _telegramBot.subirMolde(
          token: token,
          chatId: chatId,
          ruta: rutaMld,
          prefijo: hashRemoto,
          messageThreadId: hilo,
          progreso: progreso,
        );

    try {
      manifest = await subir(thread);
    } catch (e) {
      if (topic.isEmpty && thread == null) rethrow;
      // El topic puede no existir: se crea con el nombre pedido y reintenta.
      try {
        thread = await _telegramBot.crearTopic(
          token: token,
          chatId: chatId,
          nombre: nombreTopic,
        );
        _add('· topic "$nombreTopic" creado ($thread)');
        manifest = await subir(thread);
      } catch (e2) {
        // Si no se pudo crear ni usar: avisa y sube al general.
        _add('⚠ topic "$nombreTopic" falló: $e2; se sube al general');
        thread = null;
        manifest = await subir(null);
      }
    }
    final subidaSql = await _telegramBot.subirArchivo(
      token: token,
      chatId: chatId,
      ruta: rutaSql,
      nombre: '$hashRemoto.sql.db',
      messageThreadId: thread,
    );
    if (subidaSql.size != sqlSize) {
      throw StateError('Telegram guardó una SQL con tamaño inesperado');
    }
    final completo = TelegramMldManifest(
      size: manifest.size,
      parts: manifest.parts,
      sha256: hashMld,
      sql: TelegramUploadedFile(
        fileId: subidaSql.fileId,
        messageId: subidaSql.messageId,
        size: subidaSql.size,
        sha256: hashSql,
      ),
      messageThreadId: thread,
    );
    final rutaManifiesto = await TelegramMldManifestStore.crear(
      nombre: nombre,
      clave: claveSql,
      manifest: completo,
    );
    final subidaManifiesto = await _telegramBot.subirArchivo(
      token: token,
      chatId: chatId,
      ruta: rutaManifiesto.path,
      nombre: '$hashRemoto.hash.db',
      messageThreadId: thread,
    );
    await Indice.guardarManifiestoTelegram(
      pass: passIndice,
      nombre: nombre,
      accountId: accountId,
      chatId: chatId,
      fileId: subidaManifiesto.fileId,
      messageThreadId: thread,
    );
    _add('✓ "$nombre": .mld en ${manifest.parts.length} partes, SQL cifrada '
        'y hash.db con sus IDs; indice.db guarda solo el puntero al hash.db');
  }

  Future<void> _telegramBotRestaurarSeleccion() async {
    final nombres = _selSubir.toList()..sort();
    if (nombres.isEmpty) {
      _add('· seleccioná los moldes que querés recuperar');
      return;
    }
    if (!mounted || _telegramBotOcupado) return;
    setState(() => _telegramBotOcupado = true);
    try {
      final passIndice = await _passIndice();
      var recuperados = 0;
      for (final nombre in nombres) {
        try {
          await _telegramBotRestaurarUno(
            nombre: nombre,
            passIndice: passIndice,
          );
          recuperados++;
        } catch (e) {
          _add('✗ recuperar "$nombre" de Telegram: $e');
        }
      }
      _add('· Telegram: $recuperados/${nombres.length} molde(s) recuperado(s)');
      if (recuperados > 0) await _refrescarMoldes();
    } catch (e) {
      _add('✗ recuperar selección de Telegram: $e');
    } finally {
      if (mounted) setState(() => _telegramBotOcupado = false);
    }
  }

  Future<void> _telegramBotRestaurarUno({
    required String nombre,
    required String passIndice,
  }) async {
    final ent = await Indice.entrada(pass: passIndice, nombre: nombre);
    if (ent == null) throw StateError('"$nombre" no está en indice.db');
    final meta = await Indice.manifiestoTelegram(
      pass: passIndice,
      nombre: nombre,
    );
    if ('${meta?['modo'] ?? ''}' != 'bot') {
      throw StateError('indice.db no tiene un respaldo Bot API de "$nombre"');
    }
    final accountId = '${meta?['account_id'] ?? ''}';
    final account = accountId.isEmpty
        ? null
        : await Indice.cuentaNube(pass: passIndice, id: accountId);
    final config = account == null
        ? await Indice.botTelegram(passIndice)
        : (token: account.token, chatId: account.destino);
    if (config.token.isEmpty) {
      throw StateError(
        'no está la cuenta Telegram que subió "$nombre"; '
        'restaurá el indice.db correcto o volvé a registrar esa cuenta',
      );
    }
    var claveSql = _passSqlPorMolde[nombre] ?? '${ent['pass_sql'] ?? ''}';
    if (claveSql.isEmpty && _infoAbierta?.nombre == nombre) {
      claveSql = _clave;
    }
    if (claveSql.isEmpty) {
      throw StateError('falta la clave SQL de "$nombre" guardada en indice.db');
    }
    final manifestFileId = '${meta?['manifest_file_id'] ?? ''}';
    if (manifestFileId.isEmpty) {
      throw StateError('indice.db no tiene el puntero al hash.db de "$nombre"');
    }
    final tempDir = await Directory.systemTemp.createTemp('tg_mld_restore_');
    try {
      final manifest = await _telegramLeerManifiesto(
        nombre: nombre,
        clave: claveSql,
        token: config.token,
        fileId: manifestFileId,
      );
      final legacyMldSize = (meta?['mld_size'] as int?) ?? 0;
      if (legacyMldSize > 0 && manifest.size != legacyMldSize) {
        throw StateError('hash.db no coincide con indice.db');
      }

      final rutaSqlIndice = '${ent['db_ruta'] ?? ''}';
      final sqlDestino = rutaSqlIndice.isNotEmpty
          ? File(rutaSqlIndice)
          : File(await CreateMoldeSql.rutaDbPropia(nombre));
      if (await sqlDestino.exists()) {
        final sqlLocal = CajaSql();
        try {
          await sqlLocal.abrirRuta(sqlDestino.path, clave: claveSql);
        } finally {
          sqlLocal.cerrar();
        }
      } else {
        final sqlFileId = manifest.sql?.fileId.isNotEmpty == true
            ? manifest.sql!.fileId
            : '${meta?['sql_file_id'] ?? ''}';
        if (sqlFileId.isEmpty) {
          throw StateError(
            'hash.db no contiene la referencia a la SQL de "$nombre"',
          );
        }
        final sqlTemporal = File(
          '${tempDir.path}${Platform.pathSeparator}$nombre.sql.db',
        );
        await _telegramBot.descargarArchivo(
          token: config.token,
          fileId: sqlFileId,
          destination: sqlTemporal,
        );
        final sqlSize = manifest.sql?.size ??
            ((meta?['sql_size'] as int?) ?? 0);
        if (sqlSize > 0 && await sqlTemporal.length() != sqlSize) {
          throw StateError('SQL descargada incompleta para "$nombre"');
        }
        final expectedSqlHash = manifest.sql?.sha256 ?? '';
        if (expectedSqlHash.isNotEmpty &&
            await HuggingFace.sha256Archivo(sqlTemporal.path) !=
                expectedSqlHash) {
          throw StateError('Hash SHA-256 de la SQL incorrecto');
        }
        final sqlRemota = CajaSql();
        try {
          await sqlRemota.abrirRuta(sqlTemporal.path, clave: claveSql);
        } finally {
          sqlRemota.cerrar();
        }
        await sqlDestino.parent.create(recursive: true);
        await sqlTemporal.copy(sqlDestino.path);
        await Indice.actualizarRutas(
          pass: passIndice,
          nombre: nombre,
          dbRuta: sqlDestino.path,
          mldRuta: '${ent['mld_ruta'] ?? ''}',
        );
        _add('✓ SQL de "$nombre" recuperada y validada; ahora se descarga '
            'el molde');
      }

      final rutaIndice = '${ent['mld_ruta'] ?? ''}';
      final destino = rutaIndice.isNotEmpty
          ? File(rutaIndice)
          : await MediaBase.archivoMolde(nombre);
      if (!await destino.exists()) {
        await _telegramBot.restaurarMolde(
          token: config.token,
          manifest: manifest,
          destination: destino,
        );
      } else if (await destino.length() != manifest.size) {
        throw StateError(
          'ya existe un .mld distinto en ${destino.path}; no se sobrescribió',
        );
      }
      if (manifest.sha256.isNotEmpty &&
          await HuggingFace.sha256Archivo(destino.path) != manifest.sha256) {
        await destino.delete();
        throw StateError('Hash SHA-256 del molde incorrecto');
      }
      await Indice.actualizarRutas(
        pass: passIndice,
        nombre: nombre,
        dbRuta: sqlDestino.path,
        mldRuta: destino.path,
      );
      _add('✓ "$nombre" recuperado desde Telegram (SQL + '
          '${fmtBytes(manifest.size)} de .mld)');
    } finally {
      await tempDir.delete(recursive: true);
    }
  }

  Future<TelegramMldManifest> _telegramLeerManifiesto({
    required String nombre,
    required String clave,
    required String token,
    required String fileId,
  }) async {
    final tempDir = await Directory.systemTemp.createTemp('tg_manifest_');
    try {
      final file =
          File('${tempDir.path}${Platform.pathSeparator}$nombre.hash.db');
      await _telegramBot.descargarArchivo(
        token: token,
        fileId: fileId,
        destination: file,
      );
      return await TelegramMldManifestStore.leer(
        ruta: file.path,
        clave: clave,
      );
    } finally {
      await tempDir.delete(recursive: true);
    }
  }

  /// Baja el molde completo (todas las partes del .mld) y su SQL
  /// cifrada desde Telegram, y los deja en disco como copia local.
  Future<void> _telegramBajarTodoLocal({required String nombre}) async {
    final pi = await _passIndice();
    final ent = await Indice.entrada(pass: pi, nombre: nombre);
    if (ent == null) throw StateError('"$nombre" no está en indice.db');
    var claveSql = _passSqlPorMolde[nombre] ?? '${ent['pass_sql'] ?? ''}';
    if (claveSql.isEmpty) {
      throw StateError('falta la clave SQL de "$nombre" en indice.db');
    }
    final teleMeta = await Indice.manifiestoTelegram(pass: pi, nombre: nombre);
    if (teleMeta == null || '${teleMeta['modo'] ?? ''}' != 'bot') {
      throw StateError('"$nombre" no tiene copia en Telegram');
    }
    final accountId = '${teleMeta['account_id'] ?? ''}';
    final account = accountId.isEmpty
        ? null
        : await Indice.cuentaNube(pass: pi, id: accountId);
    final config = account == null
        ? await Indice.botTelegram(pi)
        : (token: account.token, chatId: account.destino);
    if (config.token.isEmpty) {
      throw StateError('falta token del Bot API en index.db');
    }
    final fileId = '${teleMeta['manifest_file_id'] ?? ''}';
    if (fileId.isEmpty) {
      throw StateError('index.db no tiene file_id del hash.db');
    }
    final manifest = await _telegramLeerManifiesto(
      nombre: nombre,
      clave: claveSql,
      token: config.token,
      fileId: fileId,
    );

    final mld = await MediaBase.archivoMolde(nombre);
    await mld.parent.create(recursive: true);
    final temporalMld = File('${mld.path}.bajando');
    final sink = temporalMld.openWrite();
    var bytes = 0;
    try {
      final partes = [...manifest.parts]
        ..sort((a, b) => a.offset.compareTo(b.offset));
      for (final p in partes) {
        final tmp = File(
            '${Directory.systemTemp.path}/tg_local_${p.offset}_'
            '${DateTime.now().microsecondsSinceEpoch}.part');
        try {
          await _telegramBot.descargarArchivo(
            token: config.token,
            fileId: p.fileId,
            destination: tmp,
          );
          final datos = await tmp.readAsBytes();
          if (datos.length != p.length) {
            throw StateError('parte incompleta (${datos.length}/${p.length})');
          }
          sink.add(datos);
          bytes += datos.length;
          _add('· bajando "$nombre": $bytes/${manifest.size} bytes');
        } finally {
          if (await tmp.exists()) await tmp.delete();
        }
      }
    } finally {
      await sink.close();
    }
    if (bytes != manifest.size) {
      await temporalMld.delete();
      throw StateError('molde incompleto ($bytes/${manifest.size})');
    }
    if (await mld.exists()) {
      await mld.copy('${mld.path}.bak_${DateTime.now().millisecondsSinceEpoch}');
      await mld.delete();
    }
    await temporalMld.rename(mld.path);

    final sqlId = manifest.sql?.fileId ?? '${teleMeta['sql_file_id'] ?? ''}';
    if (sqlId.isEmpty) {
      throw StateError('hash.db no trae la referencia a la SQL');
    }
    final sqlDest = await CreateMoldeSql.rutaDbPropia(nombre);
    await File(sqlDest).parent.create(recursive: true);
    final sqlTmp = File('${sqlDest}.bajando');
    await _telegramBot.descargarArchivo(
      token: config.token,
      fileId: sqlId,
      destination: sqlTmp,
    );
    if (await File(sqlDest).exists()) {
      await File(sqlDest)
          .copy('$sqlDest.bak_${DateTime.now().millisecondsSinceEpoch}');
      await File(sqlDest).delete();
    }
    await sqlTmp.rename(sqlDest);

    await Indice.actualizarRutas(
      pass: pi,
      nombre: nombre,
      dbRuta: sqlDest,
      mldRuta: mld.path,
    );
    _add('✓ "$nombre" descargado a local (.mld + SQL cifrada)');
  }

  /// Sube el .mld y la SQL del molde al servidor P2P por hash, y lo
  /// registra como destino `p2p_server` en el índice.
  Future<void> _subirMoldeP2PDesdeNube(String nombre) async {
    final p2p = MediaBlockP2P.instancia;
    // Varias conexiones: elegir a cuál mandar.
    if (p2p.conexiones.length > 1) {
      final elegida = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Enviar a qué servidor'),
          content: SizedBox(
            width: 420,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final c in p2p.conexiones.values)
                  ListTile(
                    dense: true,
                    leading: Icon(c.conectado
                        ? Icons.link_rounded
                        : Icons.link_off_rounded),
                    title: Text(c.nombre.isNotEmpty ? c.nombre : c.clave),
                    subtitle: Text(
                        c.autenticado ? 'autenticado' : 'sin autenticar'),
                    onTap: () => Navigator.pop(ctx, c.clave),
                  ),
              ],
            ),
          ),
        ),
      );
      if (elegida == null) return;
      p2p.activaId = elegida;
    }
    if (!p2p.autenticado) {
      _add(p2p.conectado
          ? '✗ servidor conectado pero sin PIN: entrá a Mi servidor de '
              'bloques y tocá Entrar'
          : '✗ servidor no conectado: entrá a Mi servidor de bloques');
      return;
    }
    try {
      final pass = await _passIndice();
      final ent = await Indice.entrada(pass: pass, nombre: nombre);
      final mld = await MediaBase.archivoMolde(nombre);
      if (!await mld.exists()) {
        throw StateError('no hay .mld local de "$nombre"');
      }
      var hashMld = '${ent?['hash_mld'] ?? ''}';
      if (hashMld.isEmpty) {
        hashMld = await ShakeXorMolde.hashManifiestoArchivo(mld.path);
      }
      if (hashMld.isEmpty) {
        throw StateError('no se pudo calcular el hash del .mld');
      }
      var hashSql = '${ent?['hash_sql'] ?? ''}';
      _add('· servidor: subiendo $hashMld.mld '
          '(${(await mld.length()) ~/ 1024} KB)…');
      await p2p.subirArchivo('$hashMld.mld', mld);
      var sqlSize = 0;
      // Ruta real del SQL del molde (Download o soporte): no reconstruirla
      // a mano, o en algunos equipos no se encuentra y no se sube.
      final sql = File(await CreateMoldeSql.rutaDbPropia(nombre));
      if (await sql.exists()) {
        // Sin hash registrado se calcula del propio .db.
        if (hashSql.isEmpty) {
          hashSql = await ShakeXorMolde.sha256Archivo(sql.path);
        }
        sqlSize = await sql.length();
        _add('· servidor: subiendo $hashSql.db '
            '(${sqlSize ~/ 1024} KB)…');
        await p2p.subirArchivo('$hashSql.db', sql);
      }
      await Indice.guardarDestino(
        pass: pass,
        nombre: nombre,
        provider: 'p2p_server',
        // El server se define por su nombre/etiqueta, no por su hash:
        // account_id = nombre del server (cada server, su fila).
        accountId: p2p.nombreServidor.isEmpty
            ? 'server'
            : p2p.nombreServidor,
        repo: '',
        mldSize: await mld.length(),
        sqlSize: sqlSize,
      );
      _add('✓ "$nombre" subido al servidor');
    } catch (e) {
      _add('✗ subir a servidor: $e');
    }
  }

  /// Baja el molde + su SQL desde el server que lo tiene registrado en
  /// el índice (los servers se definen por su nombre/etiqueta).
  Future<void> _bajarDeServidorLocal(String nombre) async {
    final p2p = MediaBlockP2P.instancia;
    try {
      final pass = await _passIndice();
      final destinos = await Indice.destinosMolde(
          pass: pass, nombre: nombre, provider: 'p2p_server');
      if (destinos.isEmpty) {
        _add('✗ "$nombre": ningún server lo tiene registrado');
        return;
      }
      Map<String, dynamic>? elegido;
      ConexionP2P? conexion;
      for (final d in destinos) {
        final repoSrv = '${d['repo'] ?? ''}'.isNotEmpty
            ? '${d['repo']}'
            : '${d['account_id'] ?? ''}';
        for (final c in p2p.conexiones.values) {
          if (repoSrv.isNotEmpty && c.nombre == repoSrv && c.autenticado) {
            elegido = d;
            conexion = c;
            break;
          }
        }
        if (conexion != null) break;
      }
      elegido ??= destinos.first;
      final repoSrv = '${elegido['repo'] ?? ''}'.isNotEmpty
          ? '${elegido['repo']}'
          : '${elegido['account_id'] ?? ''}';
      if (conexion == null) {
        _add('· "$nombre" solo lo tiene el server "$repoSrv": '
            'ponelo en línea');
        if (mounted) {
          Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => const ServidorP2PScreen()));
        }
        return;
      }
      p2p.activaId = conexion.clave;
      final ent = await Indice.entrada(pass: pass, nombre: nombre);
      final hashMld = '${ent?['hash_mld'] ?? ''}';
      final hashSql = '${ent?['hash_sql'] ?? ''}';
      if (hashMld.isEmpty) throw StateError('sin hash_mld en el índice');
      final mld = await MediaBase.archivoMolde(nombre);
      _add('· servidor "$repoSrv": bajando $hashMld.mld por rangos…');
      await p2p.bajarArchivo('$hashMld.mld', mld);
      if (hashSql.isNotEmpty) {
        final sql = File(await CreateMoldeSql.rutaDbPropia(nombre));
        _add('· servidor "$repoSrv": bajando $hashSql.db por rangos…');
        await p2p.bajarArchivo('$hashSql.db', sql);
      }
      _add('✓ "$nombre" bajado del server "$repoSrv"');
      if (mounted) setState(() {});
    } catch (e) {
      _add('✗ bajar de server: $e');
    }
  }

  /// Sube el `.mld` de un molde a Kaggle como dataset privado.
  /// El nombre remoto se deriva del molde; si el dataset ya existe
  /// se crea una versión nueva, si no se crea el dataset.
  /// Kaggle en dos pasos: cuenta primero, después espacio (dataset/modelo).
  Future<void> _kaggleElegirYSubir(String nombre) async {
    final cuenta = await _elegirCuentaNube('kaggle', nombres: [nombre]);
    if (cuenta == null || !mounted) return;
    ({int datasets, int modelos})? espacio;
    try {
      espacio = await _kaggle.espacioUsado(
          token: cuenta.token, owner: cuenta.destino);
    } catch (_) {}
    if (!mounted) return;
    // Decimal (1000), igual que la cuota de Kaggle: 200 GB, no GiB.
    String fmt(int b) {
      if (b < 1000 * 1000) return '${(b / 1000).toStringAsFixed(0)} KB';
      if (b < 1000 * 1000 * 1000) {
        return '${(b / (1000 * 1000)).toStringAsFixed(1)} MB';
      }
      return '${(b / (1000 * 1000 * 1000)).toStringAsFixed(2)} GB';
    }

    String txt(int usado) {
      final libre = KaggleService.cuotaPorEspacio - usado;
      return 'usado ${fmt(usado)} · libre ${fmt(libre)}';
    }

    final elegido = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Kaggle · ${cuenta.nombre}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Dataset: ${espacio == null ? 'sin dato' : txt(espacio.datasets)}'),
            Text('Modelo: ${espacio == null ? 'sin dato' : txt(espacio.modelos)}'),
            const SizedBox(height: 12),
            const Text('¿Dónde lo guardo?'),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar')),
          FilledButton.tonal(
              onPressed: () => Navigator.pop(ctx, 'dataset'),
              child: const Text('Dataset')),
          FilledButton.tonal(
              onPressed: () => Navigator.pop(ctx, 'model'),
              child: const Text('Modelo')),
        ],
      ),
    );
    if (elegido == null) return;
    await _kaggleSubirMolde(
        soloNombre: nombre, espacio: elegido, cuenta: cuenta);
  }

  Future<void> _kaggleSubirMolde(
      {String? soloNombre,
      String espacio = 'dataset',
      CuentaNube? cuenta}) async {
    final nombres = soloNombre != null
        ? [soloNombre]
        : (_selSubir.isNotEmpty
            ? (_selSubir.toList()..sort())
            : (_infoAbierta == null ? <String>[] : [_infoAbierta!.nombre]));
    if (nombres.isEmpty) {
      _add('· abrí un molde o seleccioná varios para subir a Kaggle');
      return;
    }
    if (_hfOcupado) return;
    setState(() => _hfOcupado = true);
    try {
      final pass = await _passIndice();
      // Varias cuentas de Kaggle: se elige igual que HF/Telegram.
      final sel =
          cuenta ?? await _elegirCuentaNube('kaggle', nombres: nombres);
      if (sel == null) {
        throw StateError('no hay cuenta de Kaggle (agregala en Cuentas)');
      }
      final cred = (username: sel.destino, key: sel.token);
      final yaSubidos = await Indice.kaggleSubidos(pass);
      for (final nombre in nombres) {
        try {
          final archivo = await MediaBase.archivoMolde(nombre);
          if (!await archivo.exists()) {
            throw StateError('no hay .mld local de "$nombre"');
          }
          final slugBase = nombre
              .toLowerCase()
              .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
              .replaceAll(RegExp(r'^-|-$'), '');
          final slug = slugBase.length >= 6
              ? slugBase
              : 'mpv-${slugBase.isEmpty ? 'molde' : slugBase}';
          if (yaSubidos.containsKey(nombre)) {
            final previo = yaSubidos[nombre]!;
            _add('· Kaggle "$nombre": ya estaba en '
                '${previo.slug} (${previo.espacio}, se sube igual)');
          }
          final token = await _kaggle.subirArchivo(
            user: cred.username,
            key: cred.key,
            nombreRemoto: '$nombre.mld',
            archivo: archivo,
          );
          if (espacio == 'model') {
            const framework = 'other';
            const instancia = 'mediablock';
            try {
              await _kaggle.crearVersionModelo(
                user: cred.username,
                key: cred.key,
                modelSlug: slug,
                instanciaSlug: instancia,
                framework: framework,
                token: token,
                notas: 'molde $nombre',
              );
              _add('✓ Kaggle model "$nombre": versión en $slug');
            } on KaggleHttpError catch (e) {
              if (e.status != 404 && e.status != 403) rethrow;
              await _kaggle.crearModelo(
                user: cred.username,
                key: cred.key,
                titulo: nombre,
                slug: slug,
              );
              await _kaggle.crearInstanciaModelo(
                user: cred.username,
                key: cred.key,
                modelSlug: slug,
                instanciaSlug: instancia,
                framework: framework,
                token: token,
                descripcion: 'molde $nombre',
              );
              _add('✓ Kaggle model "$nombre": creado $slug');
            }
            await Indice.guardarKaggleSubido(
                pass: pass, molde: nombre, slug: slug, espacio: 'model');
            continue;
          }
          try {
            await _kaggle.crearVersion(
              user: cred.username,
              key: cred.key,
              slug: slug,
              token: token,
              notas: 'molde $nombre',
            );
            _add('✓ Kaggle "$nombre": nueva versión en $slug');
          } on KaggleHttpError catch (e) {
            // Solo si el dataset no existe se crea uno nuevo: un error
            // de red, auth o servidor NO debe disfrazarse de "crear".
            // 403 = no puede actualizar ese dataset (otra cuenta o
            // token sin scope): se prueba crear uno nuevo.
            if (e.status != 404 && e.status != 403) rethrow;
            await _kaggle.crearDataset(
              user: cred.username,
              key: cred.key,
              titulo: nombre,
              slug: slug,
              token: token,
            );
            _add('✓ Kaggle "$nombre": dataset nuevo $slug');
          }
          await Indice.guardarKaggleSubido(
              pass: pass, molde: nombre, slug: slug, espacio: 'dataset');
        } catch (e) {
          _add('✗ Kaggle "$nombre": $e');
        }
      }
    } catch (e) {
      _add('✗ Kaggle: $e');
    } finally {
      if (mounted) setState(() => _hfOcupado = false);
    }
  }

  Future<void> _telegramCuentaGuardar() async {
    try {
      final pass = await _passIndice();
      await Indice.guardarCredencialesTelegram(
        pass: pass,
        apiId: _telegramApiIdCtrl.text,
        apiHash: _telegramApiHashCtrl.text,
      );
      await _telegramActualizarEstadoIndice();
      final credentials = await Indice.credencialesTelegram(pass);
      await _telegramUser.iniciar(
        apiId: credentials.apiId,
        apiHash: credentials.apiHash,
        databaseKey: credentials.databaseKey,
      );
      _add('✓ TDLib inicializado; seguí el paso de autorización '
          '(teléfono, código y contraseña 2FA si corresponde)');
    } catch (e) {
      _add('✗ iniciar cuenta Telegram: $e');
      if (mounted) {
        setState(() {
          _telegramUserStep = TelegramUserAuthStep.error;
          _telegramUserError = '$e';
        });
      }
    }
  }

  void _telegramEnviarPasoAuth() {
    try {
      switch (_telegramUserStep) {
        case TelegramUserAuthStep.waitingPhone:
          _telegramUser.enviarTelefono(_telegramPhoneCtrl.text);
        case TelegramUserAuthStep.waitingCode:
          _telegramUser.enviarCodigo(_telegramCodeCtrl.text);
        case TelegramUserAuthStep.waitingPassword:
          _telegramUser.enviarContrasena(_telegramPasswordCtrl.text);
        default:
          _add('· TDLib no está pidiendo un dato de autorización ahora');
          return;
      }
      _add('· dato de autorización enviado a TDLib');
    } catch (e) {
      _add('✗ autorización Telegram: $e');
    }
  }

  Future<void> _telegramBotSubirIndice() async {
    if (_telegramBotOcupado) return;
    final destino = await _elegirDestinoTelegram(nombres: const []);
    if (destino == null || !mounted) return;
    setState(() => _telegramBotOcupado = true);
    Directory? tempDir;
    try {
      tempDir = await Directory.systemTemp.createTemp('tg_index_backup_');
      final passIndice = await _passIndice();
      final moldesDir = await MediaBase.carpetaMoldes();
      final indexFile =
          File('${moldesDir.path}${Platform.pathSeparator}${Indice.archivo}');
      if (!await indexFile.exists()) {
        throw StateError('No existe ${Indice.archivo}');
      }

      final hash = await HuggingFace.sha256Archivo(indexFile.path);
      final parts = await _telegramBot.subirMolde(
        token: destino.cuenta.token,
        chatId: destino.chatId,
        ruta: indexFile.path,
        prefijo: 'index_$hash',
        messageThreadId: destino.threadId,
        partExtension: 'idxpart',
      );
      final manifest = TelegramMldManifest(
        size: parts.size,
        parts: parts.parts,
        sha256: hash,
        messageThreadId: destino.threadId,
      );
      final manifestFile = await TelegramMldManifestStore.crear(
        nombre: 'index',
        clave: passIndice,
        manifest: manifest,
        directory: tempDir,
      );
      final uploadedManifest = await _telegramBot.subirArchivo(
        token: destino.cuenta.token,
        chatId: destino.chatId,
        ruta: manifestFile.path,
        nombre: 'index_$hash.hash.db',
        messageThreadId: destino.threadId,
      );
      if (await HuggingFace.sha256Archivo(indexFile.path) != hash) {
        throw StateError(
          'index.db cambió durante la subida; el puntero remoto no se guardó',
        );
      }

      await AppDb.guardar(
        'telegram_bot_index_pointer',
        Uint8List.fromList(utf8.encode(jsonEncode({
          'version': 1,
          'account_id': destino.cuenta.id,
          'chat_id': destino.chatId,
          'message_thread_id': destino.threadId,
          'manifest_file_id': uploadedManifest.fileId,
          'manifest_message_id': uploadedManifest.messageId,
          'size': parts.size,
          'sha256': hash,
        }))),
      );
      _add('✓ index.db subido por Telegram Bot en ${parts.parts.length} partes; '
          'su hash.db guarda los IDs y tamaños; file_id del hash.db: '
          '${uploadedManifest.fileId}');
    } catch (e) {
      _add('✗ subir index.db por Telegram Bot: $e');
    } finally {
      try {
        if (tempDir != null) await tempDir.delete(recursive: true);
      } catch (e) {
        _add('⚠ limpiar temporal de respaldo de index.db: $e');
      } finally {
        if (mounted) setState(() => _telegramBotOcupado = false);
      }
    }
  }

  Future<void> _telegramBotRestaurarIndice() async {
    if (_telegramBotOcupado) return;
    Directory? tempDir;
    var marcandoOcupado = false;
    try {
      final account = await _elegirCuentaNube('telegram_bot');
      if (account == null || !mounted) return;
      final stored = await AppDb.leer('telegram_bot_index_pointer');
      Map<String, dynamic>? pointer;
      if (stored != null) {
        final decoded = jsonDecode(utf8.decode(stored));
        if (decoded is! Map<String, dynamic> ||
            decoded['version'] != 1 ||
            decoded['account_id'] is! String ||
            decoded['chat_id'] is! String ||
            decoded['manifest_file_id'] is! String ||
            decoded['size'] is! int ||
            decoded['sha256'] is! String) {
          throw const FormatException('Puntero de index.db inválido');
        }
        pointer = decoded;
      }

      var fileId = '';
      var expectedSize = 0;
      var expectedHash = '';
      if (pointer != null && pointer['account_id'] == account.id) {
        fileId = pointer['manifest_file_id'] as String;
        expectedSize = pointer['size'] as int;
        expectedHash = pointer['sha256'] as String;
      } else {
        final manualFileId = await _telegramPedirFileIdIndice(account);
        if (manualFileId == null || !mounted) return;
        fileId = manualFileId;
      }
      if (fileId.isEmpty) {
        throw const FormatException('Falta el file_id del hash.db remoto');
      }

      setState(() => _telegramBotOcupado = true);
      marcandoOcupado = true;
      tempDir = await Directory.systemTemp.createTemp('tg_index_restore_');
      final passIndice = await _passIndice();
      final hashDb = File(
        '${tempDir.path}${Platform.pathSeparator}index.hash.db',
      );
      await _telegramBot.descargarArchivo(
        token: account.token,
        fileId: fileId,
        destination: hashDb,
      );
      final manifest = await TelegramMldManifestStore.leer(
        ruta: hashDb.path,
        clave: passIndice,
      );
      if ((expectedSize > 0 && manifest.size != expectedSize) ||
          (expectedHash.isNotEmpty && manifest.sha256 != expectedHash)) {
        throw StateError('El hash.db no coincide con el puntero local');
      }
      final restored = File(
        '${tempDir.path}${Platform.pathSeparator}${Indice.archivo}',
      );
      await _telegramBot.restaurarMolde(
        token: account.token,
        manifest: manifest,
        destination: restored,
      );
      final restoredHash = await HuggingFace.sha256Archivo(restored.path);
      final hashToVerify =
          expectedHash.isEmpty ? manifest.sha256 : expectedHash;
      if (hashToVerify.isEmpty || restoredHash != hashToVerify) {
        throw StateError('SHA-256 de index.db incorrecto');
      }

      final moldesDir = await MediaBase.carpetaMoldes();
      final target =
          File('${moldesDir.path}${Platform.pathSeparator}${Indice.archivo}');
      if (await target.exists()) {
        await target.copy(
          '${target.path}.bak_${DateTime.now().millisecondsSinceEpoch}',
        );
      }
      await restored.copy(target.path);
      await AppDb.guardar(
        'telegram_bot_index_pointer',
        Uint8List.fromList(utf8.encode(jsonEncode({
          'version': 1,
          'account_id': account.id,
          'chat_id': account.destino,
          'message_thread_id': manifest.messageThreadId,
          'manifest_file_id': fileId,
          'size': manifest.size,
          'sha256': manifest.sha256,
        }))),
      );
      await _refrescarMoldes();
      await _telegramActualizarEstadoIndice();
      _add('✓ index.db restaurado desde Telegram Bot; copia anterior guardada '
          'como .bak');
    } catch (e) {
      _add('✗ restaurar index.db desde Telegram Bot: $e');
    } finally {
      try {
        if (tempDir != null) await tempDir.delete(recursive: true);
      } catch (e) {
        _add('⚠ limpiar temporal de restauración de index.db: $e');
      } finally {
        if (mounted && marcandoOcupado) {
          setState(() => _telegramBotOcupado = false);
        }
      }
    }
  }

  Future<String?> _telegramPedirFileIdIndice(CuentaNube account) async {
    final controller = TextEditingController();
    final fileId = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Localizar respaldo de index.db'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Cuenta: ${account.nombre} (${account.destino})'),
              const SizedBox(height: 8),
              const Text(
                'Este dispositivo no tiene el puntero local. La Bot API no '
                'puede buscar mensajes antiguos: pegá el file_id del archivo '
                'index_<hash>.hash.db que aparece al subir el índice. Chat ID '
                'y topic no sirven para localizar ese archivo.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'file_id del hash.db',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Continuar'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (fileId != null && fileId.isEmpty) {
      _add('✗ falta el file_id del hash.db de index.db');
      return null;
    }
    return fileId;
  }

  Future<void> _telegramSubirIndice() async {
    if (!_telegramUser.isReady) {
      _add('✗ iniciá y autorizá la cuenta personal Telegram primero');
      return;
    }
    try {
      final directory = await MediaBase.carpetaMoldes();
      final indexFile =
          File('${directory.path}${Platform.pathSeparator}${Indice.archivo}');
      if (!await indexFile.exists()) {
        throw StateError('No existe ${Indice.archivo}');
      }
      final hash = await HuggingFace.sha256Archivo(indexFile.path);
      final messageId = await _telegramUser.subirIndice(
        indexFile.path,
        hash: hash,
      );
      final hashActual = await HuggingFace.sha256Archivo(indexFile.path);
      if (hashActual != hash) {
        setState(() => _telegramIndexPendiente = true);
        _add('⚠ se subió una versión de index.db (mensaje $messageId), '
            'pero el índice cambió durante el envío; volvé a respaldarlo');
        return;
      }
      await AppDb.guardar(
        'telegram_index_sha256',
        Uint8List.fromList(hash.codeUnits),
      );
      if (mounted) setState(() => _telegramIndexPendiente = false);
      _add('✓ ${Indice.archivo} cifrado respaldado en Mensajes guardados '
          '(mensaje $messageId; SHA-256 $hash)');
    } catch (e) {
      _add('✗ respaldo Telegram de index.db: $e');
    }
  }

  Future<void> _telegramBajarIndice() async {
    if (!_telegramUser.isReady) {
      _add('✗ iniciá y autorizá la cuenta personal Telegram primero');
      return;
    }
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restaurar index.db'),
        content: const Text(
          'Se descargará el último respaldo cifrado desde Mensajes guardados. '
          'El index.db local actual se conservará como .bak.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Restaurar'),
          ),
        ],
      ),
    );
    if (confirmar != true || !mounted) return;
    try {
      final directory = await MediaBase.carpetaMoldes();
      final target =
          File('${directory.path}${Platform.pathSeparator}${Indice.archivo}');
      final path = await _telegramUser.bajarUltimoIndice(target.path);
      final restoredHash = await HuggingFace.sha256Archivo(target.path);
      await AppDb.guardar(
        'telegram_index_sha256',
        Uint8List.fromList(restoredHash.codeUnits),
      );
      if (mounted) setState(() => _telegramIndexPendiente = false);
      _add('✓ index.db restaurado desde Mensajes guardados: $path');
      await _refrescarMoldes();
    } catch (e) {
      _add('✗ restaurar index.db desde Telegram: $e');
    }
  }
}
