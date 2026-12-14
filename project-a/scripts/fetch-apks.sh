#!/usr/bin/env bash
# Descarga los APKs oficiales de YouTube y YouTube Music compatibles con
# los patches actuales de ReVanced desde APKMirror.
#
# Flujo:
#   1) Intenta extraer metadata de compat del .rvp para resolver versiones.
#      Si no se encuentra, depende de YT_VERSION / YTM_VERSION del env.
#   2) Invoca scripts/apkmirror_download.py para bajar cada APK.
#      El scraper sigue la cadena version-page → variant-page →
#      key-page (con Referer) → download.php → CDN R2 de APKMirror.
#
# ¿Por qué APKMirror y no apkeep? apkeep no soporta APKMirror como fuente
# y las fuentes soportadas (apk-pure, google-play, f-droid, huawei-app-
# gallery) no tienen las versiones pinneadas que inotia00 v5.14.x
# requiere. APKMirror sí tiene archivo histórico. Ver
# docs/APKMIRROR-SCRAPER.md.
#
# Requiere: python3, gh, jq, unzip.
# Env:
#   YT_VERSION / YTM_VERSION  — versiones específicas (OBLIGATORIAS; ya no
#                               hay "latest" — APKMirror scraper requiere
#                               versión explícita).
#   ARCH                       — informativo (APKMirror sirve el APK
#                               universal con nodpi por default, válido
#                               para arm64-v8a).
#   APKEEP_SOURCE              — vestigial (ignorado; soportado para
#                               compat con disparos viejos del workflow).

set -euo pipefail
source "$(dirname "$0")/common.sh"

require_cmd python3 || require_cmd python
require_cmd jq

ARCH="${ARCH:-arm64-v8a}"

YT_PKG="com.google.android.youtube"
YTM_PKG="com.google.android.apps.youtube.music"

# Mapping package → (APKMirror org, slug). Si se añaden apps nuevas al
# pipeline en el futuro, extender aquí.
YT_APKM_ORG="google-inc";    YT_APKM_SLUG="youtube"
YTM_APKM_ORG="google-inc";   YTM_APKM_SLUG="youtube-music"

PY_SCRAPER="$SCRIPT_DIR/apkmirror_download.py"
[ -f "$PY_SCRAPER" ] || die "Falta $PY_SCRAPER — scraper APKMirror."

# ── 1+2. Bootstrap patches-meta.json ─────────────────────────────────
# FIX 2026-06-21: el .mpp ya NO trae metadata JSON embebida (confirmado en
# v1.31.0 — solo assets de UI). La metadata estructurada de compatibilidad
# vive en un archivo separado en el repo de patches: patches-list.json
# (rama main, no es asset de release). Lo bajamos directo por HTTP en vez
# de intentar extraerlo del .mpp.
resolve_patches_meta_if_needed() {
  [ -s "$META_DIR/patches-meta.json" ] && return 0
  info "patches-meta.json no existe — descargando patches-list.json del repo de patches."
  require_cmd curl
  require_cmd jq

  # Parametrizable via REVANCED_PATCHES_REPO por si cambiamos de fork.
  local patches_repo="${REVANCED_PATCHES_REPO:-MorpheApp/morphe-patches}"
  # La lista se lee del MISMO tag de patches que se va a aplicar (canal
  # stable o dev), para que las versiones de YouTube/YT Music coincidan.
  # 'main' queda de respaldo (es lo que se usaba antes).
  local patches_tag
  patches_tag="$(resolve_patches_tag)"
  info "Patches a usar: $patches_tag (canal ${MORPHE_CHANNEL:-stable})"
  local refs=("${REVANCED_PATCHES_META_BRANCH:-$patches_tag}" main)

  local tmp ref list_url
  tmp="$(mktemp)"
  for ref in "${refs[@]}"; do
    list_url="https://raw.githubusercontent.com/${patches_repo}/${ref}/patches-list.json"
    if curl -sfL "$list_url" -o "$tmp" && [ -s "$tmp" ] && jq empty "$tmp" 2>/dev/null; then
      mv "$tmp" "$META_DIR/patches-meta.json"
      ok "patches-meta.json descargado de $list_url ($(wc -c < "$META_DIR/patches-meta.json") bytes)"
      return 0
    fi
    warn "No se pudo leer $list_url"
  done
  rm -f "$tmp"

  warn "No se pudo obtener '$list_url' — versiones se resolverán como vacío."
  warn "(Revisá que el repo siga publicando patches-list.json en esa rama, o pasá YT_VERSION/YTM_VERSION a mano.)"
  echo '{"patches":[]}' > "$META_DIR/patches-meta.json"
}

resolve_patches_meta_if_needed

# ── 3. Resolución de versiones ───────────────────────────────────────
# Preferencia: env override > patches-meta > (falla con mensaje útil)
#
# Esquema real de patches-list.json (v1.31.0+):
#   { "patches": [ { "name": ..., "compatiblePackages": [
#        { "packageName": "com.google.android.youtube",
#          "targets": [ { "version": "20.51.39", "isExperimental": false }, ... ] }
#   ] } ] }
#
# Tomamos, para el package pedido, la INTERSECCIÓN de versiones no-
# experimentales entre TODOS los patches que mencionan ese package (así
# garantizamos que la versión elegida sea compatible con cualquier patch
# que se termine usando, no solo con uno) y devolvemos la más alta.
# morphe marca como isExperimental=true TODAS las versiones recientes de
# YouTube y YT Music. Filtrarlas dejaba al pipeline clavado en targets de
# hace meses, y Google bloquea la cuenta en clientes viejos ("No se puede
# acceder a tu cuenta - Actualiza la app"). Por eso ahora se aceptan por
# defecto. REVANCED_ALLOW_EXPERIMENTAL=0 vuelve al comportamiento viejo.
ALLOW_EXPERIMENTAL="${REVANCED_ALLOW_EXPERIMENTAL:-1}"
[ "$ALLOW_EXPERIMENTAL" = "1" ] && info "Resolución de versión: se aceptan targets experimentales."

resolve_version_from_meta() {
  local pkg="$1"
  jq -r --arg pkg "$pkg" --arg exp "$ALLOW_EXPERIMENTAL" '
    [.patches[]?
     | .compatiblePackages[]?
     | select(.packageName == $pkg)
     | (.targets // [])
     | map(select($exp == "1" or .isExperimental == false) | .version)
     | map(select(test("^[0-9]+([.][0-9]+)*$")))
     | select(length > 0)
    ] as $lists
    | if ($lists | length) == 0 then empty
      else
        ($lists[0] as $first
         | reduce $lists[1:][] as $l ($first; . - (. - $l))
        )
        | sort_by(split(".") | map(tonumber? // 0))
        | last // empty
      end
  ' "$META_DIR/patches-meta.json" 2>/dev/null || true
}

YT_VERSION="${YT_VERSION:-}"
YTM_VERSION="${YTM_VERSION:-}"
PINNED=0; [ -n "$YT_VERSION$YTM_VERSION" ] && PINNED=1
[ -z "$YT_VERSION"  ] && YT_VERSION="$(resolve_version_from_meta  "$YT_PKG"  || true)"
[ -z "$YTM_VERSION" ] && YTM_VERSION="$(resolve_version_from_meta "$YTM_PKG" || true)"

# ── Piso de versión mínima ────────────────────────────────────────────
# Evita que patches-list.json inestable haga retroceder a versiones viejas.
# Actualizar manualmente cada vez que se publique una versión más nueva.
YT_VERSION_FLOOR="21.39.522"  # morphe 1.45.0; 21.04.223 quedó bloqueada por Google (oct 2026)
YTM_VERSION_FLOOR="9.38.51"

version_gte() {
  # Retorna 0 (true) si $1 >= $2 comparando semver. Tolera sufijos como el
  # "21.49.127-SECONDARY" que trae morphe 2.6.0-dev.11: de cada tramo solo
  # cuenta la parte numerica. Antes int('127-SECONDARY') reventaba con un
  # Traceback y dejaba el log lleno de ruido.
  python3 - "$1" "$2" <<'PY'
import re, sys
def p(v):
    out = []
    for x in v.split('.'):
        m = re.match(r'[0-9]+', x)
        out.append(int(m.group()) if m else 0)
    return out
sys.exit(0 if p(sys.argv[1]) >= p(sys.argv[2]) else 1)
PY
}

if [ -n "$YT_VERSION" ] && ! version_gte "$YT_VERSION" "$YT_VERSION_FLOOR"; then
  warn "Version YT detectada ($YT_VERSION) < piso ($YT_VERSION_FLOOR) — usando piso."
  YT_VERSION="$YT_VERSION_FLOOR"
fi
if [ -n "$YTM_VERSION" ] && ! version_gte "$YTM_VERSION" "$YTM_VERSION_FLOOR"; then
  warn "Version YTM detectada ($YTM_VERSION) < piso ($YTM_VERSION_FLOOR) — usando piso."
  YTM_VERSION="$YTM_VERSION_FLOOR"
fi

# El scraper APKMirror requiere versión explícita (no existe "latest" en
# su URL schema). Si no hay env ni meta, abortamos con mensaje útil que
# lista las versiones conocidas-compatibles con inotia00 v5.14.1.
if [ -z "$YT_VERSION" ] || [ -z "$YTM_VERSION" ]; then
  die "Faltan versiones explícitas (YT_VERSION/YTM_VERSION) y no hay meta disponible
    (falló la descarga/parseo de patches-list.json — revisá el warning de arriba).
    Pasa versiones via workflow_dispatch. Últimas conocidas-compat
    (no-experimentales) con MorpheApp/morphe-patches v1.31.0:
      YouTube:       20.21.37, 20.31.42, 20.51.39
      YouTube Music: 7.29.52, 8.47.56, 8.51.51
    Si APKMirror no tiene una, prueba la anterior de la lista.
    Ver docs/APKMIRROR-SCRAPER.md §versiones-soportadas."
fi

# ── Aviso de atraso ───────────────────────────────────────────────────
# Si lo que vamos a construir es mas viejo que el target mas nuevo que
# publica morphe, dejarlo anotado: es la señal temprana de que Google va a
# terminar bloqueando la cuenta en esta version.
: > "$META_DIR/version-lag.txt"
newest_target() {
  jq -r --arg pkg "$1" '[.patches[]? | .compatiblePackages[]?
    | select(.packageName == $pkg) | (.targets // [])[] | .version]
    | sort_by(split(".") | map(tonumber? // 0)) | last // empty' \
    "$META_DIR/patches-meta.json" 2>/dev/null || true
}
for pair in "YouTube|$YT_PKG|$YT_VERSION" "YT Music|$YTM_PKG|$YTM_VERSION"; do
  IFS='|' read -r lbl pkg cur <<< "$pair"
  top="$(newest_target "$pkg")"
  if [ -n "$top" ] && [ -n "$cur" ] && [ "$top" != "$cur" ] && ! version_gte "$cur" "$top"; then
    warn "$lbl: se va a construir $cur pero morphe ya soporta $top — subí el piso."
    echo "$lbl: construido en $cur, morphe ya soporta $top" >> "$META_DIR/version-lag.txt"
  fi
done

info "YouTube        → $YT_VERSION  ($YT_PKG)"
info "YouTube Music  → $YTM_VERSION ($YTM_PKG)"

# Versiones que se quieren construir. Si la descarga falla, el workflow las usa
# para pedirle el APK base al PC de respaldo (.github/workflows/seed-apks-pc.yml).
printf 'YT_VERSION=%s\nYTM_VERSION=%s\n' "$YT_VERSION" "$YTM_VERSION" > "$META_DIR/wanted-versions.env"

# ── 4. Almacén de APKs base + descarga via scraper APKMirror ─────────
# Orden para cada APK base:
#   1) Almacén: artifact "base-apk-<paquete>-<version>" de este mismo repo. Lo
#      guarda el build que logró bajar el APK, o el PC de respaldo (ver
#      .github/workflows/seed-apks-pc.yml). Si está, no se toca APKMirror.
#   2) APKMirror (scraper). Si funciona, el APK queda en BASE_NEW_DIR y un paso
#      del workflow lo sube al almacén para los próximos builds.
# Por qué: desde el 2026-12-03 APKMirror le da 403 a los servidores de GitHub.
# Con esto hace falta UNA sola descarga buena por versión, no una por día.
BASE_NEW_DIR="${BASE_NEW_DIR:-$PROJECT_A_DIR/build/base-new}"
rm -rf "$BASE_NEW_DIR"; mkdir -p "$BASE_NEW_DIR"

# APK válido = trae AndroidManifest.xml y classes*.dex (no un split de config).
# Se usa <<< y no "echo | grep -q": con pipefail el grep -q cierra la tubería y
# echo muere por SIGPIPE, dando un falso "inválido" en listados largos.
apk_ok() {
  local listing
  listing="$(unzip -l "$1" 2>/dev/null)" || return 1
  grep -q 'AndroidManifest\.xml' <<< "$listing" || return 1
  grep -Eq 'classes[0-9]*\.dex' <<< "$listing"
}

# store_pull <paquete> <version> <destino>  → 0 si lo trajo del almacén
store_pull() {
  local pkg="$1" version="$2" dest="$3"
  local name="base-apk-${pkg}-${version}" id="" tmp err f
  if [ -z "${GITHUB_REPOSITORY:-}" ] || [ -z "${GH_TOKEN:-}" ] || ! command -v gh >/dev/null 2>&1; then
    info "Almacén: falta gh / GITHUB_REPOSITORY / GH_TOKEN — se salta."
    return 1
  fi
  err="$(mktemp)"
  id="$(gh api "repos/${GITHUB_REPOSITORY}/actions/artifacts?name=${name}&per_page=10" \
          --jq '[.artifacts[] | select(.expired == false)] | .[0].id // empty' 2>"$err")" || id=""
  if [ -z "$id" ]; then
    if [ -s "$err" ]; then
      info "Almacén: no pude consultar los artifacts ($(head -c 200 "$err" | tr '\n' ' '))"
    else
      info "Almacén: no hay artifact vigente '$name'."
    fi
    rm -f "$err"; return 1
  fi
  rm -f "$err"
  tmp="$(mktemp -d)"
  if ! gh api "repos/${GITHUB_REPOSITORY}/actions/artifacts/${id}/zip" > "$tmp/a.zip" 2>/dev/null \
     || ! unzip -q -o "$tmp/a.zip" -d "$tmp/x" 2>/dev/null; then
    warn "Almacén: no pude bajar/abrir el artifact $id ('$name')."
    rm -rf "$tmp"; return 1
  fi
  f="$(find "$tmp/x" -type f -name '*.apk' -print -quit)"
  if [ -z "$f" ] || ! apk_ok "$f"; then
    warn "Almacén: '$name' no trae un APK base válido — se ignora."
    rm -rf "$tmp"; return 1
  fi
  mv -f "$f" "$dest"; rm -rf "$tmp"
  return 0
}

# store_mark_new <paquete> <version> <apk> <nombre_salida>
# Deja el APK recién bajado + su nombre de artifact para que el workflow lo suba.
store_mark_new() {
  local pkg="$1" version="$2" src="$3" out_name="$4"
  cp -f "$src" "$BASE_NEW_DIR/$out_name" || return 0
  printf 'base-apk-%s-%s\n' "$pkg" "$version" > "$BASE_NEW_DIR/${out_name%.apk}.name"
}

# Versiones que los patches actuales soportan para un paquete, de mayor a menor
# (mismo criterio que resolve_version_from_meta).
supported_versions() {
  jq -r --arg pkg "$1" --arg exp "$ALLOW_EXPERIMENTAL" '
    [.patches[]? | .compatiblePackages[]? | select(.packageName == $pkg)
     | (.targets // [])
     | map(select($exp == "1" or .isExperimental == false) | .version)
     | map(select(test("^[0-9]+([.][0-9]+)*$")))
     | select(length > 0)] as $lists
    | if ($lists | length) == 0 then empty
      else ($lists[0] as $first | reduce $lists[1:][] as $l ($first; . - (. - $l)))
           | unique | sort_by(split(".") | map(tonumber)) | reverse | .[]
      end' "$META_DIR/patches-meta.json" 2>/dev/null | tr -d '\r' || true
}

# reuse_stored <paquete> <version_pedida> <destino> <piso>
# Trae del almacén la versión guardada más alta que los patches aún soporten.
reuse_stored() {
  local pkg="$1" wanted="$2" dest="$3" floor="$4" v
  for v in $(supported_versions "$pkg"); do
    [ "$v" = "$wanted" ] && continue
    version_gte "$v" "$floor" || continue
    if store_pull "$pkg" "$v" "$dest"; then
      USED_VERSION="$v"
      return 0
    fi
  done
  return 1
}

download_apk() {
  local pkg="$1" version="$2" out_name="$3" org="$4" slug="$5" floor="$6"
  local dest="$APKS_DIR/$out_name"
  USED_VERSION="$version"

  step "Buscando $pkg@$version en el almacén de APKs base"
  if store_pull "$pkg" "$version" "$dest"; then
    ok "Del almacén: $dest ($(du -h "$dest" | cut -f1)) — sin tocar APKMirror"
    return 0
  fi

  step "Descargando $pkg@$version desde APKMirror ($org/$slug)"

  if ! python3 "$PY_SCRAPER" "$org" "$slug" "$version" "$dest"; then
    # Las versiones pedidas a mano (workflow_dispatch) no se sustituyen.
    if [ "${PINNED:-0}" != "1" ] && reuse_stored "$pkg" "$version" "$dest" "$floor"; then
      warn "$pkg: no se pudo bajar $version; se reusa $USED_VERSION del almacén (los patches aún la soportan)."
      echo "$pkg: construido en $USED_VERSION, falta subir $version" >> "$META_DIR/version-lag.txt"
      return 0
    fi
    die "APKMirror scraper falló para $pkg@$version.
    Pasos de diagnóstico:
      1. Revisá el exit code arriba (2=version 404, 3=sin variantes,
         4=key missing, 5=download.php missing, 6=download inválido).
      2. Si el HTML de APKMirror cambió, revisar docs/APKMIRROR-SCRAPER.md
         §mantenimiento y actualizar los regex en apkmirror_download.py.
      3. Si es un 403: APKMirror bloquea a GitHub. El workflow le pide el APK
         al PC de respaldo (seed-apks-pc.yml) y reintenta solo."
  fi
  ok "Descargado: $dest ($(du -h "$dest" | cut -f1))"
  store_mark_new "$pkg" "$version" "$dest" "$out_name"
}

download_apk "$YT_PKG"  "$YT_VERSION"  "youtube.apk"       "$YT_APKM_ORG"  "$YT_APKM_SLUG"  "$YT_VERSION_FLOOR"
YT_VERSION="$USED_VERSION"
download_apk "$YTM_PKG" "$YTM_VERSION" "youtube-music.apk" "$YTM_APKM_ORG" "$YTM_APKM_SLUG" "$YTM_VERSION_FLOOR"
YTM_VERSION="$USED_VERSION"

# ── Meta ─────────────────────────────────────────────────────────────
cat > "$META_DIR/fetch.json" <<EOF
{
  "fetched_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "source_primary": "apkmirror",
  "arch": "$ARCH",
  "youtube": {
    "package": "$YT_PKG",
    "version": "$YT_VERSION",
    "apk": "youtube.apk"
  },
  "youtube_music": {
    "package": "$YTM_PKG",
    "version": "$YTM_VERSION",
    "apk": "youtube-music.apk"
  }
}
EOF

ok "Fetch completo. Meta: $META_DIR/fetch.json"
