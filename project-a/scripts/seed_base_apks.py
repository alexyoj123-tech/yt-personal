#!/usr/bin/env python3
"""Baja UN APK base (YouTube o YouTube Music) de APKMirror desde el PC de respaldo.

Lo usa .github/workflows/seed-apks-pc.yml, que corre en el PC de casa (runner
self-hosted): la IP de casa no esta bloqueada como las de los servidores de
GitHub. Reusa el MISMO scraper del build diario (apkmirror_download.py), asi la
variante elegida y la validacion (classes.dex) son identicas.

Uso:   python seed_base_apks.py yt|ytm
       (versiones por env: YT_VERSION / YTM_VERSION)

Deja el APK en seed-out/<paquete>-<version>.apk y escribe en $GITHUB_OUTPUT
apk_path y artifact_name para el paso que lo sube al almacen.

Si falla, deja el log en debug/seed-error.log del repo (por la API, sin git:
el PC puede no tener git) para poder diagnosticar sin entrar al PC.
"""
import base64
import json
import os
import platform
import re
import subprocess
import sys
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

APPS = {
    "yt":  ("com.google.android.youtube", "google-inc", "youtube", "YT_VERSION"),
    "ytm": ("com.google.android.apps.youtube.music", "google-inc", "youtube-music", "YTM_VERSION"),
}
VERSION_RE = re.compile(r"^[0-9]+(\.[0-9]+)*$")


def push_debug_log(text):
    """Guarda text en debug/seed-error.log del repo usando la API de contenidos."""
    token = os.environ.get("GH_TOKEN")
    repo = os.environ.get("GITHUB_REPOSITORY")
    if not token or not repo:
        return
    url = f"https://api.github.com/repos/{repo}/contents/debug/seed-error.log"
    hdr = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "User-Agent": "yt-personal-seed",
    }
    sha = None
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers=hdr), timeout=30) as r:
            sha = json.load(r).get("sha")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            print(f"No pude leer debug/seed-error.log ({e.code}).", file=sys.stderr)
            return
    except Exception as e:  # noqa: BLE001
        print(f"No pude leer debug/seed-error.log ({e!r}).", file=sys.stderr)
        return
    body = {
        "message": "debug: log del respaldo PC fallido",
        "content": base64.b64encode(text.encode("utf-8")).decode("ascii"),
        "branch": "main",
    }
    if sha:
        body["sha"] = sha
    req = urllib.request.Request(url, data=json.dumps(body).encode("utf-8"), headers=hdr, method="PUT")
    try:
        urllib.request.urlopen(req, timeout=60).close()
        print("Log guardado en debug/seed-error.log del repo.")
    except Exception as e:  # noqa: BLE001
        print(f"No pude guardar el log en el repo: {e!r}", file=sys.stderr)


def main(argv):
    if len(argv) != 2 or argv[1] not in APPS:
        print("uso: seed_base_apks.py yt|ytm", file=sys.stderr)
        return 2
    pkg, org, slug, env_name = APPS[argv[1]]
    version = os.environ.get(env_name, "").strip()
    if not VERSION_RE.match(version):
        print(f"{env_name} invalida: {version!r}", file=sys.stderr)
        return 2

    out_dir = Path("seed-out")
    out_dir.mkdir(exist_ok=True)
    out = out_dir / f"{pkg}-{version}.apk"
    scraper = Path(__file__).resolve().parent / "apkmirror_download.py"

    print(f"Bajando {pkg}@{version} de APKMirror con la IP de este PC ...", flush=True)
    proc = subprocess.Popen(
        [sys.executable, str(scraper), org, slug, version, str(out)],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, encoding="utf-8", errors="replace",
    )
    lines = []
    for line in proc.stdout:          # se muestra en vivo y se guarda para el log
        print(line, end="", flush=True)
        lines.append(line)
    rc = proc.wait()

    if rc != 0 or not out.is_file():
        header = (
            f"run_id={os.environ.get('GITHUB_RUN_ID', '?')}  "
            f"fecha={datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}\n"
            f"app={pkg} version={version} codigo={rc} "
            f"so={platform.system()} {platform.release()} python={platform.python_version()}\n\n"
        )
        print(f"APKMirror tampoco respondio desde este PC (codigo {rc}).", file=sys.stderr)
        push_debug_log(header + "".join(lines[-150:]))
        return rc or 1

    print(f"OK: {out} ({out.stat().st_size / 1048576:.1f} MB)", flush=True)
    gh_out = os.environ.get("GITHUB_OUTPUT")
    if gh_out:
        with open(gh_out, "a", encoding="utf-8") as f:
            f.write(f"apk_path={out.as_posix()}\n")
            f.write(f"artifact_name=base-apk-{pkg}-{version}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
