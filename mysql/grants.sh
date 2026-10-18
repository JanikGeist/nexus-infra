#!/usr/bin/env bash
# Prints the SQL that gives every service exactly its own schema (TKT-136):
# one database and one user per service (Keycloak included), with the data
# rights plus the DDL its migrations run (Prisma, Doctrine, Liquibase), on that
# schema only. Nothing global, no GRANT OPTION.
#
# Idempotent: it resets each user's password, plugin and grants to exactly
# these, so it also repairs a user created by an older init script. The
# password is set WITH caching_sha2_password explicitly, because MySQL 8.4 no
# longer loads mysql_native_password and an older user may still use it.
# root keeps only root@localhost (socket inside the container): root@'%' is
# dropped, unless MYSQL_ROOT_HOST is `%` (dev only, for `prisma migrate dev`
# from the host).
#
# Two runners share this file: mysql/init/init-services.sh on a fresh volume
# (inside the container) and scripts/mysql-grants.sh (`make mysql-grants`) on
# an existing one. The mcp-gate's column-level user has its own script
# (scripts/mysql-mcp-gate.sh) and is not touched here.
#
# With --accounts it prints the accounts it manages instead (user@host, one per
# line), so scripts/mysql-grants.sh can flag every other one.
#
# Environment: KEYCLOAK_DB, KEYCLOAK_USER, KEYCLOAK_PW, NEXUS_<SVC>_DB_PW and
# optionally MYSQL_ROOT_HOST.
set -euo pipefail

SERVICES=(user files sharing notifications todos vacations realtime meals mcp)

if [ "${1:-}" = "--accounts" ]; then
  echo "root@localhost"
  if [ "${MYSQL_ROOT_HOST:-localhost}" = "%" ]; then echo "root@%"; fi
  echo "${KEYCLOAK_USER:?set KEYCLOAK_USER in .env}@%"
  for svc in "${SERVICES[@]}"; do echo "nexus_${svc}_user@%"; done
  echo "nexus_mcp_gate@%" # scripts/mysql-mcp-gate.sh
  exit 0
fi

# Data plus the DDL the migration tools issue: tables, columns, indexes and
# foreign keys. No views, routines, triggers, events or temporary tables;
# none of the migrations use them.
PRIVILEGES="SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, REFERENCES"

sql_string() { # <value>: as a single-quoted SQL literal
  # Backslash first: MySQL reads it as an escape inside a literal.
  local v=${1//\\/\\\\}
  printf "'%s'" "${v//\'/\'\'}"
}

account() { # <database> <user> <password>
  local db=$1 user=$2 pw
  pw=$(sql_string "$3")
  cat <<SQL
CREATE DATABASE IF NOT EXISTS \`$db\`;
CREATE USER IF NOT EXISTS '$user'@'%' IDENTIFIED WITH caching_sha2_password BY $pw;
ALTER USER '$user'@'%' IDENTIFIED WITH caching_sha2_password BY $pw;
REVOKE ALL PRIVILEGES, GRANT OPTION FROM '$user'@'%';
GRANT $PRIVILEGES ON \`$db\`.* TO '$user'@'%';
SQL
}

: "${KEYCLOAK_DB:?set KEYCLOAK_DB in .env}" "${KEYCLOAK_USER:?set KEYCLOAK_USER in .env}"
account "$KEYCLOAK_DB" "$KEYCLOAK_USER" "${KEYCLOAK_PW:?set KEYCLOAK_PW in .env}"

for svc in "${SERVICES[@]}"; do
  var="NEXUS_${svc^^}_DB_PW"
  account "nexus_$svc" "nexus_${svc}_user" "${!var:?set $var in .env}"
done

if [ "${MYSQL_ROOT_HOST:-localhost}" = "%" ]; then
  exit 0
fi

# Only drop the remote root once the local one is there, so a mistake here
# can't lock root out.
cat <<'SQL'
SET @has_local_root = (SELECT COUNT(*) FROM mysql.user WHERE user = 'root' AND host = 'localhost');
SET @drop_remote_root = IF(@has_local_root = 1, "DROP USER IF EXISTS 'root'@'%'", 'DO 0');
PREPARE drop_remote_root FROM @drop_remote_root;
EXECUTE drop_remote_root;
DEALLOCATE PREPARE drop_remote_root;
SQL
