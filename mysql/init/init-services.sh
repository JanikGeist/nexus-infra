#!/bin/bash
set -e

mysql -u root -p"$MYSQL_ROOT_PASSWORD" <<-EOSQL
CREATE DATABASE IF NOT EXISTS \`nexus_user\`;
CREATE USER IF NOT EXISTS 'nexus_user_user'@'%' IDENTIFIED BY '${NEXUS_USER_DB_PW:?NEXUS_USER_DB_PW is not set}';
GRANT ALL PRIVILEGES ON \`nexus_user\`.* TO 'nexus_user_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_files\`;
CREATE USER IF NOT EXISTS 'nexus_files_user'@'%' IDENTIFIED BY '${NEXUS_FILES_DB_PW:?NEXUS_FILES_DB_PW is not set}';
GRANT ALL PRIVILEGES ON \`nexus_files\`.* TO 'nexus_files_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_sharing\`;
CREATE USER IF NOT EXISTS 'nexus_sharing_user'@'%' IDENTIFIED BY '${NEXUS_SHARING_DB_PW:?NEXUS_SHARING_DB_PW is not set}';
GRANT ALL PRIVILEGES ON \`nexus_sharing\`.* TO 'nexus_sharing_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_notifications\`;
CREATE USER IF NOT EXISTS 'nexus_notifications_user'@'%' IDENTIFIED BY '${NEXUS_NOTIFICATIONS_DB_PW:?NEXUS_NOTIFICATIONS_DB_PW is not set}';
GRANT ALL PRIVILEGES ON \`nexus_notifications\`.* TO 'nexus_notifications_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_todos\`;
CREATE USER IF NOT EXISTS 'nexus_todos_user'@'%' IDENTIFIED BY '${NEXUS_TODOS_DB_PW:?NEXUS_TODOS_DB_PW is not set}';
GRANT ALL PRIVILEGES ON \`nexus_todos\`.* TO 'nexus_todos_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_vacations\`;
CREATE USER IF NOT EXISTS 'nexus_vacations_user'@'%' IDENTIFIED BY '${NEXUS_VACATIONS_DB_PW:?NEXUS_VACATIONS_DB_PW is not set}';
GRANT ALL PRIVILEGES ON \`nexus_vacations\`.* TO 'nexus_vacations_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_realtime\`;
CREATE USER IF NOT EXISTS 'nexus_realtime_user'@'%' IDENTIFIED BY '${NEXUS_REALTIME_DB_PW:?NEXUS_REALTIME_DB_PW is not set}';
GRANT ALL PRIVILEGES ON \`nexus_realtime\`.* TO 'nexus_realtime_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_meals\`;
CREATE USER IF NOT EXISTS 'nexus_meals_user'@'%' IDENTIFIED BY '${NEXUS_MEALS_DB_PW:?NEXUS_MEALS_DB_PW is not set}';
GRANT ALL PRIVILEGES ON \`nexus_meals\`.* TO 'nexus_meals_user'@'%';

CREATE DATABASE IF NOT EXISTS \`nexus_mcp\`;
CREATE USER IF NOT EXISTS 'nexus_mcp_user'@'%' IDENTIFIED BY '${NEXUS_MCP_DB_PW:?NEXUS_MCP_DB_PW is not set}';
GRANT ALL PRIVILEGES ON \`nexus_mcp\`.* TO 'nexus_mcp_user'@'%';

FLUSH PRIVILEGES;
EOSQL
