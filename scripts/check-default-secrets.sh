#!/usr/bin/env bash
# Reports every credential still at a value published in this repo (TKT-119).
#
# Read-only: it only tries to log in with the known defaults and compares .env
# values, and it prints names, never values. Run it on the VPS from the
# nexus-infra directory (`make check-default-secrets`). Exit code 1 means at
# least one default is in use; rotate it and update the matching .env files.
# Exit code 2 means a live check could not run (a container is down, or no
# docker access): the result is incomplete, never "clean".
#
# Checked live, because a credential is fixed when it is first created and a
# later .env change doesn't touch it:
#   - each service's MySQL user, against the password init-services.sh used
#     to fall back to (five services never got theirs passed in);
#   - MySQL root, Keycloak's master admin, Grafana's admin and RabbitMQ's
#     admin, against the .env.example values.
# Checked in the files: every secret-looking key of nexus-infra/.env and of
# each sibling service's .env (../nexus-*/.env) that equals its .env.example
# value or the old compose default, or is empty.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

found=0
skipped=0
report() {
  echo "DEFAULT IN USE: $1"
  found=1
}

value_of() { # <file> <key>: the value, without surrounding quotes
  sed -n "s/^$2=//p" "$1" | tail -1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}

# A failed `docker exec` must not read as "login rejected": that would turn a
# stopped container into a clean result.
running() { # <container>
  if [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = "true" ]; then
    return 0
  fi
  echo "SKIPPED: $1 is not running (or docker is not accessible); its checks did not run"
  skipped=1
  return 1
}

example() { value_of .env.example "$1"; }

# --- live: MySQL root and service users -----------------------------------------
if running mysql; then
  # Over the socket: root@localhost is the only root since TKT-136.
  if docker exec mysql mysql -u root -p"$(example MYSQL_ROOT_PASSWORD)" \
    -e "SELECT 1" >/dev/null 2>&1; then
    report "MySQL root password (MYSQL_ROOT_PASSWORD; ALTER USER 'root'@'localhost')"
  fi
  for svc in user files sharing notifications todos vacations realtime meals mcp; do
    if docker exec mysql mysql -h 127.0.0.1 -u "nexus_${svc}_user" \
      -p"nexus_${svc}_pw" -e "SELECT 1" >/dev/null 2>&1; then
      report "MySQL user nexus_${svc}_user (NEXUS_${svc^^}_DB_PW and the service's .env)"
    fi
  done
fi

# --- live: Keycloak master admin -------------------------------------------------
if running keycloak; then
  # kcadm needs a config file to log in; a throwaway one, removed right after.
  if docker exec keycloak sh -c '
      cfg=$(mktemp)
      /opt/keycloak/bin/kcadm.sh config credentials --config "$cfg" \
        --server http://localhost:8080 --realm master \
        --user "$1" --password "$2" >/dev/null 2>&1
      rc=$?; rm -f "$cfg"; exit $rc' _ \
      "$(example KEYCLOAK_ADMIN)" "$(example KEYCLOAK_ADMIN_PASSWORD)"; then
    report "Keycloak master admin password (KEYCLOAK_ADMIN_PASSWORD; change it in Keycloak too, it is stored there)"
  fi
fi

# --- live: Grafana and RabbitMQ admins -------------------------------------------
if running grafana && docker exec grafana sh -c \
  'wget -qO- --header "Authorization: Basic YWRtaW46YWRtaW4=" http://127.0.0.1:3000/api/user' \
  >/dev/null 2>&1; then
  report "Grafana admin password (GRAFANA_ADMIN_PASSWORD; change it in Grafana too, it is stored there)"
fi
if running rabbitmq && docker exec rabbitmq rabbitmqctl -q authenticate_user \
  admin "$(example RABBITMQ_ADMIN_PASSWORD)" >/dev/null 2>&1; then
  report "RabbitMQ admin password (RABBITMQ_ADMIN_PASSWORD)"
fi

# --- files: .env values equal to a published one -------------------------------
# Old compose defaults that .env.example doesn't list.
declare -A old_defaults=(
  [OAUTH2_PROXY_CLIENT_SECRET]="oauth2-proxy-secret"
  [GRAFANA_ADMIN_PASSWORD]="admin"
  [APP_SECRET]="dev-secret"
  [KEYCLOAK_ADMIN_CLIENT_SECRET]="nexus-user-admin-secret"
)

check_env() { # <env file> <example file>
  local env="$1" example="$2" key value
  [ -f "$env" ] || return 0
  for key in $(grep -oE '^[A-Z0-9_]*(PASSWORD|SECRET|_PW|_TOKEN|AUTHKEY|PRIVATE_KEY)=' "$env" | tr -d = | sort -u); do
    value=$(value_of "$env" "$key")
    if [ -z "$value" ]; then
      report "$key is empty in $env"
    elif [ -f "$example" ] && [ "$value" = "$(value_of "$example" "$key")" ]; then
      report "$key in $env equals the .env.example value"
    elif [ "${old_defaults[$key]:-}" = "$value" ]; then
      report "$key in $env equals the old compose default"
    fi
  done
}

check_env .env .env.example
for dir in ../nexus-*/; do
  [ "$dir" = "../nexus-infra/" ] && continue
  check_env "${dir}.env" "${dir}.env.example"
done

if [ "$skipped" -eq 1 ]; then
  exit 2
fi
if [ "$found" -eq 0 ]; then
  echo "No default credentials found."
fi
exit "$found"
