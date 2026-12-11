part of '../mediablock_screen.dart';

/// Despacho general de nube: menu por molde y subida de seleccionados a HF.
/// Extension de _MediaBlockScreenState (ver mediablock_screen.dart).
extension MbNubeExt on _MediaBlockScreenState {
  Future<void> _nubeDeMolde(String nombre) async {
    try {
      final pass = await _passIndice();
      final ent = await Indice.entrada(pass: pass, nombre: nombre);
      if (ent == null || !mounted) return;

      final destinos =
          await Indice.destinosMolde(pass: pass, nombre: nombre);
      final destinosSrv =
          await Indice.destinosServer(pass: pass, nombre: nombre);
      final resumenesSrv = await Indice.resumenesServidores(pass);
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
      final kaggleInfo = (await Indice.kaggleSubidos(pass))[nombre];
      // Detalle por cuenta segun la SQL DEL MOLDE (tabla respaldos);
      // el indice solo marca que se subio.
      final respaldosNube =
          <({String proveedor, String cuenta, String destino, String espacio})>[];
      final claveSqlNube =
          _passSqlPorMolde[nombre] ?? '${ent['pass_sql'] ?? ''}';
      if (claveSqlNube.isNotEmpty) {
        respaldosNube.addAll(
          await CreateMoldeSql.respaldosDe(
              claveSql: claveSqlNube, molde: nombre),
        );
      }
      // Lista de servers (todos, no solo este molde): moldes
      // movidos, tráfico promedio/total en MB y última actividad
      // registrada en p2p_destinos + conexión en vivo si la hay.
      String fmtMbSrv(int b) =>
          '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
      String fmtFechaSrv(int ms) {
        if (ms <= 0) return 'sin actividad';
        final d = DateTime.fromMillisecondsSinceEpoch(ms);
        String dos(int n) => n.toString().padLeft(2, '0');
        return '${dos(d.day)}/${dos(d.month)} ${dos(d.hour)}:${dos(d.minute)}';
      }

      final lineasSrv = <String>[];
      for (final s in resumenesSrv) {
        final server = '${s['server'] ?? ''}';
        if (server.isEmpty) continue;
        final moldes = (s['moldes'] as num?)?.toInt() ?? 0;
        final total = (s['total_bytes'] as num?)?.toInt() ?? 0;
        final prom = (s['promedio_bytes'] as num?)?.toInt() ?? 0;
        final ultima = (s['ultima_actividad'] as num?)?.toInt() ?? 0;
        ConexionP2P? con;
        for (final c in MediaBlockP2P.instancia.conexiones.values) {
          if (c.nombre == server) {
            con = c;
            break;
          }
        }
        final estado = con == null
            ? 'sin conexión ahora'
            : (con.autenticado && con.conectado
                ? 'conectado ✓'
                : (con.conectado
                    ? 'conectado sin auth'
                    : 'sin conexión ahora'));
        lineasSrv.add('$server · $moldes molde(s) · '
            'prom ${fmtMbSrv(prom)}/molde (${fmtMbSrv(total)} total) · '
            'últ. actividad ${fmtFechaSrv(ultima)} · $estado');
      }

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
                  const Text('Kaggle',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  if (kaggleInfo == null)
                    const Text('Sin respaldo Kaggle registrado.')
                  else
                    Text('${kaggleInfo.slug} (${kaggleInfo.espacio})'),
                  const SizedBox(height: 14),
                  const Text('Servidor de bloques',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  if (lineasSrv.isEmpty)
                    const Text('Sin servidores registrados.')
                  else ...[
                    for (final linea in lineasSrv)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(linea),
                      ),
                    if (destinosSrv.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      const Text('En este molde:',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      for (final d in destinosSrv)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${d['server'] ?? 'server'} · '
                            '${((d['mld_size'] as num?) ?? 0) ~/ 1024} KB mld'
                            '${((d['sql_size'] as num?) ?? 0) > 0 ? ' + sql' : ''}',
                          ),
                        ),
                    ],
                  ],
                  const SizedBox(height: 14),
                  const Text('Respaldos (SQL del molde)',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  if (respaldosNube.isEmpty)
                    const Text('Sin respaldos en la SQL del molde.')
                  else
                    for (final r in respaldosNube)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '${r.proveedor} · ${r.cuenta} · ${r.destino}'
                          '${r.espacio.isEmpty ? '' : ' (${r.espacio})'}',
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
  /// Sube los seleccionados (cada uno a SU repo; por hash salta
  /// lo que ya está arriba). Log por molde + resumen.
  Future<void> _subirSeleccionados() async {
    if (_hfOcupado || _selSubir.isEmpty) return;
    final nombres = _selSubir.toList()..sort();
    final cuenta = await _elegirCuentaNube('huggingface', nombres: nombres);
    if (cuenta == null || !mounted) return;
    final elegido = await _elegirRepoPrivadoHf(cuenta);
    if (elegido == null || !mounted) return;
    setState(() => _hfOcupado = true);
    try {
      for (final nombre in nombres) {
        await Indice.guardarHf(
          pass: await _passIndice(),
          nombre: nombre,
          hfRepo: elegido.repo,
          hfToken: cuenta.token,
        );
      }
      final r = await _puenteHf.subirSeleccionados(
        passIndice: await _passIndice(),
        claveSql: _clave,
        nombres: nombres,
        conIndice: false,
        privado: elegido.privado,
        log: _add,
      );
      _add('✓ subida selección: ${r.subidos} subido(s), '
          '${r.saltados} ya estaban');
      if (mounted && r.completados.isNotEmpty) {
        setState(() => _selSubir.removeAll(r.completados));
      }
      for (final n in r.completados) {
        await CreateMoldeSql.anotarRespaldo(
          claveSql: _clave,
          molde: n,
          proveedor: 'huggingface',
          cuenta: cuenta.id,
          destino: elegido.repo,
        );
      }
      await _refrescarMoldes();
    } catch (e) {
      _add('✗ subir selección: $e');
    } finally {
      if (mounted) setState(() => _hfOcupado = false);
    }
  }
}
