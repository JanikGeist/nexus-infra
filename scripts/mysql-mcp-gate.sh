#!/usr/bin/env bash
# MySQL user of nexus-mcp's mcp-gate (TKT-130): it reads the approvals table and
# may set only gate_consumed_at, the mark that it let an approved request
# through. Column grants need the table, so run it after the nexus-mcp deploy
# whose migration adds those columns (`make mysql-mcp-gate`). Idempotent: it
# also resets the password and the grants to exactly these.
#
# Environment (from nexus-infra/.env): MYSQL_ROOT_PASSWORD, NEXUS_MCP_GATE_DB_PW
set -euo pipefail

: "${MYSQL_ROOT_PASSWORD:?}" "${NEXUS_MCP_GATE_DB_PW:?set NEXUS_MCP_GATE_DB_PW in .env}"
# SQL string literal: escape backslashes (MySQL reads them as escapes), then
# double every single quote.
pw=${NEXUS_MCP_GATE_DB_PW//\\/\\\\}
pw=${pw//\'/\'\'}

docker exec -i -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql mysql -u root <<SQL
CREATE USER IF NOT EXISTS 'nexus_mcp_gate'@'%' IDENTIFIED BY '$pw';
ALTER USER 'nexus_mcp_gate'@'%' IDENTIFIED BY '$pw';
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'nexus_mcp_gate'@'%';
GRANT SELECT (id, user_id, status, request_hash, used_at, gate_consumed_at)
  ON \`nexus_mcp\`.\`approvals\` TO 'nexus_mcp_gate'@'%';
GRANT UPDATE (gate_consumed_at) ON \`nexus_mcp\`.\`approvals\` TO 'nexus_mcp_gate'@'%';
SQL
echo "[mysql-mcp-gate] nexus_mcp_gate: SELECT on approvals (6 columns), UPDATE of gate_consumed_at"
