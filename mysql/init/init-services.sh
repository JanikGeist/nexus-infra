#!/bin/bash
set -e

mysql -u root -p"$MYSQL_ROOT_PASSWORD" <<-EOSQL
CREATE DATABASE IF NOT EXISTS \`nexus_auth\`;
CREATE USER IF NOT EXISTS 'nexus_auth_user'@'%' IDENTIFIED BY '${NEXUS_AUTH_DB_PW:-nexus_auth_pw}';
GRANT ALL PRIVILEGES ON \`nexus_auth\`.* TO 'nexus_auth_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_user\`;
CREATE USER IF NOT EXISTS 'nexus_user_user'@'%' IDENTIFIED BY '${NEXUS_USER_DB_PW:-nexus_user_pw}';
GRANT ALL PRIVILEGES ON \`nexus_user\`.* TO 'nexus_user_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_files\`;
CREATE USER IF NOT EXISTS 'nexus_files_user'@'%' IDENTIFIED BY '${NEXUS_FILES_DB_PW:-nexus_files_pw}';
GRANT ALL PRIVILEGES ON \`nexus_files\`.* TO 'nexus_files_user'@'%';

FLUSH PRIVILEGES;
EOSQL
