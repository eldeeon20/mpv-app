import 'package:flutter_test/flutter_test.dart';
import 'package:pr_app/services/shake_argon.dart';

void main() {
  test('derives a deterministic key with the requested size', () async {
    final first = await ShakeArgon.deriveKey(
      passphrase: 'passphrase de prueba',
      palabraClave: 'llave global',
      bits: 512,
    );
    final second = await ShakeArgon.deriveKey(
      passphrase: 'passphrase de prueba',
      palabraClave: 'llave global',
      bits: 512,
    );

    expect(first, hasLength(64));
    expect(second, first);

    final otherPass = await ShakeArgon.deriveKey(
      passphrase: 'otra passphrase',
      palabraClave: 'llave global',
      bits: 512,
    );
    final otherKeyword = await ShakeArgon.deriveKey(
      passphrase: 'passphrase de prueba',
      palabraClave: 'otra llave global',
      bits: 512,
    );
    expect(otherPass, isNot(first));
    expect(otherKeyword, isNot(first));
  });

  test('rejects sizes outside the supported range or not byte-aligned', () {
    for (final bits in [504, 513, 8200]) {
      expect(
        () => ShakeArgon.deriveKey(
          passphrase: 'passphrase',
          palabraClave: 'clave',
          bits: bits,
        ),
        throwsArgumentError,
      );
    }
  });
}
