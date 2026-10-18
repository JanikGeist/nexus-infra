#!/usr/bin/env bash
# Gives the data volumes of the containers that no longer run as root (TKT-132)
# to the user they run as now. Until then those containers ran as root, so
# their volumes are owned by root and the non-root container can't write them.
#
# Runs in nexus-infra's deploy, right before `docker compose up -d`: a container
# whose volume needs changing is stopped first and left stopped, so no root
# process can write new root-owned files before the non-root one starts (an
# old root Redis did exactly that within seconds). Locally: `make volume-owners`.
# Idempotent: only files with another owner are touched, so once everything is
# owned correctly it is a quick scan that stops nothing.
# A container that doesn't exist yet is skipped: on a fresh install, run
# `make volume-owners`, which calls this again after the first start.
# TKT-126 added alloy and traefik, which ran as root until then because they
# read the Docker socket. Traefik's /letsencrypt is a bind mount in production
# only, so it is optional: skipped where the container has no such mount.
set -euo pipefail

BUSYBOX="busybox:1.37@sha256:bdf57e528e45e4433820e045b29b4597825a1c9e38353532d90a01445013f82e"

# container  mount point in the container  uid:gid it runs as (docker-compose.yml)  [optional]
VOLUMES="
redis     /data                999:1000
rabbitmq  /var/lib/rabbitmq    100:101
ntfy      /var/cache/ntfy      65534:65534
minio     /data                1000:1000
mysql     /var/lib/mysql       999:999
alloy     /var/lib/alloy/data  473:473
traefik   /letsencrypt         65534:65534  optional
"

echo "$VOLUMES" | while read -r container mount owner optional; do
  [ -n "$container" ] || continue
  if ! docker inspect "$container" >/dev/null 2>&1; then
    echo "$container: no such container, skipped"
    continue
  fi
  # A named volume by its name, a bind mount by its host path.
  volume=$(docker inspect "$container" \
    --format "{{range .Mounts}}{{if eq .Destination \"$mount\"}}{{if .Name}}{{.Name}}{{else}}{{.Source}}{{end}}{{end}}{{end}}")
  if [ -z "$volume" ]; then
    if [ -n "$optional" ]; then
      echo "$container: no mount at $mount, skipped"
      continue
    fi
    echo "$container: no volume at $mount, skipped" >&2
    exit 1
  fi
  uid=${owner%%:*}
  gid=${owner##*:}
  wrong=$(docker run --rm -v "$volume:/v" "$BUSYBOX" \
    sh -c "find /v \( ! -user $uid -o ! -group $gid \) | wc -l")
  if [ "$wrong" -eq 0 ]; then
    echo "$container: $volume already owned by $owner"
    continue
  fi
  docker stop "$container" >/dev/null
  docker run --rm -v "$volume:/v" "$BUSYBOX" \
    sh -c "find /v \( ! -user $uid -o ! -group $gid \) -exec chown -h $owner {} +"
  echo "$container: $volume -> $owner ($wrong entries), stopped until the next up -d"
done
