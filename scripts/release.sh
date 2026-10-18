#!/usr/bin/env bash
# Releases a service by image digest on the VPS, and rolls it back (TKT-139).
#
#   release.sh deploy <tag> <image@sha256:…>   check out the tag, pull, migrate, swap, smoke test
#   release.sh rollback                        back to the previous release (again = forward)
#
# Runs in the service's checkout (e.g. ~/nexus/nexus-todos), called by the
# deploy and rollback jobs of nexus-packages, or by hand over SSH. Nothing is
# built here: the image comes from CI (nexus-packages image.yml).
#
# The service describes itself in `release.conf` at its repo root, sourced after
# the checkout:
#   COMPOSE=(docker compose -f docker-compose.yml)   # how to call compose
#   IMAGE_VAR=TODOS_IMAGE                            # compose variable holding the image
#   SERVICE=nexus-todos                              # service the migration runs in
#   MIGRATE=(npx prisma migrate deploy)              # one-off before the swap; () = none
#   SMOKE_EXEC=("nexus-todos wget -qO/dev/null http://localhost:3000/health")
#   SMOKE_HTTP=("200 /api/todos/health" "401 /api/todos/todos")
# A SMOKE_EXEC entry is `<compose service> <command…>`, run inside it. A
# SMOKE_HTTP entry is `<status> <path or URL>`; a path is relative to
# $PUBLIC_URL, and $MCP_URL is set too, both from nexus-infra's .env.
#
# Migrations are expand-only (Engineering Guidelines): the previous image keeps
# working on the migrated schema, so a rollback swaps the image and the checkout
# back and never touches the database.
#
# State, in the service directory:
#   .release/current, .release/previous   `<tag> <image>` of the running and the one before
#   .env                                  `<IMAGE_VAR>=<image>`, so a plain `docker compose up -d`
#                                         by hand starts the released image, never a build
# The first release by digest has no .release yet: it records the image the
# running container was started from (the last on-host build) as previous.
#
# A failed smoke test after `deploy` rolls back to the previous release at once
# and exits non-zero; the failed release is not recorded.
set -euo pipefail

INFRA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE=.release
SMOKE_ATTEMPTS=${SMOKE_ATTEMPTS:-12}
SMOKE_INTERVAL=${SMOKE_INTERVAL:-5}

log() { echo "[release] $*"; }
die() { echo "[release] $*" >&2; exit 1; }

# One value from nexus-infra's .env, read as text (never sourced).
infra_env() {
  local file="$INFRA_DIR/.env"
  [ -f "$file" ] || return 0
  sed -n "s/^$1=//p" "$file" | tail -n1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}

domain=$(infra_env NEXUS_DOMAIN)
mcp_domain=$(infra_env NEXUS_MCP_DOMAIN)
PUBLIC_URL=${PUBLIC_URL:-https://${domain:-localhost}}
MCP_URL=${MCP_URL:-https://${mcp_domain:-mcp.${domain:-localhost}}}
export PUBLIC_URL MCP_URL

load_config() {
  [ -f release.conf ] || die "no release.conf in $(pwd)"
  COMPOSE=() IMAGE_VAR="" SERVICE="" MIGRATE=() SMOKE_EXEC=() SMOKE_HTTP=()
  # shellcheck source=/dev/null
  source ./release.conf
  [ "${#COMPOSE[@]}" -gt 0 ] && [ -n "$IMAGE_VAR" ] && [ -n "$SERVICE" ] \
    || die "release.conf must set COMPOSE, IMAGE_VAR and SERVICE"
}

# After checking out an older release: its own release.conf, or, for the last
# on-host build that has none, the one already loaded.
reload_config() {
  if [ -f release.conf ]; then load_config; fi
}

checkout() {
  git checkout -q "$( [[ "$1" =~ ^v ]] && echo "refs/tags/$1" || echo "$1")"
}

current_ref() { git describe --tags --exact-match HEAD 2>/dev/null || git rev-parse HEAD; }

# The image the service's running container was started from, if there is one.
running_image() {
  local id
  id=$("${COMPOSE[@]}" ps -q "$SERVICE" 2>/dev/null | head -n1)
  [ -n "$id" ] && docker inspect --format '{{.Config.Image}}' "$id"
}

# Pulls a digest unless it's here, and tags it `<repo>:<tag>` so `docker image
# prune` never sees it as dangling (images pulled only by digest have no tag).
fetch_image() {
  local tag=$1 image=$2
  docker image inspect "$image" >/dev/null 2>&1 || docker pull -q "$image" >/dev/null
  if [[ "$image" == *@sha256:* ]]; then
    docker tag "$image" "${image%@*}:$tag"
  fi
}

remove_image() {
  local tag=$1 image=$2
  [[ "$image" == *@sha256:* ]] && docker image rm "${image%@*}:$tag" >/dev/null 2>&1 || true
  docker image rm "$image" >/dev/null 2>&1 || true
}

start() {
  local image=$1
  export "$IMAGE_VAR=$image"
  "${COMPOSE[@]}" up -d --no-build </dev/null
}

smoke_once() {
  local entry svc cmd status target url code
  for entry in "${SMOKE_EXEC[@]}"; do
    read -r svc cmd <<<"$entry"
    # shellcheck disable=SC2086 # cmd is split into words on purpose
    if ! "${COMPOSE[@]}" exec -T "$svc" $cmd </dev/null >/dev/null 2>&1; then
      echo "  $svc: '$cmd' failed"
      return 1
    fi
  done
  for entry in "${SMOKE_HTTP[@]}"; do
    read -r status target <<<"$entry"
    case "$target" in
      http://* | https://*) url=$target ;;
      *) url=$PUBLIC_URL$target ;;
    esac
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url" || true)
    if [ "$code" != "$status" ]; then
      echo "  $url: $code, expected $status"
      return 1
    fi
  done
}

smoke() {
  local i out
  for i in $(seq 1 "$SMOKE_ATTEMPTS"); do
    if out=$(smoke_once); then
      log "smoke test passed (attempt $i)"
      return 0
    fi
    log "smoke test attempt $i/$SMOKE_ATTEMPTS:"
    echo "$out"
    [ "$i" -lt "$SMOKE_ATTEMPTS" ] && sleep "$SMOKE_INTERVAL"
  done
  return 1
}

# Pins IMAGE_VAR in .env, changing only that line and keeping the file's mode.
pin_image() {
  local image=$1 tmp
  [ -f .env ] || die "no .env in $(pwd)"
  tmp=$(mktemp .env.release.XXXXXX)
  cp -p .env "$tmp"
  { grep -v "^$IMAGE_VAR=" .env || true; echo "$IMAGE_VAR=$image"; } >"$tmp"
  mv "$tmp" .env
}

# Records <tag> <image> as current, the old current as previous, and removes
# the image that drops out (the one before the previous).
record() {
  local tag=$1 image=$2 old_tag old_image dropped_tag dropped_image shifted=""
  mkdir -p "$STATE"
  if [ -f "$STATE/previous" ]; then
    read -r dropped_tag dropped_image <"$STATE/previous"
  fi
  if [ -f "$STATE/current" ]; then
    read -r old_tag old_image <"$STATE/current"
    # Re-recording the current release (a re-run) leaves previous, and its image, alone.
    if [ "$old_image" != "$image" ]; then
      echo "$old_tag $old_image" >"$STATE/previous"
      shifted=1
    fi
  fi
  echo "$tag $image" >"$STATE/current"
  pin_image "$image"
  if [ -n "$shifted" ] && [ -n "${dropped_image:-}" ] && [ "$dropped_image" != "$image" ] \
    && [ "$dropped_image" != "${old_image:-}" ]; then
    remove_image "$dropped_tag" "$dropped_image"
  fi
  docker image prune -f >/dev/null
}

deploy() {
  local tag=$1 image=$2 prev_tag prev_image
  [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "not a release tag: $tag"
  [[ "$image" =~ ^[a-z0-9./_-]+@sha256:[0-9a-f]{64}$ ]] || die "not an image digest: $image"
  [ -f .env ] || die "no .env in $(pwd)"

  local first=""
  if [ -f "$STATE/current" ]; then
    read -r prev_tag prev_image <"$STATE/current"
  else
    first=1
    prev_tag=$(current_ref)
  fi

  git fetch -q --tags origin
  git checkout -q "refs/tags/$tag"
  load_config
  if [ -n "$first" ]; then
    # First release by digest: the running container's image is the way back.
    # Read with the new release.conf, as the old checkout has none.
    prev_image=$(running_image || true)
    if [ -n "$prev_image" ]; then
      mkdir -p "$STATE"
      echo "$prev_tag $prev_image" >"$STATE/current"
      log "recorded the running release as previous: $prev_tag $prev_image"
    fi
  fi
  log "$tag: $image"
  fetch_image "$tag" "$image"
  export "$IMAGE_VAR=$image"
  if [ "${#MIGRATE[@]}" -gt 0 ]; then
    log "migrating"
    "${COMPOSE[@]}" run --rm --no-deps "$SERVICE" "${MIGRATE[@]}" </dev/null
  fi
  if start "$image" && smoke; then
    record "$tag" "$image"
    log "$tag released"
    return 0
  fi

  if [ -z "${prev_image:-}" ]; then
    die "release FAILED and there is no previous release to roll back to"
  fi
  log "release FAILED, rolling back to $prev_tag"
  checkout "$prev_tag"
  reload_config
  fetch_image "$prev_tag" "$prev_image"
  start "$prev_image"
  if smoke; then
    log "rolled back to $prev_tag"
  else
    log "rolled back to $prev_tag, but its smoke test fails too"
  fi
  remove_image "$tag" "$image"
  exit 1
}

rollback() {
  local tag image
  [ -f "$STATE/previous" ] || die "no previous release recorded in $(pwd)/$STATE"
  read -r tag image <"$STATE/previous"
  log "rolling back to $tag: $image"
  # Either checkout may be the last on-host build without a release.conf.
  reload_config
  git fetch -q --tags origin || log "git fetch failed, using the local checkout"
  checkout "$tag"
  reload_config
  [ -n "${IMAGE_VAR:-}" ] || die "no release.conf in this or the previous release"
  fetch_image "$tag" "$image"
  start "$image"
  smoke || die "rolled back to $tag, but the smoke test FAILED"
  record "$tag" "$image"
  log "rolled back to $tag"
}

case "${1:-}" in
  deploy)
    [ "$#" -eq 3 ] || die "usage: release.sh deploy <tag> <image@sha256:…>"
    deploy "$2" "$3"
    ;;
  rollback)
    [ "$#" -eq 1 ] || die "usage: release.sh rollback"
    rollback
    ;;
  *) die "usage: release.sh deploy <tag> <image@sha256:…> | rollback" ;;
esac
