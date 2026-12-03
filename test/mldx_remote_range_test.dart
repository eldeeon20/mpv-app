import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pr_app/modo_sql/app/claves_app.dart';
import 'package:pr_app/modo_sql/cache/sesion_cache.dart';
import 'package:pr_app/modo_sql/cache/trozo_cache.dart';
import 'package:pr_app/modo_sql/media_server/base.dart';
import 'package:pr_app/modo_sql/media_server/claves_molde_v3.dart';
import 'package:pr_app/modo_sql/media_server/duro.dart';
import 'package:pr_app/modo_sql/media_server/shake_xor_molde.dart';
import 'package:pr_app/modo_sql/tool/create_molde_sql.dart';
import 'package:pr_app/services/shake_argon.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loads remote MLDX metadata and payload through partial ranges',
      () async {
    final root = await Directory.systemTemp.createTemp('mldx_ranges_');
    final support = Directory('${root.path}/support');
    final sources = Directory('${root.path}/sources');
    await support.create();
    await sources.create();

    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        return support.path;
      }
      throw MissingPluginException(
        'Unexpected path_provider call: ${call.method}',
      );
    });

    const moldName = 'remote_ranges';
    const sqlPassword = 'remote-range-sql-password';
    const moldPassword = 'remote-range-mold-password';
    final sourceBytes = Uint8List.fromList(
      List<int>.generate(12000, (index) => index & 0xff),
    );
    await File('${sources.path}/payload.dat').writeAsBytes(sourceBytes);
    final key = await ShakeArgon.deriveKey(
      passphrase: 'remote-range-master-key',
      palabraClave: 'remote-range-test',
      bits: 512,
    );
    await File('${support.path}/global_mold.key').writeAsBytes(key);

    final oldRemote = CreateMoldeSql.remoto;
    final oldCacheResolver = CreateMoldeSql.cacheManifiesto;
    final remoteCalls = <_RequestedRange>[];
    final metadataCache = _InMemoryMetadataCache(moldName);
    addTearDown(() async {
      CreateMoldeSql.remoto = oldRemote;
      CreateMoldeSql.cacheManifiesto = oldCacheResolver;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      await root.delete(recursive: true);
    });

    expect(
      await CreateMoldeSql.crear(
        nombre: moldName,
        origenDir: sources.path,
        clave: sqlPassword,
        passMolde: moldPassword,
        trozoClaro: 4096,
        cifrado: ShakeXorMolde.marker,
      ),
      1,
    );
    final info = await CreateMoldeSql.moldeInfo(
      claveSql: sqlPassword,
      molde: moldName,
    );
    expect(info, isNotNull);
    final localInfo = info!;
    final moldBytes = await File(localInfo.ruta).readAsBytes();
    final ring = await ClavesApp().llaveGlobalMolde();
    final manifestKey = await ClavesMoldeV3.derivarClaveMetadatosV4(
      claveMolde: moldPassword,
      anillo: ring,
      salMoldeHex: localInfo.sal,
    );
    final header = ShakeXorMolde.leerCabecera(
      Uint8List.sublistView(moldBytes, 0, ShakeXorMolde.headerLength),
    );
    final files = await ShakeXorMolde.leerManifiestoArchivo(
      path: localInfo.ruta,
      key: manifestKey,
      expectedSalt: header.salt,
    );
    final entry = files.single;
    final offset = entry['offset']! as int;
    final length = entry['length']! as int;
    final name = entry['name']! as String;
    final format = entry['format']! as String;
    final file = FichaArchivo(
      id: entry['fileId']! as int,
      molde: moldName,
      nombre: name,
      formato: format,
      tamano: length,
      inicio: offset,
      fin: offset + length,
      fecha: entry['modified']! as int,
      tags: const [],
      trozo: entry['chunkSize']! as int,
    );
    final remoteInfo = MoldeInfo(
      nombre: localInfo.nombre,
      ruta: 'hf://example/remote_ranges.mld',
      fecha: localInfo.fecha,
      total: localInfo.total,
      sal: localInfo.sal,
      cifrado: localInfo.cifrado,
      semilla: localInfo.semilla,
      hf: localInfo.hf,
    );
    CreateMoldeSql.cacheManifiesto = (_) => metadataCache;
    CreateMoldeSql.remoto = (molde, start, rangeLength) async {
      expect(molde, moldName);
      remoteCalls.add(_RequestedRange(start, rangeLength));
      if (start < 0 ||
          rangeLength <= 0 ||
          start + rangeLength > moldBytes.length) {
        throw RangeError('requested range outside the MLDX fixture');
      }
      return Uint8List.fromList(
        moldBytes.sublist(start, start + rangeLength),
      );
    };

    final actual = await CreateMoldeSql.pedirRango(
      claveSql: sqlPassword,
      passMolde: moldPassword,
      molde: moldName,
      archivo: name,
      desde: 0,
      hasta: 100,
      info: remoteInfo,
      filas: [file],
    );

    expect(actual, sourceBytes.sublist(0, 100));
    final dataRange = _RequestedRange(
      Duro.offsetDe(file.inicio, 0, file.trozo),
      Duro.largoDe(0, file.tamano, file.trozo),
    );
    expect(
      remoteCalls.map((range) => '${range.start}:${range.length}'),
      [
        '0:${ShakeXorMolde.magic.length + 1}',
        '0:${ShakeXorMolde.headerLength}',
        '${header.manifestOffset}:${header.manifestLength}',
        '${dataRange.start}:${dataRange.length}',
      ],
      reason: 'only the header, manifest and requested payload chunk are read',
    );
    expect(
      remoteCalls.every((range) => range.length < localInfo.total),
      isTrue,
      reason: 'the remote reader must not request the complete MLDX file',
    );
    expect(
      metadataCache.savedRanges
          .map((range) => '${range.start}:${range.length}'),
      [
        '0:${ShakeXorMolde.magic.length + 1}',
        '0:${ShakeXorMolde.headerLength}',
        '${header.manifestOffset}:${header.manifestLength}',
      ],
    );
  });
}

class _RequestedRange {
  const _RequestedRange(this.start, this.length);

  final int start;
  final int length;
}

class _InMemoryMetadataCache extends TrozoCache {
  _InMemoryMetadataCache(String molde)
      : super(sesion: SesionCache(), molde: molde);

  final Map<String, Uint8List> _values = {};
  final List<_RequestedRange> savedRanges = [];

  String _key(String archivo, String identidad, int inicio, int largo) =>
      '$archivo:$identidad:$inicio:$largo';

  @override
  Future<Uint8List?> leerRangoMetadata({
    required String archivo,
    required String identidad,
    required int inicio,
    required int largo,
  }) async {
    final value = _values[_key(archivo, identidad, inicio, largo)];
    return value == null ? null : Uint8List.fromList(value);
  }

  @override
  Future<void> guardarRangoMetadata({
    required String archivo,
    required String identidad,
    required int inicio,
    required int largo,
    required Uint8List datos,
  }) async {
    _values[_key(archivo, identidad, inicio, largo)] =
        Uint8List.fromList(datos);
    savedRanges.add(_RequestedRange(inicio, largo));
  }
}
