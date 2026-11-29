import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pr_app/modo_sql/media_server/shake_xor_molde.dart';

void main() {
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
    final manifest =
        ShakeXorMolde.codificarManifiesto(records);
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

    expect(await ShakeXorMolde.leerManifiestoArchivo(
      path: mold.path,
      key: key,
    ), records);
  });

  test('a different salt produces a different XOR stream', () {
    final key = Uint8List.fromList(List<int>.generate(64, (index) => index));
    final salt = ShakeXorMolde.nuevaSal();
    final plain = Uint8List.fromList([1, 2, 3, 4, 5]);
    final encrypted = ShakeXorMolde.xorChunk(
      key: key,
      salt: salt,
      fileIndex: 7,
      chunkIndex: 0,
      input: plain,
    );
    final changedSalt = Uint8List.fromList(salt);
    changedSalt[0] ^= 0x80;
    final wrong = ShakeXorMolde.xorChunk(
      key: key,
      salt: changedSalt,
      fileIndex: 7,
      chunkIndex: 0,
      input: encrypted,
    );

    expect(wrong, isNot(equals(plain)));
  });

  test('each manifest file index selects a distinct XOR stream', () {
    final key = Uint8List.fromList(List<int>.generate(64, (index) => index));
    final salt = ShakeXorMolde.nuevaSal();
    final plain = Uint8List.fromList([1, 2, 3, 4, 5]);
    final first = ShakeXorMolde.xorChunk(
      key: key,
      salt: salt,
      fileIndex: 0,
      chunkIndex: 0,
      input: plain,
    );
    final second = ShakeXorMolde.xorChunk(
      key: key,
      salt: salt,
      fileIndex: 1,
      chunkIndex: 0,
      input: plain,
    );

    expect(first, isNot(equals(second)));
  });
}
