.PHONY: start stop logs seed-dev rabbitmq-users keycloak-mcp keycloak-services keycloak-service-secret backup mysql-grants mysql-drop-retired mysql-mcp-gate keycloak-admin-access keycloak-api-audience check-default-secrets volume-owners networks test-release test-backup backup-init backup-snapshots backup-check restore

start: networks
	docker compose up -d

# The Docker networks shared with the app repos (nexus-edge, one backend per
# app; TKT-126). Every repo's compose file needs them; idempotent.
networks:
	@./scripts/networks.sh

stop:
	docker compose down

logs:
	docker compose logs -f

# Import dev test users (admin/admin and user/user) into the running Keycloak.
# Reads KEYCLOAK_ADMIN / KEYCLOAK_ADMIN_PASSWORD from .env.
seed-dev:
	@set -a && . ./.env && set +a && \
	docker cp keycloak/seeds/realm-nexus-dev-users.json keycloak:/tmp/dev-users.json && \
	docker exec keycloak /opt/keycloak/bin/kcadm.sh config credentials \
	    --server http://localhost:8080 --realm master \
	    --user "$$KEYCLOAK_ADMIN" --password "$$KEYCLOAK_ADMIN_PASSWORD" && \
	docker exec keycloak /opt/keycloak/bin/kcadm.sh create partialImport \
	    -r nexus -s ifResourceExists=SKIP -f /tmp/dev-users.json && \
	docker exec keycloak rm /tmp/dev-users.json && \
	echo "Dev users imported."

# Re-apply the RabbitMQ users and permissions from .env to the running broker
# (also done automatically on every container start).
rabbitmq-users:
	@set -a && . ./.env && set +a && \
	docker exec \
	    $$(env | grep -o '^RABBITMQ_[A-Z]*_PASSWORD' | sed 's/^/-e /') \
	    rabbitmq /etc/rabbitmq/entrypoint.sh users

# Configure realm nexus for the AI connector (nexus-mcp): scope nexus:read, the
# CIMD client policy, nexus-mcp's client and session limits. Idempotent; reads
# MCP_* and KEYCLOAK_ADMIN* from .env. Needs the cimd + resource-indicators features.
keycloak-mcp:
	@set -a && . ./.env && set +a && ./keycloak/scripts/mcp-realm.sh

# Service-to-service tokens (TKT-125): one Keycloak client per service, who may
# call whom, and which services may act as the user (token exchange). Idempotent;
# run after keycloak-mcp and after every change in the script. Prints the secret
# of a newly created client once: it goes into that service's .env (OIDC_CLIENT_SECRET).
keycloak-services:
	@set -a && . ./.env && set +a && ./keycloak/scripts/services-realm.sh

# Prints one service's client secret again: make keycloak-service-secret SERVICE=nexus-files
keycloak-service-secret:
	@test -n "$(SERVICE)" || { echo "usage: make keycloak-service-secret SERVICE=<nexus-...>" >&2; exit 1; }
	@set -a && . ./.env && set +a && \
	  docker exec keycloak /opt/keycloak/bin/kcadm.sh config credentials --server http://localhost:8080 \
	    --realm master --user "$$KEYCLOAK_ADMIN" --password "$$KEYCLOAK_ADMIN_PASSWORD" >/dev/null 2>&1 && \
	  id=$$(docker exec keycloak /opt/keycloak/bin/kcadm.sh get clients -r nexus -q clientId=$(SERVICE) --fields id,clientId | \
	    python3 -c 'import json,sys; print(next((c["id"] for c in json.load(sys.stdin) if c["clientId"]==sys.argv[1]), ""))' $(SERVICE)) && \
	  test -n "$$id" || { echo "no client $(SERVICE): run make keycloak-services" >&2; exit 1; } && \
	  docker exec keycloak /opt/keycloak/bin/kcadm.sh get clients/$$id/client-secret -r nexus | \
	    python3 -c 'import json,sys; print(json.load(sys.stdin)["value"])'

# MySQL dump plus RabbitMQ definitions to $$BACKUP_DIR (default ~/nexus-backups),
# 7 days kept. Exits 1 and keeps the old backups when the dump fails.
backup:
	@./scripts/backup.sh

# The encrypted restic repository of `make backup` (TKT-140): create it once,
# list or verify its snapshots, and restore one (SNAPSHOT=<id>, default latest;
# YES=--yes to really do it, otherwise a dry run).
backup-init:
	@./scripts/backup-admin.sh init

backup-snapshots:
	@./scripts/backup-admin.sh snapshots

backup-check:
	@./scripts/backup-admin.sh check

restore:
	@./scripts/restore.sh --snapshot $(or $(SNAPSHOT),latest) $(YES)

# Every service's MySQL user: its password from .env, rights on its own schema
# only; drops root@'%' (TKT-136). Idempotent; also run before a MySQL upgrade.
mysql-grants:
	@set -a && . ./.env && set +a && ./scripts/mysql-grants.sh

# One-off: drops the retired services' schemas and users. Irreversible, so it
# asks for the flag itself: take a dump first, then `make mysql-drop-retired YES=--yes`.
mysql-drop-retired:
	@set -a && . ./.env && set +a && ./scripts/mysql-drop-retired.sh $(YES)

# MySQL user of nexus-mcp's mcp-gate (TKT-130): reads approvals, may only mark
# one as passed. Idempotent; run after the nexus-mcp deploy that adds the columns.
mysql-mcp-gate:
	@set -a && . ./.env && set +a && ./scripts/mysql-mcp-gate.sh

# Master realm (admin sign-in) onto the Tailscale admin URL (TKT-118). Idempotent;
# run after a deploy that changes NEXUS_KEYCLOAK_ADMIN_URL. Reads KEYCLOAK_ADMIN*
# and NEXUS_KEYCLOAK_ADMIN_URL from .env; unset clears it (dev).
keycloak-admin-access:
	@set -a && . ./.env && set +a && ./keycloak/scripts/admin-access.sh

# Audience nexus-api on browser-session access tokens (TKT-126): every service
# requires it. Idempotent; run once per realm, at least 5 min before the first
# service that requires the token goes live.
keycloak-api-audience:
	@set -a && . ./.env && set +a && ./keycloak/scripts/api-audience.sh

# Read-only: reports credentials still at a value published in this repo (TKT-119).
check-default-secrets:
	@./scripts/check-default-secrets.sh

# Hands the data volumes of redis, rabbitmq, ntfy, minio and mysql to the
# non-root users they run as since TKT-132, then starts the stack. Two passes:
# on a fresh install MinIO's and ntfy's new volumes are created root-owned by
# the first up -d (their images have no such directory), and the second pass
# fixes them. The deploy runs the script once before its up -d; idempotent.
volume-owners: networks
	@./scripts/volume-owners.sh
	docker compose up -d
	@./scripts/volume-owners.sh
	docker compose up -d

# scripts/release.sh (releases a service by image digest, TKT-139) against a fake docker.
test-release:
	@./tests/release-test.sh

# scripts/backup.sh and restore.sh (TKT-140) against a fake docker.
test-backup:
	@./tests/backup-test.sh
