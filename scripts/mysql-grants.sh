#!/usr/bin/env bash
# Applies mysql/grants.sh to the running MySQL (`make mysql-grants`, TKT-136):
# each service's user gets its password from .env and only its own schema, and
# root@'%' is dropped. Idempotent; run it after adding a service, after
# rotating a DB password in .env, and before upgrading MySQL (it moves every
# user off mysql_native_password, which 8.4 no longer loads).
#
# Environment (from nexus-infra/.env): MYSQL_ROOT_PASSWORD and what
# mysql/grants.sh reads.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${MYSQL_ROOT_PASSWORD:?}"

sql=$(./mysql/grants.sh)
# Over the socket as root@localhost, the only root left afterwards.
docker exec -i -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql mysql -u root <<<"$sql"

# Every account and its plugin; one this setup doesn't create is flagged, so a
# leftover or hand-made user shows up on every run (nothing is changed).
managed=" $(./mysql/grants.sh --accounts | tr '\n' ' ') "
docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql mysql -u root -N -e "
  SELECT user, host, plugin FROM mysql.user
  WHERE user NOT IN ('mysql.infoschema', 'mysql.session', 'mysql.sys')
  ORDER BY user, host" |
  while IFS=$'\t' read -r user host plugin; do
    if [[ $managed == *" $user@$host "* ]]; then
      echo "[mysql-grants] $user@$host ($plugin)"
    else
      echo "[mysql-grants] UNMANAGED: $user@$host ($plugin)"
    fi
  done
