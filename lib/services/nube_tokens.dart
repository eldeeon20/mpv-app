import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

/// Cifra los tokens de nube para el server.
///
/// Mismo formato que `servidor_mediablock_py/migrate.py`:
/// `salt(16) | nonce(12) | ciphertext | mac(16)`, con clave
/// PBKDF2-HMAC-SHA256(master, salt, 200000) y ChaCha20-Poly1305.
/// El master es el PIN del server: solo él puede descifrarlo.
Future<String> cifrarTokensNube(
    String master, Map<String, dynamic> datos) async {
  final r = Random.secure();
  final salt = List<int>.generate(16, (_) => r.nextInt(256));
  final nonce = List<int>.generate(12, (_) => r.nextInt(256));
  final kdf =
      Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 200000, bits: 256);
  final clave = await kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(master)), nonce: salt);
  final caja = await Chacha20.poly1305Aead().encrypt(
      utf8.encode(jsonEncode(datos)), secretKey: clave, nonce: nonce);
  return base64Encode(
      [...salt, ...nonce, ...caja.cipherText, ...caja.mac.bytes]);
}
