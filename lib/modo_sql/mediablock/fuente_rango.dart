part of '../mediablock_screen.dart';

/// Lee [largo] bytes desde [absoluto] del .mld remoto de [molde].
/// Es la firma de `CreateMoldeSql.remoto` (null = no se pudo).
typedef FuenteRangoLeer = Future<Uint8List?> Function(
    String molde, int absoluto, int largo);

/// Una fuente de rango disponible para un molde concreto: solo entra
/// si el molde tiene respaldo registrado en esa nube/servidor.
class FuenteRango {
  /// 'huggingface' | 'telegram' | 'kaggle' | 'servidor'.
  final String nombre;
  final FuenteRangoLeer leer;

  const FuenteRango(this.nombre, this.leer);
}

/// Pool de fuentes de rango para moldes sin .mld local.
///
/// Elige entre las fuentes donde el molde tiene respaldo la MENOS
/// llamada (contador acumulado persistido en `Settings`), para no
/// gastar siempre la misma nube. Si la elegida falla o devuelve un
/// rango incompleto, prueba la siguiente en el mismo pedido.
class FuenteRangoPool {
  FuenteRangoPool._();

  /// Llamadas acumuladas a la fuente (0 si nunca se llamó).
  static int llamadas(String fuente) =>
      Settings.instance.fuenteRangoLlamadas[fuente] ?? 0;

  static Timer? _guardadoT;

  static void _anotar(String fuente) {
    final mapa = Settings.instance.fuenteRangoLlamadas;
    mapa[fuente] = (mapa[fuente] ?? 0) + 1;
    // Persistir con debounce: en una sesion de lectura hay muchas
    // llamadas y guardar en cada una escribiria app.db sin parar.
    _guardadoT?.cancel();
    _guardadoT = Timer(const Duration(seconds: 5), () {
      unawaited(Settings.instance.save());
    });
  }

  /// Ordena por menor cantidad de llamadas; en empate manda el orden
  /// de armado (HF, Telegram, Kaggle, Servidor).
  static List<FuenteRango> ordenar(List<FuenteRango> fuentes) {
    final conIndice = [
      for (var i = 0; i < fuentes.length; i++) (i, fuentes[i]),
    ];
    conIndice.sort((a, b) {
      final porLlamadas = llamadas(a.$2.nombre).compareTo(llamadas(b.$2.nombre));
      return porLlamadas != 0 ? porLlamadas : a.$1.compareTo(b.$1);
    });
    return [for (final e in conIndice) e.$2];
  }

  /// Arma el `remoto` para un molde a partir de sus fuentes con
  /// respaldo. `null` si el molde no tiene ninguna (comportamiento
  /// de antes: pedirRango avisa que no hay copia remota).
  static FuenteRangoLeer? remotoDe(
    String molde,
    List<FuenteRango> fuentes, {
    void Function(String s)? log,
  }) {
    if (fuentes.isEmpty) return null;
    final ordenadas = ordenar(fuentes);
    log?.call('· fuentes de rango de "$molde": '
        '${ordenadas.map((f) => '${f.nombre}(${llamadas(f.nombre)})').join(', ')} '
        '(menor llamadas primero)');
    return (String m, int absoluto, int largo) async {
      // Se reordena en cada pedido: el contador crece con cada
      // llamada, asi la proxima puede salir por otra fuente.
      for (final fuente in ordenar(fuentes)) {
        _anotar(fuente.nombre);
        try {
          final bytes = await fuente.leer(m, absoluto, largo);
          if (bytes != null && bytes.length == largo) return bytes;
          log?.call('⚠ fuente ${fuente.nombre}: rango incompleto '
              '(${bytes?.length ?? 0}/$largo), pruebo otra');
        } catch (e) {
          log?.call('⚠ fuente ${fuente.nombre}: $e, pruebo otra');
        }
      }
      return null;
    };
  }

  /// Cola de lecturas por server: una `ConexionP2P` baja UN rango por
  /// vez (_bajarRango usa estado unico de la conexion).
  static Future<void> _colaServer = Future.value();

  /// Rango desde un servidor de bloques ya conectado y autenticado:
  /// baja solo [largo] bytes desde [absoluto] (protocolo `get` con
  /// start/length, de a 8 MiB adentro) a un temporal y los devuelve
  /// en memoria. El temporal se borra siempre.
  static Future<Uint8List?> rangoDesdeServer(
    ConexionP2P conexion,
    String archivoRemoto,
    int absoluto,
    int largo,
  ) {
    final trabajo = _colaServer.then((_) async {
      final dir = await Directory.systemTemp.createTemp('mpv_srv_range_');
      final temp =
          File('${dir.path}${Platform.pathSeparator}rango.mld.part');
      try {
        await conexion.bajarArchivo(
          archivoRemoto,
          temp,
          inicio: absoluto,
          largo: largo,
        );
        return await temp.readAsBytes();
      } finally {
        // Windows: el temporal puede seguir ocupado un instante
        // (cierre del sink de la conexion). Reintentar unas veces
        // y, si sigue, dejarlo sin tapar el resultado ya leido:
        // un error de borrado aca perdia los bytes descargados.
        for (var i = 0; i < 10; i++) {
          try {
            await dir.delete(recursive: true);
            break;
          } catch (_) {
            await Future.delayed(const Duration(milliseconds: 50));
          }
        }
      }
    });
    _colaServer = trabajo.then<void>(
      (_) {},
      onError: (_, __) {},
    );
    return trabajo;
  }
}
