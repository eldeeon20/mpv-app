import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pr_app/modo_sql/media_server/claves_molde_v3.dart';
import 'package:pr_app/modo_sql/media_server/duro.dart';

void main() {
  test('v3 derives stable, distinct per-file keys and salts the XOR stream',
      () async {
    final salt = Duro.nuevaSal();
    final globalKey = Uint8List.fromList(List<int>.generate(64, (i) => i));
    final master = await ClavesMoldeV3.derivarMaestra(
      clave: 'una clave de prueba suficientemente larga',
      llaveGlobal: globalKey,
      salHex: salt,
    );
    final otherMaster = await ClavesMoldeV3.derivarMaestra(
      clave: 'una clave de prueba suficientemente larga',
      llaveGlobal: Uint8List.fromList(List<int>.generate(64, (i) => i + 1)),
      salHex: salt,
    );
    expect(master, hasLength(64));
    expect(otherMaster, isNot(master));
    final first = await ClavesMoldeV3.derivarArchivo(
      claveMaestra: master,
      molde: 'molde',
      nombre: 'uno.bin',
      salHex: salt,
    );
    final same = await ClavesMoldeV3.derivarArchivo(
      claveMaestra: master,
      molde: 'molde',
      nombre: 'uno.bin',
      salHex: salt,
    );
    final other = await ClavesMoldeV3.derivarArchivo(
      claveMaestra: master,
      molde: 'molde',
      nombre: 'dos.bin',
      salHex: salt,
    );
    final delimiterCollision = await ClavesMoldeV3.derivarArchivo(
      claveMaestra: master,
      molde: 'a|b',
      nombre: 'c',
      salHex: salt,
    );
    final distinctPath = await ClavesMoldeV3.derivarArchivo(
      claveMaestra: master,
      molde: 'a',
      nombre: 'b|c',
      salHex: salt,
    );
    expect(same, first);
    expect(other, isNot(first));
    expect(delimiterCollision, isNot(distinctPath));

    final clear = Uint8List.fromList(List<int>.generate(4096, (i) => i % 251));
    final saltBytes = Uint8List.fromList(List<int>.generate(64, (i) => i));
    final packet = await Duro.cifrarTrozo(
      claveArchivo: first,
      sal: saltBytes,
      indice: 0,
      claro: clear,
    );
    expect(
      await Duro.descifrarTrozo(
        claveArchivo: first,
        sal: saltBytes,
        indice: 0,
        paquete: packet,
      ),
      clear,
    );
    final alteredSalt = Uint8List.fromList(saltBytes);
    alteredSalt[0] ^= 1;
    expect(
      await Duro.descifrarTrozo(
        claveArchivo: first,
        sal: alteredSalt,
        indice: 0,
        paquete: packet,
      ),
      isNot(equals(clear)),
    );
  });
}
