# MediaBlock: formato MLDX

Este documento describe el formato que implementa actualmente el código:
`shake256-xor-v1`. El archivo físico empieza con la firma `MLDX` y la versión
`1`. El salt del molde es público; las claves no se guardan en el `.mld`.

## Vista general

```mermaid
flowchart TD
    P["Pass del molde"] --> KDF["SHAKE256: 1024 B de secreto + 64 B de salt"]
    A["Clave local de la app"] --> KDF
    KDF --> ARGON["Argon2id: 128 MiB, 2 iteraciones"]
    ARGON --> KM["Clave maestra del molde: 512 bits"]
    KM --> MF["Manifiesto y footer, con dominios SHAKE separados"]
    KM --> HKDF["HKDF-SHA256 por archivo: molde + nombre + salt público"]
    HKDF --> KF["Clave de archivo: 32 B"]
    KF --> XOR["SHAKE256(key, salt, índice archivo, índice bloque)"]
    XOR --> C["XOR con bytes del archivo"]
    C --> MLD["Bloques cifrados + manifiesto cifrado + footer"]
    MF --> MLD
```

La clave local de la app es un secreto aleatorio de 32 bytes guardado en el
directorio privado de la aplicación. Por eso, la misma pass en otra instalación
no produce la misma clave maestra si no se conserva también esa clave local.
La derivación se ejecuta en un isolate.

## Derivación de claves

1. Se codifican la pass y la clave local de la app en UTF-8. La clave local se
   pasa como `palabraClave` en Base64 URL-safe.
2. SHAKE256 recibe el dominio `shake-argon-v1\0`, ambos valores precedidos por
   su longitud de 32 bits big-endian, y produce 1088 bytes.
3. Los primeros 1024 bytes son el secreto de entrada de Argon2id; los 64 bytes
   restantes son su salt interno.
4. Argon2id usa paralelismo 1, 128 MiB, 2 iteraciones y entrega 512 bits para
   la clave maestra del molde.
5. Para cada archivo se deriva una clave de 32 bytes con HKDF-SHA256:

   ```text
   salt = salt público del MLDX
   info = "mediablock-file-v3\0" + nombreMolde + "\0" + nombreArchivo
   ```

Las previas usan una subclave derivada así:

```text
HMAC-SHA256(claveArchivo, UTF8("mediablock-entry|" + nombrePrevia))
```

Después cada una se cifra con su propio índice de archivo. Este HMAC se usa
para derivar una subclave, no como autenticador del ciphertext.

## Qué significa SHAKE256 en este formato

`SHAKEDigest(256)` selecciona SHAKE256: la capacidad de Keccak es 512 bits
(resistencia genérica de 256 bits) y la tasa de absorción es 1088 bits, es
decir, 136 bytes. El `256` no limita la salida a 256 bits: el tamaño de salida
lo decide cada llamada al XOF. Para un bloque de 64 KiB, se piden exactamente
64 KiB de flujo.

```mermaid
flowchart LR
    SEED["Semilla binaria: dominio + clave + salt + índices"] --> ABS["Absorber y aplicar padding SHAKE"]
    ABS --> STATE["Keccak-f[1600]: estado de 1600 bits"]
    STATE --> SQUEEZE["Squeeze: repetir permutación cuando haga falta"]
    SQUEEZE --> OUT["N bytes de flujo, N = largo del bloque"]
    OUT --> XOR["XOR con el bloque claro o cifrado"]
```

La aplicación no implementa Keccak a mano: `pointycastle` procesa la semilla y
produce el flujo solicitado. Cifrado y descifrado construyen exactamente la
misma semilla, por eso recuperan el mismo flujo.

### Ejemplo de un byte

Supongamos que SHAKE produce `0x9c` para la posición de un byte y el dato claro
es `0x41`:

```text
cifrar:    0x41 XOR 0x9c = 0xdd
descifrar: 0xdd XOR 0x9c = 0x41
```

En un archivo real, el flujo es diferente para cada combinación de clave,
salt, `fileIndex` y `chunkIndex`. No se guarda ni se transmite el flujo SHAKE.

## Disposición de bytes

Todos los offsets son absolutos desde el comienzo del `.mld`. El bloque de
datos empieza en el byte 69.

| Offset | Tamaño | Contenido |
|---|---:|---|
| 0 | 4 B | Magic ASCII `MLDX` |
| 4 | 1 B | Versión `1` |
| 5 | 64 B | Salt público aleatorio |
| 69 | Variable | Bloques cifrados de archivos y previas, concatenados |
| `manifestStart` | Variable | Manifiesto JSON cifrado con XOR/SHAKE256 |
| `total - 8` | 8 B | Longitud del manifiesto cifrada |

No hay bytes de overhead por bloque (`Duro.overhead == 0`). El tamaño de bloque
actual es 64 KiB. La longitud del manifiesto, antes de cifrarse, se representa
como un entero sin signo de 64 bits big-endian.

El manifiesto descifrado tiene esta forma:

```json
{
  "version": 1,
  "count": 1,
  "files": [
    {
      "index": 0,
      "name": "carpeta/video.mp4",
      "offset": 69,
      "length": 123456,
      "sha256": "<64 caracteres hex>",
      "format": "mp4",
      "modified": 0,
      "tags": ["video"]
    }
  ]
}
```

`count` incluye las entradas de previas cuando existen. Cada rango apunta a los
bytes cifrados de esa entrada; `length` es el tamaño del contenido claro. Los
índices empiezan en cero y siguen el orden físico de las entradas.

## Cifrado al crear un molde

```mermaid
flowchart TD
    SRC["Cada archivo origen"] --> HASH["SHA-256 del archivo claro"]
    SRC --> SPLIT["Leer bloques de hasta 64 KiB"]
    SPLIT --> KEY["Derivar clave por archivo"]
    KEY --> SEED["Semilla SHAKE: dominio + clave + salt + índices"]
    SEED --> STREAM["Generar flujo del mismo largo que el bloque"]
    SPLIT --> XOR["C = claro XOR flujo"]
    STREAM --> XOR
    XOR --> DATA["Anexar ciphertext y registrar offset/length/index"]
    HASH --> ENTRY["Registrar SHA-256 en el manifiesto"]
    DATA --> JSON["Serializar manifiesto como JSON"]
    ENTRY --> JSON
    JSON --> ENC["Cifrar manifiesto y longitud con dominios separados"]
    ENC --> FOOT["Anexar manifiesto cifrado y footer de 8 B"]
```

Para cada bloque, la semilla se serializa así:

```text
"mldx-file-chunk-v1" || 0x00
|| uint32_be(longitud(clave)) || clave
|| salt64
|| uint64_be(fileIndex)
|| uint64_be(chunkIndex)
```

SHAKE256 expande esa semilla hasta el largo del bloque. El ciphertext es:

```text
ciphertext = plaintext XOR flujo_SHAKE
```

El manifiesto usa `mldx-manifest-v1`; la longitud del footer usa
`mldx-manifest-length-v1`. La separación de dominios evita reutilizar el mismo
flujo entre datos, manifiesto y footer.

Cada bloque se puede descifrar sin procesar los anteriores: se calcula su
offset usando el inicio del archivo, el tamaño de bloque y su índice; se
reconstruye su flujo SHAKE con los índices guardados/calculados y se aplica
XOR. Esta independencia es lo que permite leer rangos desde disco o mediante
HTTP Range.

## Descifrado y lectura por rangos

```mermaid
flowchart TD
    IN[".mld local o lector remoto de rangos"] --> HDR["Leer MLDX, versión y salt"]
    PASS["Pass + clave local de la app"] --> MASTER["Recalcular clave maestra"]
    HDR --> FOOT["Leer últimos 8 B"]
    MASTER --> FOOT
    FOOT --> LEN["Descifrar longitud y ubicar manifiesto"]
    LEN --> MAN["Leer y descifrar manifiesto"]
    MASTER --> MAN
    MAN --> VALID["Validar JSON, cantidad, índices y rangos"]
    VALID --> FIND["Buscar archivo, offset, length e índice"]
    FIND --> RANGE["Leer solo los bloques que cubren el rango solicitado"]
    MASTER --> FILEKEY["Derivar clave del archivo"]
    FILEKEY --> XOR["Generar el mismo flujo SHAKE y aplicar XOR"]
    RANGE --> XOR
    XOR --> CLEAR["Entregar bytes claros del rango"]
    CLEAR --> FULL{"¿Se pidió el archivo completo?"}
    FULL -- Sí --> CHECK["Comparar SHA-256 claro con el manifiesto"]
    FULL -- No --> PARTIAL["No se verifica el hash completo"]
```

El descifrado vuelve a aplicar XOR con los mismos valores: XOR es su propia
inversa. Para una petición parcial se calculan los índices de bloque, se leen
los bytes correspondientes desde el `.mld` local o la fuente remota y se
recupera solo el tramo pedido. Si se descifra el archivo completo, se compara
su SHA-256 con el valor del manifiesto; si no coincide, se informa el error y
se purga la caché de ese archivo.

## Hashes, índice y límites de seguridad

- Cada archivo (incluidas las previas) tiene SHA-256 de su contenido claro
  dentro del manifiesto cifrado.
- Al crear el `.mld`, se calcula también SHA-256 del archivo MLDX completo y
  se guarda como `hash_mld` en el índice global. El flujo existente de carga a
  Hugging Face puede usar ese hash como nombre remoto del `.mld`.
- El cálculo de SHA-256 lee el archivo en bloques; no transmite el archivo.
- XOR con un flujo SHAKE no es cifrado autenticado. No hay tag/MAC por bloque.
  El hash del manifiesto permite detectar cambios cuando se valida el archivo
  completo, pero no autentica rangos parciales ni reemplaza un AEAD.
- El salt no es secreto. Cambiarlo cambia las claves/flujos derivados y hace
  que el manifiesto y los datos existentes no puedan descifrarse correctamente.

## Estado actual de los índices

El índice global registra el pass del molde y `hash_mld`, junto con otros
metadatos de sincronización. Además, el código actual mantiene un
`m_<molde>.db` con metadatos del molde y filas de archivos para la interfaz;
parte de esos rangos y nombres también aparece en el manifiesto MLDX. Por tanto,
la migración a un `.db` que contenga exclusivamente pass y hash todavía no está
hecha.

## Implementación

- Formato, cabecera, manifiesto, footer y hashes:
  `lib/modo_sql/media_server/shake_xor_molde.dart`
- Flujo XOR por bloques:
  `lib/modo_sql/media_server/duro.dart`
- Creación y lectura de rangos:
  `lib/modo_sql/tool/create_molde_sql.dart`
- SHAKE256 + Argon2id:
  `lib/services/shake_argon.dart`
