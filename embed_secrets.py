#!/usr/bin/env python3
"""
Assistente local para gerar uSecretsLocal.inc (.gitignore) com mascaramento XOR
para Firebird e Dropbox OAuth2 (App Key + App Secret + Refresh Token),
sem usar curl e sem expor tokens ou senhas em chat ou Git.

Uso:
  python embed_secrets.py
"""
import base64
import getpass
import json
import os
import secrets
import urllib.error
import urllib.parse
import urllib.request
import webbrowser

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
OUT_FILE = os.path.join(BASE_DIR, "uSecretsLocal.inc")


def fmt_array(data: bytes, mask: bytes) -> tuple[int, str]:
    if not data:
        return 0, "array[0..0] of Byte = ($00)"
    items = [f"${b ^ mask[i % len(mask)]:02X}" for i, b in enumerate(data)]
    if len(items) <= 16:
        return len(data), f"array[0..{len(data) - 1}] of Byte = ({', '.join(items)})"
    lines = ["    " + ", ".join(items[i:i + 16]) for i in range(0, len(items), 16)]
    body = ",\n".join(lines)
    return len(data), f"array[0..{len(data) - 1}] of Byte = (\n{body}\n  )"


def exchange_code_for_refresh_token(app_key: str, app_secret: str, code: str) -> str:
    url = "https://api.dropboxapi.com/oauth2/token"
    payload = urllib.parse.urlencode({
        "code": code,
        "grant_type": "authorization_code",
    }).encode("utf-8")
    basic = base64.b64encode(f"{app_key}:{app_secret}".encode("utf-8")).decode("ascii")
    req = urllib.request.Request(
        url,
        data=payload,
        method="POST",
        headers={
            "Authorization": f"Basic {basic}",
            "Content-Type": "application/x-www-form-urlencoded",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            data = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"Dropbox retornou HTTP {exc.code}: {body}") from exc
    except urllib.error.URLError as exc:
        raise RuntimeError(f"Falha de rede ao conectar ao Dropbox: {exc.reason}") from exc

    refresh_token = data.get("refresh_token", "")
    if not refresh_token:
        raise RuntimeError(
            "A resposta do Dropbox não trouxe 'refresh_token'. "
            "Verifique se a URL usada tinha token_access_type=offline."
        )
    return refresh_token


def main() -> None:
    print("=== Gerador local de uSecretsLocal.inc (SyndPonto AutoBackup) ===")
    print("AVISO: segredos embutidos no .exe dificultam leitura trivial (strings),")
    print("       mas NÃO impedem engenharia reversa técnica por quem possuir o .exe.\n")

    db_user = input("Usuário Firebird [SYSDBA]: ").strip() or "SYSDBA"
    db_pass = getpass.getpass("Senha Firebird: ").strip()

    print("\n--- Dropbox OAuth2 (Refresh Token offline) ---")
    dbx_key = input("DROPBOX_APP_KEY (vazio para pular): ").strip()
    dbx_secret = ""
    dbx_refresh = ""
    dbx_token = ""

    if dbx_key:
        dbx_secret = getpass.getpass("DROPBOX_APP_SECRET: ").strip()
        mode = input("Você já tem o refresh_token? (s/N — N para trocar o code agora): ").strip().lower()
        if mode == "s":
            dbx_refresh = getpass.getpass("DROPBOX_REFRESH_TOKEN: ").strip()
        else:
            auth_url = (
                "https://www.dropbox.com/oauth2/authorize"
                f"?client_id={urllib.parse.quote(dbx_key)}"
                "&token_access_type=offline&response_type=code"
            )
            print("\n1. Abra esta URL no navegador e clique em Permitir:")
            print(f"   {auth_url}\n")
            try:
                webbrowser.open(auth_url)
            except Exception:
                pass
            code = input("2. Cole aqui o CODE exibido pelo Dropbox (sem < >): ").strip()
            if not code:
                raise SystemExit("Operação cancelada: nenhum code informado.")
            print("Trocando code por refresh_token no Dropbox...")
            dbx_refresh = exchange_code_for_refresh_token(dbx_key, dbx_secret, code)
            print("[OK] refresh_token obtido com sucesso!")

    mask = secrets.token_bytes(16)
    mask_hex = ", ".join(f"${b:02X}" for b in mask)

    u_len, u_arr = fmt_array(db_user.encode("utf-8"), mask)
    p_len, p_arr = fmt_array(db_pass.encode("utf-8"), mask)
    k_len, k_arr = fmt_array(dbx_key.encode("utf-8"), mask)
    s_len, s_arr = fmt_array(dbx_secret.encode("utf-8"), mask)
    r_len, r_arr = fmt_array(dbx_refresh.encode("utf-8"), mask)
    t_len, t_arr = fmt_array(dbx_token.encode("utf-8"), mask)

    content = f"""// Arquivo local gerado por embed_secrets.py (.gitignore) — NÃO versionar.
// AVISO: mascaramento XOR dificulta leitura trivial, mas não impede engenharia reversa do .exe.
const
  EMB_MASK: array[0..{len(mask) - 1}] of Byte = ({mask_hex});

  EMB_DB_USER_LEN = {u_len};
  EMB_DB_USER: {u_arr};

  EMB_DB_PASS_LEN = {p_len};
  EMB_DB_PASS: {p_arr};

  EMB_DBX_KEY_LEN = {k_len};
  EMB_DBX_KEY: {k_arr};

  EMB_DBX_SECRET_LEN = {s_len};
  EMB_DBX_SECRET: {s_arr};

  EMB_DBX_REFRESH_LEN = {r_len};
  EMB_DBX_REFRESH: {r_arr};

  EMB_DBX_TOKEN_LEN = {t_len};
  EMB_DBX_TOKEN: {t_arr};
"""
    with open(OUT_FILE, "w", encoding="utf-8-sig") as f:
        f.write(content)
    print(f"\n[OK] Gerado: {OUT_FILE}")
    print("Agora recompile no Delphi 13 (Shift+F9) para embutir as credenciais no executável.")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"\n[ERRO] {exc}")
        raise SystemExit(1)
