part of '../mediablock_screen.dart';

/// Flujos Kaggle: elegir cuenta y subir molde.
/// Extension de _MediaBlockScreenState (ver mediablock_screen.dart).
extension MbKaggleFlujosExt on _MediaBlockScreenState {
  /// Slug de Kaggle desde un texto libre: se queda con el último
  /// tramo tras `/` (acepta `usuario/slug`), minúsculas y guiones.
  /// null si no queda nada utilizable.
  String? _normalizarSlugKaggle(String texto) {
    final limpio = texto.trim().split('/').last;
    final base = limpio
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (base.isEmpty) return null;
    return base.length >= 6 ? base : 'mpv-$base';
  }

  String _slugKaggleDe(String nombre) =>
      _normalizarSlugKaggle(nombre) ?? 'mpv-molde';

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
    // Ya subido (SQL del molde, tabla respaldos por cuenta). El
    // índice solo guarda molde->slug/espacio, sin cuenta: ese
    // respaldo se marca aparte.
    var yaDatasetTxt = '';
    var yaModelTxt = '';
    try {
      final claveSqlYa = _passSqlPorMolde[nombre] ??
          '${(await Indice.entrada(pass: await _passIndice(), nombre: nombre))?['pass_sql'] ?? ''}';
      if (claveSqlYa.isNotEmpty) {
        for (final r in await CreateMoldeSql.respaldosDe(
            claveSql: claveSqlYa, molde: nombre)) {
          if (r.proveedor != 'kaggle') continue;
          if (r.cuenta.trim().toLowerCase() !=
              cuenta.destino.trim().toLowerCase()) {
            continue;
          }
          if (r.espacio == 'model') {
            yaModelTxt = 'Ya subido en esta cuenta · Modelo: ${r.destino}';
          } else {
            yaDatasetTxt = 'Ya subido en esta cuenta · Dataset: ${r.destino}';
          }
        }
      }
      if (yaDatasetTxt.isEmpty && yaModelTxt.isEmpty) {
        final previo =
            (await Indice.kaggleSubidos(await _passIndice()))[nombre];
        if (previo != null) {
          final txtPrev =
              'Ya subido · ${previo.espacio}(${previo.slug}) — el índice no guarda la cuenta';
          if (previo.espacio == 'model') {
            yaModelTxt = txtPrev;
          } else {
            yaDatasetTxt = txtPrev;
          }
        }
      }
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

    final slugCtrl = TextEditingController(text: _slugKaggleDe(nombre));
    final elegido = await showDialog<({String espacio, String slug})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Kaggle · ${cuenta.nombre}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Dataset: ${espacio == null ? 'sin dato' : txt(espacio.datasets)}'),
            Text('Modelo: ${espacio == null ? 'sin dato' : txt(espacio.modelos)}'),
            if (yaDatasetTxt.isNotEmpty) Text(yaDatasetTxt),
            if (yaModelTxt.isNotEmpty) Text(yaModelTxt),
            const SizedBox(height: 12),
            TextField(
              controller: slugCtrl,
              decoration: const InputDecoration(
                labelText: 'Slug del repo (sin usuario)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            const Text('¿Dónde lo guardo?'),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar')),
          FilledButton.tonal(
              onPressed: () =>
                  Navigator.pop(ctx, (espacio: 'dataset', slug: slugCtrl.text)),
              child: const Text('Dataset')),
          FilledButton.tonal(
              onPressed: () =>
                  Navigator.pop(ctx, (espacio: 'model', slug: slugCtrl.text)),
              child: const Text('Modelo')),
        ],
      ),
    );
    final slugTexto = slugCtrl.text;
    slugCtrl.dispose();
    if (elegido == null) return;
    final slugFinal = _normalizarSlugKaggle(slugTexto);
    if (slugFinal == null) {
      _add('✗ Kaggle: slug vacío, no se sube');
      return;
    }
    await _kaggleSubirMolde(
        soloNombre: nombre,
        espacio: elegido.espacio,
        cuenta: cuenta,
        slugRepo: slugFinal);
  }
  Future<void> _kaggleSubirMolde(
      {String? soloNombre,
      String espacio = 'dataset',
      CuentaNube? cuenta,
      String? slugRepo}) async {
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
      var huboSubida = false;
      for (final nombre in nombres) {
        try {
          final archivo = await MediaBase.archivoMolde(nombre);
          if (!await archivo.exists()) {
            throw StateError('no hay .mld local de "$nombre"');
          }
          final slug = slugRepo ?? _slugKaggleDe(nombre);
          // Aviso previo desde la SQL DEL MOLDE (cuenta + espacio);
          // sin fila ahi, alcanza la marca del indice (cuenta vieja
          // desconocida). Misma cuenta+espacio: no se resube.
          final claveSqlMolde = _passSqlPorMolde[nombre] ??
              '${(await Indice.entrada(pass: pass, nombre: nombre))?['pass_sql'] ?? ''}';
          final kgPrevios = <({String proveedor, String cuenta, String destino, String espacio})>[
            if (claveSqlMolde.isNotEmpty)
              for (final r in await CreateMoldeSql.respaldosDe(
                  claveSql: claveSqlMolde, molde: nombre))
                if (r.proveedor == 'kaggle') r,
          ];
          if (kgPrevios.isEmpty && yaSubidos.containsKey(nombre)) {
            final previo = yaSubidos[nombre]!;
            kgPrevios.add((
              proveedor: 'kaggle',
              cuenta: '',
              destino: previo.slug,
              espacio: previo.espacio,
            ));
          }
          final mismoEspacio =
              kgPrevios.where((r) => r.espacio == espacio).toList();
          if (mismoEspacio.any((r) =>
              r.cuenta.trim().isEmpty ||
              r.cuenta.trim().toLowerCase() ==
                  cred.username.trim().toLowerCase())) {
            _add('⚠ Kaggle: esta cuenta (${cred.username}) ya subió '
                '"$nombre" en $espacio (${mismoEspacio.first.destino}) '
                '— no se resube');
            continue;
          }
          if (mismoEspacio.isNotEmpty) {
            _add('· Kaggle: "$nombre" ya está en $espacio de otra '
                'cuenta (${mismoEspacio.first.cuenta}); esta cuenta '
                '(${cred.username}) sube el suyo');
          } else if (kgPrevios.isNotEmpty) {
            _add('· Kaggle: "$nombre" ya está en '
                '${kgPrevios.map((r) => '${r.espacio} (${r.destino})').join(', ')}; '
                'se suma tambien en $espacio');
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
            await CreateMoldeSql.anotarRespaldo(
              claveSql: claveSqlMolde,
              molde: nombre,
              proveedor: 'kaggle',
              cuenta: cred.username,
              destino: slug,
              espacio: 'model',
            );
            huboSubida = true;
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
          await CreateMoldeSql.anotarRespaldo(
            claveSql: claveSqlMolde,
            molde: nombre,
            proveedor: 'kaggle',
            cuenta: cred.username,
            destino: slug,
            espacio: 'dataset',
          );
          huboSubida = true;
        } catch (e) {
          _add('✗ Kaggle "$nombre": $e');
        }
      }
      // Refrescar la lista (icono Kaggle) igual que HF/Telegram:
      // sin esto el mapa _kaggleInfoPorMolde queda viejo hasta el
      // proximo refresco manual.
      if (huboSubida) await _refrescarMoldes();
    } catch (e) {
      _add('✗ Kaggle: $e');
    } finally {
      if (mounted) setState(() => _hfOcupado = false);
    }
  }
}
