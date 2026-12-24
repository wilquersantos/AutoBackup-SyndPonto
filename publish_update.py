#!/usr/bin/env python3
"""
Publica uma nova versão do AutoBackup no Dropbox (/BackupSyndPonto/_Atualizacao/)
para que todos os clientes detectem e baixem a atualização automaticamente.

Lê as credenciais OAuth2 localmente de uSecretsLocal.inc (sem expor tokens)
e envia:
  - AutoBackup_32bits.exe
  - AutoBackup_64bits.exe
  - version.json (com versão, notas e SHA-256 de ambos os executáveis)

Uso:
  python publish_update.py
  python publish_update.py --dry-run
  python publish_update.py --version 1.0.1 --notes "Correções e melhorias"
"""
import argparse
import hashlib
import json
import os
import re
import urllib.error
import urllib.parse
import urllib.request

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
DIST_DIR = os.path.join(BASE_DIR, "dist")
MAIN_FORM = os.path.join(BASE_DIR, "uMainForm.pas")
SECRETS_INC = os.path.join(BASE_DIR, "uSecretsLocal.inc")

DROPBOX_UPDATE_DIR = "/BackupSyndPonto/_Atualizacao"
EXE_32 = "AutoBackup_32bits.exe"
EXE_64 = "AutoBackup_64bits.exe"


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def detect_app_version() -> str:
    with open(MAIN_FORM, "r", encoding="utf-8-sig") as f:
        text = f.read()
    m = re.search(r"APP_VERSION\s*=\s*'([^']+)'", text)
    return m.group(1) if m else "1.0.0"


def _parse_byte_array(text: str, name: str) -> bytes:
    m = re.search(rf"{name}\s*:\s*array\[\d+\.\.\d+\]\s*of\s*Byte\s*=\s*\(([^)]*)\);", text, re.S)
    if not m:
        return b""
    return bytes(int(x, 16) for x in re.findall(r"\$([0-9A-Fa-f]{2})", m.group(1)))


def _decode_field(text: str, prefix: str, mask: bytes) -> str:
    ml = re.search(rf"{prefix}_LEN\s*=\s*(\d+)\s*;", text)
    if not ml or int(ml.group(1)) == 0:
        return ""
    length = int(ml.group(1))
    data = _parse_byte_array(text, prefix)[:length]
    return bytes(b ^ mask[i % len(mask)] for i, b in enumerate(data)).decode("utf-8")


def load_dropbox_oauth_from_inc() -> tuple[str, str, str]:
    if not os.path.exists(SECRETS_INC):
        raise RuntimeError("uSecretsLocal.inc não encontrado. Rode python embed_secrets.py primeiro.")
    with open(SECRETS_INC, "r", encoding="utf-8-sig") as f:
        text = f.read()
    mask = _parse_byte_array(text, "EMB_MASK")
    key = _decode_field(text, "EMB_DBX_KEY", mask)
    secret = _decode_field(text, "EMB_DBX_SECRET", mask)
    refresh = _decode_field(text, "EMB_DBX_REFRESH", mask)
    if not (key and secret and refresh):
        raise RuntimeError("Credenciais OAuth2 do Dropbox ausentes em uSecretsLocal.inc.")
    return key, secret, refresh


def get_access_token(app_key: str, app_secret: str, refresh_token: str) -> str:
    payload = urllib.parse.urlencode({
        "grant_type": "refresh_token",
        "refresh_token": refresh_token,
        "client_id": app_key,
        "client_secret": app_secret,
    }).encode("utf-8")
    req = urllib.request.Request(
        "https://api.dropboxapi.com/oauth2/token",
        data=payload,
        method="POST",
        headers={"Content-Type": "application/x-www-form-urlencoded"},
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    token = data.get("access_token", "")
    if not token:
        raise RuntimeError("access_token ausente na resposta do Dropbox.")
    return token


def upload_bytes(token: str, remote_path: str, data: bytes) -> None:
    api_arg = json.dumps({"path": remote_path, "mode": "overwrite", "mute": True})
    req = urllib.request.Request(
        "https://content.dropboxapi.com/2/files/upload",
        data=data,
        method="POST",
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/octet-stream",
            "Dropbox-API-Arg": api_arg,
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=180) as resp:
            resp.read()
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"HTTP {exc.code} ao enviar {remote_path}: {body}") from exc


def main() -> None:
    parser = argparse.ArgumentParser(description="Publica atualização do AutoBackup no Dropbox.")
    parser.add_argument("--version", help="Versão (padrão: lida de APP_VERSION em uMainForm.pas)")
    parser.add_argument("--notes", help="Notas da versão")
    parser.add_argument("--dry-run", action="store_true", help="Apenas gera dist/version.json sem enviar")
    args = parser.parse_args()

    path_32 = os.path.join(DIST_DIR, EXE_32)
    path_64 = os.path.join(DIST_DIR, EXE_64)
    for p in (path_32, path_64):
        if not os.path.exists(p):
            raise RuntimeError(f"Executável não encontrado: {p}. Compile Win32 e Win64 no Delphi 13 antes.")

    version = (args.version or detect_app_version()).strip()
    notes = args.notes if args.notes is not None else input("Notas da versão (opcional): ").strip()

    print(f"Calculando SHA-256 para a versão {version}...")
    manifest = {
        "version": version,
        "notes": notes,
        "file_32": EXE_32,
        "sha256_32": sha256_file(path_32),
        "file_64": EXE_64,
        "sha256_64": sha256_file(path_64),
    }
    manifest_bytes = json.dumps(manifest, indent=2, ensure_ascii=False).encode("utf-8")

    local_manifest = os.path.join(DIST_DIR, "version.json")
    with open(local_manifest, "wb") as f:
        f.write(manifest_bytes)
    print(f"[OK] Manifesto gerado: {local_manifest}")

    if args.dry_run:
        print("Modo --dry-run: nenhum upload realizado.")
        return

    app_key, app_secret, refresh = load_dropbox_oauth_from_inc()
    print("Autenticando no Dropbox...")
    token = get_access_token(app_key, app_secret, refresh)

    for fname, fpath in ((EXE_32, path_32), (EXE_64, path_64)):
        remote = f"{DROPBOX_UPDATE_DIR}/{fname}"
        print(f"Enviando {fname} -> {remote} ...")
        with open(fpath, "rb") as f:
            upload_bytes(token, remote, f.read())

    # Envia version.json por último para que clientes só vejam a versão nova
    # depois que ambos os executáveis já estiverem completos no Dropbox.
    remote_json = f"{DROPBOX_UPDATE_DIR}/version.json"
    print(f"Enviando version.json -> {remote_json} ...")
    upload_bytes(token, remote_json, manifest_bytes)
    print(f"\n[SUCESSO] Versão {version} publicada em {DROPBOX_UPDATE_DIR}!")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"\n[ERRO] {exc}")
        raise SystemExit(1)
