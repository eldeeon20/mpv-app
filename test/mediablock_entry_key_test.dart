import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:pr_app/modo_sql/media_server/duro.dart';

void main() {
  test('preview entries use the shared key and their manifest indexes',
      () async {
    final key = Uint8List.fromList(List.generate(64, (i) => i));
    final salt = Uint8List.fromList(List.generate(64, (i) => i ^ 0x55));
    final clear = Uint8List.fromList(List.generate(4096, (i) => i & 0xff));
    final file = await Duro.cifrarTrozo(
      claveArchivo: key,
      passphrase: 'mold-password',
      sal: salt,
      indice: 0,
      fileIndex: 0,
      claro: clear,
    );
    final preview = await Duro.cifrarTrozo(
      claveArchivo: key,
      passphrase: 'mold-password',
      sal: salt,
      indice: 0,
      fileIndex: 1,
      claro: clear,
    );

    expect(preview, isNot(equals(file)));
    expect(
      await Duro.descifrarTrozo(
        claveArchivo: key,
        passphrase: 'mold-password',
        sal: salt,
        indice: 0,
        fileIndex: 1,
        paquete: preview,
      ),
      equals(clear),
    );
  });
}
