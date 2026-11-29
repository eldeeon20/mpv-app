# MediaBlock: formato MLDX

Este documento describe `shake256-xor-v3`. El archivo físico empieza con la
firma `MLDX` y la versión `3`. El salt del molde es público; las llaves no se
guardan en el `.mld`.

## Vista general

```mermaid
flowchart TD
    APP["app_master.key"] --> ARGON["SHAKE256 + Argon2id"]
    ARGON --> KEY["Llave global (anillo), N bits"]
    P["Pass del molde"]
    S["Salt público de 64 B, en claro"]
    KEY --> SHAKE["SHAKE256: llave global + pass + salt público"]
    S --> SHAKE
    P --> SHAKE
    SHAKE --> DATA["Cifrar datos de archivos y previas"]
    SHAKE --> INFO["Cifrar manifiesto: nombres, hashes y rangos"]
    DATA --> MLD["MLDX: salt público + datos y manifiesto cifrados"]
    INFO --> MLD
```

El salt aleatorio de 64 bytes se guarda en claro en la cabecera. La llave
global, la pass propia de cada molde y el salt público de ese molde alimentan
SHAKE256 para cifrar sus datos, previas y el manifiesto con nombres, hashes y
rangos. La contraseña SQL no forma parte de este cifrado.

La llave global, también llamada anillo, se deriva una vez por instalación con
SHAKE256 y Argon2id.
`app_master.key` es el material binario estable de entrada; el anillo de `N`
bits se guarda en `global_mold.key`. SHAKE256 produce 1024 bytes de secreto y
64 bytes de salt determinístico para Argon2id; Argon2id usa 128 MiB, 2
iteraciones y paralelismo 1. `N` se elige entre 512 y 8192 bits.

## Qué significa SHAKE256 en este formato

`SHAKEDigest(256)` selecciona SHAKE256: la capacidad de Keccak es 512 bits
(resistencia genérica de 256 bits) y el rate es 1088 bits, es decir, 136 bytes.
Ese rate interno no es el tamaño de los chunks del archivo. `Duro` conserva
chunks de 64 × 1024 bytes (65.536 bytes = 64 KiB); SHAKE entrega 65.536 bytes
continuos para cada llamada de salida, conservando el mismo estado XOF.

```mermaid
flowchart LR
    SEED["Semilla binaria: dominio + pass + salt + índices"] --> ABS["Absorber y aplicar padding SHAKE"]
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

En un archivo real hay un flujo por entrada, inicializado con la llave global,
la pass, el salt y el `fileIndex`. El flujo no incluye `chunkIndex` en la
semilla. Cada `chunkIndex` identifica la posición del chunk en el archivo y la
llamada siguiente consume los bytes siguientes del mismo estado SHAKE.

Por ejemplo, un archivo de 1 MiB tiene 16 chunks: el primer `doOutput` entrega
los bytes 0–65.535 del flujo; el siguiente entrega 65.536–131.071, y así hasta
el índice 15. No se reinicia SHAKE al cambiar de chunk.

## Cabecera, archivos y manifiesto: cómo el molde enumera su contenido

La cabecera no contiene los nombres de los archivos. Solo identifica el formato
y entrega el salt público sin cifrar. La lista de contenido está en un
manifiesto JSON cifrado al final del `.mld`; se necesitan la llave global, la
pass del molde y ese salt público para leerla.

Al crear el molde, la app ordena las rutas relativas de los archivos. Por cada
archivo anexa sus bytes cifrados y registra una entrada en el manifiesto. El
`index` es secuencial desde cero y sigue el orden físico de las entradas;
`offset` apunta al comienzo absoluto de sus datos dentro del `.mld`; `length`
es el tamaño claro del archivo. Las previas también son entradas separadas
(nombres `.prev/...`) con su propio índice, rango y hash.

El manifiesto contiene, para cada entrada:

| Campo | Qué representa |
|---|---|
| `index` | Índice secuencial usado para separar los flujos SHAKE |
| `name` | Ruta relativa del archivo o nombre de la previa |
| `offset` | Byte absoluto donde empiezan sus datos cifrados |
| `length` | Tamaño del contenido claro; no incluye cabecera |
| `sha256` | SHA-256 del contenido claro |
| `format`, `modified`, `tags` | Metadatos de interfaz |

El `.mld` es la copia autocontenida cifrada de esa lista. Además, la aplicación
guarda filas de archivos en `m_<molde>.db` para mostrar y buscar contenido en la
interfaz. Al leer un archivo, compara el `offset` y `length` de la fila SQL con
los del manifiesto; si no coinciden, rechaza el rango.

## Disposición de bytes

Todos los offsets son absolutos desde el comienzo del `.mld`. El bloque de
datos empieza en el byte 69.

| Offset | Tamaño | Contenido |
|---|---:|---|
| 0 | 4 B | Magic ASCII `MLDX` |
| 4 | 1 B | Versión `3` |
| 5 | 64 B | Salt público aleatorio |
| 69 | Variable | Bloques cifrados de archivos y previas, concatenados |
| `manifestStart` | Variable | Manifiesto JSON cifrado con XOR/SHAKE256 |
| `total - 8` | 8 B | Longitud del manifiesto cifrada |

No hay bytes de overhead por bloque (`Duro.overhead == 0`). El tamaño de bloque
actual es 64 KiB. La longitud del manifiesto, antes de cifrarse, se representa
como un entero sin signo de 64 bits big-endian.

El manifiesto descifrado tiene esta forma (los hashes son ilustrativos):

```json
{
  "version": 3,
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
    SRC --> SPLIT["Leer chunk de archivo: 64 KiB"]
    SPLIT --> SEED["Inicializar SHAKE: llave global + pass + salt + fileIndex"]
    SEED --> STREAM["Mantener estado; doOutput por cada chunkIndex"]
    SPLIT --> XOR["C = claro XOR flujo"]
    STREAM --> XOR
    XOR --> DATA["Anexar ciphertext y registrar offset/length/index"]
    HASH --> ENTRY["Registrar SHA-256 en el manifiesto"]
    DATA --> JSON["Serializar manifiesto como JSON"]
    ENTRY --> JSON
    JSON --> ENC["Cifrar manifiesto y longitud con dominios separados"]
    ENC --> FOOT["Anexar manifiesto cifrado y footer de 8 B"]
```

SHAKE256 se inicializa una vez para cada entrada con la llave global, la
pass, el salt público y el índice de la entrada. `chunkIndex` no se agrega a la semilla:
identifica el chunk actual. El cifrador mantiene el mismo objeto SHAKE y hace
`doOutput` por cada chunk de 64 KiB. Así, las llamadas consumen
consecutivamente el mismo flujo sin reinicializar ni volver a absorber la
semilla. El ciphertext de cada tramo es:

```text
ciphertext = plaintext XOR flujo_SHAKE
```

El manifiesto usa `mldx-manifest-v1`; la longitud del footer usa
`mldx-manifest-length-v1`. La separación de dominios evita reutilizar el mismo
flujo entre datos, manifiesto y footer.

Al pedir un rango que empieza después del byte cero, se inicializa el estado
una vez y se consume la salida anterior hasta alcanzar ese offset. Luego se
descifran consecutivamente los chunks solicitados con el mismo estado. Por eso
un rango lejano requiere avanzar por la salida previa; SHAKE no ofrece un salto
instantáneo a un offset arbitrario.

## Descifrado y lectura por rangos

```mermaid
flowchart TD
    IN[".mld local o lector remoto de rangos"] --> HDR["Leer MLDX, versión y salt"]
    P["Pass + salt público + llave global"] --> SHAKE["SHAKE256"]
    HDR --> FOOT["Leer últimos 8 B"]
    SHAKE --> FOOT
    FOOT --> LEN["Descifrar longitud y ubicar manifiesto"]
    LEN --> MAN["Leer y descifrar manifiesto"]
    SHAKE --> MAN
    MAN --> VALID["Validar JSON, cantidad, índices, rangos y salt"]
    VALID --> FIND["Buscar archivo, offset, length e índice"]
    FIND --> RANGE["Leer chunks de 64 KiB que cubren el rango"]
    SHAKE --> XOR["Avanzar el flujo SHAKE de llave global + pass + salt + índice hasta el rango"]
    RANGE --> XOR
    XOR --> CLEAR["Entregar bytes claros del rango"]
    CLEAR --> FULL{"¿Se pidió el archivo completo?"}
    FULL -- Sí --> CHECK["Comparar SHA-256 claro con el manifiesto"]
    FULL -- No --> PARTIAL["No se verifica el hash completo"]
```

Para recuperar el manifiesto, el lector lee el footer de 8 bytes al final del
archivo. Con la llave global, la pass y el salt deshace el XOR del footer y obtiene
el largo cifrado del manifiesto. Resta ese largo y los 8 bytes del footer al tamaño
total para encontrar `manifestStart`; lee y descifra el JSON, y valida versión,
cantidad, índices consecutivos y rangos dentro de la zona de datos.

Luego busca por `name`, toma `index`, `offset`, `length` y `sha256`, y coteja
`offset`/`length` con la fila SQL. Para la petición `[desde, hasta)`, calcula
los chunks desde `desde ~/ 64 KiB` hasta `(hasta - 1) ~/ 64 KiB` y lee solo
esos bytes desde el `.mld` local o mediante HTTP Range. Inicializa SHAKE256
con la llave global, la pass, el salt y el `fileIndex`; si el rango empieza después
del byte cero, consume la salida previa hasta ese offset. Los chunks siguientes
se extraen del mismo estado, y `chunkIndex` solo indica cuál se procesa. XOR
recupera el tramo claro. El hash del manifiesto se compara con el SHA-256 del contenido
cuando se leyó el archivo completo; un rango parcial no permite comprobar el
hash del archivo entero.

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
- El salt no es secreto. Cambiarlo cambia los flujos SHAKE;
  no se puede descifrar correctamente el manifiesto o los datos con otro salt.

## Índice SQL y hash del molde

El índice global registra el pass del molde, el salt, el tamaño y
`hash_mld` (SHA-256 del `.mld` completo), junto con metadatos de sincronización.
El `hash_mld` sirve para identificar/verificar el archivo contenedor; no
sustituye los SHA-256 de contenido del manifiesto. El código también mantiene
`m_<molde>.db` con filas de archivos y rangos para la interfaz. Por tanto, la
migración a un `.db` que contenga exclusivamente pass y hash todavía no está
hecha.

## Prueba de integración en GitHub Actions

`test/shake_xor_molde_test.dart` crea un `.mld` temporal con `uno.txt` (1 MiB)
y `dos.txt` usando `CreateMoldeSql.crear`. Así, `uno.txt` cruza 16 chunks de
64 KiB durante una sola salida SHAKE continua. Después el test lee las filas
SQL y el manifiesto cifrado, comprueba nombres, índices, offsets, tamaños y
SHA-256, descifra ambos archivos por el flujo de lectura real y compara sus
contenidos y hashes. El workflow `test-shake-argon` ejecuta esta prueba al
modificarse el test o el código MLDX.

## Implementación

- Formato, cabecera, manifiesto, footer y hashes:
  `lib/modo_sql/media_server/shake_xor_molde.dart`
- Flujo XOR por bloques:
  `lib/modo_sql/media_server/duro.dart`
- Creación y lectura de rangos:
  `lib/modo_sql/tool/create_molde_sql.dart`
- Generación del anillo SHAKE256 + Argon2id:
  `lib/services/shake_argon.dart`
