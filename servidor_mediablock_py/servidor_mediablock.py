"""Servidor ciego de MediaBlock por WebRTC (solo gestor).

Guarda, lista, entrega por rangos y borra blobs (.mld / .db) por nombre,
SIN llave y SIN poder leer el contenido: para este proceso son bytes
opacos. La autenticación es un PIN que se pasa al lanzar el script.

Uso:

    python servidor_mediablock.py --pin 4821 --carpeta ./datos

La app se conecta por WebRTC (data channel). Señalización manual, sin
servicios externos: el script imprime SU OFERTA en base64 por consola y
espera que pegues la RESPUESTA de la app, también en base64:

    OFERTA   = base64({"sdp": ..., "type": "offer"})
    RESPUESTA= base64({"sdp": ..., "type": "answer"})

Protocolo del data channel (mensajes de texto = JSON; binario = datos
de la operación activa):

    {"op":"auth","pin":"4821"}          -> {"ok":true} | cierra la conexión
    {"op":"list"}                      -> {"ok":true,"files":[{name,size,mtime}]}
    {"op":"stat","name":"abc.mld"}      -> {"ok":true,"size":N}
    {"op":"put","name":"abc.mld","size":N}  -> {"op":"put_ready"}
          luego N bytes binarios; el server responde {"op":"put_ok"} al final
    {"op":"get","name":"abc.mld","start":0,"length":1048576} -> {"op":"get_ready","length":L}
          luego L bytes binarios
    {"op":"del","name":"abc.mld"}       -> {"ok":true}
"""

import argparse
import asyncio
import base64
import json
import re
from pathlib import Path

from aiortc import (
    RTCConfiguration,
    RTCIceServer,
    RTCPeerConnection,
    RTCSessionDescription,
)

# STUN públicos: sin esto el servidor solo junta candidatos host y no
# hay conexión entre redes distintas (para NAT duro haría falta TURN).
STUN = [
    "stun:stun.l.google.com:19302",
    "stun:stun1.l.google.com:19302",
    "stun:stun.cloudflare.com:3478",
]

NOMBRE_VALIDO = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,200}$")
MAX_INTENTOS_PIN = 5
TAM_CHUNK = 256 * 1024


class Almacen:
    """Blobs opacos en disco: nunca lee ni interpreta el contenido."""

    def __init__(self, carpeta: Path):
        self.carpeta = carpeta
        self.carpeta.mkdir(parents=True, exist_ok=True)

    def _ruta(self, nombre: str) -> Path:
        if not NOMBRE_VALIDO.match(nombre):
            raise ValueError(f"nombre inválido: {nombre!r}")
        return self.carpeta / nombre

    def listar(self):
        return [
            {
                "name": p.name,
                "size": p.stat().st_size,
                "mtime": int(p.stat().st_mtime),
            }
            for p in sorted(self.carpeta.iterdir())
            if p.is_file() and NOMBRE_VALIDO.match(p.name)
        ]

    def tamano(self, nombre: str) -> int:
        return self._ruta(nombre).stat().st_size

    def borrar(self, nombre: str) -> None:
        self._ruta(nombre).unlink(missing_ok=True)

    def abrir_escritura(self, nombre: str, tamano: int):
        return Escritor(self._ruta(nombre), tamano)

    def leer(self, nombre: str, inicio: int, largo: int) -> bytes:
        ruta = self._ruta(nombre)
        with ruta.open("rb") as f:
            f.seek(inicio)
            return f.read(largo)


class Escritor:
    """Escritura atómica: .parcial y rename al completar el tamaño."""

    def __init__(self, ruta: Path, tamano: int):
        self.ruta = ruta
        self.tamano = tamano
        self.tmp = ruta.with_name(ruta.name + ".parcial")
        self.f = self.tmp.open("wb")
        self.escrito = 0

    def agregar(self, datos: bytes):
        self.f.write(datos)
        self.escrito += len(datos)

    def cerrar(self) -> bool:
        self.f.close()
        if self.escrito != self.tamano:
            self.tmp.unlink(missing_ok=True)
            return False
        self.tmp.replace(self.ruta)
        return True

    def abortar(self):
        self.f.close()
        self.tmp.unlink(missing_ok=True)


class Sesion:
    """Una conexión WebRTC autenticada con su estado de operación."""

    def __init__(self, canal, almacen: Almacen, pin: str):
        self.canal = canal
        self.almacen = almacen
        self.pin = pin
        self.autenticado = False
        self.intentos = 0
        self.escritor = None
        self.lectura = None  # bytes pendientes de enviar de un get

    def enviar_json(self, obj):
        self.canal.send(json.dumps(obj))

    async def enviar_binario(self, datos: bytes):
        for i in range(0, len(datos), TAM_CHUNK):
            self.canal.send(datos[i:i + TAM_CHUNK])

    async def al_mensaje(self, mensaje):
        if isinstance(mensaje, bytes):
            await self.al_binario(mensaje)
            return
        try:
            cmd = json.loads(mensaje)
        except json.JSONDecodeError:
            self.enviar_json({"ok": False, "error": "json inválido"})
            return
        try:
            await self.al_comando(cmd)
        except Exception as e:  # el server no se cae por un pedido malo
            self.enviar_json({"ok": False, "error": str(e)})

    async def al_binario(self, datos: bytes):
        if self.escritor is not None:
            self.escritor.agregar(datos)
            if self.escritor.escrito >= self.escritor.tamano:
                ok = self.escritor.cerrar()
                self.escritor = None
                self.enviar_json({"op": "put_ok" if ok else "put_error"})
        elif self.lectura is not None:
            # Datos binarios del cliente inesperados en un get.
            self.lectura = None
        else:
            self.enviar_json({"ok": False, "error": "binario inesperado"})

    async def al_comando(self, cmd: dict):
        op = cmd.get("op")
        if op == "auth":
            if str(cmd.get("pin", "")) == self.pin:
                self.autenticado = True
                self.enviar_json({"ok": True})
            else:
                self.intentos += 1
                self.enviar_json({"ok": False, "error": "PIN incorrecto"})
                if self.intentos >= MAX_INTENTOS_PIN:
                    await self.canal.close()
            return
        if not self.autenticado:
            self.enviar_json({"ok": False, "error": "no autenticado"})
            return

        if op == "list":
            self.enviar_json({"ok": True, "files": self.almacen.listar()})
        elif op == "stat":
            self.enviar_json(
                {"ok": True, "size": self.almacen.tamano(cmd["name"])})
        elif op == "put":
            self.escritor = self.almacen.abrir_escritura(
                cmd["name"], int(cmd["size"]))
            self.enviar_json({"op": "put_ready"})
        elif op == "get":
            datos = self.almacen.leer(
                cmd["name"], int(cmd.get("start", 0)),
                int(cmd.get("length", 0)))
            self.enviar_json({"op": "get_ready", "length": len(datos)})
            await self.enviar_binario(datos)
        elif op == "del":
            self.almacen.borrar(cmd["name"])
            self.enviar_json({"ok": True})
        else:
            self.enviar_json({"ok": False, "error": f"op desconocida: {op}"})


async def esperar_ice(pc):
    """Espera a juntar candidatos ICE para mandar el SDP completo."""
    for _ in range(150):
        if pc.iceGatheringState == "complete":
            return
        await asyncio.sleep(0.1)


def a_base64(obj: dict) -> str:
    return base64.b64encode(json.dumps(obj).encode()).decode()


def de_base64(texto: str) -> dict:
    return json.loads(base64.b64decode(texto.strip()).decode())


async def sesion_cli(almacen: Almacen, pin: str):
    """Señalización manual: oferta en base64 por consola, respuesta igual."""
    pc = RTCPeerConnection(RTCConfiguration(
        iceServers=[RTCIceServer(urls=STUN)]))
    canal = pc.createDataChannel("mediablock")
    sesion = Sesion(canal, almacen, pin)

    @canal.on("message")
    def al_mensaje(mensaje):
        asyncio.ensure_future(sesion.al_mensaje(mensaje))

    @canal.on("open")
    def al_abrir():
        print("[canal] abierto", flush=True)

    @canal.on("close")
    def al_cerrar():
        print("[canal] cerrado", flush=True)

    @pc.on("iceconnectionstatechange")
    async def al_ice():
        print(f"[ice] {pc.iceConnectionState}", flush=True)

    @pc.on("connectionstatechange")
    async def al_estado():
        print(f"[pc] {pc.connectionState}", flush=True)
        if pc.connectionState in ("failed", "closed"):
            if sesion.escritor is not None:
                sesion.escritor.abortar()
            await pc.close()

    oferta = await pc.createOffer()
    await pc.setLocalDescription(oferta)
    await esperar_ice(pc)
    print("\n=== OFERTA (pegala en la app) ===", flush=True)
    print(a_base64({"sdp": pc.localDescription.sdp,
                    "type": pc.localDescription.type}), flush=True)
    respuesta_b64 = await asyncio.to_thread(
        input, "\n=== RESPUESTA de la app (base64) + Enter: ")
    respuesta = de_base64(respuesta_b64)
    await pc.setRemoteDescription(RTCSessionDescription(
        sdp=respuesta["sdp"], type=respuesta["type"]))
    print("conectando... (Ctrl+C para salir)", flush=True)
    await asyncio.Event().wait()


def main():
    ap = argparse.ArgumentParser(description="Servidor ciego MediaBlock")
    ap.add_argument("--pin", required=True, help="PIN de conexión")
    ap.add_argument("--carpeta", default="./datos",
                    help="carpeta donde guarda los blobs")
    args = ap.parse_args()

    almacen = Almacen(Path(args.carpeta))
    try:
        asyncio.run(sesion_cli(almacen, args.pin))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
