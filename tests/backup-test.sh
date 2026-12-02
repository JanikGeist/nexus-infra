#!/usr/bin/env bash
# Runs scripts/backup.sh and scripts/restore.sh against a fake `docker` and a
# fake `make` (TKT-140): the order of the steps, the failure paths (nothing
# half-written kept, ntfy and Grafana always unpaused, a restore that fails
# says what it left stopped), the off-site repository options and the dry run.
# The real thing was drilled in the dev stack; this keeps it from regressing.
# Usage: tests/backup-test.sh (needs only bash, gzip and coreutils).
# The checks are strings eval'd by check(), so they stay single-quoted (SC2016).
# shellcheck disable=SC2016,SC2034
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT

mkdir "$dir/bin"
# Fake docker: logs every call to $FAKE/docker.log. FAIL_<STEP>=1 makes a step fail.
cat >"$dir/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker $*" >>"$FAKE/docker.log"
args=" $* "
case "$1" in
  exec)
    case "$args" in
      *mysqldump*)
        [ -z "${FAIL_DUMP:-}" ] || { echo "CREATE TABLE half"; exit 1; }
        echo "CREATE TABLE t;"
        [ -n "${FAIL_TRUNC:-}" ] || echo "-- Dump completed on now"
        ;;
      *export_definitions*) echo '{"users":[]}' ;;
      *" mysql mysql -u root -N -e "*) printf 'keycloak\nnexus_todos\n' ;;
      *" mysql mysql -u root -e "*) ;;
      *" mysql mysql -u root"*) cat >>"$FAKE/mysql.in"; [ -z "${FAIL_IMPORT:-}" ] || exit 1 ;;
      *import_definitions*) cat >/dev/null ;;
    esac
    ;;
  inspect)
    case "$args" in
      *State.Running*) echo true ;;
      *State.Health*) echo healthy ;;
      *Mounts*) echo "vol_$2" ;;
    esac
    ;;
  ps) printf '%s\n' mysql rabbitmq traefik nexus-todos keycloak minio ntfy grafana ;;
  volume) [ "$2" != ls ] || echo vol_avatars ;;
  run)
    case "$args" in
      *restic/restic*)
        case "$args" in
          *" backup "*) [ -z "${FAIL_RESTIC:-}" ] || exit "$FAIL_RESTIC" ;;
          *" snapshots "*) echo "ID 0123abcd" ;;
        esac
        ;;
      *"cp -a /src/ntfy"*) [ -z "${FAIL_STAGE:-}" ] || exit 1 ;;
      *" cat /r/backup/mysql/"*) printf 'CREATE TABLE t;\n' | gzip ;;
      *" cat /r/backup/rabbitmq/"*) printf '{}' | gzip ;;
    esac
    ;;
esac
exit 0
EOF
cat >"$dir/bin/make" <<'EOF'
#!/usr/bin/env bash
echo "make $*" >>"$FAKE/docker.log"
EOF
chmod +x "$dir/bin/docker" "$dir/bin/make"

apps="$dir/apps"
mkdir -p "$apps/nexus-todos" "$apps/nexus-infra"
echo "SECRET=1" >"$apps/nexus-todos/.env"
echo "SECRET=2" >"$apps/nexus-infra/.env"
printf 'restic-secret-Zq9x\n' >"$dir/password"
export PATH="$dir/bin:$PATH" FAKE="$dir" BACKUP_DIR="$dir/backups" BACKUP_APPS_DIR="$apps" \
  BACKUP_RESTIC_PASSWORD_FILE="$dir/password" BACKUP_RESTIC_REPOSITORY="$dir/backups/restic" \
  MYSQL_ROOT_PASSWORD="r'oo\\t"

fails=0
check() {
  if eval "$2"; then echo "ok - $1"; else echo "not ok - $1"; fails=$((fails + 1)); fi
}
run() { : >"$dir/docker.log"; "$@" >"$dir/out" 2>&1; }
log_has() { grep -qF -- "$1" "$dir/docker.log"; }
# Line number of the first log line containing $1 (0 if none).
at() { grep -nF -- "$1" "$dir/docker.log" | head -n1 | cut -d: -f1 || echo 0; }
# Line number of the last log line containing $1 (0 if none).
last() { grep -nF -- "$1" "$dir/docker.log" | tail -n1 | cut -d: -f1 || echo 0; }
listing() { (cd "$dir/backups" && ls -1 nexus_* rabbitmq_defs_* 2>/dev/null) || true; }
dumps() { find "$dir/backups" -maxdepth 1 -name 'nexus_*' 2>/dev/null | wc -l; }

# --- backup.sh
mkdir -p "$dir/backups"
touch -d '10 days ago' "$dir/backups/nexus_20200101_000000.sql.gz"
run "$ROOT/scripts/backup.sh" && rc=0 || rc=$?
check "a backup passes" '[ $rc -eq 0 ] && grep -q "Backup complete" "$dir/out"'
check "  dumps, exports, pauses, copies, unpauses, snapshots and prunes in that order" \
  '[ "$(at mysqldump)" -lt "$(at export_definitions)" ] && [ "$(at export_definitions)" -lt "$(at "pause ntfy")" ] &&
   [ "$(at "pause grafana")" -lt "$(at "cp -a /src/ntfy")" ] && [ "$(at "cp -a /src/ntfy")" -lt "$(at "unpause ntfy grafana")" ] &&
   [ "$(at "unpause ntfy grafana")" -lt "$(at " backup --host nexus")" ] && [ "$(at " backup --host nexus")" -lt "$(at " forget ")" ]'
check "  snapshots MinIO without its scratch space, and the avatars" \
  'log_has "vol_minio:/backup/minio:ro" && log_has "--exclude /backup/minio/.minio.sys/tmp" && log_has "vol_avatars:/backup/avatars:ro"'
check "  snapshots every .env under its repo name, read-only" \
  'log_has "$apps/nexus-todos/.env:/backup/env/nexus-todos.env:ro" && log_has "$apps/nexus-infra/.env:/backup/env/nexus-infra.env:ro"'
check "  uses the local repository and the password file, never the password itself" \
  'log_has "$dir/backups/restic:/repo" && log_has "RESTIC_PASSWORD_FILE=/run/restic/password" && ! log_has "restic-secret-Zq9x"'
check "  keeps 7 daily, 4 weekly, 6 monthly" 'log_has "--keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune"'
check "  empties the staging copy afterwards" '[ "$(last "rm -rf /stage/ntfy /stage/grafana")" -gt "$(at " backup --host nexus")" ]'
check "  prunes plain dumps older than 7 days and keeps the new one" \
  '[ ! -e "$dir/backups/nexus_20200101_000000.sql.gz" ] && [ "$(dumps)" -eq 1 ]'

BACKUP_CHECK=1 run "$ROOT/scripts/backup.sh" && rc=0 || rc=$?
check "BACKUP_CHECK=1 runs restic check" '[ $rc -eq 0 ] && log_has "check --read-data-subset=5%"'

sleep 1 # dump names have one-second resolution
before=$(listing)
FAIL_DUMP=1 run "$ROOT/scripts/backup.sh" && rc=0 || rc=$?
check "a failed dump exits 1, keeps nothing half-written and takes no snapshot" \
  '[ $rc -eq 1 ] && [ "$(listing)" = "$before" ] && ! ls "$dir/backups"/*.partial >/dev/null 2>&1 && ! log_has restic/restic'
sleep 1
FAIL_TRUNC=1 run "$ROOT/scripts/backup.sh" && rc=0 || rc=$?
check "a dump without its completion trailer (cut off, exit 0) is refused too" \
  '[ $rc -eq 1 ] && grep -q "incomplete" "$dir/out" && [ "$(listing)" = "$before" ] && ! log_has restic/restic'

exec 8>"$dir/backups/.backup.lock"
flock -n 8
run "$ROOT/scripts/backup.sh" && rc=0 || rc=$?
check "a second backup while one runs stops at once" \
  '[ $rc -eq 1 ] && grep -q "another backup is running" "$dir/out" && ! log_has mysqldump'
exec 8>&-

FAIL_STAGE=1 run "$ROOT/scripts/backup.sh" && rc=0 || rc=$?
check "a failed staging copy exits 1 and still unpauses ntfy and Grafana" \
  '[ $rc -ne 0 ] && log_has "unpause ntfy grafana" && ! log_has " backup --host nexus"'

FAIL_RESTIC=1 run "$ROOT/scripts/backup.sh" && rc=0 || rc=$?
check "a failed snapshot exits non-zero and doesn't forget old ones" '[ $rc -ne 0 ] && ! log_has " forget "'

FAIL_RESTIC=3 run "$ROOT/scripts/backup.sh" && rc=0 || rc=$?
check "restic exit 3 (a file vanished while read) is a warning: the backup goes on" \
  '[ $rc -eq 0 ] && grep -q "WARN: restic could not read some files" "$dir/out" && log_has " forget " && grep -q "Backup complete" "$dir/out"'

BACKUP_RESTIC_PASSWORD_FILE="$dir/missing" run "$ROOT/scripts/backup.sh" && rc=0 || rc=$?
check "without a restic password it refuses before touching anything" \
  '[ $rc -eq 1 ] && grep -q "no restic password" "$dir/out" && [ ! -s "$dir/docker.log" ]'

mkdir -p "$dir/ssh"
BACKUP_RESTIC_REPOSITORY="sftp:u1@box.example:/nexus" BACKUP_SSH_DIR="$dir/ssh" \
  run "$ROOT/scripts/backup.sh" && rc=0 || rc=$?
check "an sftp: repository is passed as a URL, the SSH directory copied root-owned, no local mount" \
  '[ $rc -eq 0 ] && log_has "RESTIC_REPOSITORY=sftp:u1@box.example:/nexus" && log_has "$dir/ssh:/ssh-src:ro" &&
   log_has "--entrypoint /bin/sh" && log_has "chown -R root:root /root/.ssh" && ! log_has ":/repo "'

# --- restore.sh
run "$ROOT/scripts/restore.sh" && rc=0 || rc=$?
check "a restore without --yes is a dry run" \
  '[ $rc -eq 0 ] && grep -q "dry run" "$dir/out" && ! log_has "docker stop" && ! log_has " restore "'

run "$ROOT/scripts/restore.sh" --snapshot "1;rm" --yes && rc=0 || rc=$?
check "a snapshot id that isn't hex is refused" '[ $rc -ne 0 ] && [ ! -s "$dir/docker.log" ]'

: >"$dir/mysql.in"
run "$ROOT/scripts/restore.sh" --snapshot 0123abcd --env-dir "$dir/env-out" --yes && rc=0 || rc=$?
check "a restore passes" '[ $rc -eq 0 ] && grep -q "restore complete" "$dir/out"'
check "  stops what uses the data, keeps mysql, rabbitmq and the edge" \
  'log_has "docker stop nexus-todos keycloak minio ntfy grafana" && ! grep "docker stop" "$dir/docker.log" | grep -qE " (mysql|rabbitmq|traefik)( |$)"'
check "  replaces the volumes (avatars too) after stopping" \
  '[ "$(at "docker stop")" -lt "$(at "vol_minio:/dst")" ] && log_has "vol_avatars:/dst"'
check "  drops every non-system schema before the import" \
  'log_has "DROP DATABASE \`keycloak\`" && log_has "DROP DATABASE \`nexus_todos\`" && [ "$(last "DROP DATABASE")" -lt "$(last "mysql mysql -u root")" ]'
check "  starts Keycloak, MinIO, ntfy and Grafana first, then the apps, one at a time, after the grants" \
  '[ "$(at "docker start keycloak")" -gt "$(at "make -C")" ] && [ "$(at "docker start grafana")" -lt "$(at "docker start nexus-todos")" ] &&
   ! log_has "docker start keycloak minio"'
# MYSQL_ROOT_PASSWORD is r'oo\t: the quote doubled, the backslash doubled.
root_pw="'r''oo\\\\t'"
check "  sets this stack's root password on both root accounts, escaped, then reloads the grants" \
  'grep -qxF "ALTER USER IF EXISTS '"'"'root'"'"'@'"'"'localhost'"'"' IDENTIFIED BY $root_pw;" "$dir/mysql.in" &&
   grep -qxF "ALTER USER IF EXISTS '"'"'root'"'"'@'"'"'%'"'"' IDENTIFIED BY $root_pw;" "$dir/mysql.in" &&
   grep -qx "FLUSH PRIVILEGES;" "$dir/mysql.in"'
check "  re-applies the MySQL grants and the RabbitMQ users from this .env" \
  'log_has "mysql-grants" && log_has "rabbitmq-users"'
check "  writes the .env files to the given folder, mode 700" \
  'log_has "$dir/env-out:/out" && [ "$(stat -c %a "$dir/env-out")" = 700 ]'

(cd "$dir" && run "$ROOT/scripts/restore.sh" --snapshot latest --env-dir rel-env --yes) && rc=0 || rc=$?
check "a relative --env-dir is made absolute, never a docker volume" '[ $rc -eq 0 ] && log_has "$dir/rel-env:/out"'

FAIL_IMPORT=1 run "$ROOT/scripts/restore.sh" --snapshot latest --env-dir "$dir/env-out2" --yes && rc=0 || rc=$?
check "a restore that fails mid-way exits non-zero and names what it left stopped" \
  '[ $rc -ne 0 ] && grep -q "stopped containers were not restarted: nexus-todos keycloak minio ntfy grafana" "$dir/out" && ! log_has "docker start"'

if [ "$fails" -gt 0 ]; then
  echo "--- last output"
  cat "$dir/out"
  exit 1
fi
