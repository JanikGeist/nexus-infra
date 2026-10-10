#!/usr/bin/env bash
# Adds the audience nexus-api to the access tokens of the oauth2-proxy client
# (browser sessions). Since TKT-126 every service verifies the access token
# oauth2-proxy passes along and requires aud=nexus-api, the same audience the AI
# connector's exchanged tokens already carry. Idempotent; run it once per realm
# (`make keycloak-api-audience`), dev or prod. A fresh dev realm gets the mapper
# from keycloak/import/realm-nexus.json.
#
# Sessions pick it up on their next token refresh (oauth2-proxy refreshes every
# 4 minutes), so run it at least 5 minutes before the first service that
# requires the token is deployed.
#
# Environment (from nexus-infra/.env): KEYCLOAK_ADMIN, KEYCLOAK_ADMIN_PASSWORD
set -euo pipefail

: "${KEYCLOAK_ADMIN:?}" "${KEYCLOAK_ADMIN_PASSWORD:?}"
REALM=nexus
MAPPER="audience nexus-api"

kc() { docker exec -i keycloak /opt/keycloak/bin/kcadm.sh "$@"; }
log() { echo "[keycloak-api-audience] $*"; }

kc config credentials --server http://localhost:8080 --realm master \
  --user "$KEYCLOAK_ADMIN" --password "$KEYCLOAK_ADMIN_PASSWORD" >/dev/null

client_id=$(kc get clients -r "$REALM" -q clientId=oauth2-proxy --fields id |
  python3 -c 'import json,sys; c=json.load(sys.stdin); print(c[0]["id"] if c else "")')
if [ -z "$client_id" ]; then
  echo "client oauth2-proxy not found in realm $REALM" >&2
  exit 1
fi

existing=$(kc get "clients/$client_id/protocol-mappers/models" -r "$REALM" |
  python3 -c "import json,sys; print(next((m['id'] for m in json.load(sys.stdin) if m['name']=='$MAPPER'), ''))")
if [ -n "$existing" ]; then
  log "oauth2-proxy already adds aud nexus-api"
  exit 0
fi

kc create "clients/$client_id/protocol-mappers/models" -r "$REALM" -f - <<JSON
{"name":"$MAPPER","protocol":"openid-connect","protocolMapper":"oidc-audience-mapper",
 "config":{"included.custom.audience":"nexus-api","access.token.claim":"true","id.token.claim":"false","introspection.token.claim":"true"}}
JSON
log "oauth2-proxy access tokens now carry aud nexus-api"
