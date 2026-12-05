# servidor_mediablock_py

Servidor ciego de blobs para MediaBlock: guarda, lista, entrega por rangos
y borra archivos `.mld` / `.db` por nombre, **sin llave y sin leer el
contenido**. Se conecta con la app por WebRTC (data channel) y autentica
con un PIN fijado al lanzarlo.

## Uso

```bash
pip install aiohttp aiortc
python servidor_mediablock.py --pin 4821 --carpeta ./datos
```

- Señalización manual, sin servicios externos: el servidor imprime su
  **oferta en base64** y espera que pegues la **respuesta en base64** de
  la app (la app muestra la respuesta para copiar). Mismo formato en los
  dos lados: `base64({"sdp": ..., "type": ...})`.
- El PIN se valida en el primer mensaje del data channel; tras 5 fallos
  cierra la conexión.

## Protocolo (data channel)

Texto = JSON de control; binario = datos de la operación activa.

```json
{"op":"auth","pin":"4821"}
{"op":"list"}
{"op":"stat","name":"abc.mld"}
{"op":"put","name":"abc.mld","size":123456}   -> luego los bytes
{"op":"get","name":"abc.mld","start":0,"length":1048576}
{"op":"del","name":"abc.mld"}
```

El servidor solo conoce nombres, tamaños y fechas: nunca interpreta lo
que guarda. Las escrituras son atómicas (`.parcial` + rename).
