#!/usr/bin/env bash
# Creates the Docker networks the platform shares across repos (TKT-126) and
# attaches app containers that are still running from an older compose file.
#
#   nexus-edge             Traefik, the oauth2-proxies, Keycloak, ntfy and every
#                          app: what the edge routes to, and app-to-app calls.
#   nexus-<app>-backend    one per app, internal (no route out): the app and only
#                          the infra it uses (MySQL, RabbitMQ; MinIO for files,
#                          Keycloak for nexus-user). Nothing on the edge reaches it.
#
# They are external networks: no compose project owns them, so `docker compose
# down` in one repo never tries to remove a network other repos still use.
# Networks only nexus-infra's own containers use (sessions, logs, ...) stay in
# docker-compose.yml.
#
# Runs in nexus-infra's deploy before `docker compose up -d`; locally through
# `make networks` (also part of `make start`). Idempotent.
set -euo pipefail

APPS="user files sharing notifications todos realtime vacations meals mcp"

ensure_network() {
  local name="$1"
  shift
  if docker network inspect "$name" >/dev/null 2>&1; then
    return
  fi
  docker network create "$@" "$name" >/dev/null
  echo "$name: created"
}

ensure_network nexus-edge
for app in $APPS; do
  ensure_network "nexus-$app-backend" --internal
done

# An app container started from a compose file older than these networks sits
# only on the old flat nexus-net, which the infra containers leave on this
# deploy. Attaching it keeps it running until its own deploy recreates it;
# for containers already on their networks this is a no-op.
#
# compose service  networks (the service name is added as an alias on each)
APP_CONTAINERS="
nexus-user-app       nexus-user-backend
nexus-user-web       nexus-edge:nexus-user nexus-user-backend
nexus-frontend       nexus-edge
nexus-files          nexus-edge nexus-files-backend
nexus-sharing        nexus-edge nexus-sharing-backend
nexus-notifications  nexus-edge nexus-notifications-backend
nexus-todos          nexus-edge nexus-todos-backend
nexus-realtime       nexus-edge nexus-realtime-backend
nexus-vacations      nexus-edge nexus-vacations-backend
nexus-meals          nexus-edge nexus-meals-backend
nexus-mcp            nexus-edge nexus-mcp-backend
mcp-gate             nexus-edge
"

echo "$APP_CONTAINERS" | while read -r service networks; do
  [ -n "$service" ] || continue
  for id in $(docker ps -q --filter "label=com.docker.compose.service=$service"); do
    attached=$(docker inspect "$id" --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}')
    for entry in $networks; do
      network=${entry%%:*}
      case " $attached " in *" $network "*) continue ;; esac
      aliases=(--alias "$service")
      [ "$entry" = "$network" ] || aliases+=(--alias "${entry#*:}")
      docker network connect "${aliases[@]}" "$network" "$id"
      echo "$service ($id): attached to $network"
    done
  done
done
