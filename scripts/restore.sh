#!/usr/bin/env bash
# nexus-infra/scripts/restore.sh
# Restores a backup.sh snapshot into the running stack (`make restore`; TKT-140).
#
#   restore.sh [--snapshot <id>|latest] [--env-dir <dir>] --yes
#
# Without --yes it only shows the snapshot and what would be replaced.
# With it, in this order:
#   1. the snapshot is restored into a scratch volume (nothing live is touched yet)
#   2. every running container that reads or writes the restored data is stopped:
#      everything except mysql, rabbitmq and the stateless edge (KEEP below)
#   3. the minio, ntfy, Grafana and nexus-user avatar volumes are replaced by the
#      snapshot's copies
#   4. every non-system MySQL schema is dropped (a dump never drops a schema, so a
#      table created after the snapshot would survive and its migration couldn't
#      run again), then the dump is imported; root keeps *this* stack's password
#      (the dump carries the old one), then `make mysql-grants` gives every service
#      user its password from this stack's .env again
#   5. the RabbitMQ definitions are imported, then `make rabbitmq-users` (passwords
#      from this .env again)
#   6. the stopped containers are started again, Keycloak, MinIO, ntfy and Grafana
#      first, then the apps one at a time, each once it is healthy (all at once
#      is the restart storm that got MySQL OOM-killed on the VPS, 2026-10-18)
#   7. the snapshot's .env files are written to --env-dir (default
#      ~/nexus-restore-env-<timestamp>, mode 700), never over the live ones:
#      on a new VPS copy them into place before starting the services
# The scratch volume is removed at the end.
#
# Deleted users come back with a restore: a user who deleted their account
# after the snapshot is in the restored data again (see the runbook; TKT-167).
# A snapshot older than the deployed images: redeploy the current tags afterwards,
# so their migrations run again on the restored schema (expand-only, TKT-139).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=backup-lib.sh
source "$SCRIPT_DIR/backup-lib.sh"

log() { echo "[restore] $*"; }
die() { echo "[restore] ERROR: $*" >&2; exit 1; }

RESTORE_VOLUME=nexus-restore
# Containers that keep running: the two being restored into, and the edge that
# holds no restored data.
FIRST=" keycloak minio ntfy grafana "
KEEP=" mysql rabbitmq traefik redis loki alloy docker-api-proxy oauth2-proxy oauth2-proxy-bearer tailscale "

snapshot=latest
env_dir="$HOME/nexus-restore-env-$(date +%Y%m%d_%H%M%S)"
yes=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --snapshot) snapshot=${2:?--snapshot needs an id}; shift 2 ;;
    --env-dir) env_dir=${2:?--env-dir needs a directory}; shift 2 ;;
    --yes) yes=1; shift ;;
    *) die "usage: restore.sh [--snapshot <id>|latest] [--env-dir <dir>] --yes" ;;
  esac
done
[[ "$snapshot" =~ ^(latest|[0-9a-f]{8,64})$ ]] || die "not a snapshot id: $snapshot"
# Absolute, or docker would take it for a named volume instead of a bind mount.
env_dir=$(realpath -m "$env_dir")

load_backup_config
[[ -n "$MYSQL_ROOT_PASSWORD" ]] || die "MYSQL_ROOT_PASSWORD is not set (environment or $INFRA_DIR/.env)"
require_restic_password

restic_run -- snapshots --host "$BACKUP_HOST" --tag nexus "$snapshot"

stop=()
while read -r name; do
  [[ "$KEEP" == *" $name "* ]] || stop+=("$name")
done < <(docker ps --format '{{.Names}}')

if [ -z "$yes" ]; then
  log "dry run: this would replace the MySQL data, the RabbitMQ definitions and the minio,"
  log "ntfy and Grafana volumes with snapshot '$snapshot', stopping and restarting:"
  log "  ${stop[*]:-(nothing running)}"
  log "and write the snapshot's .env files to $env_dir. Run again with --yes."
  exit 0
fi

# Resolve the volumes while their containers still exist.
minio_volume=$(volume_of minio /data)
ntfy_volume=$(volume_of ntfy /var/cache/ntfy)
grafana_volume=$(volume_of grafana /var/lib/grafana)
avatars_volume=$(avatar_volume)

docker volume rm -f "$RESTORE_VOLUME" >/dev/null
docker volume create "$RESTORE_VOLUME" >/dev/null
trap 'docker volume rm -f "$RESTORE_VOLUME" >/dev/null 2>&1 || true' EXIT
log "restoring snapshot $snapshot into the scratch volume"
restic_run -v "$RESTORE_VOLUME:/restore" -- \
  restore "$snapshot" --host "$BACKUP_HOST" --tag nexus --target /restore
in_restore() { docker run --rm -i -v "$RESTORE_VOLUME:/r:ro" "$BUSYBOX" "$@"; }
for path in mysql/nexus.sql.gz rabbitmq/definitions.json.gz minio avatars state/ntfy state/grafana env; do
  in_restore test -e "/r/backup/$path" || die "the snapshot has no /backup/$path"
done

if [ "${#stop[@]}" -gt 0 ]; then
  log "stopping: ${stop[*]}"
  docker stop "${stop[@]}" >/dev/null
fi
# From here on a failure leaves the stack stopped; say so, and how to go on.
trap 'docker volume rm -f "$RESTORE_VOLUME" >/dev/null 2>&1 || true
      echo "[restore] FAILED; stopped containers were not restarted: ${stop[*]:-}" >&2' EXIT

for pair in "$minio_volume:minio" "$avatars_volume:avatars" "$ntfy_volume:state/ntfy" "$grafana_volume:state/grafana"; do
  volume=${pair%%:*}
  path=${pair#*:}
  log "replacing volume $volume"
  docker run --rm -v "$volume:/dst" -v "$RESTORE_VOLUME:/r:ro" "$BUSYBOX" \
    sh -c "find /dst -mindepth 1 -delete && cp -a /r/backup/$path/. /dst/"
done

mysql_root() { docker exec -i -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql mysql -u root "$@"; }
schemas=$(mysql_root -N -e "SELECT schema_name FROM information_schema.schemata
  WHERE schema_name NOT IN ('mysql', 'sys', 'information_schema', 'performance_schema')" </dev/null)
for schema in $schemas; do
  log "dropping schema $schema"
  mysql_root -e "DROP DATABASE \`$schema\`" </dev/null
done
log "importing the MySQL dump"
in_restore cat /r/backup/mysql/nexus.sql.gz | gunzip | mysql_root
# The dump replaced the grant tables, but MySQL still runs on the ones in memory
# until FLUSH PRIVILEGES, so this stack's root password still works here: set it
# on the restored root accounts before reloading them.
pw=${MYSQL_ROOT_PASSWORD//\\/\\\\}
pw=${pw//\'/\'\'}
mysql_root <<SQL
ALTER USER IF EXISTS 'root'@'localhost' IDENTIFIED BY '$pw';
ALTER USER IF EXISTS 'root'@'%' IDENTIFIED BY '$pw';
FLUSH PRIVILEGES;
SQL
make -C "$INFRA_DIR" --no-print-directory mysql-grants

log "importing the RabbitMQ definitions"
in_restore cat /r/backup/rabbitmq/definitions.json.gz | gunzip |
  docker exec -i rabbitmq sh -c 'cat > /tmp/definitions.json && rabbitmqctl -q import_definitions /tmp/definitions.json; rc=$?; rm -f /tmp/definitions.json; exit $rc'
make -C "$INFRA_DIR" --no-print-directory rabbitmq-users

# Healthy, or running if it has no health check; gives up after 2 minutes.
wait_ready() {
  local state
  for _ in $(seq 1 "${RESTORE_WAIT_TRIES:-60}"); do
    state=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$1")
    case "$state" in healthy | running) return 0 ;; esac
    sleep 2
  done
  log "WARN: $1 is not healthy after 2 minutes ($state); going on"
}
ordered=()
for name in "${stop[@]}"; do [[ "$FIRST" != *" $name "* ]] || ordered+=("$name"); done
for name in "${stop[@]}"; do [[ "$FIRST" == *" $name "* ]] || ordered+=("$name"); done
for name in "${ordered[@]}"; do
  log "starting $name"
  docker start "$name" >/dev/null
  wait_ready "$name"
done
trap 'docker volume rm -f "$RESTORE_VOLUME" >/dev/null 2>&1 || true' EXIT

(umask 077 && mkdir -p "$env_dir")
docker run --rm -v "$RESTORE_VOLUME:/r:ro" -v "$env_dir:/out" "$BUSYBOX" \
  sh -c "cp /r/backup/env/*.env /out/ && chown -R $(id -u):$(id -g) /out && chmod 600 /out/*.env"
log "the snapshot's .env files are in $env_dir (not applied)"
log "restore complete; check every /api/<svc>/health"
