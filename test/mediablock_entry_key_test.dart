import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:pr_app/modo_sql/media_server/shake_xor_molde.dart';

void main() {
  test('mismo salt: fileIndex y blockIndex separan cada parte', () {
    final key = Uint8List.fromList(List.generate(64, (i) => i));
    final salt = Uint8List.fromList(List.generate(64, (i) => i ^ 0x55));
    final clear = Uint8List.fromList(List.generate(4096, (i) => i & 0xff));
    Uint8List cifrar(int file, int bloque) => ShakeXorMolde.xorIndexedBlock(
          key: key,
          salt: salt,
          fileIndex: file,
          blockIndex: bloque,
          passphrase: 'mold-password',
          input: clear,
        );
    final file = cifrar(0, 0);
    final preview = cifrar(1, 0);
    final otroBloque = cifrar(0, 1);
    expect(preview, isNot(equals(file)));
    expect(otroBloque, isNot(equals(file)));
    expect(cifrar(1, 0), equals(preview));
  });
}
