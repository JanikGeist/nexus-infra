# nexus-infra
Local infra stack for Nexus: Traefik routing, MySQL, Keycloak, and ForwardAuth plumbing.

## Prereqs
- Docker with Compose v2.
- Sibling repos present for `../nexus-core` and `../nexus-frontend` if you want those built.

## Quickstart
1) Copy envs: `cp .env.example .env` and tweak values (DB creds, HMAC secret, issuer/audience).
2) Start the stack: `docker compose up -d` (or `docker compose up -d traefik mysql keycloak whoami` to skip app builds).
3) Watch logs if needed: `docker compose logs -f traefik`.

Exposed hostnames (via Traefik):
- `traefik.localhost` → Traefik dashboard
- `core.localhost` → nexus-core (ForwardAuth enabled)
- `frontend.localhost` → Nuxt dev server
- `whoami.localhost` → Traefik whoami test service

TLS is pre-wired with a `websecure` entrypoint in configs but left disabled until certs are mounted.

## Smoke checks
- Dashboard: open `http://traefik.localhost`.
- Whoami: `curl http://whoami.localhost` should respond with container info.
- Header hygiene (spoofed headers stripped on both request/response):
  ```bash
  curl -i -H "X-User-Id: spoofed" http://whoami.localhost
  ```
  Response should **not** include any `X-User-*` headers.

## Keycloak seed (realm `nexus`)
- Admin console: `http://localhost:8082` (user/pass from `.env`: `KEYCLOAK_ADMIN`/`KEYCLOAK_ADMIN_PASSWORD`; defaults `admin`/`admin`). Compose passes them as `KC_BOOTSTRAP_ADMIN_*`, which only create the master admin on an empty database.
- Seeded users: `admin` / password `admin` (roles: ROLE_ADMIN, ROLE_USER), `user` / password `user` (role: ROLE_USER).
- Clients:
  - `nexus-frontend` (public PKCE): redirect URIs `http://frontend.localhost/login-callback`, `http://localhost:3000/login-callback`; web origins `http://frontend.localhost`, `http://localhost:3000`.
  - `nexus-core` (confidential): client secret `nexus-core-secret`, standard flow + direct access enabled.

## Logging (Loki + Alloy + Grafana)

All container logs are collected centrally and viewed in Grafana behind SSO:

- **Alloy** (`alloy/config.alloy`) tails every container's stdout via the Docker socket
  (read-only) and labels each line with `container` / `compose_service` / `compose_project`.
- **Loki** (`loki/loki-config.yml`) stores and indexes logs; 30-day retention, internal-only.
- **Grafana** (`grafana/provisioning/`) displays them — a provisioned "Service Logs" dashboard
  plus Explore. It sits behind the Traefik `oauth2-auth-admin` gate (**ROLE_ADMIN only** — logs
  are admin-only; authenticated non-admins get 403) and trusts the injected `X-Auth-Request-Email`
  header for silent SSO (no separate Grafana login).

Grafana is served **under `/grafana` on the main domain** (`GF_SERVER_SERVE_FROM_SUB_PATH`), so it
needs **no separate subdomain, DNS record, or cert**. Open `http://nexus.localhost/grafana` (dev) /
`https://<NEXUS_DOMAIN>/grafana` (prod); set `NEXUS_GRAFANA_ROOT_URL` in `.env` to match. No new
Keycloak client is required — the shared `_oauth2_proxy` cookie covers the path. Because Grafana is
now same-origin with nexus-frontend, the frontend embeds the dashboard in a kiosk-mode iframe
(`GF_SECURITY_ALLOW_EMBEDDING`); the `oauth2-auth-admin` gate still fronts every request.

Quick ingestion check (Loki is not exposed to the host):
```bash
docker exec alloy wget -qO- 'http://loki:3100/loki/api/v1/query?query={compose_service="nexus-files"}'
```

## Messaging (RabbitMQ)

Services exchange events and commands asynchronously through RabbitMQ 4 (`rabbitmq/`). Rule of
thumb: if the caller needs the answer to reply to the user, keep HTTP; if it is informing others
that something happened, or asking for work that can finish later, use the broker.

- **Internal only.** AMQP is reachable as `rabbitmq:5672` on `nexus-net`; no port is published.
  Services connect with `AMQP_URL=amqp://<service>:<password>@rabbitmq:5672/nexus`.
- **Topology** (`rabbitmq/definitions.json`, loaded at boot), vhost `nexus`:
  - `nexus.events`: topic exchange for facts, routing key `<service>.<aggregate>.<event>`
    (e.g. `files.file.deleted`).
  - `nexus.commands`: direct exchange for work with exactly one owner (e.g. `notifications.send`).
  - `nexus.dlx`: topic dead-letter exchange.
  - Queues are not defined here: each consuming service declares its own durable quorum queues
    `<service>.<purpose>` and their bindings at startup, with `x-delivery-limit: 5`,
    `x-dead-letter-exchange: nexus.dlx` and `x-dead-letter-routing-key: <service>.<purpose>`, plus a
    parking queue `<service>.<purpose>.dlq` bound to `nexus.dlx` with that routing key.
- **Users** come from `.env`, not from the definitions file: `rabbitmq/entrypoint.sh` applies
  `admin` plus one user per service (`RABBITMQ_<SERVICE>_PASSWORD`) on every container start, and
  `make rabbitmq-users` re-applies them to the running broker. A service whose password is empty
  gets no user. Each service may:
  - configure only queues named `<service>.*`
  - publish to `nexus.events` / `nexus.commands` / `nexus.dlx`, with `nexus.events` and `nexus.dlx`
    routing keys limited to `<service>.*`
  - read (bind and consume) from the shared exchanges and its own queues.
- **Caller identity.** Publishers set the AMQP `user_id` property to their broker user. RabbitMQ
  rejects a message whose `user_id` doesn't match the connection's user, so consumers can trust it
  the way they trust the delegation JWT's `caller` claim.
- **Envelope** (JSON, `content_type: application/json`, `message_id` = `id`):
  ```json
  { "id": "uuid", "type": "files.file.deleted", "version": 1,
    "occurredAt": "ISO-8601", "source": "nexus-files",
    "correlationId": "optional", "data": { } }
  ```
- **Management UI** at `/rabbitmq` on the main domain, behind `oauth2-auth-admin` (ROLE_ADMIN only),
  then the broker's own `admin` login (`RABBITMQ_ADMIN_PASSWORD`).
- **Backups:** `scripts/backup.sh` exports the definitions (topology, users as password hashes,
  permissions). Queue contents are transient and not backed up.

## Config reference
- Compose: `docker-compose.yml` (Traefik, MySQL 8, Keycloak 26, whoami, app stubs).
- Traefik static: `traefik/traefik.yml` (dashboard, entrypoints).
- Traefik dynamic: `traefik/dynamic/routers.yml` (host routing) and `traefik/dynamic/middlewares.yml` (ForwardAuth to `http://nexus-core:8000/auth/forward`, header strip middleware).
