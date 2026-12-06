"""Identidad Nostr del servidor: se genera una vez y se guarda.

La clave privada (nsec) vive en ~/.mediablock/nostr_key.hex (o donde se
indique), fuera de la carpeta de blobs. Si falta nostr-sdk, se instala
solo con pip antes de usarlo.
"""

import subprocess
import sys
from pathlib import Path

RUTA_DEFECTO = Path.home() / ".mediablock" / "nostr_key.hex"


def _sdk():
    """Importa nostr_sdk; si no está, lo instala y reintenta."""
    try:
        import nostr_sdk
        return nostr_sdk
    except ImportError:
        print("falta nostr-sdk: instalando con pip…", flush=True)
        subprocess.check_call(
            [sys.executable, "-m", "pip", "install", "nostr-sdk"])
        import nostr_sdk
        return nostr_sdk


def cargar_nsec(ruta: Path = RUTA_DEFECTO) -> str:
    """Devuelve el nsec guardado; si no existe, genera uno y lo guarda."""
    if ruta.exists():
        nsec = ruta.read_text().strip()
        if nsec:
            return nsec
    sdk = _sdk()
    nsec = sdk.Keys.generate().secret_key().to_bech32()
    ruta.parent.mkdir(parents=True, exist_ok=True)
    ruta.write_text(nsec)
    return nsec


def npub_de(nsec: str) -> str:
    """npub (bech32) de ese nsec."""
    sdk = _sdk()
    return sdk.Keys.parse(nsec).public_key().to_bech32()
