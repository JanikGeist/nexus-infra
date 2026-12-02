#!/usr/bin/env bash
# The restic repository of backup.sh (TKT-140):
#   backup-admin.sh init        create the repository once (`make backup-init`)
#   backup-admin.sh snapshots   list the snapshots (`make backup-snapshots`)
#   backup-admin.sh check       verify the repository, reading 5 % of the data (`make backup-check`)
# Configuration as in backup.sh (BACKUP_RESTIC_* in the environment or .env).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=backup-lib.sh
source "$SCRIPT_DIR/backup-lib.sh"

load_backup_config
require_restic_password

case "${1:-}" in
  init)
    if repository_is_local; then
      (umask 077 && mkdir -p "$BACKUP_RESTIC_REPOSITORY")
    fi
    log "initialising $(repository_label)"
    restic_run -- init
    ;;
  snapshots) restic_run -- snapshots --host "$BACKUP_HOST" --tag nexus ;;
  check) restic_run -- check --read-data-subset=5% ;;
  *) die "usage: backup-admin.sh init | snapshots | check" ;;
esac
