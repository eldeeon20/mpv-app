# MPV App

App Flutter independiente con **MediaBlock** (moldes cifrados `.mld`) y
**reproductor multimedia** (media_kit/libmpv).

El Rust quedó reducido a lo pedido:

- `unarc` — compresión/descompresión ZIP, RAR, 7z, tar, gz…
- `nostrn` — cliente Nostr (cuenta, perfil, mensajes)
- `nostringer` — firmas de anillo
- `shamir` — secretos compartidos
- `pkarr` — claves, publicar y resolver

Fuera: Tor, candle, needle, WebGPU, iroh, torrents/rqbit, HF, Colab,
Laurelia y el resto del árbol viejo.

## Cifrado (portado tal cual, sin cambios de formato)

- **PRBX** (`lib/services/crypto_vault.dart`): envelope
  `"PRBX" | version | salt16 | nonce12 | ciphertext | tag16`,
  AES-256-GCM + PBKDF2-HMAC-SHA256 (200k iteraciones). Compatible con
  los `.prbx` viejos; incluye modo LOTE v2 (`PRBX(maestro, [LOTE][len][pass][datos])`).

  Detalle del formato v1 (`version = 1`, cabecera de 33 bytes):

  | Offset | Tamaño | Campo |
  |---|---|---|
  | 0..3 | 4 | MAGIC `PRBX` (`50 52 42 58`) |
  | 4 | 1 | versión (`1`) |
  | 5..20 | 16 | salt aleatorio (entrada del KDF) |
  | 21..32 | 12 | nonce aleatorio (AES-GCM) |
  | 33..N-16 | variable | ciphertext |
  | N-16..N | 16 | tag GCM (128 bits) |

  La clave se deriva con PBKDF2-HMAC-SHA256, 200 000 iteraciones y 256 bits
  usando el salt del archivo. Salt y nonce se generan con `Random.secure()`:
  el mismo plano y la misma contraseña producen envelopes distintos. El tag
  autentica el ciphertext; si la contraseña es incorrecta o los datos fueron
  alterados, `decrypt` devuelve `null` y `decryptFile` falla con
  `FormatException`.

  `encryptFile`/`decryptFile` trabajan por bloques de 1 MiB a disco: escriben
  primero en un temporal `*.prbx-<random>.tmp` junto al destino y solo lo
  renombran al destino cuando GCM valida el tag. Ante cualquier error se
  elimina el temporal y el destino queda intacto (escritura atómica).

  **LOTE v2**: dentro del envelope viaja
  `[LOTE][u32be len][pass][datos]` — marca de 4 bytes, longitud de la pass en
  big-endian, la contraseña del lote y el contenido, todo cifrado con la
  contraseña maestra. `decryptLote` devuelve la pass del lote junto al
  contenido; en v1 (PRBX directo) la pass del lote es vacía.
- **ToolSec** (`lib/toolsec/`): API de alto nivel sobre PRBX (más el XOR
  legado solo para migrar blobs viejos) + diálogo *Cifrado PRBX* en la home.
- **app.db** (`lib/services/app_db.dart`): archivo completo cifrado con
  sqlite3mc **ChaCha20** (`PRAGMA cipher = 'chacha20'`).
- **MediaBlock**: moldes `.mld` cifrados; la previa AVIF es aparte.
  El formato SHAKE256-XOR MLDX y sus flujos se documentan en
  [MEDIABLOCK_MLDX.md](./MEDIABLOCK_MLDX.md).

## Builds (GitHub Actions, NO local)

Los binarios se generan en CI en dos etapas separadas:

1. **`rust-lib`** (manual, `workflow_dispatch`)
   - Android arm64 → `librust_lib_pr_app.so` + `libc++_shared.so`
   - Windows x64 → `rust_lib_pr_app.dll`
   - Regenera los bindings FRB y **commitea** todo
     (`rust_builder/android/src/main/jniLibs/`,
     `rust_builder/windows/prebuilt/`, `lib/src/rust/`,
     `rust/src/frb_generated.rs`).

2. **`build-app`** (manual, `workflow_dispatch`)
   - Con `RUST_PREBUILT=1` **no compila Rust**.
   - `flutter analyze` + `flutter build apk --release` (arm64)
   - `flutter build windows --release`
   - Sube los artefactos `pr_app-android` y `pr_app-windows`.

### Orden

```
Actions → rust-lib → (esperar el commit del bot) → build-app
```

Si `build-app` dice que falta un `.so`, `.dll` o los bindings, es porque
todavía no corrió `rust-lib` para ese cambio de `rust/`.
