"""Pide la IP/puerto del WebSocket a la app por DM de Nostr (NIP-17).

La app responde solo si el JSON trae la pass master y el hash que ata
npub del server + pub del WebSocket + master.

Uso:
    pip install nostr-sdk
    python pedir_ws.py --nsec <nsec del server> \\
        --app-npub <npub de la app> --master <pass master p2p> \\
        --hash <hash del server> [--relay wss://...]

El hash lo imprime el servidor al arrancar con --npub.
"""

import argparse
import asyncio
import json
import time
from datetime import timedelta

RELAYS = ["wss://relay.damus.io", "wss://nos.lol"]


async def pedir_ws(nsec: str, app_npub: str, mensaje: str,
                   relays: list[str], espera: int) -> str | None:
    try:
        from nostr_sdk import (
            Client,
            Filter,
            Keys,
            Kind,
            NostrSigner,
            PublicKey,
            RelayUrl,
            ReqTarget,
            UnwrappedGift,
            nip17_make_private_msg,
        )
    except ImportError as e:
        raise SystemExit("falta nostr-sdk: pip install nostr-sdk") from e

    keys = Keys.parse(nsec)
    try:
        client = Client(NostrSigner.keys(keys))
    except AttributeError:
        # nostr-sdk >= 0.45: Keys es el signer directo.
        client = Client(keys)
    for relay in relays:
        await client.add_relay(RelayUrl.parse(relay))
    await client.connect()

    app = PublicKey.parse(app_npub)
    wrap = nip17_make_private_msg(keys, app, mensaje)
    await client.send_event(wrap)
    print("pedido enviado, esperando respuesta...", flush=True)

    filtro = Filter().kind(Kind(1059)).limit(50)  # gift wrap de NIP-17
    fin = time.time() + espera
    while time.time() < fin:
        eventos = await client.fetch_events(
            ReqTarget.auto([filtro]), timedelta(seconds=10))
        for evento in eventos:
            try:
                des = await UnwrappedGift.from_gift_wrap(signer, evento)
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
                return ws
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
    ws = asyncio.run(pedir_ws(
        nsec, args.app_npub, mensaje, args.relay or RELAYS,
        args.espera))
    print(ws or "sin respuesta", flush=True)


if __name__ == "__main__":
    main()
