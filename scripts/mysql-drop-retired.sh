#!/usr/bin/env bash
# One-off cleanup (TKT-136): drops the schemas and users of the retired
# services nexus-auth, nexus-devices and nexus-plants, and `nexus_sharing`, the
# user nexus-sharing logged in with before it moved to `nexus_sharing_user`.
# Irreversible: take a dump first (scripts/backup.sh); it is the only copy
# afterwards. Needs --yes, and refuses while `nexus_sharing` is still connected.
#
# Environment (from nexus-infra/.env): MYSQL_ROOT_PASSWORD
set -euo pipefail

: "${MYSQL_ROOT_PASSWORD:?}"
if [ "${1:-}" != "--yes" ]; then
  echo "Drops nexus_auth, nexus_devices, nexus_plants, their users and the legacy nexus_sharing user. Take a dump first, then: $0 --yes" >&2
  exit 1
fi

legacy=$(docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql mysql -u root -N -e \
  "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'nexus_sharing'")
if [ "$legacy" != "0" ]; then
  echo "nexus_sharing is still connected: point nexus-sharing's DATABASE_URL at nexus_sharing_user and restart it first" >&2
  exit 1
fi

docker exec -i -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql mysql -u root <<'SQL'
DROP DATABASE IF EXISTS `nexus_auth`;
DROP DATABASE IF EXISTS `nexus_devices`;
DROP DATABASE IF EXISTS `nexus_plants`;
DROP USER IF EXISTS 'nexus_auth_user'@'%', 'nexus_devices_user'@'%', 'nexus_plants_user'@'%',
  'nexus_sharing'@'%';
SQL
echo "[mysql-drop-retired] dropped nexus_auth, nexus_devices, nexus_plants, their users and nexus_sharing"
