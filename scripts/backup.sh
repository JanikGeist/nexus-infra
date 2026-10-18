#!/usr/bin/env bash
# nexus-infra/scripts/backup.sh
# Daily MySQL + RabbitMQ definitions backup with 7-day retention (`make backup`).
#
# Backups go to BACKUP_DIR, by default ~/nexus-backups of the user running it:
# writable without root and outside every git checkout. The old default
# /opt/nexus/backups needed root, so the script stopped before the dump.
#
# Crontab as the deploy user (the repo path is wherever nexus-infra lives):
#   0 3 * * * $HOME/nexus/nexus-infra/scripts/backup.sh >> $HOME/nexus-backups/backup.log 2>&1
#
# MYSQL_ROOT_PASSWORD comes from the environment, or else from this repo's
# .env. Only that key is read: sourcing the whole file breaks on values the
# shell would expand.
#
# A dump only counts once mysqldump finished and wrote its trailer; a failed
# or cut-off one is deleted and the script exits 1, so cron logs the failure
# and old backups are kept.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(dirname "$SCRIPT_DIR")"
BACKUP_DIR="${BACKUP_DIR:-$HOME/nexus-backups}"
RETAIN_DAYS="${RETAIN_DAYS:-7}"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
BACKUP_FILE="$BACKUP_DIR/nexus_$TIMESTAMP.sql.gz"

if [[ -z "${MYSQL_ROOT_PASSWORD:-}" && -f "$INFRA_DIR/.env" ]]; then
  MYSQL_ROOT_PASSWORD=$(sed -n 's/^MYSQL_ROOT_PASSWORD=//p' "$INFRA_DIR/.env" | tail -1 |
    sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/")
fi

if [[ -z "${MYSQL_ROOT_PASSWORD:-}" ]]; then
  echo "[backup] ERROR: MYSQL_ROOT_PASSWORD is not set (environment or $INFRA_DIR/.env)" >&2
  exit 1
fi

# Dumps hold every user's data and the password hashes: owner-only.
umask 077
mkdir -p "$BACKUP_DIR"

echo "[backup] Starting backup → $BACKUP_FILE"

# Written under a temporary name and renamed once complete, so a cut-off dump
# never looks like a backup (and never pushes a good one out of retention).
tmp="$BACKUP_FILE.partial"
trap 'rm -f "$tmp"' EXIT
# MYSQL_PWD instead of -p: the password stays off the process list.
if ! docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql mysqldump -u root \
  --single-transaction --routines --events --all-databases | gzip > "$tmp"; then
  echo "[backup] ERROR: mysqldump failed; no backup written" >&2
  exit 1
fi
if ! gunzip -c "$tmp" | tail -n 1 | grep -q '^-- Dump completed'; then
  echo "[backup] ERROR: the dump is incomplete (no 'Dump completed' trailer); no backup written" >&2
  exit 1
fi
mv "$tmp" "$BACKUP_FILE"
trap - EXIT

echo "[backup] Backup complete: $(du -sh "$BACKUP_FILE" | cut -f1)"

# RabbitMQ definitions: topology plus users (password hashes) and permissions.
# Queue contents are transient and deliberately not backed up.
RABBITMQ_FILE="$BACKUP_DIR/rabbitmq_defs_$TIMESTAMP.json.gz"
if docker exec rabbitmq rabbitmqctl -q export_definitions - | gzip > "$RABBITMQ_FILE"; then
  echo "[backup] RabbitMQ definitions: $RABBITMQ_FILE"
else
  rm -f "$RABBITMQ_FILE"
  echo "[backup] WARN: RabbitMQ definitions export failed" >&2
fi

# Remove backups older than RETAIN_DAYS (only after a good dump, see above)
find "$BACKUP_DIR" -name "nexus_*.sql.gz" -mtime +"$RETAIN_DAYS" -delete
find "$BACKUP_DIR" -name "rabbitmq_defs_*.json.gz" -mtime +"$RETAIN_DAYS" -delete
echo "[backup] Cleaned up backups older than ${RETAIN_DAYS} days"
