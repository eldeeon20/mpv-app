"""Migra blobs MediaBlock entre Hugging Face, Kaggle y una carpeta local.

Los tokens NO viajan en claro: la app manda un blob cifrado

    salt(16) | nonce(12) | ChaCha20-Poly1305(JSON)

con clave = PBKDF2-HMAC-SHA256(master, salt, 200000). El master es el PIN
del servidor (el mismo que ya conoce este proceso), así que solo el server
puede descifrarlos.

El JSON de tokens acepta:

    {"hf": "hf_...", "kaggle_user": "usuario", "kaggle_key": "KGAT_..." }

(kaggle_key puede ser la clave vieja: entonces se usa Basic user:key).

Uso:
    python migrate.py --master 1234 --tokens tokens.bin \
        --desde kaggle --hacia hf \
        --kaggle-owner mioxdr --kaggle-dataset mi-dataset \
        --hf-repo usuario/repo [--hf-tipo dataset] [--carpeta ./datos]

--desde/--hacia aceptan: hf, kaggle, local. Con "local" se usa --carpeta
como origen/destino (útil para subir lo que ya tiene el servidor).
"""

import argparse
import base64
import io
import json
import mimetypes
import os
import time
import urllib.error
import urllib.request
import uuid
import zipfile
from pathlib import Path

KAGGLE = "https://www.kaggle.com/api/v1"


# --------------------------------------------------------------- cifrado
def _clave(master: str, salt: bytes) -> bytes:
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC

    return PBKDF2HMAC(
        algorithm=hashes.SHA256(), length=32, salt=salt,
        iterations=200000,
    ).derive(master.encode())


def descifrar(master: str, blob: bytes) -> dict:
    """Descifra el blob de tokens que manda la app."""
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305

    if len(blob) < 16 + 12 + 16:
        raise SystemExit("blob de tokens inválido")
    salt, nonce, datos = blob[:16], blob[16:28], blob[28:]
    claro = ChaCha20Poly1305(_clave(master, salt)).decrypt(nonce, datos, None)
    return json.loads(claro.decode())


def cifrar(master: str, datos: dict) -> bytes:
    """Inverso (para probar): mismo formato que arma la app."""
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305

    salt, nonce = os.urandom(16), os.urandom(12)
    claro = json.dumps(datos).encode()
    return salt + nonce + ChaCha20Poly1305(
        _clave(master, salt)).encrypt(nonce, claro, None)


# ----------------------------------------------------------------- Kaggle
def kaggle_auth(tokens: dict) -> str:
    clave = str(tokens.get("kaggle_key", ""))
    if clave.startswith("KGAT"):
        return f"Bearer {clave}"
    usuario = str(tokens.get("kaggle_user", ""))
    par = base64.b64encode(f"{usuario}:{clave}".encode()).decode()
    return f"Basic {par}"


def _http(req, timeout=600) -> bytes:
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def kaggle_bajar(owner: str, slug: str, tokens: dict, carpeta: Path) -> int:
    """Baja el dataset (zip) y lo extrae en [carpeta]."""
    url = f"{KAGGLE}/datasets/download/{owner}/{slug}"
    req = urllib.request.Request(
        url, headers={"Authorization": kaggle_auth(tokens)})
    datos = _http(req)
    carpeta.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(io.BytesIO(datos)) as z:
        z.extractall(carpeta)
    return len(datos)


def _multipart(campos: dict, archivo: tuple | None = None):
    """(content_type, body) para multipart/form-data."""
    borde = f"----mediablock{uuid.uuid4().hex}"
    out = io.BytesIO()
    for k, v in campos.items():
        out.write(f"--{borde}\r\n".encode())
        out.write(f'Content-Disposition: form-data; name="{k}"\r\n\r\n'.encode())
        out.write(f"{v}\r\n".encode())
    if archivo is not None:
        nombre, datos = archivo
        tipo = mimetypes.guess_type(nombre)[0] or "application/octet-stream"
        out.write(f"--{borde}\r\n".encode())
        out.write((f'Content-Disposition: form-data; name="file"; '
                   f'filename="{nombre}"\r\n').encode())
        out.write(f"Content-Type: {tipo}\r\n\r\n".encode())
        out.write(datos + b"\r\n")
    out.write(f"--{borde}--\r\n".encode())
    return f"multipart/form-data; boundary={borde}", out.getvalue()


def kaggle_subir(owner: str, slug: str, tokens: dict, carpeta: Path,
                 progreso=None) -> None:
    """Crea una versión del dataset con todos los archivos de [carpeta]."""
    auth = kaggle_auth(tokens)
    archivos = sorted(p for p in carpeta.iterdir() if p.is_file())
    if not archivos:
        raise SystemExit(f"no hay archivos en {carpeta}")
    fichas = []
    for p in archivos:
        if progreso:
            progreso(f"kaggle: subiendo {p.name} ({p.stat().st_size // 1024} KB)")
        st = p.stat()
        url = (f"{KAGGLE}/datasets/upload/file/{st.st_size}/"
               f"{int(st.st_mtime)}")
        ct, body = _multipart({"fileName": p.name},
                              (p.name, p.read_bytes()))
        req = urllib.request.Request(
            url, data=body, method="POST",
            headers={"Authorization": auth, "Content-Type": ct})
        resp = json.loads(_http(req))
        token, create_url = resp["token"], resp["createUrl"]
        put = urllib.request.Request(
            create_url, data=p.read_bytes(), method="PUT",
            headers={"x-ms-blob-type": "BlockBlob"})
        _http(put)
        fichas.append({"token": token})
    destino = {"files": fichas, "convertToCsv": False}
    version = f"{KAGGLE}/datasets/create/version/{owner}/{slug}"
    # Si no existe la versión, se crea el dataset.
    cuerpo = {"versionNotes": f"MediaBlock {time.strftime('%Y-%m-%d %H:%M')}",
              "isPrivate": True, **destino}
    req = urllib.request.Request(
        version, data=json.dumps(cuerpo).encode(), method="POST",
        headers={"Authorization": auth, "Content-Type": "application/json"})
    try:
        _http(req)
    except urllib.error.HTTPError as e:
        if e.code not in (403, 404):
            raise
        nuevo = {"title": slug, "slug": slug, "ownerSlug": owner,
                 "licenseName": "CC0-1.0", "isPrivate": True, **destino}
        req = urllib.request.Request(
            f"{KAGGLE}/datasets/create/new",
            data=json.dumps(nuevo).encode(), method="POST",
            headers={"Authorization": auth,
                     "Content-Type": "application/json"})
        _http(req)


# ----------------------------------------------------------- Hugging Face
def hf_bajar(repo: str, tipo: str, token: str, carpeta: Path) -> None:
    try:
        from huggingface_hub import snapshot_download
    except ImportError as e:
        raise SystemExit(
            "falta huggingface_hub: pip install huggingface_hub") from e
    snapshot_download(repo_id=repo, repo_type=tipo, token=token,
                      local_dir=str(carpeta))


def hf_subir(repo: str, tipo: str, token: str, carpeta: Path,
             progreso=None) -> None:
    try:
        from huggingface_hub import HfApi
    except ImportError as e:
        raise SystemExit(
            "falta huggingface_hub: pip install huggingface_hub") from e
    api = HfApi(token=token)
    api.create_repo(repo_id=repo, repo_type=tipo, private=True,
                    exist_ok=True)
    if progreso:
        progreso(f"hf: subiendo {carpeta} -> {repo}")
    api.upload_folder(folder_path=str(carpeta), repo_id=repo,
                      repo_type=tipo)


# ---------------------------------------------------------------- migrar
def migrar(*, desde: str, hacia: str, carpeta: Path, tokens: dict,
           hf_repo: str = "", hf_tipo: str = "dataset",
           kaggle_owner: str = "", kaggle_dataset: str = "",
           progreso=None) -> None:
    """Pasa todos los blobs de [desde] a [hacia]."""
    aviso = progreso or (lambda _s: None)
    tmp = carpeta / ".migrar_tmp"
    tmp.mkdir(parents=True, exist_ok=True)

    def traer(fuente: str):
        if fuente == "local":
            return carpeta
        if fuente == "hf":
            if not hf_repo:
                raise SystemExit("falta --hf-repo")
            aviso(f"hf: bajando {hf_repo}")
            hf_bajar(hf_repo, hf_tipo, tokens.get("hf", ""), tmp)
            return tmp
        if fuente == "kaggle":
            if not (kaggle_owner and kaggle_dataset):
                raise SystemExit("falta --kaggle-owner/--kaggle-dataset")
            aviso(f"kaggle: bajando {kaggle_owner}/{kaggle_dataset}")
            kaggle_bajar(kaggle_owner, kaggle_dataset, tokens, tmp)
            return tmp
        raise SystemExit(f"origen desconocido: {fuente}")

    def mandar(destino: str, origen: Path):
        if destino == "local":
            if origen != carpeta:
                for p in origen.iterdir():
                    if p.is_file():
                        p.replace(carpeta / p.name)
            return
        if destino == "hf":
            if not hf_repo:
                raise SystemExit("falta --hf-repo")
            hf_subir(hf_repo, hf_tipo, tokens.get("hf", ""), origen, aviso)
            return
        if destino == "kaggle":
            if not (kaggle_owner and kaggle_dataset):
                raise SystemExit("falta --kaggle-owner/--kaggle-dataset")
            kaggle_subir(kaggle_owner, kaggle_dataset, tokens, origen, aviso)
            return
        raise SystemExit(f"destino desconocido: {destino}")

    origen = traer(desde)
    mandar(hacia, origen)
    aviso("migración terminada")


def main():
    ap = argparse.ArgumentParser(description="Migrar blobs entre HF y Kaggle")
    ap.add_argument("--master", default=os.environ.get("MEDIABLOCK_MASTER", ""),
                    help="PIN master del server (descifra los tokens)")
    ap.add_argument("--tokens", default="",
                    help="archivo con el blob cifrado de tokens")
    ap.add_argument("--desde", default="local",
                    choices=["local", "hf", "kaggle"])
    ap.add_argument("--hacia", default="hf",
                    choices=["local", "hf", "kaggle"])
    ap.add_argument("--carpeta", default="./datos")
    ap.add_argument("--hf-repo", default="")
    ap.add_argument("--hf-tipo", default="dataset",
                    choices=["dataset", "model"])
    ap.add_argument("--kaggle-owner", default="")
    ap.add_argument("--kaggle-dataset", default="")
    ap.add_argument("--json-tokens", default="",
                    help="tokens en JSON (para probar; evita el blob)")
    args = ap.parse_args()

    if args.json_tokens:
        tokens = json.loads(args.json_tokens)
    else:
        if not args.master:
            raise SystemExit("falta --master (o MEDIABLOCK_MASTER)")
        if not args.tokens:
            raise SystemExit("falta --tokens (blob cifrado de la app)")
        tokens = descifrar(args.master, Path(args.tokens).read_bytes())

    migrar(
        desde=args.desde, hacia=args.hacia, carpeta=Path(args.carpeta),
        tokens=tokens, hf_repo=args.hf_repo, hf_tipo=args.hf_tipo,
        kaggle_owner=args.kaggle_owner,
        kaggle_dataset=args.kaggle_dataset,
        progreso=lambda s: print(s, flush=True),
    )


if __name__ == "__main__":
    main()
