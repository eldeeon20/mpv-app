import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Cliente mínimo de la API de Kaggle para subir datasets usando
/// token de API (username + key). Equivale a `ArchiveMode::Skip`:
/// el archivo cifrado se sube tal cual, sin comprimir.
class KaggleService {
  KaggleService({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;
  static const _base = 'https://www.kaggle.com/api/v1.0';

  static String _basic(String user, String key) =>
      'Basic ${base64Encode(utf8.encode('$user:$key'))}';

  Future<void> validar(String user, String key) async {
    final r = await _client.get(
      Uri.parse('$_base/users/$user'),
      headers: {'Authorization': _basic(user, key)},
    );
    if (r.statusCode != 200) {
      throw StateError('Kaggle auth falló (${r.statusCode}): ${r.body}');
    }
  }

  /// 1) Pide token de subida para un archivo.
  /// 2) Hace PUT del contenido a la URL devuelta.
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
      ..fields['fileName'] = nombreRemoto;
    final res = await _client.send(req);
    final body = await http.Response.fromStream(res);
    if (body.statusCode < 200 || body.statusCode >= 300) {
      throw StateError(
          'Kaggle upload/file falló (${body.statusCode}): ${body.body}');
    }
    final decoded = jsonDecode(body.body) as Map<String, dynamic>;
    final token = '${decoded['token'] ?? ''}';
    final createUrl = '${decoded['createUrl'] ?? ''}';
    if (token.isEmpty || createUrl.isEmpty) {
      throw StateError('Kaggle no devolvió token/createUrl');
    }

    final datos = await archivo.readAsBytes();
    final put = await _client.put(
      Uri.parse(createUrl),
      headers: {
        'Content-Length': '${datos.length}',
        'x-ms-blob-type': 'BlockBlob',
      },
      body: datos,
    );
    if (put.statusCode < 200 || put.statusCode >= 300) {
      throw StateError('Kaggle PUT falló (${put.statusCode}): ${put.body}');
    }
    return token;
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
    );
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw StateError('Kaggle create/new falló (${r.statusCode}): ${r.body}');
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
    );
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw StateError('Kaggle create/version falló (${r.statusCode}): ${r.body}');
    }
    return r.body;
  }

  void cerrar() => _client.close();
}
