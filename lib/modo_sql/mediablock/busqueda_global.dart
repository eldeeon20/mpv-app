part of '../mediablock_screen.dart';

/// Busqueda global de tags/nombres en TODOS los moldes registrados,
/// sin tocar el indice (el indice NO lleva tags: viven en la SQL de
/// cada molde). Recorre las SQL de a 3 moldes por vez y va mostrando
/// los hits a medida que aparecen (estilo buscador de Windows).
/// Un molde sin .mld local ni remoto usable se omite y se cuenta.
extension MbBusquedaGlobalExt on _MediaBlockScreenState {
  void _alCambiarBusquedaGlobal(String texto) {
    _busquedaGlobalT?.cancel();
    // Invalida de una cualquier busqueda en curso.
    _busquedaGlobalId++;
    final q = texto.trim();
    if (q.isEmpty) {
      if (mounted) {
        setState(() {
          _busquedaGlobalResultados.clear();
          _busquedaGlobalCorriendo = false;
          _busquedaGlobalProcesados = 0;
          _busquedaGlobalTotal = 0;
        });
      }
      return;
    }
    _busquedaGlobalT = Timer(
      const Duration(milliseconds: 400),
      () => _buscarTagGlobal(q),
    );
  }

  Future<void> _buscarTagGlobal(String q) async {
    final id = ++_busquedaGlobalId;
    if (!mounted) return;
    setState(() {
      _busquedaGlobalResultados.clear();
      _busquedaGlobalCorriendo = true;
      _busquedaGlobalProcesados = 0;
      _busquedaGlobalTotal = 0;
    });
    try {
      final resumenes =
          await Indice.resumenesBusqueda(await _passIndice());
      if (id != _busquedaGlobalId || !mounted) return;
      setState(() => _busquedaGlobalTotal = resumenes.length);
      _add('· busqueda "$q" en ${resumenes.length} molde(s), de a 3…');
      final qLower = q.toLowerCase();
      var omitidos = 0;
      for (var i = 0; i < resumenes.length; i += 3) {
        if (id != _busquedaGlobalId || !mounted) return;
        final hasta =
            i + 3 > resumenes.length ? resumenes.length : i + 3;
        final lote = resumenes.sublist(i, hasta);
        final hitsLote = <({String molde, FichaArchivo fila})>[];
        // Maximo 3 SQL a la vez; cada lote muestra sus hits al salir.
        await Future.wait(lote.map((r) async {
          try {
            final filas = await CreateMoldeSql.filasDe(
              claveSql: r.passSql,
              molde: r.nombre,
            );
            for (final f in filas) {
              if (f.nombre.toLowerCase().contains(qLower) ||
                  f.tags.any((t) => t.toLowerCase().contains(qLower))) {
                hitsLote.add((molde: r.nombre, fila: f));
              }
            }
          } catch (_) {
            omitidos++;
          }
        }));
        if (id != _busquedaGlobalId || !mounted) return;
        setState(() {
          _busquedaGlobalResultados.addAll(hitsLote);
          _busquedaGlobalProcesados = hasta;
        });
      }
      _add('· busqueda "$q": ${_busquedaGlobalResultados.length} hit(s) '
          'en ${_busquedaGlobalProcesados} molde(s)'
          '${omitidos > 0 ? ', $omitidos omitido(s) sin .mld local' : ''}');
    } catch (e) {
      if (id == _busquedaGlobalId) _add('✗ busqueda global: $e');
    } finally {
      if (id == _busquedaGlobalId && mounted) {
        setState(() => _busquedaGlobalCorriendo = false);
      }
    }
  }
}

/// Campo + resultados progresivos de la busqueda global (pestana Moldes).
class MbBusquedaGlobalTags extends StatelessWidget {
  final _MediaBlockScreenState host;

  const MbBusquedaGlobalTags(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    final resultados = host._busquedaGlobalResultados;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: host._busquedaGlobalCtrl,
            style: const TextStyle(fontSize: 12),
            decoration: InputDecoration(
              hintText: 'Buscar tag en todos los moldes…',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              prefixIconConstraints:
                  const BoxConstraints(minWidth: 38, minHeight: 40),
              suffixIcon: host._busquedaGlobalCorriendo
                  ? const Padding(
                      padding: EdgeInsets.all(10),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : null,
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            onChanged: host._alCambiarBusquedaGlobal,
          ),
          if (host._busquedaGlobalCorriendo)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'buscando… ${host._busquedaGlobalProcesados}/'
                '${host._busquedaGlobalTotal} moldes',
                style:
                    TextStyle(fontSize: 11, color: Paleta.suave(context)),
              ),
            ),
          for (final r in resultados.take(50))
            ListTile(
              dense: true,
              title: Text(r.fila.nombre,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${r.molde}'
                '${r.fila.tags.isEmpty ? '' : ' · ${r.fila.tags.join(', ')}'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () async {
                await host._abrirMolde(r.molde);
                if (host.mbMounted) {
                  host._tagFiltroCtrl.text = host._busquedaGlobalCtrl.text;
                }
              },
            ),
          if (resultados.length > 50)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('+${resultados.length - 50} mas',
                  style: const TextStyle(fontSize: 11)),
            ),
        ],
      ),
    );
  }
}
