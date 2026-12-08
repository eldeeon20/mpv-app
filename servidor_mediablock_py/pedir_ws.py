"""Pide la IP/puerto del WebSocket a la app por DM de Nostr (NIP-17).

La app responde solo si el JSON trae la pass master y el hash que ata
npub del server + pub del WebSocket + master.

Uso:
    pip install nostr-sdk
    python pedir_ws.py --nsec <nsec del server> \
        --app-npub <npub de la app> --master <pass master p2p> \
        --hash <hash del server> [--relay wss://...]

El hash lo imprime el servidor al arrancar con --npub.
"""

import argparse
import asyncio
import json
import time
from datetime import timedelta
from pathlib import Path

RELAYS = ["wss://relay.damus.io", "wss://nos.lol"]


async def pedir_ws(nsec: str, app_npub: str, mensaje: str,
                   relays: list[str],
                   espera: int) -> tuple[str, str] | None:
    try:
        from nostr_sdk import (
            Client,
            Filter,
            Keys,
            Kind,
            PublicKey,
            RelayUrl,
            ReqTarget,
            UnwrappedGift,
            nip17_make_private_msg,
        )
    except ImportError as e:
        raise SystemExit("falta nostr-sdk: pip install nostr-sdk") from e

    keys = Keys.parse(nsec)
    # 0.45: el Client no lleva signer; se lo pasa a cada operación.
    client = Client()
    ok, fallaron = [], []
    for relay in relays:
        try:
            salida = await client.add_relay(RelayUrl.parse(relay))
            if getattr(salida, "failed", None):
                fallaron.append(f"{relay}: {salida.failed}")
            else:
                ok.append(relay)
        except Exception as e:
            fallaron.append(f"{relay}: {e}")
    await client.connect()
    print(f"relays ok: {', '.join(ok) or '-'}", flush=True)
    if fallaron:
        print(f"relays fallaron: {'; '.join(fallaron)}", flush=True)

    app = PublicKey.parse(app_npub)
    await client.send_event(nip17_make_private_msg(keys, app, mensaje))
    print("pedido enviado, esperando respuesta...", flush=True)

    # El gift wrap trae la pub del destinatario: filtrar por la mía.
    filtro = Filter().kind(Kind(1059)).pubkey(keys.public_key()).limit(50)
    fin = time.time() + espera
    ultimo_envio = time.time()
    while time.time() < fin:
        # Reenvío cada 15 s: el mensaje pudo perderse en un relay.
        if time.time() - ultimo_envio >= 15:
            await client.send_event(nip17_make_private_msg(keys, app, mensaje))
            print("pedido reenviado (15 s)", flush=True)
            ultimo_envio = time.time()
        try:
            eventos = await client.fetch_events(
                ReqTarget.auto([filtro]), timedelta(seconds=10))
        except Exception as e:
            print(f"fetch falló: {e}; reintento", flush=True)
            await asyncio.sleep(3)
            continue
        for evento in eventos:
            try:
                des = await UnwrappedGift.from_gift_wrap_async(keys, evento)
            except Exception:
                continue  # no es para mí o no descifra
            if des.sender().to_hex() != app.to_hex():
                continue
            try:
                respuesta = json.loads(des.rumor().content())
            except Exception:
                continue
            ws = respuesta.get("ws")
            if isinstance(ws, str) and ws.startswith("ws"):
                return ws, f"{respuesta.get('id', '')}"
        await asyncio.sleep(3)
    return None


def main():
    ap = argparse.ArgumentParser(description="Pedir el WS a la app por Nostr")
    ap.add_argument("--nsec", default=None,
                    help="nsec del server (default: el guardado en "
                         "~/.mediablock/nostr_key.hex, se genera si falta)")
    ap.add_argument("--app-npub", required=True, help="npub de la app")
    ap.add_argument("--master", required=True, help="pass master p2p")
    ap.add_argument("--hash", default="", help="hash del server (--npub)")
    ap.add_argument("--relay", action="append", default=[])
    ap.add_argument("--espera", type=int, default=90)
    args = ap.parse_args()

    nsec = args.nsec
    if not nsec:
        from nostr_identidad import cargar_nsec, npub_de
        nsec = cargar_nsec()
        print(f"npub del server: {npub_de(nsec)}", flush=True)
    mensaje = json.dumps({"pass": args.master, "hash": args.hash})
    r = asyncio.run(pedir_ws(
        nsec, args.app_npub, mensaje, args.relay or RELAYS,
        args.espera))
    if not r:
        print("sin respuesta", flush=True)
        return
    ws, id_acuerdo = r
    print(f"ws: {ws}", flush=True)
    if id_acuerdo:
        # El servidor del WS lo lee y lo presenta al conectar.
        ruta = Path.home() / ".mediablock" / "id_pendiente"
        ruta.parent.mkdir(parents=True, exist_ok=True)
        ruta.write_text(id_acuerdo)
        print(f"id acordado guardado en {ruta}", flush=True)


if __name__ == "__main__":
    main()
