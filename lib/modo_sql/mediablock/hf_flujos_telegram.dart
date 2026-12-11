part of '../mediablock_screen.dart';

/// Flujos Telegram: Bot API (molde, manifiesto, indice) y cuenta TDLib.
/// Extension de _MediaBlockScreenState (ver mediablock_screen.dart).
extension MbTelegramFlujosExt on _MediaBlockScreenState {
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

    // Nombre de topic (no numérico): hay que CREARLO antes de subir.
    // Subir primero sin hilo "funciona" (el archivo cae al General del
    // grupo foro) y el topic nunca se creaba: la creación solo se
    // intentaba si esa primera subida fallaba.
    var hiloRecienCreado = false;
    if (thread == null && topic.isNotEmpty && topicNumerico == null) {
      try {
        thread = await _telegramBot.crearTopic(
          token: token,
          chatId: chatId,
          nombre: nombreTopic,
        );
        hiloRecienCreado = true;
        _add('· topic "$nombreTopic" creado ($thread)');
      } catch (e2) {
        _add('⚠ topic "$nombreTopic" falló: $e2; se sube al general');
        thread = null;
      }
    }

    try {
      manifest = await subir(thread);
    } catch (e) {
      // Sin hilo (general) o con el recién creado, el error es real
      // (red/archivo): no hay fallback útil, y crear otro topic
      // duplicaría.
      if (thread == null || hiloRecienCreado) rethrow;
      // Hilo por ID que ya no existe: se crea con nombre por defecto
      // y se reintenta una vez.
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
    await CreateMoldeSql.anotarRespaldo(
      claveSql: claveSql,
      molde: nombre,
      proveedor: 'telegram_bot',
      cuenta: accountId,
      destino: chatId,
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
