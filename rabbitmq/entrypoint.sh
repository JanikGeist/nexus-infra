#!/bin/sh
# Starts RabbitMQ, then applies the broker users from the environment.
#
# Definitions files can only carry password hashes, so the users live here
# instead of in definitions.json: every start re-applies them from .env, which
# keeps the broker in step with the secrets on each `docker compose up -d`.
#
#   entrypoint.sh           start the broker, then apply users (container CMD)
#   entrypoint.sh users     apply users against the running broker (make rabbitmq-users)
set -eu

VHOST=nexus

# Short service names: the broker user, the AMQP user_id a service stamps on
# its messages, and the prefix of its queues (<service>.<purpose>) and of the
# events it may publish (<service>.<aggregate>.<event>).
SERVICES="user files sharing notifications todos meals realtime vacations mcp"

log() { echo "[rabbitmq-users] $*"; }

# rabbitmqctl as the broker's own user: run as root before the server is up,
# it would create the Erlang cookie owned by root and the server can't read it.
ctl() {
  if [ "$(id -u)" = 0 ]; then
    su-exec rabbitmq rabbitmqctl "$@"
  else
    rabbitmqctl "$@"
  fi
}

upsert_user() {
  name="$1"
  password="$2"
  if ctl -q list_users --no-table-headers | cut -f1 | grep -qx "$name"; then
    ctl -q change_password "$name" "$password" >/dev/null
  else
    ctl -q add_user "$name" "$password" >/dev/null
  fi
}

apply_users() {
  if [ -z "${RABBITMQ_ADMIN_PASSWORD:-}" ]; then
    log "ERROR: RABBITMQ_ADMIN_PASSWORD is not set; no admin user"
  else
    upsert_user admin "$RABBITMQ_ADMIN_PASSWORD"
    ctl -q set_user_tags admin administrator >/dev/null
    ctl -q set_permissions -p "$VHOST" admin '.*' '.*' '.*' >/dev/null
    log "admin applied"
  fi

  for svc in $SERVICES; do
    var="RABBITMQ_$(echo "$svc" | tr '[:lower:]' '[:upper:]')_PASSWORD"
    eval "password=\${$var:-}"
    if [ -z "$password" ]; then
      log "WARN: $var is not set; skipping $svc"
      continue
    fi
    upsert_user "$svc" "$password"
    ctl -q set_user_tags "$svc" >/dev/null
    # configure: declare only its own queues (<svc>.<purpose> and <svc>.<purpose>.dlq)
    # write:     publish to the shared exchanges, bind its own queues; nexus.dlx
    #            because declaring a queue with x-dead-letter-exchange needs it
    # read:      bind from the shared exchanges, consume its own queues
    ctl -q set_permissions -p "$VHOST" "$svc" \
      "^$svc\\..*" \
      "^(nexus\\.events|nexus\\.commands|nexus\\.dlx|$svc\\..*)\$" \
      "^(nexus\\.events|nexus\\.commands|nexus\\.dlx|$svc\\..*)\$" >/dev/null
    # Events are published only in the service's own namespace, and a service
    # can only dead-letter into its own parking queues (<svc>.<purpose>.dlq,
    # bound by x-dead-letter-routing-key = <svc>.<purpose>).
    ctl -q set_topic_permissions -p "$VHOST" "$svc" nexus.events "^$svc\\." ".*" >/dev/null
    ctl -q set_topic_permissions -p "$VHOST" "$svc" nexus.dlx "^$svc\\." ".*" >/dev/null
    log "$svc applied"
  done
}

if [ "${1:-}" = "users" ]; then
  apply_users
  exit 0
fi

docker-entrypoint.sh rabbitmq-server &
pid=$!
trap 'kill -TERM "$pid" 2>/dev/null' TERM INT

# await_startup fails at once while the node isn't reachable yet, so retry it.
started=false
for _ in $(seq 1 60); do
  if ctl -q await_startup >/dev/null 2>&1; then
    started=true
    break
  fi
  kill -0 "$pid" 2>/dev/null || break
  sleep 2
done
if $started; then
  apply_users || log "ERROR: applying users failed"
else
  log "ERROR: broker did not start; users not applied"
fi

# wait returns early when a signal arrives; wait again for the clean shutdown.
status=0
wait "$pid" || status=$?
if kill -0 "$pid" 2>/dev/null; then
  status=0
  wait "$pid" || status=$?
fi
exit "$status"
