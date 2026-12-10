"""Servidor ciego de MediaBlock por WebSocket (TCP).

Guarda, lista, entrega por rangos y borra blobs (.mld / .db) por nombre,
SIN llave y SIN poder leer el contenido: para este proceso son bytes
opacos. La autenticación es un PIN que se pasa al lanzar el script.

Uso:

    python servidor_mediablock.py --pin 4821 --carpeta ./datos

La app se conecta a ws://<host>:<puerto>/ws (TCP, sin UDP ni WebRTC).
Protocolo del WebSocket (texto = JSON; binario = datos de la operación
activa):

    {"op":"auth","pin":"4821"}          -> {"ok":true} | cierra
    {"op":"list"}                      -> {"op":"list","files":[{name,size,mtime,iso}]}
    {"op":"list","tipo":"mld|db|todo",  -> idem, filtrado y ordenado en el server
     "min_size":N,"max_size":N,           (min/max en bytes, inclusive)
     "desde":epoch,"hasta":epoch,         (fecha de subida, epoch segundos)
     "orden":"nombre|tamano|fecha","dir":"asc|desc"}
    {"op":"stat","name":"abc.mld"}      -> {"ok":true,"size":N}
    {"op":"put","name":"abc.mld","size":N}  -> {"op":"put_ready"}
          luego N bytes binarios; el server responde {"op":"put_ok"} al final
    {"op":"get","name":"abc.mld","start":0,"length":1048576} -> {"op":"get_ready","length":L}
          luego L bytes binarios
    {"op":"del","name":"abc.mld"}       -> {"ok":true}
"""

import argparse
import asyncio
import hashlib
import hmac
import json
import re
from datetime import datetime
from pathlib import Path

import aiohttp
from aiohttp import WSMsgType, web
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

NOMBRE_VALIDO = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,200}$")
# Nunca se sirve ni se acepta por el protocolo: es material secreto.
NOMBRE_RESERVADO = "server_key.hex"
MAX_INTENTOS_PIN = 5
TAM_CHUNK = 256 * 1024
# Conexiones simultáneas que acepta este servidor (la app puede tener más).
MAX_CONEXIONES = 10


def _igual(a: str, b: str) -> bool:
    """Comparación en tiempo constante (no filtra por prefijo)."""
    return hmac.compare_digest(a.encode(), b.encode())


def _int_o_none(valor) -> int | None:
    """Convierte un parámetro opcional del protocolo; basura = sin filtro."""
    try:
        return int(valor) if valor is not None else None
    except (TypeError, ValueError):
        return None


def cargar_llave_servidor(carpeta: Path,
                          ruta: Path | None = None) -> Ed25519PrivateKey:
    """Par de llaves del server: una vez y FUERA de la carpeta de blobs.

    Si existe la vieja `carpeta/server_key.hex` se migra y se borra: la
    clave privada nunca debe poder listarse ni descargarse.
    """
    destino = ruta or (Path.home() / ".mediablock" / "server_key.hex")
    vieja = carpeta / "server_key.hex"
    destino.parent.mkdir(parents=True, exist_ok=True)
    if not destino.exists() and vieja.exists():
        destino.write_text(vieja.read_text().strip())
        vieja.unlink()
    if destino.exists():
        return Ed25519PrivateKey.from_private_bytes(
            bytes.fromhex(destino.read_text().strip()))
    llave = Ed25519PrivateKey.generate()
    destino.write_text(llave.private_bytes(
        serialization.Encoding.Raw,
        serialization.PrivateFormat.Raw,
        serialization.NoEncryption(),
    ).hex())
    return llave


def hash_servidor(npub_app: str, npub_server: str, pub_ws: str,
                  master: str) -> str:
    """Ata las dos identidades Nostr (app y server), la del WebSocket
    (ed25519) y la master: la app solo responde si coincide con un
    server que ya conoce."""
    return hashlib.sha256(
        f"{npub_app}|{npub_server}|{pub_ws}|{master}".encode()).hexdigest()


def leer_id_pendiente() -> str:
    """Id acordado por Nostr (lo escribe pedir_ws.py); se consume una vez."""
    ruta = Path.home() / ".mediablock" / "id_pendiente"
    if not ruta.exists():
        return ""
    valor = ruta.read_text().strip()
    ruta.unlink(missing_ok=True)
    return valor


def publica_hex(llave: Ed25519PrivateKey) -> str:
    return llave.public_key().public_bytes(
        serialization.Encoding.Raw,
        serialization.PublicFormat.Raw,
    ).hex()


class Almacen:
    """Blobs opacos en disco: nunca lee ni interpreta el contenido."""

    def __init__(self, carpeta: Path):
        self.carpeta = carpeta
        self.carpeta.mkdir(parents=True, exist_ok=True)

    def _ruta(self, nombre: str) -> Path:
        if not NOMBRE_VALIDO.match(nombre) or nombre == NOMBRE_RESERVADO:
            raise ValueError(f"nombre inválido: {nombre!r}")
        return self.carpeta / nombre

    def listar(self, tipo: str = "todo", min_size: int | None = None,
               max_size: int | None = None, desde: int | None = None,
               hasta: int | None = None, orden: str = "nombre",
               sentido: str = "asc"):
        """Lista blobs con filtros y orden, sin leer su contenido.

        tipo: todo | mld | db (sql). min/max: bytes inclusive.
        desde/hasta: epoch segundos inclusive. El mtime es la fecha de
        subida: el archivo aparece recién al completarse la escritura.
        """
        tipo = (tipo or "todo").lower()
        if tipo == "sql":
            tipo = "db"
        filas = []
        for p in self.carpeta.iterdir():
            if not p.is_file():
                continue
            if not NOMBRE_VALIDO.match(p.name) or p.name == NOMBRE_RESERVADO:
                continue
            sufijo = p.suffix.lower()
            if tipo == "mld" and sufijo != ".mld":
                continue
            if tipo == "db" and sufijo != ".db":
                continue
            st = p.stat()
            if min_size is not None and st.st_size < min_size:
                continue
            if max_size is not None and st.st_size > max_size:
                continue
            if desde is not None and st.st_mtime < desde:
                continue
            if hasta is not None and st.st_mtime > hasta:
                continue
            filas.append({
                "name": p.name,
                "size": st.st_size,
                "mtime": int(st.st_mtime),
                "iso": datetime.fromtimestamp(
                    st.st_mtime).isoformat(timespec="seconds"),
            })
        claves = {
            "nombre": lambda f: f["name"].lower(),
            "tamano": lambda f: f["size"],
            "fecha": lambda f: f["mtime"],
        }
        filas.sort(key=claves.get(orden, claves["nombre"]),
                   reverse=(sentido == "desc"))
        return filas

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
            # largo <= 0 = hasta el final (la app manda 0 cuando no lo
            # conoce; antes devolvía 0 bytes).
            if largo <= 0:
                return f.read()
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
    """Una conexión WebSocket autenticada con su estado de operación."""

    def __init__(self, ws, almacen: Almacen, master: str, acceso: str,
                 nombre: str = "server", llave=None, sesiones=None):
        self.ws = ws
        self.almacen = almacen
        self.nombre = nombre
        self.llave = llave
        # Sesiones vivas (para avisar cambios a las demás apps).
        self.sesiones = sesiones if sesiones is not None else set()
        # master: autoriza la conexión. acceso: autoriza los datos
        # (se elige por sesión y el cliente la manda en el auth).
        self.master = master
        self.acceso = acceso
        self.autenticado = False
        self.intentos = 0
        self.escritor = None

    async def enviar_json(self, obj):
        await self.ws.send_str(json.dumps(obj))

    async def enviar_binario(self, datos: bytes):
        for i in range(0, len(datos), TAM_CHUNK):
            await self.ws.send_bytes(datos[i:i + TAM_CHUNK])

    async def _avisar_cambio(self, nombre_archivo: str):
        """Avisa a las DEMÁS sesiones que cambió un archivo: otra app
        refresca su lista sola (sin loop: la respuesta list no lleva ok)."""
        for otra in list(self.sesiones):
            if otra is self or not otra.autenticado:
                continue
            try:
                await otra.enviar_json(
                    {"op": "changed", "name": nombre_archivo})
            except Exception:
                pass

    async def _fallo(self, motivo: str):
        self.intentos += 1
        await self.enviar_json({"ok": False, "error": motivo})
        if self.intentos >= MAX_INTENTOS_PIN:
            await self.ws.close()

    async def al_mensaje(self, msg):
        if msg.type == WSMsgType.BINARY:
            await self.al_binario(msg.data)
        elif msg.type == WSMsgType.TEXT:
            try:
                cmd = json.loads(msg.data)
            except json.JSONDecodeError:
                await self.enviar_json({"ok": False, "error": "json inválido"})
                return
            try:
                await self.al_comando(cmd)
            except Exception as e:  # un pedido malo no tumba el server
                await self.enviar_json({"ok": False, "error": str(e)})

    async def al_binario(self, datos: bytes):
        if self.escritor is not None:
            self.escritor.agregar(datos)
            if self.escritor.escrito >= self.escritor.tamano:
                nombre_archivo = self.escritor.ruta.name
                ok = self.escritor.cerrar()
                self.escritor = None
                await self.enviar_json(
                    {"op": "put_ok" if ok else "put_error"})
                if ok:
                    await self._avisar_cambio(nombre_archivo)
        else:
            await self.enviar_json({"ok": False, "error": "binario inesperado"})

    async def al_comando(self, cmd: dict):
        op = cmd.get("op")
        if op == "challenge":
            # Prueba de identidad: firmamos el nonce de la app con la
            # llave privada del server (no autentica datos, autentica
            # al server).
            nonce = bytes.fromhex(str(cmd.get("nonce", "")))
            if self.llave is None:
                await self.enviar_json(
                    {"op": "proof", "error": "server sin llave"})
                return
            firma = self.llave.sign(nonce)
            await self.enviar_json(
                {"op": "proof", "sig": firma.hex()})
            return
        if op == "auth":
            master = str(cmd.get("pin", ""))
            acceso = str(cmd.get("acceso", ""))
            if not _igual(master, self.master):
                await self._fallo("pass master incorrecta")
                return
            if not _igual(acceso, self.acceso):
                await self._fallo("pass de acceso incorrecta")
                return
            self.autenticado = True
            await self.enviar_json({"ok": True, "server": self.nombre})
            return
        if not self.autenticado:
            await self.enviar_json({"ok": False, "error": "no autenticado"})
            return

        if op == "list":
            # Sin "ok": si llevara ok, la app lo tomaba como auth-ok y
            # pedía otra lista en loop.
            await self.enviar_json({
                "op": "list",
                "files": self.almacen.listar(
                    tipo=str(cmd.get("tipo", "todo")),
                    min_size=_int_o_none(cmd.get("min_size")),
                    max_size=_int_o_none(cmd.get("max_size")),
                    desde=_int_o_none(cmd.get("desde")),
                    hasta=_int_o_none(cmd.get("hasta")),
                    orden=str(cmd.get("orden", "nombre")),
                    sentido=str(cmd.get("dir", "asc")),
                ),
            })
        elif op == "stat":
            await self.enviar_json(
                {"ok": True, "size": self.almacen.tamano(cmd["name"])})
        elif op == "put":
            self.escritor = self.almacen.abrir_escritura(
                cmd["name"], int(cmd["size"]))
            await self.enviar_json({"op": "put_ready"})
        elif op == "get":
            # Por rangos y en streaming: nunca todo el blob en memoria.
            ruta = self.almacen._ruta(cmd["name"])
            inicio = int(cmd.get("start", 0))
            largo = int(cmd.get("length", 0))
            tam = ruta.stat().st_size
            if largo <= 0:
                largo = max(0, tam - inicio)
            largo = min(largo, max(0, tam - inicio))
            await self.enviar_json(
                {"op": "get_ready", "length": largo})
            with ruta.open("rb") as f:
                f.seek(inicio)
                restante = largo
                while restante > 0:
                    trozo = f.read(min(TAM_CHUNK, restante))
                    if not trozo:
                        break
                    await self.ws.send_bytes(trozo)
                    restante -= len(trozo)
        elif op == "del":
            self.almacen.borrar(cmd["name"])
            await self.enviar_json({"ok": True})
            await self._avisar_cambio(cmd["name"])
        elif op == "migrar":
            await self._migrar(cmd)
        else:
            await self.enviar_json(
                {"ok": False, "error": f"op desconocida: {op}"})

    async def _migrar(self, cmd: dict):
        """Sube/baja los blobs entre este server y HF/Kaggle.

        Los tokens vienen cifrados con la master (que ya tiene el server);
        `desde=local` sube directo lo que hay en la carpeta del almacén.
        """
        import base64
        import asyncio

        from migrate import descifrar, migrar

        try:
            blob = base64.b64decode(str(cmd.get("tokens", "")))
            tokens = descifrar(self.master, blob)
        except Exception as e:
            await self.enviar_json(
                {"op": "migrar_error", "error": f"tokens: {e}"})
            return
        loop = asyncio.get_running_loop()

        def progreso(s: str):
            asyncio.run_coroutine_threadsafe(
                self.enviar_json({"op": "migrar_log", "linea": s}), loop)

        try:
            await asyncio.to_thread(
                migrar,
                desde=str(cmd.get("desde", "local")),
                hacia=str(cmd.get("hacia", "hf")),
                carpeta=self.almacen.carpeta,
                tokens=tokens,
                hf_repo=str(cmd.get("hf_repo", "")),
                hf_tipo=str(cmd.get("hf_tipo", "dataset")),
                kaggle_owner=str(cmd.get("kaggle_owner", "")),
                kaggle_dataset=str(cmd.get("kaggle_dataset", "")),
                progreso=progreso,
            )
            await self.enviar_json({"op": "migrar_ok"})
        except Exception as e:
            await self.enviar_json({"op": "migrar_error", "error": str(e)})


async def conectar(url: str, almacen: Almacen, master: str,
                   acceso: str, nombre: str = "server", llave=None,
                   npub: str | None = None):
    """Modo inverso: la VM sale y se conecta al WebSocket de la app.

    Útil cuando el servidor no tiene puerto entrante (solo salida TCP).
    El protocolo es el mismo; la app manda los comandos.
    """
    async with aiohttp.ClientSession() as sesion_http:
        async with sesion_http.ws_connect(url) as ws:
            print(f"[ws] conectado a {url}", flush=True)
            sesiones: set = set()
            sesion = Sesion(ws, almacen, master, acceso, nombre, llave,
                            sesiones=sesiones)
            sesiones.add(sesion)
            id_pend = leer_id_pendiente()
            if id_pend:
                await ws.send_str(json.dumps({"op": "id", "id": id_pend}))
            await ws.send_str(json.dumps({
                "op": "hello",
                "server": nombre,
                "pub": publica_hex(llave) if llave else "",
                # Identidad Nostr del server (para atar el hash).
                "npub": npub or "",
            }))
            async for msg in ws:
                await sesion.al_mensaje(msg)
            if sesion.escritor is not None:
                sesion.escritor.abortar()
            print("[ws] desconectado", flush=True)


async def servidor(almacen: Almacen, master: str, acceso: str,
                   puerto: int, nombre: str = "server", llave=None,
                   npub: str | None = None):
    activas: set = set()
    sesiones: set = set()

    async def ws_handler(request):
        ws = web.WebSocketResponse(max_msg_size=0)
        await ws.prepare(request)
        if len(activas) >= MAX_CONEXIONES:
            await ws.send_str(json.dumps(
                {"ok": False,
                 "error": f"máximo de conexiones ({MAX_CONEXIONES})"}))
            await ws.close()
            return ws
        activas.add(ws)
        print(f"[ws] cliente conectado ({len(activas)}/{MAX_CONEXIONES})",
              flush=True)
        try:
            sesion = Sesion(ws, almacen, master, acceso, nombre, llave,
                            sesiones=sesiones)
            sesiones.add(sesion)
            id_pend = leer_id_pendiente()
            if id_pend:
                await ws.send_str(json.dumps({"op": "id", "id": id_pend}))
            await ws.send_str(json.dumps({
                "op": "hello",
                "server": nombre,
                "pub": publica_hex(llave) if llave else "",
                "npub": npub or "",
            }))
            async for msg in ws:
                await sesion.al_mensaje(msg)
            if sesion.escritor is not None:
                sesion.escritor.abortar()
        finally:
            sesiones.discard(locals().get("sesion"))
            activas.discard(ws)
            print(f"[ws] cliente desconectado ({len(activas)}/{MAX_CONEXIONES})",
                  flush=True)
        return ws

    app = web.Application()
    app.router.add_get("/ws", ws_handler)
    runner = web.AppRunner(app)
    await runner.setup()
    site = web.TCPSite(runner, "0.0.0.0", puerto)
    await site.start()
    print(f"escuchando en ws://0.0.0.0:{puerto}/ws "
          f"(master de {len(master)} caracteres)", flush=True)
    await asyncio.Event().wait()


def main():
    ap = argparse.ArgumentParser(description="Servidor ciego MediaBlock")
    ap.add_argument("--pin", required=True,
                    help="pass master (autoriza la conexión)")
    ap.add_argument("--acceso", default=None,
                    help="pass de acceso por sesión (default: la master)")
    ap.add_argument("--carpeta", default="./datos",
                    help="carpeta donde guarda los blobs")
    ap.add_argument("--puerto", type=int, default=8765)
    ap.add_argument("--server-name", default="server",
                    help="nombre visible del servidor (lo muestra la app)")
    ap.add_argument("--key-file", default=None,
                    help="dónde guardar la clave privada del server "
                         "(default: ~/.mediablock/server_key.hex)")
    ap.add_argument("--npub", default=None,
                    help="npub del server en Nostr (para el hash de "
                         "identidad que pide la app)")
    ap.add_argument("--conectar", default=None,
                    help="ws://ip-de-la-app:puerto/ws (modo inverso: "
                         "la VM se conecta a la app; no escucha)")
    args = ap.parse_args()
    acceso = args.acceso or args.pin
    almacen = Almacen(Path(args.carpeta))
    llave = cargar_llave_servidor(
        Path(args.carpeta),
        Path(args.key_file) if args.key_file else None,
    )
    print(f"server pub (certificado): {publica_hex(llave)}", flush=True)
    # Identidad Nostr PERSISTENTE: se genera una vez y se reusa en cada
    # reinicio (si falta, el WS sigue funcionando igual).
    npub_server = None
    try:
        from nostr_identidad import cargar_nsec, npub_de
        npub_server = npub_de(cargar_nsec())
        print(f"nostr npub del server: {npub_server}", flush=True)
    except RuntimeError:
        pass
    if args.npub:
        print(f"npub de la app: {args.npub}", flush=True)
    if args.npub and npub_server:
        print("hash server: "
              f"{hash_servidor(args.npub, npub_server, publica_hex(llave), args.pin)}",
              flush=True)
    try:
        if args.conectar:
            asyncio.run(conectar(args.conectar, almacen, args.pin, acceso,
                                 args.server_name, llave, npub_server))
        else:
            asyncio.run(servidor(almacen, args.pin, acceso, args.puerto,
                                 args.server_name, llave, npub_server))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
