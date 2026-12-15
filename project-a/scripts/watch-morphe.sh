#!/usr/bin/env bash
# watch-morphe.sh — Vigilante de parches de Morphe.
#
# Cada ~10 min (ver .github/workflows/watch-morphe.yml) pregunta: ¿Morphe publicó
# un parche MAS NUEVO que el del ultimo release ytp-a-*? Si si, lanza el build
# (project-a-build.yml) y Obtainium recibe esa dev en minutos, no una vez al dia.
#
# Elige el tag con EXACTAMENTE la misma logica del build (resolve_patches_tag de
# common.sh), asi nunca dispara un build que luego use otro parche.
#
# Protecciones:
#   - no hace nada si ya hay un build en cola o corriendo;
#   - espera a que el release de Morphe tenga archivos y >= WATCH_SETTLE_SECS (5 min):
#     a veces se publica el release y los archivos se suben despues;
#   - si el intento anterior para ese mismo parche fallo, espera WATCH_COOLDOWN_SECS
#     (6 h) antes de reintentar: evita una tormenta de correos de error.
#
# Env: GH_TOKEN, GITHUB_REPOSITORY, MORPHE_CHANNEL (stable|dev),
#      DRY_RUN=1 (solo informa, no lanza el build)
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$here/common.sh"

repo="${GITHUB_REPOSITORY:?falta GITHUB_REPOSITORY}"
patches_repo="${REVANCED_PATCHES_REPO:-MorpheApp/morphe-patches}"
workflow="${WATCH_WORKFLOW:-project-a-build.yml}"
cooldown="${WATCH_COOLDOWN_SECS:-21600}"
settle="${WATCH_SETTLE_SECS:-300}"

# Cada decision queda como anotacion del job (legible por la API) y en el log.
notice() { printf '::notice title=Vigilante Morphe::%s\n' "$*"; info "$*"; }

latest="$(resolve_patches_tag)"

# Parche con el que se construyo el ultimo release ytp-a-* (va en su huella)
body="$(gh api "repos/${repo}/releases?per_page=30" \
        --jq '[.[] | select((.draft | not) and (.tag_name | startswith("ytp-a-")))] | .[0].body // ""')"
built="$(printf '%s\n' "$body" \
         | sed -n 's/.*ytp-fingerprint:[[:space:]]*\([^[:space:]]*\).*/\1/p' | head -n 1 \
         | tr ';' '\n' | sed -n 's/^patches=//p')"

if [ "$latest" = "$built" ]; then
  notice "Al día: el último build ya usa $latest."
  exit 0
fi
notice "Parche nuevo: Morphe publicó $latest y el último build usa ${built:-desconocido}."

# El release de Morphe tiene que estar completo (archivos subidos) y no ser de hace segundos
rel="$(gh api "repos/${patches_repo}/releases/tags/${latest}" \
         --jq '[(.published_at // ""), (.assets | length | tostring)] | join(" ")' 2>/dev/null || true)"
pub="${rel%% *}"; nassets="${rel##* }"
if [ -z "$pub" ]; then
  notice "No pude leer el release $latest de $patches_repo; reintento en la próxima vuelta."
  exit 0
fi
age=$(( $(date +%s) - $(date -d "$pub" +%s) ))
if [ "${nassets:-0}" -eq 0 ] || [ "$age" -lt "$settle" ]; then
  notice "El release $latest es muy reciente (${age}s, ${nassets} archivos): espero a la próxima vuelta."
  exit 0
fi

# Ya hay un build en curso: no se apila otro
busy="$(gh api "repos/${repo}/actions/workflows/${workflow}/runs?per_page=20" \
          --jq '[.workflow_runs[] | select(.status != "completed")] | length')"
if [ "${busy:-0}" -gt 0 ]; then
  notice "Ya hay un build en curso o en cola: no lanzo otro."
  exit 0
fi

# Intento reciente para ESTE parche (el titulo del run lleva [<tag>])
recent="$(TAG="$latest" COOLDOWN="$cooldown" gh api "repos/${repo}/actions/workflows/${workflow}/runs?per_page=30" \
            --jq '[.workflow_runs[]
                   | select(.display_title | contains("[" + env.TAG + "]"))
                   | select((now - (.created_at | fromdateiso8601)) < (env.COOLDOWN | tonumber))] | length')"
if [ "${recent:-0}" -gt 0 ]; then
  notice "Ya se intentó construir $latest hace menos de $((cooldown / 3600)) h y no quedó publicado: espero."
  exit 0
fi

if [ "${DRY_RUN:-}" = "1" ]; then
  notice "(solo revisar) lanzaría el build para $latest."
  exit 0
fi
notice "Lanzando el build para $latest."
gh workflow run "$workflow" -R "$repo" -f patches_tag="$latest"
