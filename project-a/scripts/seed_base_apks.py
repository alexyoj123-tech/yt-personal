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

Si falla deja el motivo por DOS vias, para poder diagnosticar sin entrar al PC:
  - una anotacion de error del job (se lee por la API de GitHub), y
  - debug/seed-error.log en el repo (por la API de contenidos, sin git).

IMPORTANTE: este script NUNCA escribe a stderr. Windows PowerShell 5.1 con
$ErrorActionPreference='Stop' corta el proceso en el primer byte que sale por
stderr (NativeCommandError), antes de que pueda guardar el log.
"""
import base64
import json
import os
import platform
import re
import subprocess
import sys
import traceback
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

APPS = {
    "yt":  ("com.google.android.youtube", "google-inc", "youtube", "YT_VERSION"),
    "ytm": ("com.google.android.apps.youtube.music", "google-inc", "youtube-music", "YTM_VERSION"),
}
VERSION_RE = re.compile(r"^[0-9]+(\.[0-9]+)*$")


def say(msg=""):
    print(msg, flush=True)


def annotate_error(title, text):
    """Anotacion de error del job (un solo renglon con los saltos escapados)."""
    msg = text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    say(f"::error title={title}::{msg}")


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
            say(f"No pude leer debug/seed-error.log ({e.code}).")
            return
    except Exception as e:  # noqa: BLE001
        say(f"No pude leer debug/seed-error.log ({e!r}).")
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
        say("Log guardado en debug/seed-error.log del repo.")
    except Exception as e:  # noqa: BLE001
        say(f"No pude guardar el log en el repo: {e!r}")


def report_failure(resumen, lines):
    header = (
        f"run_id={os.environ.get('GITHUB_RUN_ID', '?')}  "
        f"fecha={datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}\n"
        f"{resumen}\n"
        f"so={platform.system()} {platform.release()} python={platform.python_version()}\n\n"
    )
    annotate_error("Respaldo PC fallo", header + "".join(lines[-40:]))
    push_debug_log(header + "".join(lines[-150:]))


def _main(argv, lines):
    if len(argv) != 2 or argv[1] not in APPS:
        say("uso: seed_base_apks.py yt|ytm")
        return 2
    pkg, org, slug, env_name = APPS[argv[1]]
    version = os.environ.get(env_name, "").strip()
    if not VERSION_RE.match(version):
        say(f"{env_name} invalida: {version!r}")
        return 2

    out_dir = Path("seed-out")
    out_dir.mkdir(exist_ok=True)
    out = out_dir / f"{pkg}-{version}.apk"
    scraper = Path(__file__).resolve().parent / "apkmirror_download.py"

    say(f"Bajando {pkg}@{version} de APKMirror con la IP de este PC ...")
    child_env = dict(os.environ, PYTHONUTF8="1", PYTHONIOENCODING="utf-8")
    proc = subprocess.Popen(
        [sys.executable, str(scraper), org, slug, version, str(out)],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, encoding="utf-8", errors="replace", env=child_env,
    )
    for line in proc.stdout:          # se muestra en vivo y se guarda para el log
        print(line, end="", flush=True)
        lines.append(line)
    rc = proc.wait()

    if rc != 0 or not out.is_file():
        say(f"APKMirror tampoco respondio desde este PC (codigo {rc}).")
        report_failure(f"app={pkg} version={version} codigo={rc}", lines)
        return rc or 1

    say(f"OK: {out} ({out.stat().st_size / 1048576:.1f} MB)")
    gh_out = os.environ.get("GITHUB_OUTPUT")
    if gh_out:
        with open(gh_out, "a", encoding="utf-8") as f:
            f.write(f"apk_path={out.as_posix()}\n")
            f.write(f"artifact_name=base-apk-{pkg}-{version}\n")
    return 0


def main(argv):
    for s in (sys.stdout, sys.stderr):
        try:
            s.reconfigure(encoding="utf-8", errors="replace")
        except Exception:  # noqa: BLE001
            pass
    lines = []
    try:
        return _main(argv, lines)
    except Exception:  # noqa: BLE001
        tb = traceback.format_exc()
        say(tb)
        report_failure("excepcion inesperada", lines + [tb])
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
