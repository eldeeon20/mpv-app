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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
        'offset': ShakeXorMolde.headerLength,
        'length': 3,
        'sha256': fileHash,
        'format': 'bin',
      },
    ];
    final manifest = ShakeXorMolde.codificarManifiesto(records);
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
      ...ShakeXorMolde.crearCabecera(salt),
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
        cifrado: ClavesMoldeV3.marker,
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
    final master = await ClavesMoldeV3.derivarMaestra(
      clave: moldPassword,
      anillo: ring,
      salHex: moldInfo.sal,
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
      final clear = expected[name]!;
      final row = rows.singleWhere((item) => item.nombre == name);
      expect(entry['name'], name);
      expect(entry['offset'], row.inicio);
      expect(entry['length'], clear.length);
      expect(entry['sha256'], await ShakeXorMolde.sha256Bytes(clear));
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
        cifrado: ClavesMoldeV3.marker,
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
      ShakeXorMolde.headerLength,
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
