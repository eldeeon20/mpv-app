part of '../mediablock_screen.dart';

/// Flujos Hugging Face: subir/bajar molde, SQL e indice.
/// Extension de _MediaBlockScreenState (ver mediablock_screen.dart).
extension MbHfFlujosExt on _MediaBlockScreenState {
  /// HF en dos pasos (como Kaggle): cuenta primero, después repo +
  /// visibilidad. El repo viene precargado de la cuenta pero se
  /// puede cambiar a mano (debe ser de esa cuenta: se sube con su
  /// token). La visibilidad solo aplica si el repo se crea ahora;
  /// uno existente conserva la suya. null = cancelar.
  Future<({bool privado, String repo})?> _elegirRepoPrivadoHf(
      CuentaNube cuenta) async {
    if (!mounted) return null;
    final repoCtrl = TextEditingController(text: cuenta.destino);
    final elegido = await showDialog<({bool privado, String repo})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Hugging Face · ${cuenta.nombre}'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: repoCtrl,
                decoration: const InputDecoration(
                  labelText: 'Repo (usuario/repo)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              const Text('¿Dónde lo guardo? Se aplica solo si el repo '
                  'se crea ahora; si ya existe, conserva su visibilidad.'),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar')),
          FilledButton.tonal(
              onPressed: () => Navigator.pop(
                  ctx, (privado: false, repo: repoCtrl.text.trim())),
              child: const Text('Público')),
          FilledButton.tonal(
              onPressed: () => Navigator.pop(
                  ctx, (privado: true, repo: repoCtrl.text.trim())),
              child: const Text('Privado')),
        ],
      ),
    );
    repoCtrl.dispose();
    if (elegido == null || elegido.repo.isEmpty) return null;
    return elegido;
  }

  Future<void> _subirMoldeHfDesdeNube(String nombre) async {
    if (_hfOcupado) return;
    final cuenta =
        await _elegirCuentaNube('huggingface', nombres: [nombre]);
    if (cuenta == null || !mounted) return;
    final elegido = await _elegirRepoPrivadoHf(cuenta);
    if (elegido == null || !mounted) return;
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
        hfRepo: elegido.repo,
        hfToken: cuenta.token,
      );
      await _puenteHf.subirMolde(
        passIndice: passIndice,
        claveSql: claveSql,
        nombre: nombre,
        conIndice: false,
        privado: elegido.privado,
        log: _add,
      );
      _add('✓ "$nombre" subido a ${cuenta.nombre} (${elegido.repo})');
      await CreateMoldeSql.anotarRespaldo(
        claveSql: claveSql,
        molde: nombre,
        proveedor: 'huggingface',
        cuenta: cuenta.id,
        destino: elegido.repo,
      );
      await _refrescarMoldes();
    } catch (e) {
      _add('✗ subir "$nombre" a HF: $e');
    } finally {
      if (mounted) setState(() => _hfOcupado = false);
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
    final elegido = await _elegirRepoPrivadoHf(cuenta);
    if (elegido == null || !mounted) return;
    setState(() => _hfOcupado = true);
    try {
      await Indice.guardarHf(
        pass: await _passIndice(),
        nombre: m,
        hfRepo: elegido.repo,
        hfToken: cuenta.token,
      );
      await _puenteHf.subirMolde(
        passIndice: await _passIndice(),
        claveSql: _clave,
        nombre: m,
        conIndice: false,
        privado: elegido.privado,
        log: _add,
      );
      await CreateMoldeSql.anotarRespaldo(
        claveSql: _clave,
        molde: m,
        proveedor: 'huggingface',
        cuenta: cuenta.id,
        destino: elegido.repo,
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
}
