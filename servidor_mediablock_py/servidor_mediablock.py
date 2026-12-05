"""Servidor ciego de MediaBlock por WebRTC (solo gestor).

Guarda, lista, entrega por rangos y borra blobs (.mld / .db) por nombre,
SIN llave y SIN poder leer el contenido: para este proceso son bytes
opacos. La autenticación es un PIN que se pasa al lanzar el script.

Uso:

    python servidor_mediablock.py --pin 4821 --carpeta ./datos

La app se conecta por WebRTC (data channel). Señalización: este script
expone un mini HTTP para intercambiar offer/answer (sin servicios
externos):

    POST /offer   {"sdp": "...", "type": "offer"}  -> {"sdp": "...", "type": "answer"}
    GET  /health                                  -> {"ok": true}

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
import json
import re
import time
from pathlib import Path

from aiohttp import web
from aiortc import RTCPeerConnection, RTCSessionDescription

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


async def negociar(offer: dict, almacen: Almacen, pin: str):
    pc = RTCPeerConnection()
    sesiones = []

    @pc.on("datachannel")
    def al_canal(canal):
        sesion = Sesion(canal, almacen, pin)

        @canal.on("message")
        def al_mensaje(mensaje):
            asyncio.ensure_future(sesion.al_mensaje(mensaje))

        sesiones.append(sesion)

    @pc.on("connectionstatechange")
    async def al_estado():
        if pc.connectionState in ("failed", "closed"):
            for s in sesiones:
                if s.escritor is not None:
                    s.escritor.abortar()
            await pc.close()

    await pc.setRemoteDescription(
        RTCSessionDescription(sdp=offer["sdp"], type=offer["type"]))
    answer = await pc.createAnswer()
    await pc.setLocalDescription(answer)
    # Espera a juntar candidatos ICE para mandar el SDP completo.
    for _ in range(100):
        if pc.iceGatheringState == "complete":
            break
        await asyncio.sleep(0.1)
    return pc, {
        "sdp": pc.localDescription.sdp,
        "type": pc.localDescription.type,
    }


def main():
    ap = argparse.ArgumentParser(description="Servidor ciego MediaBlock")
    ap.add_argument("--pin", required=True, help="PIN de conexión")
    ap.add_argument("--carpeta", default="./datos",
                    help="carpeta donde guarda los blobs")
    ap.add_argument("--puerto", type=int, default=8765,
                    help="puerto del mini HTTP de señalización")
    args = ap.parse_args()

    almacen = Almacen(Path(args.carpeta))
    pcs = set()

    async def oferta(request: web.Request):
        offer = await request.json()
        pc, answer = await negociar(offer, almacen, args.pin)
        pcs.add(pc)
        print(f"[{time.strftime('%H:%M:%S')}] oferta aceptada",
              flush=True)
        return web.json_response(answer)

    async def salud(request: web.Request):
        return web.json_response({"ok": True})

    app = web.Application()
    app.router.add_post("/offer", oferta)
    app.router.add_get("/health", salud)
    print(f"señalización en http://localhost:{args.puerto} "
          f"(PIN de {len(args.pin)} dígitos)", flush=True)
    web.run_app(app, port=args.puerto)


if __name__ == "__main__":
    main()
