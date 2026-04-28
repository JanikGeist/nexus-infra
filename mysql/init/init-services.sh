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

CREATE DATABASE IF NOT EXISTS \`nexus_sharing\`;
CREATE USER IF NOT EXISTS 'nexus_sharing_user'@'%' IDENTIFIED BY '${NEXUS_SHARING_DB_PW:-nexus_sharing_pw}';
GRANT ALL PRIVILEGES ON \`nexus_sharing\`.* TO 'nexus_sharing_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_notifications\`;
CREATE USER IF NOT EXISTS 'nexus_notifications_user'@'%' IDENTIFIED BY '${NEXUS_NOTIFICATIONS_DB_PW:-nexus_notifications_pw}';
GRANT ALL PRIVILEGES ON \`nexus_notifications\`.* TO 'nexus_notifications_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_devices\`;
CREATE USER IF NOT EXISTS 'nexus_devices_user'@'%' IDENTIFIED BY '${NEXUS_DEVICES_DB_PW:-nexus_devices_pw}';
GRANT ALL PRIVILEGES ON \`nexus_devices\`.* TO 'nexus_devices_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_plants\`;
CREATE USER IF NOT EXISTS 'nexus_plants_user'@'%' IDENTIFIED BY '${NEXUS_PLANTS_DB_PW:-nexus_plants_pw}';
GRANT ALL PRIVILEGES ON \`nexus_plants\`.* TO 'nexus_plants_user'@'%';

FLUSH PRIVILEGES;
EOSQL
