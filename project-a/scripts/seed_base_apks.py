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
"""
import os
import re
import subprocess
import sys
from pathlib import Path

APPS = {
    "yt":  ("com.google.android.youtube", "google-inc", "youtube", "YT_VERSION"),
    "ytm": ("com.google.android.apps.youtube.music", "google-inc", "youtube-music", "YTM_VERSION"),
}
VERSION_RE = re.compile(r"^[0-9]+(\.[0-9]+)*$")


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
    rc = subprocess.run([sys.executable, str(scraper), org, slug, version, str(out)]).returncode
    if rc != 0 or not out.is_file():
        print(f"APKMirror tampoco respondio desde este PC (codigo {rc}).", file=sys.stderr)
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
