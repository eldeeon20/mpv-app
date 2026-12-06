# servidor_mediablock_py

Servidor ciego de blobs para MediaBlock: guarda, lista, entrega por rangos
y borra archivos `.mld` / `.db` por nombre, **sin llave y sin leer el
contenido**. La app se conecta por WebSocket (TCP) y se autentica con dos
passes; además el servidor demuestra su identidad firmando un nonce.

## Uso

```bash
pip install aiohttp cryptography
python servidor_mediablock.py --pin <master> --acceso <pass de sesión> \
    --carpeta ./datos --server-name mi-nube --puerto 9999
```

- `--pin`: pass master (autoriza la conexión).
- `--acceso`: pass de acceso por sesión (default: la master).
- `--server-name`: nombre visible en la app.
- `--conectar ws://ip-app:puerto/ws`: modo inverso (la VM sale; la app
  escucha). Sin esto, escucha en `0.0.0.0:<puerto>`.

## Identidad del servidor

Al arrancar se genera una vez `server_key.hex` (ed25519) en
`~/.mediablock/` (o `--key-file`), **fuera** de la carpeta de blobs: nunca
se lista ni se puede bajar por el protocolo, y el nombre queda reservado.
Si había una clave vieja en `--carpeta`, se migra y se borra.

El servidor manda `hello` con su clave pública y firma el nonce que le
manda la app (`challenge` → `proof`). La app fija esa clave la primera vez
(pinning) y la rechaza si cambia. No es TLS: autentica al servidor, no
cifra el canal.

## Protocolo (WebSocket)

Texto = JSON de control; binario = datos de la operación activa.

```json
{"op":"hello","server":"mi-nube","pub":"<hex>"}
{"op":"challenge","nonce":"<hex>"}      -> {"op":"proof","sig":"<hex>"}
{"op":"auth","pin":"<master>","acceso":"<pass>"}
{"op":"list"}
{"op":"stat","name":"abc.mld"}
{"op":"put","name":"abc.mld","size":123456}   -> luego los bytes
{"op":"get","name":"abc.mld","start":0,"length":1048576}
{"op":"del","name":"abc.mld"}
```

El servidor solo conoce nombres, tamaños y fechas: nunca interpreta lo
que guarda. Las escrituras son atómicas (`.parcial` + rename).
