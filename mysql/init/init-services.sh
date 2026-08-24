#!/bin/bash
set -e

mysql -u root -p"$MYSQL_ROOT_PASSWORD" <<-EOSQL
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

CREATE DATABASE IF NOT EXISTS \`nexus_todos\`;
CREATE USER IF NOT EXISTS 'nexus_todos_user'@'%' IDENTIFIED BY '${NEXUS_TODOS_DB_PW:-nexus_todos_pw}';
GRANT ALL PRIVILEGES ON \`nexus_todos\`.* TO 'nexus_todos_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_vacations\`;
CREATE USER IF NOT EXISTS 'nexus_vacations_user'@'%' IDENTIFIED BY '${NEXUS_VACATIONS_DB_PW:-nexus_vacations_pw}';
GRANT ALL PRIVILEGES ON \`nexus_vacations\`.* TO 'nexus_vacations_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_realtime\`;
CREATE USER IF NOT EXISTS 'nexus_realtime_user'@'%' IDENTIFIED BY '${NEXUS_REALTIME_DB_PW:-nexus_realtime_pw}';
GRANT ALL PRIVILEGES ON \`nexus_realtime\`.* TO 'nexus_realtime_user'@'%';

FLUSH PRIVILEGES;
EOSQL
