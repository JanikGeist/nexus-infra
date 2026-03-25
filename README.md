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
- Admin console: `http://localhost:8082` (user/pass from `.env`: `KEYCLOAK_ADMIN`/`KEYCLOAK_ADMIN_PASSWORD`; defaults `admin`/`admin`).
- Seeded users: `admin` / password `admin` (roles: ROLE_ADMIN, ROLE_USER), `user` / password `user` (role: ROLE_USER).
- Clients:
  - `nexus-frontend` (public PKCE): redirect URIs `http://frontend.localhost/login-callback`, `http://localhost:3000/login-callback`; web origins `http://frontend.localhost`, `http://localhost:3000`.
  - `nexus-core` (confidential): client secret `nexus-core-secret`, standard flow + direct access enabled.

## Config reference
- Compose: `docker-compose.yml` (Traefik, MySQL 8, Keycloak 24, whoami, app stubs).
- Traefik static: `traefik/traefik.yml` (dashboard, entrypoints).
- Traefik dynamic: `traefik/dynamic/routers.yml` (host routing) and `traefik/dynamic/middlewares.yml` (ForwardAuth to `http://nexus-core:8000/auth/forward`, header strip middleware).
