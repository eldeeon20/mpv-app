part of '../mediablock_screen.dart';

extension CuentasExt on _MediaBlockScreenState {
  Future<void> _refrescarCuentasNube() async {
    try {
      var pass = await _passIndice();
      if (pass.isEmpty) pass = Indice.passSesion;
      if (pass.isEmpty) {
        _add('· ingresá la clave del índice para gestionar cuentas');
        return;
      }
      final accounts = await Indice.cuentasNube(pass);
      List<Map<String, Object?>> servidores = const [];
      try {
        servidores = await Indice.servidoresP2P(pass);
      } catch (_) {}
      List<String> destinosHf = const [];
      try {
        destinosHf = await Indice.destinosHf(pass);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _cuentasNube = accounts;
        _p2pServidoresCuentas = servidores;
        _destinosHfCuentas = destinosHf;
      });
    } catch (e) {
      _add('✗ leer cuentas: $e');
    }
  }

  /// Elimina un server de la lista (`p2p_servers`): no toca sus
  /// respaldos en `p2p_destinos` (metadatos por nombre de server).
  Future<void> _eliminarServidorCuentas(Map<String, Object?> s) async {
    var pass = await _passIndice();
    if (pass.isEmpty) pass = Indice.passSesion;
    if (pass.isEmpty) {
      _add('· ingresá la clave del índice para eliminar servers');
      return;
    }
    final nombre = '${s['nombre'] ?? ''}';
    if (nombre.isEmpty) return;
    try {
      await Indice.quitarServidorP2P(pass: pass, nombre: nombre);
      Settings.instance.p2pServers
          .removeWhere((x) => '${x['nombre'] ?? ''}' == nombre);
      _add('· server "$nombre" eliminado de la lista '
          '(sus respaldos quedan registrados)');
      await _refrescarCuentasNube();
    } catch (e) {
      _add('✗ eliminar server: $e');
    }
  }

  Future<void> _crearCuentaNube() async {
    final name = TextEditingController();
    final destination = TextEditingController();
    final secret = TextEditingController();
    var provider = 'telegram_bot';
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: const Text('Agregar cuenta o destino'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: provider,
                    decoration: const InputDecoration(labelText: 'Servicio'),
                    items: const [
                      DropdownMenuItem(
                        value: 'telegram_bot',
                        child: Text('Telegram Bot API'),
                      ),
                      DropdownMenuItem(
                        value: 'huggingface',
                        child: Text('Hugging Face'),
                      ),
                      DropdownMenuItem(
                        value: 'kaggle',
                        child: Text('Kaggle'),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) refresh(() => provider = value);
                    },
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: name,
                    decoration: const InputDecoration(
                      labelText: 'Nombre para reconocerla',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: destination,
                    decoration: InputDecoration(
                      labelText: switch (provider) {
                        'telegram_bot' => 'Chat ID de destino',
                        'kaggle' => 'Usuario de Kaggle',
                        _ => 'Repo HF (usuario/repositorio)',
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: secret,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: switch (provider) {
                        'telegram_bot' => 'Token del bot',
                        'kaggle' => 'Key del token de Kaggle',
                        _ => 'Token HF (write)',
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'La credencial se guarda dentro de index.db cifrado.',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Validar y guardar'),
            ),
          ],
        ),
      ),
    );
    final accountName = name.text.trim();
    final target = destination.text.trim();
    final token = secret.text.trim();
    name.dispose();
    destination.dispose();
    secret.dispose();
    if (result != true || !mounted) return;
    try {
      if (provider == 'telegram_bot') {
        await _telegramBot.validarBot(token);
        await _telegramBot.validarDestino(token: token, chatId: target);
      } else if (provider == 'kaggle') {
        await _kaggle.validar(target, token);
      } else {
        if (!await PuenteHf.tokenValidoConBearer(token)) {
          throw StateError('El token HF no fue validado');
        }
      }
      await Indice.guardarCuentaNube(
        pass: await _passIndice(),
        provider: provider,
        name: accountName,
        destination: target,
        secret: token,
      );
      await _telegramActualizarEstadoIndice();
      await _refrescarCuentasNube();
      _add('✓ cuenta "$accountName" validada y guardada');
    } catch (e) {
      _add('✗ guardar cuenta: $e');
    }
  }

  Future<void> _eliminarCuentaNube(CuentaNube account) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar cuenta'),
        content: Text('¿Quitar "${account.nombre}" de este índice?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await Indice.quitarCuentaNube(
        pass: await _passIndice(),
        id: account.id,
      );
      await _telegramActualizarEstadoIndice();
      await _refrescarCuentasNube();
      _add('✓ cuenta "${account.nombre}" quitada del índice');
    } catch (e) {
      _add('✗ quitar cuenta: $e');
    }
  }

  Future<CuentaNube?> _elegirCuentaNube(
    String provider, {
    List<String> nombres = const [],
  }) async {
    await _refrescarCuentasNube();
    if (!mounted) return null;
    final accounts =
        _cuentasNube.where((account) => account.proveedor == provider).toList();
    // Cuántos de los moldes seleccionados ya están en cada cuenta.
    final yaPorCuenta = <String, int>{};
    if (nombres.isNotEmpty) {
      final pi = await _passIndice();
      for (final n in nombres) {
        try {
          final dests = await Indice.destinosMolde(
            pass: pi,
            nombre: n,
            provider: provider,
          );
          for (final d in dests) {
            final id = '${d['account_id'] ?? ''}';
            if (id.isEmpty) continue;
            yaPorCuenta[id] = (yaPorCuenta[id] ?? 0) + 1;
          }
        } catch (_) {}
      }
    }
    final selected = await showDialog<CuentaNube>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(switch (provider) {
          'telegram_bot' => 'Elegir cuenta Telegram Bot (${accounts.length})',
          'kaggle' => 'Elegir cuenta Kaggle (${accounts.length})',
          _ => 'Elegir cuenta Hugging Face (${accounts.length})',
        }),
        content: SizedBox(
          width: 420,
          child: accounts.isEmpty
              ? const Text('Todavía no hay cuentas de este servicio.')
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final account in accounts)
                      ListTile(
                        leading: Icon(
                            yaPorCuenta.containsKey(account.id)
                                ? Icons.check_circle_rounded
                                : provider == 'telegram_bot'
                                    ? Icons.send_rounded
                                    : Icons.cloud_rounded),
                        title: Text(account.nombre),
                        subtitle: Text(
                          account.destino +
                              (yaPorCuenta.containsKey(account.id)
                                  ? ' · ya subido ${yaPorCuenta[account.id]}'
                                  : ''),
                        ),
                        onTap: () => Navigator.pop(ctx, account),
                      ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _abrirCuentasNube();
            },
            child: const Text('Agregar cuenta'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
        ],
      ),
    );
    return selected;
  }

  Future<void> _abrirCuentasNube() async {
    final request = widget.navigationRequest;
    if (request == null) {
      await _crearCuentaNube();
      return;
    }
    request.value = -1;
    request.value = 5;
  }

  /// Elegir bot + destino: grupo (vacío = Guardados de esa cuenta) y
  /// topic (vacío = general del grupo).
  Future<({CuentaNube cuenta, String chatId, int? threadId, String topicTexto})?>
      _elegirDestinoTelegram({required List<String> nombres}) async {
    await _refrescarCuentasNube();
    if (!mounted) return null;
    final accounts =
        _cuentasNube.where((a) => a.proveedor == 'telegram_bot').toList();
    final topicCtrl = TextEditingController();
    final yaPorCuenta = <String, int>{};
    if (nombres.isNotEmpty) {
      final pi = await _passIndice();
      for (final n in nombres) {
        try {
          final dests = await Indice.destinosMolde(
              pass: pi, nombre: n, provider: 'telegram_bot');
          for (final d in dests) {
            final id = '${d['account_id'] ?? ''}';
            if (id.isNotEmpty) {
              yaPorCuenta[id] = (yaPorCuenta[id] ?? 0) + 1;
            }
          }
          // Kaggle no escribe en indice_destinos: sus subidas por
          // cuenta viven en la tabla `respaldos` de la SQL del molde
          // (cuenta = username). Sin esto el selector jamás marcaba
          // "ya subido" para Kaggle y se resubía el mismo molde.
          if (provider == 'kaggle') {
            final claveSql = _passSqlPorMolde[n] ??
                '${(await Indice.entrada(pass: pi, nombre: n))?['pass_sql'] ?? ''}';
            if (claveSql.isNotEmpty) {
              final cuentasYa = <String>{};
              for (final r in await CreateMoldeSql.respaldosDe(
                  claveSql: claveSql, molde: n)) {
                if (r.proveedor != 'kaggle') continue;
                for (final a in accounts) {
                  if (a.destino.trim().toLowerCase() ==
                      r.cuenta.trim().toLowerCase()) {
                    cuentasYa.add(a.id);
                  }
                }
              }
              for (final id in cuentasYa) {
                yaPorCuenta[id] = (yaPorCuenta[id] ?? 0) + 1;
              }
            }
          }
        } catch (_) {}
      }
    }
    final sel = await showDialog<
        ({CuentaNube cuenta, String chatId, int? threadId, String topicTexto})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Subir por Telegram Bot',
            style: TextStyle(fontSize: 14)),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (accounts.isEmpty)
                  const Text('Todavía no hay cuentas Telegram Bot.')
                else
                  for (final a in accounts)
                    ListTile(
                      dense: true,
                      leading: Icon(yaPorCuenta.containsKey(a.id)
                          ? Icons.check_circle_rounded
                          : Icons.send_rounded),
                      title: Text(a.nombre),
                      subtitle: Text(a.destino.isEmpty
                          ? 'Guardados'
                          : a.destino +
                              (yaPorCuenta.containsKey(a.id)
                                  ? ' · ya subido ${yaPorCuenta[a.id]}'
                                  : '')),
                      onTap: () {
                        final chat = a.destino.trim();
                        final topic = int.tryParse(topicCtrl.text.trim());
                        Navigator.pop(ctx, (
                          cuenta: a,
                          chatId: chat,
                          threadId: topic,
                          topicTexto: topicCtrl.text.trim(),
                        ));
                      },
                    ),
                const SizedBox(height: 8),
                TextField(
                  controller: topicCtrl,
                  decoration: const InputDecoration(
                    labelText: 'ID o nombre del topic (vacío = general)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _abrirCuentasNube();
            },
            child: const Text('Agregar cuenta'),
          ),
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar')),
        ],
      ),
    );
    topicCtrl.dispose();
    return sel;
  }

  /// Cuentas y servidores: pestañas dentro de la misma ventana
  /// (lista, agregar y cuenta personal TDLib).
  Widget _tabCuentas() {
    return DefaultTabController(
      length: 3,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 8, 4),
            child: Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Cuentas y servidores',
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4)),
                    Text('Telegram · Hugging Face · Kaggle · Servers · TDLib',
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
          // Sin deslizar: el dedo horizontal ya es de las listas.
          TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: const [
              Tab(text: 'Cuentas'),
              Tab(text: 'Agregar'),
              Tab(text: 'Telegram (TDLib)'),
            ],
          ),
          Expanded(
            child: TabBarView(
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _cuentasLista(),
                _cuentasAgregar(),
                _cuentasTdlib(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Pestaña Cuentas: solo la lista, agrupada por servicio con su total
  /// (ej. 3 de Telegram, 2 de HF, 4 de Kaggle).
  Widget _cuentasLista() {
    final tg =
        _cuentasNube.where((a) => a.proveedor == 'telegram_bot').toList();
    final hf =
        _cuentasNube.where((a) => a.proveedor == 'huggingface').toList();
    final kg = _cuentasNube.where((a) => a.proveedor == 'kaggle').toList();
    final vacia = tg.isEmpty &&
        hf.isEmpty &&
        kg.isEmpty &&
        _p2pServidoresCuentas.isEmpty &&
        _destinosHfCuentas.isEmpty;

    Widget grupo(String titulo, IconData icono, List<CuentaNube> cuentas) {
      if (cuentas.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MbSeccionTitulo('$titulo (${cuentas.length})', icono),
          for (final cuenta in cuentas)
            Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                dense: true,
                leading: Icon(icono),
                title: Text(cuenta.nombre),
                trailing: IconButton(
                  tooltip: 'Eliminar cuenta',
                  onPressed: () => _eliminarCuentaNube(cuenta),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ),
            ),
        ],
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(children: [
          const Expanded(
            child: Text('Todas las cuentas',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          IconButton(
            tooltip: 'Actualizar',
            onPressed: _refrescarCuentasNube,
            icon: const Icon(Icons.refresh_rounded, size: 18),
          ),
        ]),
        if (vacia)
          Text(
            'Sin cuentas todavía: agregalas en la pestaña Agregar.',
            style: TextStyle(fontSize: 12, color: Paleta.suave(context)),
          )
        else ...[
          grupo('Telegram Bot API', Icons.send_rounded, tg),
          grupo('Hugging Face', Icons.cloud_rounded, hf),
          grupo('Kaggle', Icons.science_outlined, kg),
          if (_destinosHfCuentas.isNotEmpty) ...[
            MbSeccionTitulo(
                'Destinos HF (${_destinosHfCuentas.length})',
                Icons.cloud_rounded),
            for (final repo in _destinosHfCuentas)
              Card(
                margin: const EdgeInsets.only(bottom: 6),
                child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.cloud_rounded),
                  title: Text(repo),
                  subtitle: const Text(
                      'destino por molde, sin cuenta registrada',
                      style: TextStyle(fontSize: 11)),
                ),
              ),
          ],
          if (_p2pServidoresCuentas.isNotEmpty) ...[
            MbSeccionTitulo(
                'Servidores P2P (${_p2pServidoresCuentas.length})',
                Icons.dns_rounded),
            for (final s in _p2pServidoresCuentas)
              Card(
                margin: const EdgeInsets.only(bottom: 6),
                child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.dns_rounded),
                  title: Text('${s['nombre'] ?? 'server'}'),
                  subtitle: Text(
                    '${s['npub'] ?? ''}'.isNotEmpty
                        ? '${s['npub']}'
                        : '${s['pub'] ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: IconButton(
                    tooltip: 'Eliminar server de la lista',
                    onPressed: () => _eliminarServidorCuentas(s),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                ),
              ),
          ],
        ],
      ],
    );
  }

  /// Pestaña Agregar: alta de cuentas de nube (varias por servicio).
  Widget _cuentasAgregar() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Agregar cuenta',
            style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text(
          'Podés tener varias cuentas por servicio (Telegram Bot, '
          'Hugging Face, Kaggle). Al subir un molde elegís cuál usar. '
          'Las credenciales se guardan dentro de index.db cifrado.',
          style: TextStyle(fontSize: 12, color: Paleta.suave(context)),
        ),
        const SizedBox(height: 12),
        FilledButton.tonalIcon(
          onPressed: _crearCuentaNube,
          icon: const Icon(Icons.add_rounded),
          label: const Text('Agregar cuenta de nube'),
        ),
      ],
    );
  }

  /// Pestaña Telegram (TDLib): cuenta personal, NO bot. Solo respalda y
  /// restaura index.db en Mensajes guardados (autorización en Android).
  Widget _cuentasTdlib() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Cuenta personal de Telegram (TDLib)',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        const Text(
          'Se usa para guardar y restaurar index.db en Mensajes guardados. '
          'No es un destino de subida de moldes. '
          'La autorización TDLib está disponible solo en Android.',
          style: TextStyle(fontSize: 12),
        ),
        const SizedBox(height: 8),
        campoTexto(_telegramApiIdCtrl, 'API ID de my.telegram.org'),
        const SizedBox(height: 6),
        campoTexto(_telegramApiHashCtrl, 'API Hash', oculto: true),
        FilledButton.tonalIcon(
          onPressed: Platform.isAndroid ? _telegramCuentaGuardar : null,
          icon: const Icon(Icons.login_rounded, size: 18),
          label: Text(Platform.isAndroid
              ? 'Guardar credenciales e iniciar TDLib'
              : 'TDLib personal no disponible en Windows'),
        ),
        if (_telegramUserStep == TelegramUserAuthStep.waitingPhone) ...[
          campoTexto(_telegramPhoneCtrl, 'teléfono internacional (+...)'),
          FilledButton.tonal(
            onPressed: _telegramEnviarPasoAuth,
            child: const Text('Enviar teléfono'),
          ),
        ],
        if (_telegramUserStep == TelegramUserAuthStep.waitingCode) ...[
          campoTexto(_telegramCodeCtrl, 'código recibido de Telegram'),
          FilledButton.tonal(
            onPressed: _telegramEnviarPasoAuth,
            child: const Text('Enviar código'),
          ),
        ],
        if (_telegramUserStep == TelegramUserAuthStep.waitingPassword) ...[
          campoTexto(_telegramPasswordCtrl, 'contraseña 2FA', oculto: true),
          FilledButton.tonal(
            onPressed: _telegramEnviarPasoAuth,
            child: const Text('Enviar contraseña'),
          ),
        ],
        if (_telegramUserError != null)
          Text(_telegramUserError!,
              style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
        if (_telegramUserStep == TelegramUserAuthStep.ready)
          const ListTile(
            dense: true,
            leading: Icon(Icons.verified_rounded, color: Colors.greenAccent),
            title: Text('Cuenta personal Telegram autorizada'),
          ),
        ListTile(
          dense: true,
          leading: Icon(
            _telegramIndexPendiente
                ? Icons.cloud_off_rounded
                : Icons.cloud_done_rounded,
            color:
                _telegramIndexPendiente ? Colors.amberAccent : Colors.greenAccent,
          ),
          title: Text(_telegramIndexPendiente
              ? 'index.db: respaldo pendiente'
              : 'index.db: respaldado'),
        ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: _telegramUser.isReady ? _telegramSubirIndice : null,
              icon: const Icon(Icons.backup_rounded, size: 18),
              label: const Text('Respaldar index.db'),
            ),
            FilledButton.tonalIcon(
              onPressed: _telegramUser.isReady ? _telegramBajarIndice : null,
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: const Text('Restaurar index.db'),
            ),
          ],
        ),
      ],
    );
  }
}
