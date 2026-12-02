# nexus-infra

The shared infrastructure of [Nexus of Constructs](https://nexusofconstructs.de),
a self-hosted platform of independent services behind one sign-in. Every app
repo runs on top of this stack.

| Component | Role |
|---|---|
| Traefik 3 | The only entry point: TLS, routing, security headers, rate limits, and `forwardAuth` to oauth2-proxy on every protected route |
| Keycloak 26 | Identity provider and OIDC issuer (realm `nexus`), clients for the services and the AI connector |
| oauth2-proxy (+ Redis) | The browser session (an `httpOnly` cookie, session in Redis); a second instance checks the AI connector's bearer tokens |
| MySQL 8.4 LTS | One schema and user per service, each user limited to its own schema |
| RabbitMQ 4 | Events and commands between the services |
| MinIO | File storage for nexus-files |
| ntfy | Self-hosted phone push |
| Loki, Alloy, Grafana | Logs of every container, viewed at `/grafana` (admins only) |

## The platform

Each service is its own repository and joins this stack's Docker networks:

| Repo | What it is |
|---|---|
| [nexus-frontend](https://github.com/JanikGeist/nexus-frontend) | Nuxt web app |
| [nexus-user](https://github.com/JanikGeist/nexus-user-service) | Profiles, roles, the service catalog (Symfony) |
| [nexus-files](https://github.com/JanikGeist/nexus-files) | File storage |
| [nexus-sharing](https://github.com/JanikGeist/nexus-sharing) | Shares, public links, membership |
| [nexus-notifications](https://github.com/JanikGeist/nexus-notifications) | In-app, browser push, email, Discord, ntfy |
| [nexus-todos](https://github.com/JanikGeist/nexus-todos) | Todos |
| [nexus-realtime](https://github.com/JanikGeist/nexus-realtime) | Live updates (SSE) and chat |
| [nexus-vacations](https://github.com/JanikGeist/nexus-vacations) | Trip planning |
| [nexus-meals](https://github.com/JanikGeist/nexus-meals) | Recipes, meal plan, shopping list |
| [nexus-mcp](https://github.com/JanikGeist/nexus-mcp) | MCP server for AI clients |
| [nexus-packages](https://github.com/JanikGeist/nexus-packages) | Shared TypeScript packages |

A request from the browser reaches Traefik, which asks oauth2-proxy whether the
session is valid and passes the user's Keycloak access token on to the service
(`X-Auth-Request-Access-Token`). Every service verifies that token itself against
the realm's keys. Services call each other with their own Keycloak tokens
(below) or through RabbitMQ.

## Run locally

Requirements: Docker with Compose v2, `make`, and the service repos cloned next
to this one (`../nexus-files`, `../nexus-frontend`, …).

1. `cp .env.example .env` and set the passwords. `make check-default-secrets`
   lists any placeholder still in use.
2. Set `DOCKER_SOCKET_GID` in `.env` (`stat -c %g /var/run/docker.sock`).
3. `make volume-owners` creates the networks (`make networks`), starts the stack
   and hands the data volumes to the non-root users the containers run as. On a
   fresh install MinIO and ntfy crash-loop on a plain `docker compose up -d`.
4. `make seed-dev` adds the dev users `admin`/`admin` (`ROLE_ADMIN`) and
   `user`/`user`.
5. `make keycloak-mcp` and `make keycloak-services` create the Keycloak clients
   for the AI connector and for every service; each service's README says which
   secret goes into its `.env`.
6. Start the services, each from its own repo (see its README), then open
   http://nexus.localhost.

Dev addresses:

- App: `http://nexus.localhost` (Grafana at `/grafana`, RabbitMQ at `/rabbitmq`)
- Keycloak: `http://localhost:8180` (admin console with `KEYCLOAK_ADMIN` /
  `KEYCLOAK_ADMIN_PASSWORD` from `.env`). It is `localhost`, not a
  `*.localhost` name, because OAuth clients such as Claude Code accept plain
  http only for exactly `localhost`; containers reach it as `keycloak:8080`.
- Traefik dashboard: `http://localhost:8080/dashboard/` (dev only)
- MySQL: `127.0.0.1:3306`

`docker-compose.override.yml` holds the dev-only settings; production uses
`docker-compose.prod.yml` and `traefik/traefik.prod.yml`.

## Service-to-service tokens (TKT-125)
- `make keycloak-services` (`keycloak/scripts/services-realm.sh`, idempotent, the source of truth for dev and prod)
  creates one confidential client per service (clientId = the service name) and one client scope `aud-<service>`
  per receiving service. A caller only gets the `aud-<target>` scopes of the targets in its `CALLS` list, so every
  token it can get is addressed to exactly one service it may call.
- Services in `EXCHANGERS` (today nexus-vacations) may exchange the signed-in user's token (RFC 8693) to call
  another service as that user; browser and AI connector tokens carry their audience for that.
- A new client's secret is printed once and goes into that service's `.env` as `OIDC_CLIENT_SECRET`;
  `make keycloak-service-secret SERVICE=nexus-files` prints it again. Run `make keycloak-mcp` first on a fresh realm.

## Networks

No flat shared network (TKT-126). Each container is only on the networks it needs:

| Network | Members | Notes |
|---|---|---|
| `nexus-edge` | Traefik, oauth2-proxy, oauth2-proxy-bearer, Keycloak, ntfy, every app (nexus-user only via nexus-user-web) | What Traefik routes to, plus app-to-app calls |
| `nexus-<app>-backend` | the app, MySQL, RabbitMQ; MinIO for files; Keycloak for user | Internal (no route out); one per app |
| `sessions` | oauth2-proxy, Redis | Internal |
| `logs` | Alloy, Loki, Grafana | Internal |
| `docker-api` | Alloy, docker-api-proxy | Internal |
| `broker-admin` | Traefik, RabbitMQ | Internal; the management UI |
| `grafana-edge` | Traefik, Grafana | Fixed subnet for Grafana's auth-proxy whitelist |
| `keycloak-db` | Keycloak, MySQL | Also carries MySQL's loopback-published port |

`nexus-edge` and the backend networks are shared with the app repos, so they are external:
`scripts/networks.sh` (`make networks`, part of `make start` and the deploy) creates them. It
also attaches app containers still running from an older compose file, so they keep working
until their own deploy.

Only `docker-api-proxy` mounts the Docker socket. It answers only Alloy, with the read-only
calls log collection needs. Traefik reads its routes from `traefik/dynamic/` alone (file
provider) and runs as an unprivileged user, like Alloy.

A new app gets its backend network in `scripts/networks.sh` and on MySQL and RabbitMQ in
`docker-compose.yml`, and puts itself on `nexus-edge` and that network in its own compose file.

## Logging (Loki + Alloy + Grafana)

All container logs are collected centrally and viewed in Grafana behind SSO:

- **Alloy** (`alloy/config.alloy`) tails every container's stdout through `docker-api-proxy`
  and labels each line with `container` / `compose_service` / `compose_project`.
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

- **Internal only.** AMQP is reachable as `rabbitmq:5672` on each app's backend network
  (`nexus-<app>-backend`); no port is published.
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
  the way they trust a service token's `azp` (TKT-125).
- **Envelope** (JSON, `content_type: application/json`, `message_id` = `id`):
  ```json
  { "id": "uuid", "type": "files.file.deleted", "version": 1,
    "occurredAt": "ISO-8601", "source": "nexus-files",
    "correlationId": "optional", "data": { } }
  ```
- **Management UI** at `/rabbitmq` on the main domain, behind `oauth2-auth-admin` (ROLE_ADMIN only),
  then the broker's own `admin` login (`RABBITMQ_ADMIN_PASSWORD`).
- **Backups:** every backup exports the definitions (topology, users as password hashes,
  permissions; see Backups). Queue contents are transient and not backed up.

## Database

- **One MySQL 8.4 LTS instance**, one schema and one user per service (and Keycloak). Each user
  has `SELECT, INSERT, UPDATE, DELETE` plus the DDL its migrations run (`CREATE, ALTER, DROP,
  INDEX, REFERENCES`) on its own schema, nothing global. The mcp-gate's user is narrower still:
  column grants on one table (`make mysql-mcp-gate`).
- **root** exists only as `root@localhost`: scripts reach it with `docker exec mysql mysql -u root`.
  A dev `.env` may set `MYSQL_ROOT_HOST=%` to keep root reachable from the host (the port is
  published on `127.0.0.1` only); production leaves it unset.
- `make mysql-grants` (`mysql/grants.sh`, idempotent) sets each user's password from `.env`, its
  grants and the `caching_sha2_password` plugin, and drops `root@'%'` unless `MYSQL_ROOT_HOST=%`. Run it after adding a service
  or rotating a DB password.
- **Backups:** the nightly dump is part of every backup (see Backups below). A dump only counts once
  it has mysqldump's completion trailer; otherwise the script exits 1 and keeps the old ones. A restore
  brings back the dump's users and grants; `make restore` resets root and runs `make mysql-grants` itself.

## Backups

`make backup` (`scripts/backup.sh`, nightly at 03:00 from the deploy user's crontab; RPO 24 h, RTO 4 h)
puts everything a lost VPS would take with it into one **encrypted restic snapshot**: the MySQL dump
(every service and Keycloak), the RabbitMQ definitions, the MinIO, nexus-user avatar, ntfy and Grafana
volumes (ntfy and Grafana copied while paused for a moment, they are SQLite) and every checkout's `.env`.
Loki logs, Redis sessions, Tailscale state (sign in again) and `acme.json` (re-issued) are left out.
restic runs as a pinned container, so it reads the volumes without root. One run at a time (a lock in
`~/nexus-backups`); restic's exit 3 (a file vanished while read) is only a warning. The stores are read
one after another, so a restore can hold a few orphan objects or missing files from the minutes between.

- Retention: 7 daily, 4 weekly, 6 monthly snapshots; on Sundays `restic check` reads 5 % of the data.
  The plain dump and definitions also stay in `~/nexus-backups` for `RETAIN_DAYS` (7).
- Configuration in `.env` (`.env.example`): `BACKUP_RESTIC_PASSWORD_FILE` (mode 600, outside every repo,
  **with a copy offline**: without it no backup can be read), `BACKUP_RESTIC_REPOSITORY` (default the local
  `~/nexus-backups/restic`; an `sftp:` or `s3:` URL for an off-site target, with `BACKUP_SSH_DIR` or
  `BACKUP_RESTIC_ENV_FILE` for its credentials).
- `make backup-init` once, `make backup-snapshots`, `make backup-check`.
- `make restore [SNAPSHOT=<id>]` shows what it would do; `YES=--yes` restores into the running stack
  (`scripts/restore.sh`): stops everything that uses the data, replaces the volumes, drops every
  non-system schema and imports the dump and the definitions with this stack's passwords, starts
  Keycloak, MinIO, ntfy and Grafana and then the apps one at a time, and writes the snapshot's `.env`
  files to a new folder (never over the live ones). After restoring a snapshot older than the deployed
  images, redeploy the current tags so their migrations run again.
- `make test-backup` tests both scripts against a fake docker (also in CI).
- **Local `prisma migrate dev`** needs a shadow database, which a service user can't create. Run it
  with root's URL against the dev stack (needs `MYSQL_ROOT_HOST=%`):
  `DATABASE_URL="mysql://root:<MYSQL_ROOT_PASSWORD>@localhost:3306/nexus_<svc>" npx prisma migrate dev`.
  Production only runs `prisma migrate deploy`, as the service user.

## Config reference

- `docker-compose.yml`: the stack; `docker-compose.override.yml` (dev) and
  `docker-compose.prod.yml` (prod) on top.
- `traefik/traefik.yml` / `traefik.prod.yml`: entry points, file provider.
- `traefik/dynamic/routers.yml` and `middlewares.yml`: every route and its
  middleware chain (security headers, rate limits, `forwardAuth`).
- `keycloak/import/realm-nexus.json`: the realm; `keycloak/scripts/`: the
  idempotent scripts behind `make keycloak-*`.
- `mysql/grants.sh`: the databases, users and grants; `mysql/init/` applies it on a
  fresh volume, `make mysql-grants` on an existing one.
- `rabbitmq/`: broker definitions and the entrypoint that applies the users.
- `scripts/`: networks, volume owners, backups.

## License

[Apache License 2.0](LICENSE), see also [NOTICE](NOTICE). Provided as is,
without support. Contributions are not accepted
([CONTRIBUTING.md](CONTRIBUTING.md)); security issues go through
[SECURITY.md](SECURITY.md).
