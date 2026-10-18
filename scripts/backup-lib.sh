# shellcheck shell=bash disable=SC2034  # the variables are read by the scripts that source it
# Shared by backup.sh, restore.sh and backup-admin.sh (TKT-140): configuration
# and the restic container. Sourced, never run.

INFRA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESTIC_IMAGE="restic/restic:0.19.1@sha256:136600b6ff6843d61d355f7f71f460a166429f35de6fd11b568fece3c9a4d510"
BUSYBOX="busybox:1.37@sha256:bdf57e528e45e4433820e045b29b4597825a1c9e38353532d90a01445013f82e"
# Holds the paused-copy of ntfy and Grafana between the copy and the snapshot.
STAGE_VOLUME=nexus-backup-stage
# One fixed host name, so restic finds the previous snapshot of this platform
# (a container's own host name changes every run).
BACKUP_HOST=nexus

log() { echo "[backup] $*"; }
die() { echo "[backup] ERROR: $*" >&2; exit 1; }

# One value from nexus-infra's .env, read as text (never sourced).
infra_env() {
  local file="$INFRA_DIR/.env"
  [ -f "$file" ] || return 0
  sed -n "s/^$1=//p" "$file" | tail -n1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}

# Every setting from the environment, or else from nexus-infra's .env.
load_backup_config() {
  MYSQL_ROOT_PASSWORD=${MYSQL_ROOT_PASSWORD:-$(infra_env MYSQL_ROOT_PASSWORD)}
  BACKUP_DIR=${BACKUP_DIR:-$HOME/nexus-backups}
  BACKUP_RESTIC_PASSWORD_FILE=${BACKUP_RESTIC_PASSWORD_FILE:-$(infra_env BACKUP_RESTIC_PASSWORD_FILE)}
  BACKUP_RESTIC_PASSWORD_FILE=${BACKUP_RESTIC_PASSWORD_FILE:-$HOME/.config/nexus-backup/restic-password}
  BACKUP_RESTIC_REPOSITORY=${BACKUP_RESTIC_REPOSITORY:-$(infra_env BACKUP_RESTIC_REPOSITORY)}
  BACKUP_RESTIC_REPOSITORY=${BACKUP_RESTIC_REPOSITORY:-$BACKUP_DIR/restic}
  BACKUP_RESTIC_ENV_FILE=${BACKUP_RESTIC_ENV_FILE:-$(infra_env BACKUP_RESTIC_ENV_FILE)}
  BACKUP_SSH_DIR=${BACKUP_SSH_DIR:-$(infra_env BACKUP_SSH_DIR)}
  APPS_DIR=${BACKUP_APPS_DIR:-$(dirname "$INFRA_DIR")}
}

require_restic_password() {
  [ -s "$BACKUP_RESTIC_PASSWORD_FILE" ] \
    || die "no restic password in $BACKUP_RESTIC_PASSWORD_FILE (see the runbook: openssl rand -base64 32, mode 600, a copy offline)"
}

# A local repository is a directory on this host; anything else is a restic URL.
repository_is_local() { [[ "$BACKUP_RESTIC_REPOSITORY" == /* ]]; }

repository_label() {
  if repository_is_local; then echo "$BACKUP_RESTIC_REPOSITORY (local)"; else echo "${BACKUP_RESTIC_REPOSITORY%%:*}: off-site"; fi
}

# The named volume mounted at <mount point> in <container>.
volume_of() {
  local volume
  volume=$(docker inspect "$1" --format "{{range .Mounts}}{{if eq .Destination \"$2\"}}{{.Name}}{{end}}{{end}}")
  [ -n "$volume" ] || die "$1 has no volume at $2"
  echo "$volume"
}

# nexus-user's avatars volume. Its container has no fixed name, so the volume is
# found by the label compose puts on it.
avatar_volume() {
  local volumes
  volumes=$(docker volume ls -q --filter label=com.docker.compose.volume=avatar-storage)
  [ -n "$volumes" ] || die "no avatar-storage volume (nexus-user) on this host"
  [ "$(wc -l <<<"$volumes")" -eq 1 ] || die "more than one avatar-storage volume: $volumes"
  echo "$volumes"
}

# restic_run [docker run options…] -- <restic arguments…>
# Runs restic in its container as root, so it reads every volume whatever its
# owner; the password file and the repository come in as mounts, credentials
# for an off-site repository through BACKUP_RESTIC_ENV_FILE / BACKUP_SSH_DIR.
restic_run() {
  local opts=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
    opts+=("$1")
    shift
  done
  [ "$#" -gt 0 ] || die "restic_run: missing --"
  shift
  local run=(--rm --hostname "$BACKUP_HOST"
    -v "$BACKUP_RESTIC_PASSWORD_FILE:/run/restic/password:ro"
    -e RESTIC_PASSWORD_FILE=/run/restic/password)
  if repository_is_local; then
    run+=(-v "$BACKUP_RESTIC_REPOSITORY:/repo" -e RESTIC_REPOSITORY=/repo)
  else
    run+=(-e "RESTIC_REPOSITORY=$BACKUP_RESTIC_REPOSITORY")
  fi
  [ -z "$BACKUP_RESTIC_ENV_FILE" ] || run+=(--env-file "$BACKUP_RESTIC_ENV_FILE")
  if [ -z "$BACKUP_SSH_DIR" ]; then
    docker run "${run[@]}" "${opts[@]}" "$RESTIC_IMAGE" "$@"
    return
  fi
  # ssh runs as root in the container and refuses a config or key owned by
  # someone else ("Bad owner"), so the deploy user's directory is copied into a
  # root-owned /root/.ssh first.
  # shellcheck disable=SC2016 # $@ belongs to the container's shell
  docker run "${run[@]}" -v "$BACKUP_SSH_DIR:/ssh-src:ro" --entrypoint /bin/sh "${opts[@]}" "$RESTIC_IMAGE" \
    -c 'cp -r /ssh-src /root/.ssh && chown -R root:root /root/.ssh && chmod -R go-rwx /root/.ssh && exec restic "$@"' \
    restic "$@"
}
