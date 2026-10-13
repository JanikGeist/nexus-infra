#!/usr/bin/env bash
# One-off cleanup (TKT-136): drops the schemas and users of the retired
# services nexus-auth, nexus-devices and nexus-plants. Irreversible: take a dump
# first (scripts/backup.sh); it is the only copy afterwards. Needs --yes.
#
# Environment (from nexus-infra/.env): MYSQL_ROOT_PASSWORD
set -euo pipefail

: "${MYSQL_ROOT_PASSWORD:?}"
if [ "${1:-}" != "--yes" ]; then
  echo "Drops nexus_auth, nexus_devices, nexus_plants and their users. Take a dump first, then: $0 --yes" >&2
  exit 1
fi

docker exec -i -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql mysql -u root <<'SQL'
DROP DATABASE IF EXISTS `nexus_auth`;
DROP DATABASE IF EXISTS `nexus_devices`;
DROP DATABASE IF EXISTS `nexus_plants`;
DROP USER IF EXISTS 'nexus_auth_user'@'%', 'nexus_devices_user'@'%', 'nexus_plants_user'@'%';
SQL
echo "[mysql-drop-retired] dropped nexus_auth, nexus_devices, nexus_plants and their users"
