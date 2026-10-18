#!/bin/bash
# Fresh volume only: the databases and users of Keycloak and every service, from
# the same SQL `make mysql-grants` applies to an existing volume (TKT-136).
set -euo pipefail

/opt/nexus/grants.sh | mysql -u root -p"$MYSQL_ROOT_PASSWORD"
