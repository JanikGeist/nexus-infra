#!/usr/bin/env bash
# Moves the master realm (where Keycloak admins sign in) onto the admin URL.
# Idempotent: run it after every deploy that changes the admin URL
# (`make keycloak-admin-access`), against dev or prod.
#
# Production serves the admin console only over Tailscale (TKT-118):
# auth.<domain> routes neither /admin nor the master realm, Keycloak runs with
# --hostname-admin=$NEXUS_KEYCLOAK_ADMIN_URL, and tailscale serve publishes that
# URL on the tailnet. --hostname-admin alone moves the console and its REST
# calls, but the console still signs in on the master realm's frontend URL,
# i.e. the public host. Setting the master realm's frontendUrl to the admin URL
# keeps the whole admin login on the tailnet. Service clients (nexus-user's
# admin client, kcadm) call keycloak:8080 / localhost:8080 and are unaffected.
#
# Environment (from nexus-infra/.env):
#   KEYCLOAK_ADMIN, KEYCLOAK_ADMIN_PASSWORD  master admin
#   NEXUS_KEYCLOAK_ADMIN_URL    e.g. https://nexus-vps.<tailnet>.ts.net:8443;
#                               unset (dev) clears the frontendUrl again
set -euo pipefail

: "${KEYCLOAK_ADMIN:?}" "${KEYCLOAK_ADMIN_PASSWORD:?}"
ADMIN_URL="${NEXUS_KEYCLOAK_ADMIN_URL:-}"

kc() { docker exec -i keycloak /opt/keycloak/bin/kcadm.sh "$@"; }
log() { echo "[keycloak-admin-access] $*"; }

kc config credentials --server http://localhost:8080 --realm master \
  --user "$KEYCLOAK_ADMIN" --password "$KEYCLOAK_ADMIN_PASSWORD" >/dev/null

kc update realms/master -s "attributes.frontendUrl=$ADMIN_URL"
if [ -n "$ADMIN_URL" ]; then
  log "master realm frontend URL set to $ADMIN_URL"
else
  log "master realm frontend URL cleared (NEXUS_KEYCLOAK_ADMIN_URL unset)"
fi
