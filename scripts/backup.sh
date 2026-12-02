#!/usr/bin/env bash
# nexus-infra/scripts/backup.sh
# Nightly backup of all platform data into an encrypted restic repository
# (`make backup`; TKT-140). RPO 24 h: run nightly, and by hand before risky work.
#
# What goes in one snapshot (paths inside the snapshot):
#   /backup/mysql/nexus.sql.gz          mysqldump --all-databases (every service and Keycloak)
#   /backup/rabbitmq/definitions.json.gz  topology, users (password hashes), permissions
#   /backup/minio                       the minio-data volume (all uploaded files), without
#                                       MinIO's own scratch space .minio.sys/tmp
#   /backup/avatars                     nexus-user's avatar-storage volume
#   /backup/state/ntfy, …/grafana       their volumes, copied while the container is paused
#                                       for a moment (SQLite files, so the copy is consistent)
#   /backup/env/<repo>.env              every checkout's .env next to nexus-infra (secrets)
# Not backed up: Loki logs (30-day retention), Redis sessions (users sign in again),
# Tailscale state (a new VPS signs in again) and Traefik's acme.json (re-issued).
#
# The stores are read one after another, so a snapshot isn't one point in time:
# the dump is taken seconds to minutes before MinIO is read, and a file uploaded
# or deleted in between is an orphan object or a missing file after a restore.
#
# The dump and the definitions are also kept as plain files in BACKUP_DIR for
# RETAIN_DAYS, as before: the quick way back after a bad migration.
#
# Crontab as the deploy user (the repo path is wherever nexus-infra lives):
#   0 3 * * * $HOME/nexus/nexus-infra/scripts/backup.sh >> $HOME/nexus-backups/backup.log 2>&1
#
# Configuration, from the environment or else from this repo's .env (only these keys
# are read, never the whole file):
#   MYSQL_ROOT_PASSWORD
#   BACKUP_RESTIC_PASSWORD_FILE  restic password, outside every repo, mode 600
#                                (default ~/.config/nexus-backup/restic-password); keep a copy offline
#   BACKUP_RESTIC_REPOSITORY     an absolute path (default $BACKUP_DIR/restic) or any restic
#                                repository URL for an off-site target (sftp:…, s3:…, rest:…)
#   BACKUP_RESTIC_ENV_FILE       optional env file for the repository (e.g. AWS_ACCESS_KEY_ID)
#   BACKUP_SSH_DIR               optional directory with the key and known_hosts for sftp:
#   BACKUP_APPS_DIR              where the repo checkouts live (default: this repo's parent)
#
# Any failure exits 1, so cron logs it; a failed or cut-off dump is never kept,
# and the ntfy and Grafana containers are always unpaused again. A second run
# while one is going (cron and `make backup`) stops at once: they would share
# the staging volume. restic's exit 3 (some file vanished while it was read; the
# snapshot is still written) is a warning, not a failure.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=backup-lib.sh
source "$SCRIPT_DIR/backup-lib.sh"

BACKUP_DIR="${BACKUP_DIR:-$HOME/nexus-backups}"
RETAIN_DAYS="${RETAIN_DAYS:-7}"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
BACKUP_FILE="$BACKUP_DIR/nexus_$TIMESTAMP.sql.gz"
RABBITMQ_FILE="$BACKUP_DIR/rabbitmq_defs_$TIMESTAMP.json.gz"

load_backup_config
[[ -n "$MYSQL_ROOT_PASSWORD" ]] || die "MYSQL_ROOT_PASSWORD is not set (environment or $INFRA_DIR/.env)"
require_restic_password

# Dumps hold every user's data and the password hashes: owner-only.
umask 077
mkdir -p "$BACKUP_DIR"
exec 9>"$BACKUP_DIR/.backup.lock"
flock -n 9 || die "another backup is running (lock $BACKUP_DIR/.backup.lock)"

log "Starting backup → $BACKUP_FILE"

# Written under a temporary name and renamed once complete, so a cut-off dump
# never looks like a backup (and never pushes a good one out of retention).
tmp="$BACKUP_FILE.partial"
trap 'rm -f "$tmp"' EXIT
# MYSQL_PWD instead of -p: the password stays off the process list.
if ! docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql mysqldump -u root \
  --single-transaction --routines --events --all-databases | gzip >"$tmp"; then
  die "mysqldump failed; no backup written"
fi
if ! gunzip -c "$tmp" | tail -n 1 | grep -q '^-- Dump completed'; then
  die "the dump is incomplete (no 'Dump completed' trailer); no backup written"
fi
mv "$tmp" "$BACKUP_FILE"
trap - EXIT
log "MySQL dump complete: $(du -sh "$BACKUP_FILE" | cut -f1)"

# RabbitMQ definitions: topology plus users (password hashes) and permissions.
# Queue contents are transient and deliberately not backed up.
if ! docker exec rabbitmq rabbitmqctl -q export_definitions - | gzip >"$RABBITMQ_FILE"; then
  rm -f "$RABBITMQ_FILE"
  die "RabbitMQ definitions export failed"
fi
log "RabbitMQ definitions: $RABBITMQ_FILE"

# ntfy and Grafana keep SQLite databases: copy their volumes into the staging
# volume while the two containers are paused (a second or two), so the snapshot
# never holds a half-written database. MinIO is backed up live: objects are
# written to a temporary name and renamed, so a file is either whole or absent.
ntfy_volume=$(volume_of ntfy /var/cache/ntfy)
grafana_volume=$(volume_of grafana /var/lib/grafana)
minio_volume=$(volume_of minio /data)
avatars_volume=$(avatar_volume)
docker volume create "$STAGE_VOLUME" >/dev/null
paused=()
unpause() { [ "${#paused[@]}" -eq 0 ] || docker unpause "${paused[@]}" >/dev/null || true; }
trap unpause EXIT
for c in ntfy grafana; do
  if [ "$(docker inspect -f '{{.State.Running}}' "$c")" = true ]; then
    docker pause "$c" >/dev/null
    paused+=("$c")
  fi
done
docker run --rm \
  -v "$ntfy_volume:/src/ntfy:ro" -v "$grafana_volume:/src/grafana:ro" -v "$STAGE_VOLUME:/stage" \
  "$BUSYBOX" sh -c 'rm -rf /stage/ntfy /stage/grafana && cp -a /src/ntfy /stage/ntfy && cp -a /src/grafana /stage/grafana'
unpause
paused=()
trap - EXIT

# Every checkout's .env, read-only, under the repo's name.
env_mounts=()
for env in "$APPS_DIR"/*/.env; do
  [ -f "$env" ] || continue
  repo=$(basename "$(dirname "$env")")
  env_mounts+=(-v "$env:/backup/env/$repo.env:ro")
done
[ "${#env_mounts[@]}" -gt 0 ] || die "no .env files found under $APPS_DIR"

log "restic backup → $(repository_label)"
rc=0
restic_run \
  -v "$BACKUP_FILE:/backup/mysql/nexus.sql.gz:ro" \
  -v "$RABBITMQ_FILE:/backup/rabbitmq/definitions.json.gz:ro" \
  -v "$minio_volume:/backup/minio:ro" \
  -v "$avatars_volume:/backup/avatars:ro" \
  -v "$STAGE_VOLUME:/backup/state:ro" \
  "${env_mounts[@]}" \
  -- backup --host "$BACKUP_HOST" --tag nexus --exclude /backup/minio/.minio.sys/tmp /backup || rc=$?
case "$rc" in
  0) ;;
  3) log "WARN: restic could not read some files (they changed or vanished while it read them); the snapshot was written" ;;
  *) die "restic backup failed (exit $rc)" ;;
esac
# The staged copy has done its job; don't keep a second copy of it lying around.
docker run --rm -v "$STAGE_VOLUME:/stage" "$BUSYBOX" sh -c 'rm -rf /stage/ntfy /stage/grafana'
log "restic: forgetting old snapshots (7 daily, 4 weekly, 6 monthly)"
restic_run -- forget --host "$BACKUP_HOST" --tag nexus \
  --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune
if [ "$(date +%u)" = 7 ] || [ -n "${BACKUP_CHECK:-}" ]; then
  log "restic check (5 % of the data)"
  restic_run -- check --read-data-subset=5%
fi

# Remove the plain dumps older than RETAIN_DAYS (only after a good backup, see above)
find "$BACKUP_DIR" -maxdepth 1 -name "nexus_*.sql.gz" -mtime +"$RETAIN_DAYS" -delete
find "$BACKUP_DIR" -maxdepth 1 -name "rabbitmq_defs_*.json.gz" -mtime +"$RETAIN_DAYS" -delete
log "Backup complete"
