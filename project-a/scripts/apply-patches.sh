#!/usr/bin/env bash
# Aplica los patches de ReVanced a YouTube y YouTube Music.
#
# Baja las últimas releases de:
#   - revanced/revanced-cli (JAR)
#   - revanced/revanced-patches (.rvp, formato moderno)
#   - ReVanced/GmsCore (APK MicroG fork)
#
# Genera APKs parcheados sin firmar en $PATCHED_DIR/.
# NO firma — eso lo hace sign-apks.sh.

set -euo pipefail
source "$(dirname "$0")/common.sh"

require_cmd java
require_cmd gh
require_cmd jq

# ── Descargar herramientas ───────────────────────────────────────────
# MIGRACIÓN 2026-04-23: inotia00/revanced-patches archivado (ver Bug #10
# en TROUBLESHOOTING.md). Nueva fuente: MorpheApp, mantenido por los mismos
# desarrolladores ex-ReVanced/inotia00 con código limpio desde cero.
# - morphe-patches v1.24.0+ (formato .mpp)
# - morphe-cli v1.7.0+ (drop-in syntax compat con revanced-cli v5)
# - MicroG-RE v6.1.3+ (reemplazo ligero 12.8 MB vs 100 MB de ReVanced/GmsCore)
CLI_REPO="${REVANCED_CLI_REPO:-MorpheApp/morphe-cli}"
PATCHES_REPO="${REVANCED_PATCHES_REPO:-MorpheApp/morphe-patches}"
GMSCORE_REPO="${REVANCED_GMSCORE_REPO:-MorpheApp/MicroG-RE}"

# CLI = última release estable, igual que los patches (que siempre van a
# "latest"). FIX 2026-10-31: estaba fijo en v1.18.0 y cada vez que Morphe
# sacaba patches nuevos (v1.48.0, v2.0.0 con morphe-patcher 2.x) el CLI viejo
# reventaba con NoSuchMethodError. Morphe publica CLI y patches juntos, así
# que "latest" + "latest" siempre coinciden. REVANCED_CLI_TAG fuerza un tag.
CLI_TAG="${REVANCED_CLI_TAG:-}"
if [ -z "$CLI_TAG" ]; then
  CLI_TAG="$(gh_latest_tag "$CLI_REPO")"
  info "CLI sin tag fijo → última release estable: $CLI_TAG"
fi

# Regex del asset MicroG-RE: 'microg-<ver>.apk'. Si el naming cambia,
# override con env REVANCED_GMSCORE_REGEX.
GMSCORE_REGEX="${REVANCED_GMSCORE_REGEX:-microg-[0-9.]+(-dev\\.[0-9]+)?\\.apk$}"

step "Descargando morphe-cli ($CLI_REPO @ $CLI_TAG), patches ($PATCHES_REPO), MicroG-RE ($GMSCORE_REPO)"

# El regex de CLI acepta ambos formatos histórico y actual:
# - revanced-cli-<ver>-all.jar (histórico, inotia00/ReVanced)
# - morphe-cli-<ver>-all.jar   (actual, Morphe)
CLI_JAR="$(ensure_tool "revanced-cli.jar"  "$CLI_REPO"     "(revanced-cli|morphe-cli|morphe-desktop)-.*-all\\.jar$" "$CLI_TAG")"
# Mismo tag que resolvio fetch-apks.sh (stable o dev, ver resolve_patches_tag).
PATCHES_TAG="$(resolve_patches_tag)"
info "Patches: $PATCHES_TAG (canal ${MORPHE_CHANNEL:-stable})"
PATCHES_RVP="$(ensure_tool "revanced-patches.mpp" "$PATCHES_REPO" "patches-.*\.mpp$" "$PATCHES_TAG")"
# En canal dev se toma tambien pre-releases (app.morphe.android.gms desde 8.0.0-dev.1).
if [ "${MORPHE_CHANNEL:-stable}" = "dev" ]; then
  GMSCORE_TAG="$(gh_newest_tag "$GMSCORE_REPO")"
else
  GMSCORE_TAG="$(gh_latest_tag "$GMSCORE_REPO")"
fi
GMSCORE_APK="$(ensure_tool "gmscore.apk" "$GMSCORE_REPO" "$GMSCORE_REGEX" "$GMSCORE_TAG")"

# Variante arm64-v8a del MicroG-RE: mismo build, ~42 MB en vez de ~107 MB
# (el universal trae todas las arquitecturas). Se publica como asset EXTRA,
# para descargar a mano cuando la conexion no aguanta los 107 MB. El universal
# se sigue publicando igual, porque la TV Box y los telefonos de la familia
# pueden no ser arm64 y ese es el que usa Obtainium.
# Opcional a proposito: si upstream cambia el naming, el build NO debe fallar.
# OJO con dos cosas que ya rompieron el build (2026-10-04):
#   1. El default va en comillas SIMPLES. Dentro de ${VAR:-...} con comillas
#      dobles, el \. se convertia en \\. y la regex no matcheaba nada.
#   2. La llamada va dentro de un `if`, no con `|| true`. ensure_tool llama a
#      die, que hace `exit`: eso termina la subshell de $( ) antes de que el
#      `|| true` llegue a evaluarse, y set -e mata el script entero. Dentro de
#      un `if`, set -e no aplica y la rama else funciona como corresponde.
GMSCORE_ARM64_REGEX_DEFAULT='microg-[0-9.]+(-dev\.[0-9]+)?(-icon)?-arm64-v8a\.apk$'
GMSCORE_ARM64_REGEX="${REVANCED_GMSCORE_ARM64_REGEX:-$GMSCORE_ARM64_REGEX_DEFAULT}"
if GMSCORE_ARM64_APK="$(ensure_tool "gmscore-arm64.apk" "$GMSCORE_REPO" "$GMSCORE_ARM64_REGEX" "$GMSCORE_TAG" 2>/dev/null)"; then
  :
else
  GMSCORE_ARM64_APK=""
fi
if [ -n "${GMSCORE_ARM64_APK:-}" ] && [ -s "${GMSCORE_ARM64_APK:-/nonexistent}" ]; then
  info "GmsCore arm64: $GMSCORE_ARM64_APK ($(du -h "$GMSCORE_ARM64_APK" | cut -f1))"
  cp "$GMSCORE_ARM64_APK" "$PATCHED_DIR/gmscore-arm64.apk"
else
  info "GmsCore arm64: no disponible upstream — se omite (no es fatal)."
fi

info "CLI:       $CLI_JAR  (repo=$CLI_REPO tag=$CLI_TAG env=${REVANCED_CLI_TAG:-NO_SET})"
info "Patches:   $PATCHES_RVP"
info "GmsCore:   $GMSCORE_APK"

# Aqui vivia un bloque "DIAGNÓSTICO CLI (temporal)" que se removio el
# 2026-10-07. Bajaba un segundo jar de 48 MB en cada build solo para probarlo,
# y lo capturaba con $( ... 2>&1 ): eso metia el log de ensure_tool ([INFO] GET
# ... mas el progreso de curl) dentro de CLI_TEST_PATH en vez de la ruta. De
# ahi salian "du: cannot access '[INFO] GET ...'" y, peor, un
# "Error: Unable to access jarfile [INFO] GET ..." que parecia la causa de los
# builds rotos sin serlo. El CLI de verdad ya se valida solo: si $CLI_JAR no
# sirviera, el list-patches de abajo falla.

# ── Meta de patches (usado también por fetch-apks.sh en próximos runs) ──
info "Extrayendo metadata de patches (compatible_packages + versions)"
java -jar "$CLI_JAR" list-patches \
  --patches="$PATCHES_RVP" \
  --with-packages --with-versions \
  --out "$META_DIR/patches-meta.txt" 2>/dev/null || warn "list-patches falló (no bloqueante)."

# ── Función: aplicar patches a un APK ────────────────────────────────
# Uso: apply_patch <input_apk> <out_apk> <label> [-- <extra_opts>...]
# Los extra_opts se pasan literalmente a revanced-cli (típicamente -O
# para configurar options de patches, ej. appIcon / appName).
apply_patch() {
  local input_apk="$1" out_apk="$2" label="$3"
  shift 3
  # Resto de args = opciones extra (típicamente -O flags).
  local extra_opts=("$@")

  [ -f "$input_apk" ] || die "No encuentro input: $input_apk"

  step "Parcheando $label → $(basename "$out_apk")"
  # morphe-cli v1.7.0 es drop-in replacement de revanced-cli v5 syntax:
  #   -p=<file.mpp>         : set de patches
  #   -e "<PatchName>"      : habilita un patch específico (enable, -e)
  #   -O "key=value"        : override una opción del patch anterior
  #   -o=<apk>              : archivo de salida
  #   --unsigned            : NO firma (Morphe-specific flag, ideal — firmamos
  #                           con apksigner en sign-apks.sh)
  #   --continue-on-error   : continúa si un patch menor falla
  # NOTA: en CLI v1.12.0 --purge fue removido (purge es default; para desactivar
  # se usa --disable-purge). Antes existía como flag afirmativo en v1.9.0.
  # NO pasamos --keystore; el APK sale sin firmar gracias a --unsigned.
  java -jar "$CLI_JAR" patch \
    --patches="$PATCHES_RVP" \
    "${extra_opts[@]}" \
    -o "$out_apk" \
    --unsigned \
    --continue-on-error \
    "$input_apk"
  [ -f "$out_apk" ] || die "Patch OK pero no existe $out_apk"
  ok "$label parcheado: $(du -h "$out_apk" | cut -f1)"
}

# ── Opciones de branding (Morphe v1.24.0+) ──────────────────────────
# Patches clave que habilitamos explícitamente:
#   "Custom branding" (unificado icon+name)   — opciones: customName, customIcon
#   "Change package name"                     — NO enabled by default en Morphe.
#     Debe habilitarse para que el APK coexista con el pre-instalado de
#     Samsung/Google. Opciones safe: updatePermissions/Providers=true.
#   "GmsCore support"                         — enabled, auto, integra con MicroG-RE.
#   "Spoof video streams"                     — enabled, auto, resuelve HTTP 400
#                                                server-side (el patch clave que
#                                                inotia00 NO exponía).
#
# El customIcon espera una carpeta con:
#   mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/
#     morphe_adaptive_background_custom.png   (108/162/216/324/432 px)
#     morphe_adaptive_foreground_custom.png
# Íconos extraídos del APK oficial 20.47.62 / 8.47.56 Q4 2024 via apktool,
# commiteados en project-a/assets/morphe-icons/.
MORPHE_ICONS="$REPO_ROOT/project-a/assets/morphe-icons"

YT_OPTS=(
  # ── Identidad y firma ──────────────────────────────────────────────
  -e "Custom branding"
  -O "customName=YouTube"
  -O "customIcon=$MORPHE_ICONS/youtube"
  -e "Clone app"
  -O "packageName=app.morphe.android.youtube"
  # ── Compatibilidad y estabilidad ──────────────────────────────────
  -e "GmsCore support"
  -e "Spoof video streams"  # v1.36.0: usa visionOS en vez de TV, fix el bug 1:00
  -e "Spoof app version"
  -e "Spoof device dimensions"
  -e "Bypass image region restrictions"
  -e "Bypass link redirects"
  -e "Check watch history domain name resolution"
  -e "Disable DRC audio"
  -e "Disable QUIC protocol"
  # ── Descarga externa (YTDLnis) ────────────────────────────────────
  -e "Downloads"
  # ── Eliminar anuncios ─────────────────────────────────────────────
  -e "Hide ads"
  # ── Funciones premium desbloqueadas ──────────────────────────────
  -e "Remove background playback restrictions"
  -e "Remove viewer discretion dialog"
  -e "SponsorBlock"
  -e "Return YouTube Dislike"
  -e "Play all"
  -e "Save to Watch later"
  -e "Loop video"
  -e "Reload video"
  -e "Copy video link"
  -e "Open videos fullscreen"
  -e "Exit fullscreen mode"
  -e "Open Shorts in regular player"
  -e "Shorts autoplay"
  -e "Disable Shorts resuming on startup"
  -e "Open links externally"
  -e "Open system share sheet"
  -e "Open channel of live avatar"
  -e "Play all"
  # ── Reproductor ───────────────────────────────────────────────────
  -e "Swipe controls"
  -e "Double tap to seek"
  -e "Seekbar"
  -e "Playback speed"
  # Miniplayer DESACTIVADO — reemplaza PiP del sistema con mini-reproductor interno
  # que desaparece al salir de YouTube. Usar PiP nativo de Android en su lugar.
  # NOTA: Reactivar si en el futuro Morphe agrega opcion de "System PiP" en Miniplayer.
  -e "Add to queue"
  -e "Ambient mode"
  -e "Custom player overlay opacity"
  -e "Force original audio"
  -e "Video quality"
  -e "Alternative thumbnails"
  -e "Media notification controls"
  # ── UI / Limpieza ─────────────────────────────────────────────────
  -e "Theme"
  -e "Navigation bar"
  -e "Hide layout components"
  -e "Hide Shorts components"
  -e "Hide player flyout menu components"
  -e "Hide end screen cards"
  -e "Hide end screen suggested video"
  -e "Hide autoplay preview"
  -e "Hide related videos"
  -e "Hide related video overlay"
  -e "Hide info cards"
  -e "Hide timestamp"
  # Disable player popup panels DESACTIVADO — bloquea el trigger de PiP del sistema
  -e "Disable rolling number animations"
  -e "Disable sign in to TV popup"
  -e "Disable haptic feedback"
  -e "Disable video codecs"
  -e "Change start page"
  -e "Captions"
  -e "Sanitize sharing links"
)

YTM_OPTS=(
  # ── Identidad y firma ──────────────────────────────────────────────
  -e "Custom branding"
  -O "customName=YouTube Music"
  -O "customIcon=$MORPHE_ICONS/ytmusic"
  -e "Clone app"
  -O "packageName=app.morphe.android.apps.youtube.music"
  # ── Compatibilidad y estabilidad ──────────────────────────────────
  -e "GmsCore support"
  -e "Spoof video streams"  # v1.36.0: fix bug 1:00
  -e "Bypass certificate checks"
  -e "Check watch history domain name resolution"
  -e "Disable DRC audio"
  -e "Disable QUIC protocol"
  # ── Descarga externa (YTDLnis) ────────────────────────────────────
  -e "Downloads"
  # ── Eliminar anuncios ─────────────────────────────────────────────
  -e "Hide ads"
  # ── Funciones premium desbloqueadas ──────────────────────────────
  -e "Remove background playback restrictions"
  -e "Enable exclusive audio playback"
  -e "Force original audio"
  -e "Remember repeat state"
  -e "Crossfade"
  # ── Reproductor / UI ──────────────────────────────────────────────
  -e "Theme"
  -e "Navigation bar"
  -e "Miniplayer previous and next buttons"
  -e "Enable forced miniplayer"
  -e "Enable swipe to dismiss miniplayer"
  -e "Change miniplayer color"
  -e "Hide buttons"
  -e "Hide filter bar"
  -e "Change start page"
  -e "Sanitize sharing links"
)

apply_patch "$APKS_DIR/youtube.apk"       "$PATCHED_DIR/youtube-patched.apk"       "YouTube"       "${YT_OPTS[@]}"
apply_patch "$APKS_DIR/youtube-music.apk" "$PATCHED_DIR/youtube-music-patched.apk" "YouTube Music" "${YTM_OPTS[@]}"
# ── Fix: INSTALL_FAILED_DUPLICATE_PERMISSION ─────────────────────────
# El patch "Change package name" renombra el paquete pero deja la
# DECLARACIÓN del permiso C2D_MESSAGE con el prefijo original, lo que
# causa conflicto con la YouTube de sistema en cualquier dispositivo
# (incluso deshabilitada). fix-manifest.py reemplaza el nombre del
# permiso en el manifest binario (safe: misma longitud en UTF-16LE).
step "Fix permiso C2D_MESSAGE (INSTALL_FAILED_DUPLICATE_PERMISSION)"
python3 "$SCRIPT_DIR/fix-manifest.py" "$PATCHED_DIR/youtube-patched.apk"
# GmsCore se copia tal cual al output; es un requisito externo pero se
# redistribuye junto con los otros APKs en el Release.
cp -f "$GMSCORE_APK" "$PATCHED_DIR/gmscore.apk"
ok "GmsCore copiado: $PATCHED_DIR/gmscore.apk"

# ── SmartTube para Android TV ────────────────────────────────────────
# yuliskov/SmartTube es Apache 2.0 — permite redistribución. Lo bajamos
# arm64-v8a (compat con la mayoría de TV Boxes 2020+), lo copiamos al
# directorio de patched/, y sign-apks.sh lo re-firma con nuestro
# keystore para consistencia con los otros 3 APKs.
step "Descargando SmartTube (Android TV) desde yuliskov/SmartTube"
SMARTTUBE_REPO="${SMARTTUBE_REPO:-yuliskov/SmartTube}"
SMARTTUBE_REGEX="${SMARTTUBE_REGEX:-SmartTube_stable_.*_arm64-v8a\\.apk$}"
SMARTTUBE_APK_SRC="$(ensure_tool "smarttube.apk" "$SMARTTUBE_REPO" "$SMARTTUBE_REGEX")"
cp -f "$SMARTTUBE_APK_SRC" "$PATCHED_DIR/smarttube.apk"
ok "SmartTube copiado: $PATCHED_DIR/smarttube.apk"

# ── Verificación defensiva: patches efectivamente aplicados ───────────
# Previene regresión al escenario de "falsa victoria" (run #7): si los
# patches no cargaron por incompat binaria, el package name quedaría
# como el original y el flag -b / exit-0 no alertarían. Chequear el
# rename del GmsCore support patch es la señal más confiable.
step "Verificando que los patches se aplicaron (package name debe cambiar)"
require_cmd aapt2

verify_package() {
  local apk="$1" expected="$2" label="$3"
  local actual
  actual="$(aapt2 dump badging "$apk" 2>/dev/null | awk -F\' '/^package/{print $2; exit}')"
  if [ "$actual" = "$expected" ]; then
    ok "$label: package=$actual ✓ (rename aplicado)"
  else
    die "$label: package esperado='$expected' actual='$actual'. Los patches NO se aplicaron (posible incompat CLI/patches). Revisa el SEVERE del log."
  fi
}

# Package names esperados tras "Change package name" patch de Morphe.
# El único valor posible en el patch es "Default" → Morphe decide el naming.
# Esperado: app.morphe.android.youtube / app.morphe.android.apps.youtube.music
# (patrón consistente con morphe-* de sus forks). Si el primer build da otro
# nombre, aapt2 del log lo confirma — override via env EXPECTED_*_PACKAGE.
EXPECTED_YT_PACKAGE="${EXPECTED_YT_PACKAGE:-app.morphe.android.youtube}"
EXPECTED_YTM_PACKAGE="${EXPECTED_YTM_PACKAGE:-app.morphe.android.apps.youtube.music}"

verify_package "$PATCHED_DIR/youtube-patched.apk"       "$EXPECTED_YT_PACKAGE"  "YouTube"
verify_package "$PATCHED_DIR/youtube-music-patched.apk" "$EXPECTED_YTM_PACKAGE" "YouTube Music"

# ── Meta del patch run ───────────────────────────────────────────────
# Para CLI usamos el tag pineado (no "latest" del repo).
CLI_VER="${CLI_TAG}"
PATCHES_VER="$PATCHES_TAG"
GMS_VER="$GMSCORE_TAG"
SMARTTUBE_VER="$(gh_latest_tag "$SMARTTUBE_REPO")"

cat > "$META_DIR/patch.json" <<EOF
{
  "patched_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "revanced_cli_version": "$CLI_VER",
  "revanced_patches_version": "$PATCHES_VER",
  "gmscore_version": "$GMS_VER",
  "smarttube_version": "$SMARTTUBE_VER",
  "outputs": [
    "youtube-patched.apk",
    "youtube-music-patched.apk",
    "gmscore.apk",
    "smarttube.apk"
  ]
}
EOF

ok "Patch completo. Meta: $META_DIR/patch.json"
