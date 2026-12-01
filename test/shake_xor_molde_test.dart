import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:pr_app/modo_sql/app/claves_app.dart';
import 'package:pr_app/modo_sql/media_server/base.dart';
import 'package:pr_app/modo_sql/media_server/claves_molde_v3.dart';
import 'package:pr_app/modo_sql/media_server/shake_xor_molde.dart';
import 'package:pr_app/modo_sql/tool/create_molde_sql.dart';
import 'package:pr_app/modo_sql/preview_molde.dart';
import 'package:pr_app/services/shake_argon.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loads the master key from global_mold.key in app support', () async {
    final root = await Directory.systemTemp.createTemp('claves_app_disk_');
    final support = Directory('${root.path}/support');
    await support.create();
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
    final generated = await ShakeArgon.deriveKey(
      passphrase: 'CI master-key test passphrase',
      palabraClave: 'CI master-key test keyword',
      bits: 512,
    );
    await File('${support.path}/global_mold.key').writeAsBytes(generated);
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      await root.delete(recursive: true);
    });

    final loaded = await ClavesApp().llaveGlobalMolde();
    expect(generated, hasLength(64));
    expect(loaded.length * 8, 512);
    expect(loaded, generated);
  });

  test('refuses to create a v4 mold and leaves no file without master key',
      () async {
    final root = await Directory.systemTemp.createTemp('mldx_missing_key_');
    final support = Directory('${root.path}/support');
    final sources = Directory('${root.path}/sources');
    await support.create();
    await sources.create();
    await File('${sources.path}/payload.txt').writeAsString('payload');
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
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      await root.delete(recursive: true);
    });

    await expectLater(
      CreateMoldeSql.crear(
        nombre: 'missing_master',
        origenDir: sources.path,
        clave: 'sql password',
        passMolde: 'mold password',
        cifrado: ShakeXorMolde.marker,
      ),
      throwsA(isA<StateError>()),
    );
    expect(
      await File('${support.path}/media_server/missing_master.mld').exists(),
      isFalse,
    );
  });

  test('encrypts three text files and stores their encrypted metadata last',
      () async {
    final root = await Directory.systemTemp.createTemp('mldx_metadata_last_');
    final support = Directory('${root.path}/support');
    final sources = Directory('${root.path}/sources');
    await support.create();
    await sources.create();
    final testKey = await ShakeArgon.deriveKey(
      passphrase: 'CI v4 round-trip master passphrase',
      palabraClave: 'CI v4 round-trip master keyword',
      bits: 512,
    );
    await File('${support.path}/global_mold.key').writeAsBytes(testKey);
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
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      await root.delete(recursive: true);
    });

    const moldName = 'metadata_last';
    const sqlPassword = 'sql test password';
    const moldPassword = 'mold test password';
    final originalFiles = <String, List<int>>{
      '0.txt': utf8.encode('first payload'),
      '1.txt': utf8.encode('second payload'),
      '2.txt': utf8.encode('third payload'),
    };
    for (final entry in originalFiles.entries) {
      await File('${sources.path}/${entry.key}').writeAsBytes(entry.value);
    }

    expect(
      await CreateMoldeSql.crear(
        nombre: moldName,
        origenDir: sources.path,
        clave: sqlPassword,
        passMolde: moldPassword,
        trozoClaro: 16 * 1024 * 1024,
        tagsPorArchivo: const {
          '0.txt': ['gatitos'],
          '2.txt': ['gatitos'],
        },
        cifrado: ShakeXorMolde.marker,
      ),
      3,
    );

    final info = await CreateMoldeSql.moldeInfo(
      claveSql: sqlPassword,
      molde: moldName,
    );
    expect(info, isNotNull);
    final mold = info!;
    final ring = await ClavesApp().llaveGlobalMolde();
    expect(ring, testKey);
    final metadataKey = await ClavesMoldeV3.derivarClaveMetadatosV4(
      claveMolde: moldPassword,
      anillo: ring,
      salMoldeHex: mold.sal,
    );
    final bytes = await File(mold.ruta).readAsBytes();
    final version = ShakeXorMolde.versionDesdePrefijo(
      Uint8List.sublistView(bytes, 0, ShakeXorMolde.magic.length + 1),
    );
    expect(version, ShakeXorMolde.version);
    final header = ShakeXorMolde.leerCabecera(
      Uint8List.sublistView(bytes, 0, ShakeXorMolde.headerLength),
    );
    final manifestStart = header.manifestOffset!;
    final manifestLength = header.manifestLength!;
    expect(manifestStart + manifestLength, bytes.length);
    expect(manifestStart, greaterThan(ShakeXorMolde.headerLength));

    final encryptedMetadata =
        Uint8List.sublistView(bytes, manifestStart, bytes.length);
    expect(
      latin1.decode(encryptedMetadata),
      isNot(contains('0.txt')),
    );
    final clearMetadata = ShakeXorMolde.xorManifest(
      key: metadataKey,
      salt: header.salt,
      input: Uint8List.fromList(encryptedMetadata),
    );
    final manifest = ShakeXorMolde.decodificarManifiesto(clearMetadata);
    expect(manifest.map((entry) => entry['name']), [
      '0.txt',
      '1.txt',
      '2.txt',
    ]);
    expect(manifest.map((entry) => entry['fileId']), [0, 1, 2]);
    ShakeXorMolde.validarSaltsArchivos(manifest, header.salt);
    expect(
      await ShakeXorMolde.leerManifiestoArchivo(
        path: mold.ruta,
        key: metadataKey,
        expectedSalt: header.salt,
      ),
      manifest,
    );

    final byTag = await CreateMoldeSql.filasPorTag(
      claveSql: sqlPassword,
      molde: moldName,
      tag: 'gatitos',
    );
    expect(byTag.map((file) => file.id), [0, 2]);
    final rows = await CreateMoldeSql.filasDe(
      claveSql: sqlPassword,
      molde: moldName,
    );
    final keyFile = File('${support.path}/global_mold.key');
    await keyFile.delete();
    await expectLater(
      CreateMoldeSql.filasDe(claveSql: sqlPassword, molde: moldName),
      throwsA(isA<StateError>()),
    );
    await keyFile.writeAsBytes(testKey, flush: true);
    for (final file in byTag) {
      final clear = await CreateMoldeSql.pedirRango(
        claveSql: sqlPassword,
        passMolde: moldPassword,
        molde: moldName,
        archivo: file.nombre,
        desde: 0,
        hasta: file.tamano,
        info: mold,
        filas: rows,
      );
      expect(clear, originalFiles[file.nombre]);
    }

    final wrongKey = await ClavesMoldeV3.derivarClaveMetadatosV4(
      claveMolde: 'wrong password',
      anillo: ring,
      salMoldeHex: mold.sal,
    );
    expect(
      () => ShakeXorMolde.decodificarManifiesto(
        ShakeXorMolde.xorManifest(
          key: wrongKey,
          salt: header.salt,
          input: Uint8List.fromList(encryptedMetadata),
        ),
      ),
      throwsFormatException,
    );
  });

  test('stores the file directory and hashes in the encrypted mold manifest',
      () async {
    final directory = await Directory.systemTemp.createTemp('mldx_manifest_');
    addTearDown(() => directory.delete(recursive: true));

    final salt = Uint8List.fromList(
      List<int>.generate(ShakeXorMolde.saltLength, (index) => index),
    );
    final key = Uint8List.fromList(List<int>.generate(64, (index) => index));
    final fileHash = List<String>.filled(64, 'a').join();
    final records = <Map<String, Object?>>[
      {
        'index': 0,
        'name': 'carpeta/archivo.bin',
        'offset': ShakeXorMolde.legacyHeaderLength,
        'length': 3,
        'sha256': fileHash,
        'format': 'bin',
      },
    ];
    final manifest = ShakeXorMolde.codificarManifiesto(
      records,
      formatVersion: ShakeXorMolde.legacyVersion,
    );
    final encrypted = ShakeXorMolde.xorManifest(
      key: key,
      salt: salt,
      input: manifest,
    );
    final footer = ShakeXorMolde.codificarFooter(
      key: key,
      salt: salt,
      manifestLength: encrypted.length,
    );
    final mold = File('${directory.path}/sample.mld');
    await mold.writeAsBytes([
      ...ShakeXorMolde.crearCabecera(
        salt,
        formatVersion: ShakeXorMolde.legacyVersion,
      ),
      1,
      2,
      3,
      ...encrypted,
      ...footer,
    ]);

    expect(
        await ShakeXorMolde.leerManifiestoArchivo(
          path: mold.path,
          key: key,
        ),
        records);
  });

  test('builds a two-file MLDX, reads its index and round-trips both TXT files',
      () async {
    final root = await Directory.systemTemp.createTemp('mldx_roundtrip_');
    final support = Directory('${root.path}/support');
    final sourcesDir = Directory('${root.path}/sources');
    await support.create();
    await sourcesDir.create();
    final testKey = Uint8List.fromList(
      List<int>.generate(64, (index) => index),
    );
    await File('${support.path}/global_mold.key').writeAsBytes(testKey);
    addTearDown(() => root.delete(recursive: true));

    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(
      const ui.Rect.fromLTWH(0, 0, 2, 2),
      ui.Paint()..color = const ui.Color(0xFFFF0000),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(2, 2);
    final imagePng = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    expect(imagePng, isNotNull);

    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        return support.path;
      }
      throw MissingPluginException(
          'Unexpected path_provider call: ${call.method}');
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    const moldName = 'roundtrip';
    const sqlPassword = 'pass SQL de prueba';
    const moldPassword = 'pass de molde de prueba';
    final expected = <String, List<int>>{
      'imagen.png': imagePng!.buffer.asUint8List(),
      'uno.txt': List<int>.generate(
        1024 * 1024,
        (index) => 0x41 + index % 26,
      ),
      'dos.txt': utf8.encode('segundo archivo con contenido diferente\n'),
    };
    final sharedGlobalKey = await ClavesApp().llaveGlobalMolde();
    expect(sharedGlobalKey, hasLength(64));
    for (final entry in expected.entries) {
      await File('${sourcesDir.path}/${entry.key}').writeAsBytes(entry.value);
    }

    expect(
      await CreateMoldeSql.crear(
        nombre: moldName,
        origenDir: sourcesDir.path,
        clave: sqlPassword,
        passMolde: moldPassword,
        tagsPorArchivo: const {
          'imagen.png': ['foto'],
          'uno.txt': ['presupuesto'],
        },
        cifrado: ShakeXorMolde.marker,
      ),
      4,
    );
    expect(await ClavesApp().llaveGlobalMolde(), sharedGlobalKey);

    final info = await CreateMoldeSql.moldeInfo(
      claveSql: sqlPassword,
      molde: moldName,
    );
    expect(info, isNotNull);
    final moldInfo = info!;
    final rows = await CreateMoldeSql.filasDe(
      claveSql: sqlPassword,
      molde: moldName,
    );
    expect(rows, hasLength(expected.length));

    final ring = await ClavesApp().llaveGlobalMolde();
    final master = await ClavesMoldeV3.derivarClaveMetadatosV4(
      claveMolde: moldPassword,
      anillo: ring,
      salMoldeHex: moldInfo.sal,
    );
    final index = await ShakeXorMolde.leerManifiestoArchivo(
      path: moldInfo.ruta,
      key: master,
      expectedSalt: ShakeXorMolde.salDesdeHex(moldInfo.sal),
    );
    expect(index, hasLength(expected.length + 1));
    for (var i = 0; i < index.length; i++) {
      final entry = index[i];
      final name = entry['name']! as String;
      expect(entry['index'], i);
      if (PreviewMolde.esPrevia(name)) continue;
      expect(
          entry['fileId'], rows.singleWhere((item) => item.nombre == name).id);
      final clear = expected[name]!;
      final row = rows.singleWhere((item) => item.nombre == name);
      expect(entry['name'], name);
      expect(entry['offset'], row.inicio);
      expect(entry['length'], clear.length);
      expect(entry['sha256'], await ShakeXorMolde.sha256Bytes(clear));
      expect(entry['salt'], isA<String>());
      final decrypted = await CreateMoldeSql.pedirRango(
        claveSql: sqlPassword,
        passMolde: moldPassword,
        molde: moldName,
        archivo: name,
        desde: 0,
        hasta: clear.length,
        info: moldInfo,
        filas: rows,
      );
      expect(decrypted, clear);
      expect(
        await ShakeXorMolde.sha256Bytes(decrypted),
        entry['sha256'],
      );
    }
    expect(index.where((entry) => entry.containsKey('parentId')).length, 1);
    final filtered = await CreateMoldeSql.filasPorTag(
      claveSql: sqlPassword,
      molde: moldName,
      tag: 'presupuesto',
    );
    expect(filtered, hasLength(1));
    expect(filtered.single.id, 2);
    expect(filtered.single.nombre, 'uno.txt');
    final filteredPreview = await CreateMoldeSql.filasPorTag(
      claveSql: sqlPassword,
      molde: moldName,
      tag: 'foto',
    );
    expect(filteredPreview.single.id, 1);
    final selectedPreviews = await CreateMoldeSql.previasDe(
      claveSql: sqlPassword,
      passMolde: moldPassword,
      molde: moldName,
      archivo: filteredPreview.single.nombre,
      fileId: filteredPreview.single.id,
      info: moldInfo,
    );
    expect(selectedPreviews, hasLength(1));
    expect(selectedPreviews.single, isNot(expected['imagen.png']));
    final box = await CreateMoldeSql.abrirIndice(
      claveSql: sqlPassword,
      molde: moldName,
    );
    try {
      expect(
        box.db.select('SELECT id, tag FROM etiquetas_archivo ORDER BY id;'),
        hasLength(2),
      );
      expect(
        box.db.select('SELECT * FROM archivos;'),
        isEmpty,
      );
    } finally {
      box.cerrar();
    }

    final previewName = PreviewMolde.entrada('imagen.png', 0);
    final previewEntry =
        index.singleWhere((entry) => entry['name'] == previewName);
    final previews = await CreateMoldeSql.previasDe(
      claveSql: sqlPassword,
      passMolde: moldPassword,
      molde: moldName,
      archivo: 'imagen.png',
      info: moldInfo,
    );
    expect(previews, hasLength(1));
    expect(
      await ShakeXorMolde.sha256Bytes(previews.single),
      previewEntry['sha256'],
    );

    await expectLater(
      CreateMoldeSql.pedirRango(
        claveSql: sqlPassword,
        passMolde: 'pass equivocada',
        molde: moldName,
        archivo: 'uno.txt',
        desde: 0,
        hasta: expected['uno.txt']!.length,
        info: moldInfo,
        filas: rows,
      ),
      throwsA(isA<FormatException>()),
    );

    const secondMoldName = 'roundtrip_second';
    const secondMoldPassword = 'otra pass de molde';
    expect(
      await CreateMoldeSql.crear(
        nombre: secondMoldName,
        origenDir: sourcesDir.path,
        clave: sqlPassword,
        passMolde: secondMoldPassword,
        cifrado: ShakeXorMolde.marker,
      ),
      4,
    );
    expect(await ClavesApp().llaveGlobalMolde(), sharedGlobalKey);
    final secondInfo = await CreateMoldeSql.moldeInfo(
      claveSql: sqlPassword,
      molde: secondMoldName,
    );
    expect(secondInfo, isNotNull);
    expect(secondInfo!.sal, isNot(moldInfo.sal));
    final secondRows = await CreateMoldeSql.filasDe(
      claveSql: sqlPassword,
      molde: secondMoldName,
    );
    final secondClear = await CreateMoldeSql.pedirRango(
      claveSql: sqlPassword,
      passMolde: secondMoldPassword,
      molde: secondMoldName,
      archivo: 'uno.txt',
      desde: 0,
      hasta: expected['uno.txt']!.length,
      info: secondInfo,
      filas: secondRows,
    );
    expect(secondClear, expected['uno.txt']);
    await expectLater(
      CreateMoldeSql.pedirRango(
        claveSql: sqlPassword,
        passMolde: secondMoldPassword,
        molde: moldName,
        archivo: 'uno.txt',
        desde: 0,
        hasta: expected['uno.txt']!.length,
        info: moldInfo,
        filas: rows,
      ),
      throwsA(isA<FormatException>()),
    );

    final changedSalt = ShakeXorMolde.salDesdeHex(moldInfo.sal);
    changedSalt[0] ^= 0x80;
    final changedSaltHex = changedSalt
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    final changedMoldPath = '${root.path}/salt_changed.mld';
    final changedMoldBytes = await File(moldInfo.ruta).readAsBytes();
    changedMoldBytes.setRange(
      ShakeXorMolde.magic.length + 1,
      ShakeXorMolde.legacyHeaderLength,
      changedSalt,
    );
    await File(changedMoldPath).writeAsBytes(changedMoldBytes);
    final changedInfo = MoldeInfo(
      nombre: moldInfo.nombre,
      ruta: changedMoldPath,
      fecha: moldInfo.fecha,
      total: moldInfo.total,
      sal: changedSaltHex,
      cifrado: moldInfo.cifrado,
      semilla: moldInfo.semilla,
      hf: moldInfo.hf,
    );
    await expectLater(
      CreateMoldeSql.pedirRango(
        claveSql: sqlPassword,
        passMolde: moldPassword,
        molde: moldName,
        archivo: 'uno.txt',
        desde: 0,
        hasta: expected['uno.txt']!.length,
        info: changedInfo,
        filas: rows,
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('a different salt produces a different XOR stream', () {
    final key = Uint8List.fromList(List<int>.generate(64, (index) => index));
    final salt = ShakeXorMolde.nuevaSal();
    final plain = Uint8List.fromList([1, 2, 3, 4, 5]);
    final encrypted = ShakeXorMolde.xorChunk(
      key: key,
      passphrase: 'pass molde',
      salt: salt,
      fileIndex: 7,
      chunkIndex: 0,
      input: plain,
    );
    final changedSalt = Uint8List.fromList(salt);
    changedSalt[0] ^= 0x80;
    final wrong = ShakeXorMolde.xorChunk(
      key: key,
      passphrase: 'pass molde',
      salt: changedSalt,
      fileIndex: 7,
      chunkIndex: 0,
      input: encrypted,
    );

    expect(wrong, isNot(equals(plain)));
  });

  test('the mold passphrase is part of the continuous file stream seed', () {
    final key = Uint8List.fromList(List<int>.generate(64, (index) => index));
    final salt = ShakeXorMolde.nuevaSal();
    final plain = Uint8List.fromList([1, 2, 3, 4, 5]);
    final encrypted = ShakeXorMolde.xorChunk(
      key: key,
      passphrase: 'correct mold pass',
      salt: salt,
      fileIndex: 7,
      chunkIndex: 0,
      input: plain,
    );
    final wrongPass = ShakeXorMolde.xorChunk(
      key: key,
      passphrase: 'different mold pass',
      salt: salt,
      fileIndex: 7,
      chunkIndex: 0,
      input: encrypted,
    );

    expect(wrongPass, isNot(equals(plain)));
  });

  test('each manifest file index selects a distinct XOR stream', () {
    final key = Uint8List.fromList(List<int>.generate(64, (index) => index));
    final salt = ShakeXorMolde.nuevaSal();
    final plain = Uint8List.fromList([1, 2, 3, 4, 5]);
    final first = ShakeXorMolde.xorChunk(
      key: key,
      passphrase: 'pass molde',
      salt: salt,
      fileIndex: 0,
      chunkIndex: 0,
      input: plain,
    );
    final second = ShakeXorMolde.xorChunk(
      key: key,
      passphrase: 'pass molde',
      salt: salt,
      fileIndex: 1,
      chunkIndex: 0,
      input: plain,
    );

    expect(first, isNot(equals(second)));
  });

  test('keeps one SHAKE stream continuous across sixteen 64 KiB chunks', () {
    const chunkSize = 64 * 1024;
    const fileIndex = 7;
    final key = Uint8List.fromList(List<int>.generate(64, (index) => index));
    final salt = ShakeXorMolde.nuevaSal();
    final clear =
        Uint8List.fromList(List<int>.generate(16 * chunkSize, (i) => i % 251));
    final oneOutput = ShakeXorMolde.iniciarFlujoArchivo(
      key: key,
      salt: salt,
      fileIndex: fileIndex,
      passphrase: 'pass molde',
    ).xorNext(clear, chunkIndex: 0);

    final stream = ShakeXorMolde.iniciarFlujoArchivo(
      key: key,
      salt: salt,
      fileIndex: fileIndex,
      passphrase: 'pass molde',
    );
    final encryptedChunks = BytesBuilder(copy: false);
    var chunkIndex = 0;
    for (var start = 0; start < clear.length; start += chunkSize) {
      final end =
          start + chunkSize < clear.length ? start + chunkSize : clear.length;
      encryptedChunks.add(
        stream.xorNext(
          Uint8List.sublistView(clear, start, end),
          chunkIndex: chunkIndex,
        ),
      );
      chunkIndex++;
    }

    final joined = encryptedChunks.takeBytes();
    expect(chunkIndex, 16);
    expect(joined, oneOutput);
    expect(
      ShakeXorMolde.xorChunk(
        key: key,
        passphrase: 'pass molde',
        salt: salt,
        fileIndex: fileIndex,
        chunkIndex: 1,
        chunkSize: chunkSize,
        input: Uint8List.sublistView(clear, chunkSize, chunkSize * 2),
      ),
      joined.sublist(chunkSize, chunkSize * 2),
    );
  });

  test('does not repeat any of sixteen consecutive SHAKE output blocks', () {
    const chunkSize = 64 * 1024;
    const fileIndex = 7;
    final key = Uint8List.fromList(List<int>.generate(64, (index) => index));
    final salt = ShakeXorMolde.nuevaSal();
    final stream = ShakeXorMolde.iniciarFlujoArchivo(
      key: key,
      salt: salt,
      fileIndex: fileIndex,
      passphrase: 'pass molde',
    );
    final outputBlocks = <String>{};
    for (var index = 0; index < 16; index++) {
      final output = stream.xorNext(
        Uint8List(chunkSize),
        chunkIndex: index,
      );
      expect(
        outputBlocks.add(base64Encode(output)),
        isTrue,
        reason: 'SHAKE output block $index repeats a previous block',
      );
    }
    expect(outputBlocks, hasLength(16));
  });
}
