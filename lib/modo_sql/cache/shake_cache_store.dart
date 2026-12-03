import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../services/shake_argon.dart';
import '../media_server/shake_xor_molde.dart';

class ShakeCacheItem {
  const ShakeCacheItem({
    required this.tipo,
    required this.molde,
    required this.archivo,
    required this.grupo,
    required this.datos,
    this.indice,
  });

  final String tipo;
  final String molde;
  final String archivo;
  final String grupo;
  final int? indice;
  final Uint8List datos;
}

class ShakeCacheStore {
  ShakeCacheStore._(
    this._directorio,
    this._salDerivacion,
    this._claveCifrado,
    this._claveMac,
  );

  static const _magic = [0x4d, 0x42, 0x43, 0x48];
  static const _version = 2;
  static const _claveContexto = 'mediablock-cache-shake-v2';
  static const _nombreManifiesto = 'manifest.bin';
  static const _longitudMac = 32;

  final Directory _directorio;
  final Uint8List _salDerivacion;
  final Uint8List _claveCifrado;
  final Uint8List _claveMac;
  final Map<String, _EntradaShake> _entradas = {};
  Future<void> _cola = Future<void>.value();
  bool _cerrada = false;

  static Future<ShakeCacheStore> abrir({
    required Directory directorio,
    required String passphrase,
  }) async {
    if (passphrase.isEmpty) {
      throw ArgumentError('cache SHAKE: la pass del índice está vacía');
    }
    await directorio.create(recursive: true);
    final archivoManifiesto =
        File('${directorio.path}${Platform.pathSeparator}$_nombreManifiesto');
    final salDerivacion = await archivoManifiesto.exists()
        ? await _leerSalDerivacion(archivoManifiesto)
        : ShakeXorMolde.nuevaSal();
    final derivada = await ShakeArgon.deriveKey(
      passphrase: passphrase,
      palabraClave: '$_claveContexto:${_hex(salDerivacion)}',
      bits: 512,
    );
    final claveCifrado = Uint8List.fromList(derivada.sublist(0, 32));
    final claveMac = Uint8List.fromList(derivada.sublist(32, 64));
    derivada.fillRange(0, derivada.length, 0);
    final store = ShakeCacheStore._(
      directorio,
      salDerivacion,
      claveCifrado,
      claveMac,
    );
    try {
      if (await archivoManifiesto.exists()) {
        await store._leerManifiesto();
        await store._limpiarHuerfanos();
      } else {
        await store._guardarManifiesto();
      }
    } catch (_) {
      store._borrarClaves();
      rethrow;
    }
    return store;
  }

  File get _archivoManifiesto =>
      File('${_directorio.path}${Platform.pathSeparator}$_nombreManifiesto');

  Future<Map<int, Uint8List>> leerTrozos({
    required String molde,
    required String archivo,
    required List<int> indices,
  }) {
    return _serial(() async {
      final resultado = <int, Uint8List>{};
      final tocadas = <_EntradaShake>[];
      for (final indice in indices.toSet()) {
        final id = await _id(
          tipo: 'trozo',
          molde: molde,
          archivo: archivo,
          indice: indice,
          grupo: '$archivo:$indice',
        );
        final entrada = _entradas[id];
        if (entrada == null) continue;
        resultado[indice] = await _leerEntrada(id, entrada);
        tocadas.add(entrada);
      }
      if (tocadas.isNotEmpty) {
        _tocar(tocadas);
        await _guardarManifiesto();
      }
      return resultado;
    });
  }

  Future<Uint8List?> leer({
    required String tipo,
    required String molde,
    required String archivo,
    required String grupo,
    int? indice,
  }) {
    return _serial(() async {
      final id = await _id(
        tipo: tipo,
        molde: molde,
        archivo: archivo,
        indice: indice,
        grupo: grupo,
      );
      final entrada = _entradas[id];
      if (entrada == null) return null;
      final datos = await _leerEntrada(id, entrada);
      _tocar([entrada]);
      await _guardarManifiesto();
      return datos;
    });
  }

  Future<void> guardar({
    required List<ShakeCacheItem> items,
    required int limiteMoldeBytes,
    required Set<String> tiposLimitados,
  }) {
    if (items.isEmpty) return Future<void>.value();
    if (items.any((item) => item.molde != items.first.molde)) {
      throw ArgumentError('cache SHAKE: una escritura debe usar un solo molde');
    }
    return _serial(() async {
      final anteriores = Map<String, _EntradaShake>.from(_entradas);
      final archivosViejos = <String>{};
      try {
        final ahora = DateTime.now().microsecondsSinceEpoch;
        for (final item in items) {
          final id = await _id(
            tipo: item.tipo,
            molde: item.molde,
            archivo: item.archivo,
            indice: item.indice,
            grupo: item.grupo,
          );
          final sal = ShakeXorMolde.nuevaSal();
          final cifrado = ShakeXorMolde.xorIndexedBlock(
            key: _claveCifrado,
            salt: sal,
            fileIndex: 0,
            blockIndex: item.indice ?? 0,
            input: item.datos,
          );
          final nombre = '$id-${_hex(sal.sublist(0, 8))}.bin';
          await _escribirAtomico(_archivoDato(nombre), cifrado);
          final mac = await _macBloque(id, sal, cifrado);
          final anterior = _entradas[id];
          if (anterior != null) archivosViejos.add(anterior.archivoDisco);
          _entradas[id] = _EntradaShake(
            id: id,
            tipo: item.tipo,
            molde: item.molde,
            archivo: item.archivo,
            grupo: item.grupo,
            indice: item.indice,
            tamano: item.datos.length,
            ultimo: ahora,
            sal: _hex(sal),
            mac: _hex(mac),
            archivoDisco: nombre,
          );
        }

        archivosViejos.addAll(
          _evictarMolde(
            molde: items.first.molde,
            limiteBytes: limiteMoldeBytes,
            tipos: tiposLimitados,
          ),
        );
        await _guardarManifiesto();
      } catch (_) {
        _entradas
          ..clear()
          ..addAll(anteriores);
        rethrow;
      }
      await _borrarNoReferenciados(archivosViejos);
    });
  }

  Future<int> bytes({
    String? molde,
    Set<String>? tipos,
  }) {
    return _serial(() async {
      return _entradas.values
          .where((entrada) =>
              (molde == null || entrada.molde == molde) &&
              (tipos == null || tipos.contains(entrada.tipo)))
          .fold<int>(0, (total, entrada) => total + entrada.tamano);
    });
  }

  Future<void> persistir() {
    return Future<void>.value();
  }

  Future<void> limpiar({
    String? molde,
    String? archivo,
    required Set<String> tipos,
  }) {
    return _serial(() async {
      final anteriores = Map<String, _EntradaShake>.from(_entradas);
      final borrados = <String>{};
      _entradas.removeWhere((_, entrada) {
        final coincide = tipos.contains(entrada.tipo) &&
            (molde == null || entrada.molde == molde) &&
            (archivo == null || entrada.archivo == archivo);
        if (coincide) borrados.add(entrada.archivoDisco);
        return coincide;
      });
      try {
        await _guardarManifiesto();
      } catch (_) {
        _entradas
          ..clear()
          ..addAll(anteriores);
        rethrow;
      }
      await _borrarNoReferenciados(borrados);
    });
  }

  Future<void> evictarGlobal(int limiteBytes) {
    if (limiteBytes <= 0) return Future<void>.value();
    return _serial(() async {
      final total = _entradas.values.fold<int>(
        0,
        (suma, entrada) => suma + entrada.tamano,
      );
      if (total <= limiteBytes) return;

      final anteriores = Map<String, _EntradaShake>.from(_entradas);
      final borrados = <String>{};
      var restante = total;
      for (final grupo in _grupos(_entradas.values).entries.toList()
        ..sort((a, b) => a.value.ultimo.compareTo(b.value.ultimo))) {
        if (restante <= limiteBytes) break;
        for (final entrada in grupo.value.entradas) {
          _entradas.remove(entrada.id);
          borrados.add(entrada.archivoDisco);
          restante -= entrada.tamano;
        }
      }
      try {
        await _guardarManifiesto();
      } catch (_) {
        _entradas
          ..clear()
          ..addAll(anteriores);
        rethrow;
      }
      await _borrarNoReferenciados(borrados);
    });
  }

  Future<void> cerrar() {
    return _serial(() async {
      _cerrada = true;
      _borrarClaves();
    });
  }

  static Future<Uint8List> _leerSalDerivacion(File archivo) async {
    final handle = await archivo.open();
    try {
      final longitudCabecera = _magic.length + 1 + ShakeXorMolde.saltLength;
      final cabecera = await handle.read(longitudCabecera);
      if (cabecera.length != longitudCabecera ||
          !_iguales(
            cabecera.sublist(0, _magic.length),
            _magic,
          ) ||
          cabecera[_magic.length] != _version) {
        throw const FormatException('cache SHAKE: cabecera inválida');
      }
      return Uint8List.fromList(
        cabecera.sublist(_magic.length + 1, longitudCabecera),
      );
    } finally {
      await handle.close();
    }
  }

  void _borrarClaves() {
    _claveCifrado.fillRange(0, _claveCifrado.length, 0);
    _claveMac.fillRange(0, _claveMac.length, 0);
  }

  Future<Uint8List> _leerEntrada(String id, _EntradaShake entrada) async {
    if (entrada.id != id || !_nombreDatoValido(id, entrada.archivoDisco)) {
      throw StateError('cache SHAKE: metadatos de entrada inválidos');
    }
    final cifrado = await _archivoDato(entrada.archivoDisco).readAsBytes();
    final sal = _desdeHex(entrada.sal, ShakeXorMolde.saltLength);
    final mac = _desdeHex(entrada.mac, _longitudMac);
    final esperado = await _macBloque(id, sal, cifrado);
    if (!_igualesConstantes(mac, esperado)) {
      throw StateError('cache SHAKE: autenticación de bloque falló');
    }
    final datos = ShakeXorMolde.xorIndexedBlock(
      key: _claveCifrado,
      salt: sal,
      fileIndex: 0,
      blockIndex: entrada.indice ?? 0,
      input: cifrado,
    );
    if (datos.length != entrada.tamano) {
      throw StateError('cache SHAKE: tamaño de bloque no coincide');
    }
    return datos;
  }

  Future<void> _leerManifiesto() async {
    final bytes = await _archivoManifiesto.readAsBytes();
    final inicioSal = _magic.length + 1 + ShakeXorMolde.saltLength;
    final inicioCifrado = inicioSal + ShakeXorMolde.saltLength;
    if (bytes.length < inicioCifrado + _longitudMac ||
        !_iguales(bytes.sublist(0, _magic.length), _magic) ||
        bytes[_magic.length] != _version) {
      throw const FormatException('cache SHAKE: manifiesto inválido');
    }

    final cuerpo = Uint8List.sublistView(bytes, 0, bytes.length - _longitudMac);
    final macAlmacenado = Uint8List.sublistView(bytes, bytes.length - _longitudMac);
    final macEsperado = await _mac(cuerpo);
    if (!_igualesConstantes(macAlmacenado, macEsperado)) {
      throw StateError('cache SHAKE: pass incorrecta o manifiesto alterado');
    }

    final salDerivacion = Uint8List.sublistView(
      bytes,
      _magic.length + 1,
      inicioSal,
    );
    if (!_iguales(salDerivacion, _salDerivacion)) {
      throw const FormatException('cache SHAKE: sal de derivación no coincide');
    }
    final sal = Uint8List.sublistView(bytes, inicioSal, inicioCifrado);
    final claro = ShakeXorMolde.xorManifest(
      key: _claveCifrado,
      salt: sal,
      input: Uint8List.sublistView(bytes, inicioCifrado, bytes.length - _longitudMac),
    );
    final raiz = jsonDecode(utf8.decode(claro)) as Map<String, dynamic>;
    if (raiz['version'] != _version || raiz['entradas'] is! List) {
      throw const FormatException('cache SHAKE: versión de manifiesto inválida');
    }
    for (final valor in raiz['entradas'] as List) {
      if (valor is! Map<String, dynamic>) {
        throw const FormatException('cache SHAKE: entrada inválida');
      }
      final entrada = _EntradaShake.desdeJson(valor);
      if (_entradas.containsKey(entrada.id)) {
        throw const FormatException('cache SHAKE: ID de entrada duplicado');
      }
      _entradas[entrada.id] = entrada;
    }
  }

  Future<void> _guardarManifiesto() async {
    final sal = ShakeXorMolde.nuevaSal();
    final claro = Uint8List.fromList(utf8.encode(jsonEncode({
      'version': _version,
      'entradas': [
        for (final entrada in _entradas.values) entrada.aJson(),
      ],
    })));
    final cifrado = ShakeXorMolde.xorManifest(
      key: _claveCifrado,
      salt: sal,
      input: claro,
    );
    final cabecera = Uint8List.fromList([
      ..._magic,
      _version,
      ..._salDerivacion,
      ...sal,
    ]);
    final cuerpo = Uint8List.fromList([...cabecera, ...cifrado]);
    final mac = await _mac(cuerpo);
    await _escribirAtomico(
      _archivoManifiesto,
      Uint8List.fromList([...cuerpo, ...mac]),
    );
  }

  List<String> _evictarMolde({
    required String molde,
    required int limiteBytes,
    required Set<String> tipos,
  }) {
    final borrados = <String>[];
    var total = _entradas.values
        .where((entrada) =>
            entrada.molde == molde && tipos.contains(entrada.tipo))
        .fold<int>(0, (suma, entrada) => suma + entrada.tamano);
    while (total > limiteBytes) {
      final candidatos = _grupos(
        _entradas.values.where(
          (entrada) => entrada.molde == molde && tipos.contains(entrada.tipo),
        ),
      ).entries.toList()
        ..sort((a, b) => a.value.ultimo.compareTo(b.value.ultimo));
      if (candidatos.isEmpty) break;
      for (final entrada in candidatos.first.value.entradas) {
        _entradas.remove(entrada.id);
        borrados.add(entrada.archivoDisco);
        total -= entrada.tamano;
      }
    }
    return borrados;
  }

  Map<String, _GrupoShake> _grupos(Iterable<_EntradaShake> entradas) {
    final grupos = <String, _GrupoShake>{};
    for (final entrada in entradas) {
      final llave = '${entrada.molde}\u0000${entrada.grupo}';
      final grupo = grupos.putIfAbsent(llave, _GrupoShake.new);
      grupo.entradas.add(entrada);
      if (grupo.entradas.length == 1 || entrada.ultimo < grupo.ultimo) {
        grupo.ultimo = entrada.ultimo;
      }
    }
    return grupos;
  }

  void _tocar(Iterable<_EntradaShake> tocadas) {
    final ahora = DateTime.now().microsecondsSinceEpoch;
    final grupos = tocadas
        .map((entrada) => '${entrada.molde}\u0000${entrada.grupo}')
        .toSet();
    for (final entrada in _entradas.values) {
      if (grupos.contains('${entrada.molde}\u0000${entrada.grupo}')) {
        entrada.ultimo = ahora;
      }
    }
  }

  Future<void> _borrarNoReferenciados(Set<String> nombres) async {
    final usados = _entradas.values.map((entrada) => entrada.archivoDisco).toSet();
    for (final nombre in nombres) {
      if (usados.contains(nombre) || !_nombreDatoValido('', nombre)) continue;
      final archivo = _archivoDato(nombre);
      if (await archivo.exists()) await archivo.delete();
    }
  }

  Future<void> _limpiarHuerfanos() async {
    final usados = _entradas.values.map((entrada) => entrada.archivoDisco).toSet();
    await for (final entidad in _directorio.list(followLinks: false)) {
      if (entidad is! File) continue;
      final nombre = entidad.uri.pathSegments.last;
      if (RegExp(r'^[0-9a-f]{64}-[0-9a-f]{16}\.bin$').hasMatch(nombre) &&
          !usados.contains(nombre)) {
        await entidad.delete();
      }
    }
  }

  File _archivoDato(String nombre) =>
      File('${_directorio.path}${Platform.pathSeparator}$nombre');

  Future<String> _id({
    required String tipo,
    required String molde,
    required String archivo,
    int? indice,
    required String grupo,
  }) async {
    final identidad =
        utf8.encode(jsonEncode([tipo, molde, archivo, indice, grupo]));
    final hash = await Sha256().hash(identidad);
    return _hex(hash.bytes);
  }

  Future<Uint8List> _macBloque(
    String id,
    Uint8List sal,
    List<int> cifrado,
  ) {
    return _mac([
      ...utf8.encode('cache-shake-block-v1\u0000'),
      ...utf8.encode(id),
      ...sal,
      ...cifrado,
    ]);
  }

  Future<Uint8List> _mac(List<int> datos) async {
    final mac = await Hmac.sha256().calculateMac(
      datos,
      secretKey: SecretKey(_claveMac),
    );
    return Uint8List.fromList(mac.bytes);
  }

  Future<void> _escribirAtomico(File destino, List<int> bytes) async {
    final temporal = File(
      '${destino.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await temporal.writeAsBytes(bytes, flush: true);
    await temporal.rename(destino.path);
  }

  bool _nombreDatoValido(String id, String nombre) {
    if (id.isEmpty) {
      return RegExp(r'^[0-9a-f]{64}-[0-9a-f]{16}\.bin$').hasMatch(nombre);
    }
    return RegExp('^$id-[0-9a-f]{16}\\.bin\$').hasMatch(nombre);
  }

  Future<T> _serial<T>(Future<T> Function() operacion) {
    final resultado = _cola.then((_) {
      if (_cerrada) throw StateError('cache SHAKE: sesión cerrada');
      return operacion();
    });
    _cola = resultado.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return resultado;
  }

  static bool _iguales(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _igualesConstantes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diferencia = 0;
    for (var i = 0; i < a.length; i++) {
      diferencia |= a[i] ^ b[i];
    }
    return diferencia == 0;
  }

  static Uint8List _desdeHex(String valor, int longitud) {
    if (valor.length != longitud * 2 ||
        !RegExp('^[0-9a-f]{${longitud * 2}}\$').hasMatch(valor)) {
      throw const FormatException('cache SHAKE: hexadecimal inválido');
    }
    return Uint8List.fromList([
      for (var i = 0; i < valor.length; i += 2)
        int.parse(valor.substring(i, i + 2), radix: 16),
    ]);
  }

  static String _hex(List<int> bytes) =>
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

class _EntradaShake {
  _EntradaShake({
    required this.id,
    required this.tipo,
    required this.molde,
    required this.archivo,
    required this.grupo,
    required this.indice,
    required this.tamano,
    required this.ultimo,
    required this.sal,
    required this.mac,
    required this.archivoDisco,
  });

  final String id;
  final String tipo;
  final String molde;
  final String archivo;
  final String grupo;
  final int? indice;
  final int tamano;
  int ultimo;
  final String sal;
  final String mac;
  final String archivoDisco;

  Map<String, Object?> aJson() => {
        'id': id,
        'tipo': tipo,
        'molde': molde,
        'archivo': archivo,
        'grupo': grupo,
        'indice': indice,
        'tamano': tamano,
        'ultimo': ultimo,
        'sal': sal,
        'mac': mac,
        'archivoDisco': archivoDisco,
      };

  static _EntradaShake desdeJson(Map<String, dynamic> datos) {
    final id = datos['id'];
    final archivoDisco = datos['archivoDisco'];
    final tipo = datos['tipo'];
    final molde = datos['molde'];
    final archivo = datos['archivo'];
    final grupo = datos['grupo'];
    final indice = datos['indice'];
    final tamano = datos['tamano'];
    final ultimo = datos['ultimo'];
    final sal = datos['sal'];
    final mac = datos['mac'];
    if (id is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(id) ||
        archivoDisco is! String ||
        !RegExp('^$id-[0-9a-f]{16}\\.bin\$').hasMatch(archivoDisco) ||
        tipo is! String ||
        molde is! String ||
        archivo is! String ||
        grupo is! String ||
        (indice != null && indice is! int) ||
        tamano is! int ||
        tamano < 0 ||
        ultimo is! int ||
        sal is! String ||
        sal.length != ShakeXorMolde.saltLength * 2 ||
        mac is! String ||
        mac.length != ShakeCacheStore._longitudMac * 2) {
      throw const FormatException('cache SHAKE: metadatos de entrada inválidos');
    }
    return _EntradaShake(
      id: id,
      tipo: tipo,
      molde: molde,
      archivo: archivo,
      grupo: grupo,
      indice: indice as int?,
      tamano: tamano,
      ultimo: ultimo,
      sal: sal,
      mac: mac,
      archivoDisco: archivoDisco,
    );
  }
}

class _GrupoShake {
  final List<_EntradaShake> entradas = [];
  int ultimo = 0;
}
