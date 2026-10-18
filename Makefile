.PHONY: start stop logs seed-dev rabbitmq-users keycloak-mcp keycloak-admin-access keycloak-api-audience check-default-secrets volume-owners networks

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
