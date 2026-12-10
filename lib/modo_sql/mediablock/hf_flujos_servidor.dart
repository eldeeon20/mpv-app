part of '../mediablock_screen.dart';

/// Flujos servidor de bloques P2P: enviar molde y bajarlo de un servidor.
/// Extension de _MediaBlockScreenState (ver mediablock_screen.dart).
extension MbServidorFlujosExt on _MediaBlockScreenState {
  /// Sube el .mld y la SQL del molde al servidor P2P por hash, y lo
  /// registra en la tabla `p2p_destinos` del índice.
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
      await Indice.guardarDestinoServer(
        pass: pass,
        nombre: nombre,
        server: p2p.nombreServidor.isEmpty ? 'server' : p2p.nombreServidor,
        mldSize: await mld.length(),
        sqlSize: sqlSize,
      );
      await CreateMoldeSql.anotarRespaldo(
        claveSql: _passSqlPorMolde[nombre] ?? '${ent?['pass_sql'] ?? ''}',
        molde: nombre,
        proveedor: 'servidor',
        cuenta: p2p.nombreServidor.isEmpty ? 'server' : p2p.nombreServidor,
        destino: '$hashMld.mld',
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
      final destinos =
          await Indice.destinosServer(pass: pass, nombre: nombre);
      if (destinos.isEmpty) {
        _add('✗ "$nombre": ningún server lo tiene registrado');
        return;
      }
      Map<String, dynamic>? elegido;
      ConexionP2P? conexion;
      for (final d in destinos) {
        final repoSrv = '${d['server'] ?? ''}';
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
      final repoSrv = '${elegido['server'] ?? ''}';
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
}
