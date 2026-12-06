"""Identidad Nostr del servidor: se genera una vez y se guarda.

La clave privada (nsec) vive en ~/.mediablock/nostr_key.hex (o donde se
indique), fuera de la carpeta de blobs. Requiere nostr-sdk.
"""

from pathlib import Path

RUTA_DEFECTO = Path.home() / ".mediablock" / "nostr_key.hex"


def cargar_nsec(ruta: Path = RUTA_DEFECTO) -> str:
    """Devuelve el nsec guardado; si no existe, genera uno y lo guarda."""
    if ruta.exists():
        nsec = ruta.read_text().strip()
        if nsec:
            return nsec
    try:
        from nostr_sdk import Keys
    except ImportError as e:
        raise RuntimeError("falta nostr-sdk: pip install nostr-sdk") from e
    nsec = Keys.generate().secret_key().to_bech32()
    ruta.parent.mkdir(parents=True, exist_ok=True)
    ruta.write_text(nsec)
    return nsec


def npub_de(nsec: str) -> str:
    """npub (bech32) de ese nsec."""
    try:
        from nostr_sdk import Keys
    except ImportError as e:
        raise RuntimeError("falta nostr-sdk: pip install nostr-sdk") from e
    return Keys.parse(nsec).public_key().to_bech32()
