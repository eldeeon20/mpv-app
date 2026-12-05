import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pr_app/modo_sql/media_server/claves_molde_v3.dart';

void main() {
  test('v4 deriva llaves estables y distintas por anillo/pass/salt',
      () async {
    final ring = Uint8List.fromList(List<int>.generate(64, (i) => i));
    final salt = Uint8List.fromList(List<int>.generate(64, (i) => i));
    final otroSalt = Uint8List.fromList(List<int>.generate(64, (i) => i + 1));
    final a = await ClavesMoldeV3.derivarClaveArchivoV4(
        anillo: ring, claveMolde: 'pass larga', salArchivo: salt);
    final b = await ClavesMoldeV3.derivarClaveArchivoV4(
        anillo: ring, claveMolde: 'pass larga', salArchivo: salt);
    final otraPass = await ClavesMoldeV3.derivarClaveArchivoV4(
        anillo: ring, claveMolde: 'otra pass', salArchivo: salt);
    final otroSaltKey = await ClavesMoldeV3.derivarClaveArchivoV4(
        anillo: ring, claveMolde: 'pass larga', salArchivo: otroSalt);
    final otroAnillo = await ClavesMoldeV3.derivarClaveArchivoV4(
        anillo: Uint8List.fromList(List<int>.generate(64, (i) => i + 1)),
        claveMolde: 'pass larga',
        salArchivo: salt);
    expect(a, equals(b));
    expect(a, hasLength(ring.length));
    expect(otraPass, isNot(equals(a)));
    expect(otroSaltKey, isNot(equals(a)));
    expect(otroAnillo, isNot(equals(a)));
  });
}
