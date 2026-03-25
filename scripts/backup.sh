#!/usr/bin/env bash
# nexus-infra/scripts/backup.sh
# Daily MySQL backup with 7-day retention.
#
# Usage (crontab example — run as the deploy user):
#   0 3 * * * /opt/nexus/nexus-infra/scripts/backup.sh >> /var/log/nexus-backup.log 2>&1
#
# Requires MYSQL_ROOT_PASSWORD to be set in the environment, or sourced from .env:
#   source /opt/nexus/nexus-infra/.env && /opt/nexus/nexus-infra/scripts/backup.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(dirname "$SCRIPT_DIR")"
BACKUP_DIR="${BACKUP_DIR:-/opt/nexus/backups}"
RETAIN_DAYS="${RETAIN_DAYS:-7}"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
BACKUP_FILE="$BACKUP_DIR/nexus_$TIMESTAMP.sql.gz"

# Source .env if MYSQL_ROOT_PASSWORD is not already set
if [[ -z "${MYSQL_ROOT_PASSWORD:-}" && -f "$INFRA_DIR/.env" ]]; then
  # shellcheck disable=SC1091
  set -a && source "$INFRA_DIR/.env" && set +a
fi

if [[ -z "${MYSQL_ROOT_PASSWORD:-}" ]]; then
  echo "[backup] ERROR: MYSQL_ROOT_PASSWORD is not set" >&2
  exit 1
fi

mkdir -p "$BACKUP_DIR"

echo "[backup] Starting backup → $BACKUP_FILE"

docker exec mysql mysqldump \
  -u root -p"$MYSQL_ROOT_PASSWORD" \
  --single-transaction \
  --all-databases \
  | gzip > "$BACKUP_FILE"

echo "[backup] Backup complete: $(du -sh "$BACKUP_FILE" | cut -f1)"

# Remove backups older than RETAIN_DAYS
find "$BACKUP_DIR" -name "nexus_*.sql.gz" -mtime +"$RETAIN_DAYS" -delete
echo "[backup] Cleaned up backups older than ${RETAIN_DAYS} days"
