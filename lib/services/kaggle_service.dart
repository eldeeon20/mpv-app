import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Error HTTP de Kaggle con su status, para distinguir un 404 (dataset
/// inexistente) de un error de red, auth o servidor.
class KaggleHttpError implements Exception {
  final int status;
  final String mensaje;
  KaggleHttpError(this.status, this.mensaje);

  @override
  String toString() => mensaje;
}

/// Cliente mínimo de la API de Kaggle para subir datasets usando
/// token de API (username + key). Equivale a `ArchiveMode::Skip`:
/// el archivo cifrado se sube tal cual, sin comprimir.
class KaggleService {
  KaggleService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const _base = 'https://www.kaggle.com/api/v1';
  static const _timeout = Duration(seconds: 60);
  // Subidas: largo pero acotado (un .mld grande tarda).
  static const _timeoutSubida = Duration(minutes: 30);

  static String _basic(String user, String key) => key.startsWith('KGAT')
      // Token nuevo: la API lo acepta como Bearer.
      ? 'Bearer $key'
      : 'Basic ${base64Encode(utf8.encode('$user:$key'))}';

  /// Reintenta solo lo idempotente (GET / PUT del blob): ante timeout o
  /// corte de conexión. Los POST que crean datasets/versiones NO se
  /// reintentan para no duplicar.
  Future<T> _reintentar<T>(Future<T> Function() fn, {int intentos = 3}) async {
    Object? ultimo;
    for (var i = 0; i < intentos; i++) {
      try {
        return await fn();
      } on TimeoutException catch (e) {
        ultimo = e;
      } on http.ClientException catch (e) {
        ultimo = e;
      }
      await Future<void>.delayed(Duration(milliseconds: 400 * (i + 1)));
    }
    throw StateError('Kaggle: sin respuesta tras $intentos intentos ($ultimo)');
  }

  Future<void> validar(String user, String key) async {
    final r = await _reintentar(() => _client.get(
          Uri.parse('$_base/datasets/list?group=my&page=1'),
          headers: {'Authorization': _basic(user, key)},
        ).timeout(_timeout));
    if (r.statusCode != 200) {
      throw KaggleHttpError(
          r.statusCode, 'Kaggle auth falló (${r.statusCode})');
    }
  }

  /// 1) Pide token de subida: metadata + archivo en streaming (el
  ///    contenido va como file part, nunca entero en RAM).
  /// 2) Hace PUT del contenido a la URL devuelta, también en streaming.
  Future<String> subirArchivo({
    required String user,
    required String key,
    required String nombreRemoto,
    required File archivo,
  }) async {
    final stat = await archivo.stat();
    final modificado = stat.modified.toUtc().millisecondsSinceEpoch ~/ 1000;
    final url = Uri.parse(
      '$_base/datasets/upload/file/${stat.size}/$modificado',
    );
    final req = http.MultipartRequest('POST', url)
      ..headers['Authorization'] = _basic(user, key)
      ..fields['fileName'] = nombreRemoto
      ..files.add(http.MultipartFile(
        'file',
        archivo.openRead(),
        stat.size,
        filename: nombreRemoto,
      ));
    final res = await http.Response.fromStream(
        await _client.send(req).timeout(_timeoutSubida));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw KaggleHttpError(res.statusCode,
          'Kaggle upload/file falló (${res.statusCode}): ${res.body}');
    }
    final decoded = jsonDecode(res.body) as Map<String, dynamic>;
    final token = '${decoded['token'] ?? ''}';
    final createUrl = '${decoded['createUrl'] ?? ''}';
    if (token.isEmpty || createUrl.isEmpty) {
      throw StateError('Kaggle no devolvió token/createUrl');
    }

    await _reintentar(() async {
      final put = http.StreamedRequest('PUT', Uri.parse(createUrl))
        ..headers['x-ms-blob-type'] = 'BlockBlob'
        ..contentLength = stat.size;
      final respuesta = _client.send(put);
      await archivo.openRead().pipe(put.sink);
      final r = await http.Response.fromStream(
          await respuesta.timeout(_timeoutSubida));
      if (r.statusCode < 200 || r.statusCode >= 300) {
        throw KaggleHttpError(
            r.statusCode, 'Kaggle PUT falló (${r.statusCode}): ${r.body}');
      }
    });
    return token;
  }

  /// Lee [largo] bytes desde [inicio] de un archivo de dataset.
  /// Kaggle redirige a GCS, que soporta HTTP Range (kagglehub lo usa
  /// para reanudar). Si el server ignora el Range (200), se recorta acá.
  Future<Uint8List> leerRango({
    required String user,
    required String key,
    required String owner,
    required String dataset,
    required String archivo,
    required int inicio,
    required int largo,
  }) async {
    if (inicio < 0 || largo < 0) {
      throw ArgumentError('Kaggle: rango inválido');
    }
    if (largo == 0) return Uint8List(0);
    final url =
        Uri.parse('$_base/datasets/download/$owner/$dataset/$archivo');
    final r = await _client.get(url, headers: {
      'Authorization': _basic(user, key),
      'Range': 'bytes=$inicio-${inicio + largo - 1}',
    }).timeout(_timeoutSubida);
    if (r.statusCode == 206) {
      if (r.bodyBytes.length != largo) {
        throw KaggleHttpError(r.statusCode,
            'Kaggle Range incompleto (${r.bodyBytes.length} de $largo)');
      }
      return Uint8List.fromList(r.bodyBytes);
    }
    if (r.statusCode == 200) {
      // Ignoró el Range: se recorta del cuerpo completo.
      if (inicio + largo > r.bodyBytes.length) {
        throw KaggleHttpError(
            r.statusCode, 'Kaggle: el archivo remoto es más corto');
      }
      return Uint8List.sublistView(r.bodyBytes, inicio, inicio + largo);
    }
    throw KaggleHttpError(r.statusCode,
        'Kaggle download falló (${r.statusCode}): ${r.body}');
  }

  /// Cuota publicada por Kaggle (200 GB para datasets privados y
  /// 200 GB para modelos privados).
  static const cuotaPorEspacio = 200000000000;

  /// Espacio usado de datasets y modelos privados vía la API REST
  /// oficial con Bearer (KGAT_...). Devuelve bytes usados por espacio.
  Future<({int datasets, int modelos})> espacioUsado({
    required String token,
    required String owner,
  }) async {
    final ds = await _paged(token, '/api/v1/datasets/list', {'user': owner},
        'datasets');
    final usadoDs = ds.where(_privado).fold<int>(0, (a, d) => a + _tam(d));
    final mo = await _paged(token, '/api/v1/models/list', {'owner': owner},
        'models');
    final usadoMo = mo.where(_privado).fold<int>(0, (a, m) {
      var total = _tam(m);
      if (total == 0) {
        for (final i in (m['instances'] as List? ?? [])) {
          if (i is Map) total += _tam(i);
        }
      }
      return a + total;
    });
    return (datasets: usadoDs, modelos: usadoMo);
  }

  static bool _privado(Map m) =>
      m['isPrivate'] == true || m['is_private'] == true;

  static int _tam(Map m) {
    for (final k in ['totalBytes', 'total_bytes', 'totalSize', 'total_size']) {
      final v = m[k];
      if (v is num) return v.toInt();
    }
    return 0;
  }

  Future<List<Map<String, dynamic>>> _paged(
      String token, String path, Map<String, String> params, String key) async {
    final items = <Map<String, dynamic>>[];
    var pageToken = '';
    while (true) {
      final q = {...params, 'pageSize': '100',
        if (pageToken.isNotEmpty) 'pageToken': pageToken};
      final url = Uri.parse('https://www.kaggle.com$path').replace(
          queryParameters: q);
      final r = await _client.get(url, headers: {
        'Authorization': 'Bearer $token',
        'Accept': 'application/json',
      }).timeout(_timeout);
      if (r.statusCode < 200 || r.statusCode >= 300) {
        throw KaggleHttpError(
            r.statusCode, 'Kaggle REST ${r.statusCode}: ${r.body}');
      }
      final data = jsonDecode(r.body);
      if (data is List) {
        items.addAll(data.whereType<Map>().map(
            (e) => Map<String, dynamic>.from(e)));
        return items;
      }
      final mapa = data as Map<String, dynamic>;
      items.addAll((mapa[key] as List? ?? [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e)));
      pageToken = '${mapa['nextPageToken'] ?? ''}';
      if (pageToken.isEmpty) return items;
    }
  }

  Future<String> crearDataset({
    required String user,
    required String key,
    required String titulo,
    required String slug,
    required String token,
    bool privado = true,
  }) async {
    final body = jsonEncode({
      'title': titulo,
      'slug': slug,
      'ownerSlug': user,
      'licenseName': 'CC0-1.0',
      'isPrivate': privado,
      'convertToCsv': false,
      'files': [
        {'token': token},
      ],
    });
    final r = await _client.post(
      Uri.parse('$_base/datasets/create/new'),
      headers: {
        'Authorization': _basic(user, key),
        'Content-Type': 'application/json',
      },
      body: body,
    ).timeout(_timeout);
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw KaggleHttpError(
          r.statusCode, 'Kaggle create/new falló (${r.statusCode}): ${r.body}');
    }
    return r.body;
  }

  /// Crea un modelo (contenedor de instancias) en el espacio de modelos.
  Future<String> crearModelo({
    required String user,
    required String key,
    required String titulo,
    required String slug,
    bool privado = true,
  }) async {
    final r = await _client.post(
      Uri.parse('$_base/models/create/new'),
      headers: {
        'Authorization': _basic(user, key),
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'ownerSlug': user,
        'title': titulo,
        'slug': slug,
        'subtitle': titulo,
        'description': 'MediaBlock $titulo',
        'isPrivate': privado,
        'licenseName': 'Apache 2.0',
      }),
    ).timeout(_timeout);
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw KaggleHttpError(
          r.statusCode, 'Kaggle models/create/new (${r.statusCode}): ${r.body}');
    }
    return r.body;
  }

  /// Crea una instancia (variación) del modelo con el archivo subido.
  Future<String> crearInstanciaModelo({
    required String user,
    required String key,
    required String modelSlug,
    required String instanciaSlug,
    required String framework,
    required String token,
    String descripcion = '',
  }) async {
    final r = await _client.post(
      Uri.parse('$_base/models/$user/$modelSlug/create/instance'),
      headers: {
        'Authorization': _basic(user, key),
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'ownerSlug': user,
        'modelSlug': modelSlug,
        'instanceSlug': instanciaSlug,
        'framework': framework,
        'licenseName': 'Apache 2.0',
        'overview': descripcion,
        'usage': 'MediaBlock',
        'files': [
          {'token': token},
        ],
      }),
    ).timeout(_timeout);
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw KaggleHttpError(r.statusCode,
          'Kaggle models/create/instance (${r.statusCode}): ${r.body}');
    }
    return r.body;
  }

  /// Crea una versión nueva de la instancia del modelo.
  Future<String> crearVersionModelo({
    required String user,
    required String key,
    required String modelSlug,
    required String instanciaSlug,
    required String framework,
    required String token,
    required String notas,
  }) async {
    final r = await _client.post(
      Uri.parse('$_base/models/$user/$modelSlug/$framework/'
          '$instanciaSlug/create/version'),
      headers: {
        'Authorization': _basic(user, key),
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'ownerSlug': user,
        'modelSlug': modelSlug,
        'instanceSlug': instanciaSlug,
        'framework': framework,
        'versionNotes': notas,
        'files': [
          {'token': token},
        ],
      }),
    ).timeout(_timeout);
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw KaggleHttpError(r.statusCode,
          'Kaggle models/create/version (${r.statusCode}): ${r.body}');
    }
    return r.body;
  }

  Future<String> crearVersion({
    required String user,
    required String key,
    required String slug,
    required String token,
    required String notas,
    bool privado = true,
  }) async {
    final body = jsonEncode({
      'versionNotes': notas,
      'isPrivate': privado,
      'convertToCsv': false,
      'deleteOldVersions': false,
      'files': [
        {'token': token},
      ],
    });
    final r = await _client.post(
      Uri.parse('$_base/datasets/create/version/$user/$slug'),
      headers: {
        'Authorization': _basic(user, key),
        'Content-Type': 'application/json',
      },
      body: body,
    ).timeout(_timeout);
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw KaggleHttpError(r.statusCode,
          'Kaggle create/version falló (${r.statusCode}): ${r.body}');
    }
    return r.body;
  }

  void cerrar() => _client.close();
}
