#!/usr/bin/env bash
# Runs scripts/release.sh against a throwaway service checkout with a fake
# `docker` (TKT-139): first release by digest, a failing release that rolls
# itself back, the next release, and rollback forth and back. The real thing
# only runs on the VPS, so this is what catches a broken state machine before.
# Usage: tests/release-test.sh (needs only bash and git).
# The checks are strings eval'd by check(), so they stay single-quoted
# (SC2016), and rc is read inside them (SC2034).
# shellcheck disable=SC2016,SC2034
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELEASE="$ROOT/scripts/release.sh"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT

# Fake docker: the "running" image of the one service lives in $dir/running;
# an image whose digest starts with b's fails its health check.
mkdir "$dir/bin"
cat >"$dir/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker $*" >>"$FAKE/docker.log"
case "$1 $2" in
  "compose -f") shift 3 ;;
esac
case "$1" in
  ps) [ -s "$FAKE/running" ] && echo cid ;;
  up) echo "${TEST_IMAGE:?}" >"$FAKE/running" ;;
  run) echo "migrate with $TEST_IMAGE" >>"$FAKE/migrations" ;;
  exec) ! grep -q '@sha256:b' "$FAKE/running" ;;
  inspect) cat "$FAKE/running" ;;
  image) [ "$2" != inspect ] || grep -qxF "$3" "$FAKE/pulled" ;;
  pull) echo "$3" >>"$FAKE/pulled" ;;
  tag | login | logout) ;;
  *) echo "fake docker: unexpected $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$dir/bin/docker"
export PATH="$dir/bin:$PATH" FAKE="$dir" PUBLIC_URL=http://unused MCP_URL=http://unused
export SMOKE_ATTEMPTS=2 SMOKE_INTERVAL=0
touch "$dir/pulled" "$dir/migrations" "$dir/docker.log"

git_() { git -c user.name=t -c user.email=t@t "$@"; }
git_ init -q --bare "$dir/origin.git"
git_ clone -q "$dir/origin.git" "$dir/src" 2>/dev/null
cd "$dir/src"
printf '.env\n.release/\n' >.gitignore
cat >release.conf <<'EOF'
COMPOSE=(docker compose -f docker-compose.yml)
IMAGE_VAR=TEST_IMAGE
SERVICE=svc
MIGRATE=(npx prisma migrate deploy)
SMOKE_EXEC=("svc wget -qO/dev/null http://localhost:3000/health")
SMOKE_HTTP=()
EOF
# v1.0.0 is the last on-host build: it has no release.conf yet.
mv release.conf ../release.conf
for v in v1.0.0 v1.1.0 v1.2.0; do
  echo "$v" >version
  if [ "$v" != v1.0.0 ] && [ -f ../release.conf ]; then mv ../release.conf .; fi
  git_ add -A && git_ commit -qm "$v" && git_ tag "$v"
done
git_ push -q origin HEAD --tags
git_ clone -q "$dir/origin.git" "$dir/svc" 2>/dev/null
cd "$dir/svc"
git checkout -q refs/tags/v1.0.0
printf 'SECRET=keep\nTEST_IMAGE=stale\n' >.env
chmod 600 .env
echo "local/svc:latest" >"$dir/running"
echo "local/svc:latest" >>"$dir/pulled"

A="ghcr.io/o/svc@sha256:$(printf 'a%.0s' {1..64})"
B="ghcr.io/o/svc@sha256:$(printf 'b%.0s' {1..64})"
C="ghcr.io/o/svc@sha256:$(printf 'c%.0s' {1..64})"

fails=0
check() {
  if eval "$2"; then echo "ok - $1"; else echo "not ok - $1"; fails=$((fails + 1)); fi
}
release() { "$RELEASE" "$@" >"$dir/out" 2>&1; }
state() { cat ".release/$1" 2>/dev/null; }

release deploy v1.1.0 "$A" && rc=0 || rc=$?
check "first release by digest passes" '[ $rc -eq 0 ]'
check "  runs the new image after migrating with it" \
  '[ "$(cat "$dir/running")" = "$A" ] && grep -qxF "migrate with $A" "$dir/migrations"'
check "  records it as current and the on-host build as previous" \
  '[ "$(state current)" = "v1.1.0 $A" ] && [ "$(state previous)" = "v1.0.0 local/svc:latest" ]'
check "  pins the image in .env, keeps the rest and the mode" \
  'grep -qx "TEST_IMAGE=$A" .env && grep -qx SECRET=keep .env && [ "$(grep -c ^TEST_IMAGE= .env)" -eq 1 ] && [ "$(stat -c %a .env)" = 600 ]'
check "  checks out the tag" '[ "$(cat version)" = v1.1.0 ]'

release deploy v1.2.0 "$B" && rc=0 || rc=$?
check "a release whose smoke test fails exits non-zero" '[ $rc -ne 0 ] && grep -q "rolled back to v1.1.0" "$dir/out"'
check "  runs the previous image and checkout again" \
  '[ "$(cat "$dir/running")" = "$A" ] && [ "$(cat version)" = v1.1.0 ]'
check "  leaves the recorded state and .env alone" \
  '[ "$(state current)" = "v1.1.0 $A" ] && [ "$(state previous)" = "v1.0.0 local/svc:latest" ] && grep -qx "TEST_IMAGE=$A" .env'

release deploy v1.2.0 "$C" && rc=0 || rc=$?
check "the next release passes" '[ $rc -eq 0 ] && [ "$(cat "$dir/running")" = "$C" ]'
check "  shifts current to previous" '[ "$(state current)" = "v1.2.0 $C" ] && [ "$(state previous)" = "v1.1.0 $A" ]'
check "  removes the on-host build that dropped out" 'grep -q "docker image rm local/svc:latest" "$dir/docker.log"'

release rollback && rc=0 || rc=$?
check "rollback returns to the previous release" \
  '[ $rc -eq 0 ] && [ "$(cat "$dir/running")" = "$A" ] && [ "$(cat version)" = v1.1.0 ] && grep -qx "TEST_IMAGE=$A" .env'
check "  without migrating or pulling" \
  '[ "$(grep -c . "$dir/migrations")" -eq 3 ] && ! grep -q "docker pull" <(grep -A99 "rolling back to v1.1.0" "$dir/out")'
check "  and swaps current and previous" '[ "$(state current)" = "v1.1.0 $A" ] && [ "$(state previous)" = "v1.2.0 $C" ]'

release rollback && rc=0 || rc=$?
check "a second rollback goes forward again" \
  '[ $rc -eq 0 ] && [ "$(cat "$dir/running")" = "$C" ] && [ "$(state current)" = "v1.2.0 $C" ] && [ "$(state previous)" = "v1.1.0 $A" ]'

release deploy v1.2 "$C" && rc=0 || rc=$?
check "a tag that isn't vX.Y.Z is refused" '[ $rc -ne 0 ] && [ "$(cat "$dir/running")" = "$C" ]'
release deploy v1.2.0 "ghcr.io/o/svc:latest" && rc=0 || rc=$?
check "an image without a digest is refused" '[ $rc -ne 0 ]'

# The way back to the last on-host build, whose checkout has no release.conf.
rm -rf .release
sed -i '/^TEST_IMAGE=/d' .env
git checkout -q refs/tags/v1.0.0
echo "local/svc:latest" >"$dir/running"
release deploy v1.2.0 "$B" && rc=0 || rc=$?
check "a failing first release rolls back to the on-host build" \
  '[ $rc -ne 0 ] && [ "$(cat "$dir/running")" = local/svc:latest ] && [ "$(cat version)" = v1.0.0 ] && grep -q "rolled back to v1.0.0" "$dir/out"'
release deploy v1.1.0 "$A" && release rollback && rc=0 || rc=$?
check "a rollback returns to the on-host build" \
  '[ $rc -eq 0 ] && [ "$(cat "$dir/running")" = local/svc:latest ] && [ "$(cat version)" = v1.0.0 ] && grep -qx TEST_IMAGE=local/svc:latest .env'
release rollback && rc=0 || rc=$?
check "  and a second rollback goes forward from it again" \
  '[ $rc -eq 0 ] && [ "$(cat "$dir/running")" = "$A" ] && [ "$(cat version)" = v1.1.0 ]'

if [ "$fails" -gt 0 ]; then
  echo "--- last output"
  cat "$dir/out"
  exit 1
fi
