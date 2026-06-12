#!/bin/bash
#
# One-time backfill: rewrite user-ID columns in all service databases from the
# old nexus-user internal UUID to the Keycloak sub (idp_id).
#
# Context: with the OAuth2 Proxy migration, services receive the Keycloak sub
# in X-Auth-Request-User instead of the nexus-user UUID in X-User-Id. Existing
# rows keyed on the old UUID must be rewritten or owners lose access to their data.
#
# The mapping lives in nexus_user.user: id (BINARY(16), old UUID) -> idp_id
# (Keycloak sub). Only values that match an old UUID are rewritten, so the
# script is idempotent — a second run finds nothing left to update.
#
# Usage:
#   ./scripts/backfill-keycloak-sub.sh            # dry run (default): prints per-column match counts
#   ./scripts/backfill-keycloak-sub.sh --apply    # perform the updates in a single transaction per DB
#
# Requires: the mysql container running, MYSQL_ROOT_PASSWORD in nexus-infra/.env.

set -euo pipefail

cd "$(dirname "$0")/.."

if [[ ! -f .env ]]; then
  echo "ERROR: nexus-infra/.env not found (need MYSQL_ROOT_PASSWORD)" >&2
  exit 1
fi
# Don't source .env — generated secrets may contain characters that are shell
# syntax (compose parses the file literally, a shell does not). Extract only
# the one variable this script needs, tolerating optional surrounding quotes.
MYSQL_ROOT_PASSWORD=$(grep -m1 '^MYSQL_ROOT_PASSWORD=' .env | cut -d= -f2-)
MYSQL_ROOT_PASSWORD=${MYSQL_ROOT_PASSWORD#[\"\']}
MYSQL_ROOT_PASSWORD=${MYSQL_ROOT_PASSWORD%[\"\']}
if [[ -z "$MYSQL_ROOT_PASSWORD" ]]; then
  echo "ERROR: MYSQL_ROOT_PASSWORD not set in nexus-infra/.env" >&2
  exit 1
fi

MODE="${1:-dry-run}"
if [[ "$MODE" != "dry-run" && "$MODE" != "--apply" ]]; then
  echo "Usage: $0 [--apply]" >&2
  exit 1
fi

# db table column — every user-ID column across the service databases.
COLUMNS=(
  "nexus_files folders owner_user_id"
  "nexus_files files owner_user_id"
  "nexus_sharing shares owner_user_id"
  "nexus_sharing shares grantee_user_id"
  "nexus_sharing public_links owner_user_id"
  "nexus_notifications Notification recipientId"
  "nexus_notifications Notification senderId"
  "nexus_notifications UserChannelSetting userId"
  "nexus_notifications WebPushSubscription userId"
  "nexus_devices devices owner_user_id"
  "nexus_plants rooms owner_user_id"
  "nexus_plants plants owner_user_id"
)

run_sql() {
  docker exec -i mysql mysql -u root -p"${MYSQL_ROOT_PASSWORD}" --batch --skip-column-names "$@"
}

echo "Building old-UUID -> Keycloak-sub mapping from nexus_user.user ..."
MAPPING_COUNT=$(run_sql <<'SQL'
SELECT COUNT(*) FROM nexus_user.user;
SQL
)
echo "Mapping rows available: ${MAPPING_COUNT}"

TOTAL=0
for entry in "${COLUMNS[@]}"; do
  read -r DB TABLE COLUMN <<< "$entry"

  COUNT=$(run_sql <<SQL
SELECT COUNT(*)
FROM \`${DB}\`.\`${TABLE}\` t
JOIN nexus_user.user u ON t.\`${COLUMN}\` = BIN_TO_UUID(u.id);
SQL
)
  TOTAL=$((TOTAL + COUNT))
  printf '%-22s %-22s %-18s %s rows to rewrite\n' "$DB" "$TABLE" "$COLUMN" "$COUNT"

  if [[ "$MODE" == "--apply" && "$COUNT" -gt 0 ]]; then
    run_sql <<SQL
START TRANSACTION;
UPDATE \`${DB}\`.\`${TABLE}\` t
JOIN nexus_user.user u ON t.\`${COLUMN}\` = BIN_TO_UUID(u.id)
SET t.\`${COLUMN}\` = u.idp_id;
COMMIT;
SQL
    echo "  -> updated"
  fi
done

echo
if [[ "$MODE" == "--apply" ]]; then
  echo "Backfill applied (${TOTAL} rows). Re-run without --apply to verify 0 rows remain."
else
  echo "Dry run complete (${TOTAL} rows would be rewritten). Run with --apply to perform the backfill."
fi
