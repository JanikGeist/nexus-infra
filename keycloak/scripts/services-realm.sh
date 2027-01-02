#!/usr/bin/env bash
# Configures realm `nexus` for service-to-service calls (TKT-125). Idempotent:
# run it after every change here, against dev or prod (`make keycloak-services`).
# The prod realm is edited in place, so this script is the source of truth.
#
#   - one confidential client per service, clientId = the service name. A service
#     that calls others has a service account (client credentials); every client
#     is also an audience other services can ask for
#   - client scope `aud-<service>` per receiving service: adds aud=<service>. It is
#     an optional scope of exactly the callers listed in CALLS below, so a token
#     is only ever issued for a target the caller may call, and it carries that
#     one audience (a token for nexus-sharing can't be replayed to nexus-user)
#   - token exchange (RFC 8693) for the services in EXCHANGERS, which call others
#     with the signed-in user's authority (delegation): they swap the user's
#     access token for one addressed to the target (sub = the user, azp = the
#     calling service). Keycloak only exchanges a token whose audience includes
#     the requester, so browser sessions (oauth2-proxy) and the AI connector's
#     exchanged tokens (scope nexus-api-audience) get those audiences. A service
#     declaring a fact about its own resource (an owner) uses its own client
#     credentials token instead: that is the service's authority, not the user's
#   - service tokens carry no roles (fullScopeAllowed=false, no roles scope):
#     receivers authorize by azp (ALLOWED_CALLERS), never by role
#   - nexus-user-admin (nexus-user's client for Keycloak's Admin API) gets the
#     built-in scope kc-admin-api: since Keycloak 26.8.2 the Admin API refuses
#     tokens without it. Keycloak only adds it to its own admin clients
#
# Run it after `make keycloak-mcp` (which creates nexus-api-audience). Without
# that scope (a dev realm without the AI connector) the AI connector's tokens are
# skipped with a warning; everything else is configured.
#
# A new client's secret is printed once; it goes into that service's .env as
# OIDC_CLIENT_SECRET. Re-print one with `make keycloak-service-secret SERVICE=<name>`.
#
# Environment (from nexus-infra/.env): KEYCLOAK_ADMIN, KEYCLOAK_ADMIN_PASSWORD
set -euo pipefail

: "${KEYCLOAK_ADMIN:?}" "${KEYCLOAK_ADMIN_PASSWORD:?}"
REALM=nexus

SERVICES=(nexus-user nexus-files nexus-sharing nexus-notifications nexus-todos
  nexus-realtime nexus-vacations nexus-meals nexus-mcp)
# "<caller> <target>": every service-to-service HTTP call on the platform.
CALLS=(
  "nexus-files nexus-sharing"
  "nexus-meals nexus-files"
  "nexus-mcp nexus-realtime"
  "nexus-notifications nexus-files"
  "nexus-notifications nexus-realtime"
  "nexus-notifications nexus-user"
  "nexus-realtime nexus-sharing"
  "nexus-realtime nexus-user"
  "nexus-sharing nexus-user"
  "nexus-vacations nexus-files"
  "nexus-vacations nexus-realtime"
  "nexus-vacations nexus-sharing"
  "nexus-vacations nexus-user"
)
# Services that call others with the signed-in user's authority.
EXCHANGERS=(nexus-vacations)

# kcadm reports every create on stderr; real errors still fail the script.
kc() { docker exec -i keycloak /opt/keycloak/bin/kcadm.sh "$@" 2> >(grep -v '^Created new' >&2); }
log() { echo "[keycloak-services] $*"; }
contains() { local x; for x in "${@:2}"; do [ "$x" = "$1" ] && return 0; done; return 1; }
client_uuid() {
  kc get clients -r "$REALM" -q "clientId=$1" --fields id,clientId |
    python3 -c 'import json,sys; print(next((c["id"] for c in json.load(sys.stdin) if c["clientId"]==sys.argv[1]), ""))' "$1"
}
scope_uuid() {
  kc get client-scopes -r "$REALM" --fields id,name |
    python3 -c 'import json,sys; print(next((s["id"] for s in json.load(sys.stdin) if s["name"]==sys.argv[1]), ""))' "$1"
}
# Adds the audience mapper "audience <aud>" to a client or client scope, once.
ensure_audience_mapper() { # <clients/<uuid>|client-scopes/<uuid>> <aud>
  local existing
  existing=$(kc get "$1/protocol-mappers/models" -r "$REALM" |
    python3 -c 'import json,sys; print(next((m["id"] for m in json.load(sys.stdin) if m["name"]==sys.argv[1]), ""))' "audience $2")
  [ -n "$existing" ] && return 0
  kc create "$1/protocol-mappers/models" -r "$REALM" -f - >/dev/null <<JSON
{"name":"audience $2","protocol":"openid-connect","protocolMapper":"oidc-audience-mapper",
 "config":{"included.client.audience":"$2","access.token.claim":"true","id.token.claim":"false","introspection.token.claim":"true"}}
JSON
}

kc config credentials --server http://localhost:8080 --realm master \
  --user "$KEYCLOAK_ADMIN" --password "$KEYCLOAK_ADMIN_PASSWORD" >/dev/null

callers=()
targets=()
for call in "${CALLS[@]}"; do
  read -r caller target <<<"$call"
  contains "$caller" "${callers[@]}" || callers+=("$caller")
  contains "$target" "${targets[@]}" || targets+=("$target")
done

# --- one client per service ----------------------------------------------------
basic_scope=$(scope_uuid basic)
for service in "${SERVICES[@]}"; do
  calls=false exchange=false
  contains "$service" "${callers[@]}" && calls=true
  contains "$service" "${EXCHANGERS[@]}" && exchange=true
  client_json=$(python3 -c 'import json,sys; print(json.dumps({
    "clientId": sys.argv[1], "name": sys.argv[1],
    "description": "Service identity for calls between Nexus services (TKT-125)",
    "protocol": "openid-connect", "publicClient": False, "clientAuthenticatorType": "client-secret",
    "standardFlowEnabled": False, "implicitFlowEnabled": False, "directAccessGrantsEnabled": False,
    "serviceAccountsEnabled": sys.argv[2] == "true", "fullScopeAllowed": False,
    "attributes": {"standard.token.exchange.enabled": sys.argv[3]}}))' "$service" "$calls" "$exchange")
  id=$(client_uuid "$service")
  if [ -z "$id" ]; then
    echo "$client_json" | kc create clients -r "$REALM" -f - >/dev/null
    id=$(client_uuid "$service")
    if [ "$calls" = true ]; then
      log "client $service created; its secret goes into $service's .env (OIDC_CLIENT_SECRET):"
      kc get "clients/$id/client-secret" -r "$REALM" | python3 -c 'import json,sys; print("  " + json.load(sys.stdin)["value"])'
    else
      log "client $service created (audience only, no secret needed)"
    fi
  else
    echo "$client_json" | kc update "clients/$id" -r "$REALM" -f - >/dev/null
    log "client $service updated (secret unchanged)"
  fi
  # Only `basic` (sub, azp) by default: no profile, email or role claims, and
  # no audience a token wasn't asked for. `service_account` (client_id) stays,
  # Keycloak adds it to every client with a service account.
  kc get "clients/$id/default-client-scopes" -r "$REALM" --fields id,name |
    python3 -c 'import json,sys; [print(s["id"]) for s in json.load(sys.stdin) if s["name"] not in ("basic","service_account")]' |
    while read -r sid; do kc delete "clients/$id/default-client-scopes/$sid" -r "$REALM" </dev/null; done
  kc get "clients/$id/optional-client-scopes" -r "$REALM" --fields id,name |
    python3 -c 'import json,sys; [print(s["id"]) for s in json.load(sys.stdin) if not s["name"].startswith("aud-")]' |
    while read -r sid; do kc delete "clients/$id/optional-client-scopes/$sid" -r "$REALM" </dev/null; done
  kc update "clients/$id/default-client-scopes/$basic_scope" -r "$REALM" >/dev/null
done

# --- one audience scope per receiving service -----------------------------------
for target in "${targets[@]}"; do
  sid=$(scope_uuid "aud-$target")
  if [ -z "$sid" ]; then
    kc create client-scopes -r "$REALM" -f - >/dev/null <<JSON
{"name":"aud-$target","protocol":"openid-connect","description":"Service-to-service tokens for $target (TKT-125)",
 "attributes":{"include.in.token.scope":"true","display.on.consent.screen":"false"}}
JSON
    sid=$(scope_uuid "aud-$target")
    log "client scope aud-$target created"
  fi
  ensure_audience_mapper "client-scopes/$sid" "$target"
  # Never a realm default: only the callers below may ask for it.
  kc delete "default-default-client-scopes/$sid" -r "$REALM" >/dev/null 2>&1 || true
  kc delete "default-optional-client-scopes/$sid" -r "$REALM" >/dev/null 2>&1 || true
done

# --- who may call whom ------------------------------------------------------------
for service in "${SERVICES[@]}"; do
  id=$(client_uuid "$service")
  allowed=()
  for call in "${CALLS[@]}"; do
    read -r caller target <<<"$call"
    [ "$caller" = "$service" ] && allowed+=("aud-$target")
  done
  # Drop targets that were removed from CALLS.
  kc get "clients/$id/optional-client-scopes" -r "$REALM" --fields id,name |
    python3 -c 'import json,sys; keep=set(sys.argv[1:]); [print(s["id"]) for s in json.load(sys.stdin) if s["name"] not in keep]' "${allowed[@]}" |
    while read -r sid; do kc delete "clients/$id/optional-client-scopes/$sid" -r "$REALM" </dev/null; done
  for scope in "${allowed[@]}"; do
    kc update "clients/$id/optional-client-scopes/$(scope_uuid "$scope")" -r "$REALM" >/dev/null
  done
  [ ${#allowed[@]} -gt 0 ] && log "$service may call ${allowed[*]#aud-}"
done

# --- user tokens the exchangers may exchange ----------------------------------------
proxy_id=$(client_uuid oauth2-proxy)
api_scope=$(scope_uuid nexus-api-audience)
[ -n "$proxy_id" ] || { echo "client oauth2-proxy not found in realm $REALM" >&2; exit 1; }
owners=("clients/$proxy_id")
if [ -n "$api_scope" ]; then
  owners+=("client-scopes/$api_scope")
else
  echo "[keycloak-services] warning: no client scope nexus-api-audience (run make keycloak-mcp, then this again):" \
    "the AI connector's tokens can't be exchanged by ${EXCHANGERS[*]} yet" >&2
fi
for owner in "${owners[@]}"; do
  for service in "${EXCHANGERS[@]}"; do ensure_audience_mapper "$owner" "$service"; done
  # Drop the audience of a service that no longer exchanges.
  kc get "$owner/protocol-mappers/models" -r "$REALM" |
    python3 -c 'import json,sys; keep={"audience "+s for s in sys.argv[1:]}
[print(m["id"]) for m in json.load(sys.stdin) if m["name"].startswith("audience nexus-") and m["name"]!="audience nexus-api" and m["name"] not in keep]' "${EXCHANGERS[@]}" |
    while read -r mid; do kc delete "$owner/protocol-mappers/models/$mid" -r "$REALM" </dev/null; done
done
log "browser and AI connector tokens can be exchanged by ${EXCHANGERS[*]}"

# --- nexus-user's access to the Admin API ---------------------------------------------
admin_id=$(client_uuid nexus-user-admin)
admin_scope=$(scope_uuid kc-admin-api)
if [ -z "$admin_id" ]; then
  echo "client nexus-user-admin not found in realm $REALM" >&2
  exit 1
elif [ -n "$admin_scope" ]; then
  kc update "clients/$admin_id/default-client-scopes/$admin_scope" -r "$REALM" >/dev/null
  log "nexus-user-admin may call the Admin API (scope kc-admin-api)"
else
  log "no client scope kc-admin-api: Keycloak before 26.8.2, nothing to do"
fi

log "done"
