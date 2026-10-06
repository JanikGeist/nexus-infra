#!/usr/bin/env bash
# Configures realm `nexus` for the AI connector (nexus-mcp). Idempotent: run it
# after every change here, against dev or prod (`make keycloak-mcp`). The prod
# realm is edited in place (never re-imported), so this script, not
# realm-nexus.json, is the source of truth for everything below.
#
#   - client scopes `nexus:read` ("Read your Nexus data") and one `<source>:write`
#     per tool source, e.g. `todos:write` ("Create and change your todos"):
#     optional, never realm defaults, so they never land in oauth2-proxy / Home
#     Assistant tokens. Clients ask for a write scope only when a write tool
#     answers with a scope challenge (step-up, TKT-72). Keycloak stores a CIMD
#     client on first use with the optional scopes of that moment, so a new
#     scope is also added to every CIMD client registered before it
#   - client policy `mcp-cimd-clients`: AI clients identify themselves with a
#     Client ID Metadata Document (CIMD) URL on a trusted domain; PKCE S256 and
#     consent are enforced, and the only resource they may ask for is the MCP
#     endpoint (with feature resource-indicators that resource becomes `aud`)
#   - confidential client `<MCP_CANONICAL_URI>`: nexus-mcp's own client, the
#     requester in the token exchange (TKT-79). Exchanged tokens get
#     aud=nexus-api (client `nexus-api`, scope `nexus-api-audience`), sub, email,
#     username, and only the realm role ROLE_USER (fullScopeAllowed=false), so
#     an admin's exchanged token never carries ROLE_ADMIN
#   - sessions: offline sessions (AI connections) end after 30 days at the
#     latest; refresh tokens rotate and can't be reused. Keycloak only rotates
#     realm-wide, so this also covers the web login: oauth2-proxy must use its
#     Redis session store (it locks refreshes; the cookie store gets logged out)
#
# Needs the Keycloak features cimd and resource-indicators (docker-compose.yml).
#
# Environment (from nexus-infra/.env):
#   KEYCLOAK_ADMIN, KEYCLOAK_ADMIN_PASSWORD  master admin
#   MCP_CANONICAL_URI           e.g. https://mcp.nexusofconstructs.de/mcp
#   MCP_CIMD_TRUSTED_DOMAINS    comma-separated hosts allowed for client_id and
#                               redirect URIs (wildcards like *.claude.ai work)
#   MCP_CIMD_ALLOW_HTTP         true only in development
set -euo pipefail

REALM=nexus
# name|consent text|description. GET tools need nexus:read, writes <source>:write
# (source = its name in nexus-mcp's MCP_SPEC_SOURCES); a new source adds a line.
MCP_SCOPES=(
  "nexus:read|Read your Nexus data|Read access to your own Nexus data for connected AI clients"
  "todos:write|Create and change your todos|Lets connected AI clients create, change and complete your todos"
  "meals:write|Change your recipes, meal plan and shopping list|Lets connected AI clients save and edit recipes, plan meals and change your shopping list"
)
PROFILE=mcp-cimd
POLICY=mcp-cimd-clients
OFFLINE_MAX_SECONDS=$((30 * 24 * 3600))

: "${KEYCLOAK_ADMIN:?}" "${KEYCLOAK_ADMIN_PASSWORD:?}" "${MCP_CANONICAL_URI:?}"
TRUSTED_DOMAINS="${MCP_CIMD_TRUSTED_DOMAINS:-claude.ai,localhost,127.0.0.1}"
ALLOW_HTTP="${MCP_CIMD_ALLOW_HTTP:-false}"

kc() { docker exec -i keycloak /opt/keycloak/bin/kcadm.sh "$@"; }
log() { echo "[keycloak-mcp] $*"; }
# Comma list -> JSON array of strings.
json_list() { python3 -c 'import json,sys; print(json.dumps([s.strip() for s in sys.argv[1].split(",") if s.strip()]))' "$1"; }

kc config credentials --server http://localhost:8080 --realm master \
  --user "$KEYCLOAK_ADMIN" --password "$KEYCLOAK_ADMIN_PASSWORD" >/dev/null

# --- client scopes for AI clients ----------------------------------------------
scope_id_of() {
  kc get client-scopes -r "$REALM" --fields id,name |
    python3 -c 'import json,sys; print(next((s["id"] for s in json.load(sys.stdin) if s["name"]==sys.argv[1]), ""))' "$1"
}
mcp_scope_ids=()
for entry in "${MCP_SCOPES[@]}"; do
  IFS='|' read -r name consent description <<<"$entry"
  id=$(scope_id_of "$name")
  scope_json=$(python3 -c 'import json,sys; print(json.dumps({
    "name": sys.argv[1], "protocol": "openid-connect", "description": sys.argv[3],
    "attributes": {"display.on.consent.screen": "true", "consent.screen.text": sys.argv[2],
                   "include.in.token.scope": "true"}}))' "$name" "$consent" "$description")
  if [ -z "$id" ]; then
    echo "$scope_json" | kc create client-scopes -r "$REALM" -f - >/dev/null
    id=$(scope_id_of "$name")
    log "client scope $name created"
  else
    echo "$scope_json" | kc update "client-scopes/$id" -r "$REALM" -f - >/dev/null
    log "client scope $name updated"
  fi
  # Optional for new clients (CIMD clients may request it), never a default.
  kc delete "default-default-client-scopes/$id" -r "$REALM" >/dev/null 2>&1 || true
  kc update "default-optional-client-scopes/$id" -r "$REALM" >/dev/null
  mcp_scope_ids+=("$id")
done

# --- sessions ----------------------------------------------------------------
kc update "realms/$REALM" \
  -s offlineSessionMaxLifespanEnabled=true \
  -s "offlineSessionMaxLifespan=$OFFLINE_MAX_SECONDS" \
  -s "offlineSessionIdleTimeout=$OFFLINE_MAX_SECONDS" \
  -s revokeRefreshToken=true \
  -s refreshTokenMaxReuse=0
log "offline sessions capped at 30 days, refresh tokens rotate"

# --- client policy for CIMD clients --------------------------------------------
domains=$(json_list "$TRUSTED_DOMAINS")
schemes='["https"]'
[ "$ALLOW_HTTP" = true ] && schemes='["https","http"]'

kc get "client-policies/profiles" -r "$REALM" | python3 -c '
import json, sys
current = json.load(sys.stdin)
name, domains, resource, allow_http = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3], sys.argv[4] == "true"
profile = {"name": name, "description": "AI clients of nexus-mcp (Client ID Metadata Documents)", "executors": [
  {"executor": "client-id-metadata-document", "configuration": {
    "cimd-allow-permitted-domains": domains,
    "cimd-allow-http-scheme": allow_http,
    "cimd-restrict-same-domain": False,
    "cimd-resource-indicator-allow-list": [resource],
    "only-allow-confidential-client": False,
    "accept-public-client-with-confidential-client-only-grant": True}},
  {"executor": "pkce-enforcer", "configuration": {"auto-configure": True}},
  {"executor": "consent-required", "configuration": {"auto-configure": True}}]}
profiles = [p for p in current.get("profiles", []) if p.get("name") != name] + [profile]
print(json.dumps({"profiles": profiles}))
' "$PROFILE" "$domains" "$MCP_CANONICAL_URI" "$ALLOW_HTTP" | kc update "client-policies/profiles" -r "$REALM" -f - >/dev/null

kc get "client-policies/policies" -r "$REALM" | python3 -c '
import json, sys
current = json.load(sys.stdin)
name, profile, domains, schemes = sys.argv[1], sys.argv[2], json.loads(sys.argv[3]), json.loads(sys.argv[4])
policy = {"name": name, "description": "Authorization requests whose client_id is a metadata document URL on a trusted domain",
  "enabled": True,
  "conditions": [{"condition": "client-id-uri", "configuration": {
    "is-negative-logic": False, "client-id-uri-scheme": schemes, "client-id-uri-allow-permitted-domains": domains}}],
  "profiles": [profile]}
policies = [p for p in current.get("policies", []) if p.get("name") != name] + [policy]
print(json.dumps({"policies": policies}))
' "$POLICY" "$PROFILE" "$domains" "$schemes" | kc update "client-policies/policies" -r "$REALM" -f - >/dev/null
log "client policy $POLICY: trusted domains $TRUSTED_DOMAINS, http allowed: $ALLOW_HTTP"

# --- nexus-mcp's own confidential client -------------------------------------------
client_id=$(kc get clients -r "$REALM" -q "clientId=$MCP_CANONICAL_URI" --fields id |
  python3 -c 'import json,sys; c=json.load(sys.stdin); print(c[0]["id"] if c else "")')
client_json=$(python3 -c 'import json,sys; print(json.dumps({
  "clientId": sys.argv[1], "name": "nexus-mcp (AI connector)",
  "description": "Resource server for AI clients; exchanges their tokens for calls to the Nexus services",
  "protocol": "openid-connect", "publicClient": False, "clientAuthenticatorType": "client-secret",
  "standardFlowEnabled": False, "implicitFlowEnabled": False, "directAccessGrantsEnabled": False,
  "serviceAccountsEnabled": False, "fullScopeAllowed": False,
  "attributes": {"standard.token.exchange.enabled": "true"}}))' "$MCP_CANONICAL_URI")
if [ -z "$client_id" ]; then
  echo "$client_json" | kc create clients -r "$REALM" -f - >/dev/null
  client_id=$(kc get clients -r "$REALM" -q "clientId=$MCP_CANONICAL_URI" --fields id |
    python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["id"])')
  log "client $MCP_CANONICAL_URI created; its secret goes into nexus-mcp's .env (MCP_CLIENT_SECRET):"
  kc get "clients/$client_id/client-secret" -r "$REALM" | python3 -c 'import json,sys; print("  " + json.load(sys.stdin)["value"])'
else
  echo "$client_json" | kc update "clients/$client_id" -r "$REALM" -f - >/dev/null
  log "client $MCP_CANONICAL_URI updated (secret unchanged)"
fi

# --- token exchange: target audience nexus-api ----------------------------------
api_id=$(kc get clients -r "$REALM" -q clientId=nexus-api --fields id |
  python3 -c 'import json,sys; c=json.load(sys.stdin); print(c[0]["id"] if c else "")')
api_json='{"clientId":"nexus-api","name":"Nexus APIs (audience of exchanged AI tokens)","description":"Only accepted by oauth2-proxy-bearer; no login flows","publicClient":false,"standardFlowEnabled":false,"implicitFlowEnabled":false,"directAccessGrantsEnabled":false,"serviceAccountsEnabled":false,"fullScopeAllowed":false}'
if [ -z "$api_id" ]; then
  echo "$api_json" | kc create clients -r "$REALM" -f - >/dev/null
  log "client nexus-api created"
else
  echo "$api_json" | kc update "clients/$api_id" -r "$REALM" -f - >/dev/null
fi

aud_scope_id=$(kc get client-scopes -r "$REALM" --fields id,name |
  python3 -c 'import json,sys; print(next((s["id"] for s in json.load(sys.stdin) if s["name"]=="nexus-api-audience"), ""))')
if [ -z "$aud_scope_id" ]; then
  kc create client-scopes -r "$REALM" -f - >/dev/null <<'JSON'
{"name":"nexus-api-audience","protocol":"openid-connect","description":"Adds aud nexus-api to tokens nexus-mcp gets by token exchange",
 "attributes":{"include.in.token.scope":"false","display.on.consent.screen":"false"},
 "protocolMappers":[{"name":"audience nexus-api","protocol":"openid-connect","protocolMapper":"oidc-audience-mapper",
   "config":{"included.client.audience":"nexus-api","access.token.claim":"true","id.token.claim":"false","introspection.token.claim":"true"}}]}
JSON
  aud_scope_id=$(kc get client-scopes -r "$REALM" --fields id,name |
    python3 -c 'import json,sys; print(next(s["id"] for s in json.load(sys.stdin) if s["name"]=="nexus-api-audience"))')
  log "client scope nexus-api-audience created"
fi

# nexus-mcp's client: the audience scope and the identity scopes by default,
# the AI scopes as the ones tool calls request, ROLE_USER as the only role.
for default_scope in nexus-api-audience basic profile email roles; do
  id=$(kc get client-scopes -r "$REALM" --fields id,name |
    python3 -c 'import json,sys; print(next(s["id"] for s in json.load(sys.stdin) if s["name"]==sys.argv[1]))' "$default_scope")
  kc update "clients/$client_id/default-client-scopes/$id" -r "$REALM" >/dev/null
done
for id in "${mcp_scope_ids[@]}"; do
  kc update "clients/$client_id/optional-client-scopes/$id" -r "$REALM" >/dev/null
done
kc get "roles/ROLE_USER" -r "$REALM" --fields id,name | python3 -c 'import json,sys; print(json.dumps([json.load(sys.stdin)]))' |
  kc create "clients/$client_id/scope-mappings/realm" -r "$REALM" -f - >/dev/null
scope_names="${MCP_SCOPES[*]%%|*}"
log "token exchange: audience nexus-api, scopes ${scope_names// /, }, role ROLE_USER only"

# --- AI clients registered before a scope existed --------------------------------
# A CIMD client is persisted as an ordinary client whose clientId is its metadata
# URL; it keeps the optional scopes the realm had when it first signed in.
kc get clients -r "$REALM" --fields id,clientId | python3 -c '
import json, sys
from urllib.parse import urlsplit
domains, own = json.loads(sys.argv[1]), sys.argv[2]
def trusted(host):
    return any(host == d or (d.startswith("*.") and host.endswith(d[1:])) for d in domains)
for c in json.load(sys.stdin):
    url = urlsplit(c["clientId"])
    if c["clientId"] != own and url.scheme in ("http", "https") and trusted(url.hostname or ""):
        print(c["id"], c["clientId"])
' "$domains" "$MCP_CANONICAL_URI" | while read -r cimd_id cimd_client; do
  for id in "${mcp_scope_ids[@]}"; do
    # </dev/null: kc runs `docker exec -i`, which would swallow the loop's input
    kc update "clients/$cimd_id/optional-client-scopes/$id" -r "$REALM" >/dev/null </dev/null
  done
  log "AI client $cimd_client: optional scopes ${scope_names// /, }"
done

log "done"
