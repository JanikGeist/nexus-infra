# Changelog

All notable changes to this project are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.12.0] - 2027-01-02

### Changed

- Login and routing images: Traefik 3.6.4 to 3.8.3, Keycloak 26.8.0 to 26.8.4, oauth2-proxy 7.15.3 to 7.15.6, Redis 8.8.3 to 8.12.2. Keycloak migrates its database on the first start; 26.8.0 still runs on it
- Encoded special characters in paths are refused by explicit settings, because Traefik allows them by default since 3.6.7
- Traefik drops request headers whose names only differ from another header by characters like `_` or `.` (e.g. `X_Auth_Request_User`)
- `make keycloak-services` gives `nexus-user-admin` the scope `kc-admin-api`, which Keycloak's Admin API requires since 26.8.2. Run it right after this release: until then users can't be managed in the admin pages

## [1.11.2] - 2027-01-02

### Changed

- Tailscale 1.102.5 to 1.106.6 (production only)

## [1.11.1] - 2027-01-02

### Changed

- ntfy 2.11.0 to 2.41.0. It migrates its databases on the first start and 2.11 refuses to start on them afterwards, so going back needs the ntfy volume from a backup

## [1.11.0] - 2027-01-02

### Changed

- Logging images: Loki 3.4.2 to 3.7.11, Alloy 1.7.5 to 1.23.0, Grafana 11.5.2 to 13.4.1, socket-proxy 1.13.1 to 1.14.0. Grafana migrates its database on the first start, so going back to 11.5 needs the Grafana volume from a backup
- Loki's health check uses Loki's own `-health` command, because the image no longer has a shell or wget
- Grafana's memory limit 256 to 384 MiB, which version 13 needs
- Grafana no longer downloads plugins at startup; it uses the ones in its image
- Dependabot proposes image updates in small groups instead of one PR for all

## [1.10.0] - 2027-01-01

### Changed

- **Breaking:** the production compose file reads the Tailscale node name from `NEXUS_TS_HOSTNAME` (required in `.env`) instead of a fixed name. Set it to the current node name before the next deploy; a different value registers a new Tailscale node
- CI pins the shared workflows to nexus-packages v1.0.1

## [1.9.0] - 2026-12-03

### Added

- Traefik `compress` middleware (gzip, Brotli, zstd) on the frontend router and the JSON API routers; server-sent event streams and nexus-files' file bytes stay uncompressed
- `mysql/my.cnf` (mounted read-only): `innodb_buffer_pool_size` 64M, `performance_schema` off, `max_connections` 60. The MySQL container needs a restart for it (a short outage of every database-backed service)
- `mem_reservation` and a lowered `oom_score_adj` (-500) on MySQL and Keycloak, so under memory pressure the kernel kills a Node service before the database or login
- nexus-notifications may call nexus-realtime (`make keycloak-services`), to publish the notification bell's live updates

### Changed

- Container memory limits: MySQL 512 to 384 MiB, RabbitMQ 512 to 256 MiB, MinIO 512 to 256 MiB, Traefik 256 to 128 MiB; Tailscale gets a 128 MiB cap
- Traefik gets `GOMEMLIMIT=96MiB`, so Go's garbage collector works below the new container limit
- Keycloak's database pool is capped (`KC_DB_POOL_MAX_SIZE` 15, initial 3; the default maximum is 100) so it fits MySQL's `max_connections` 60
- Loki's results cache 100 to 32 MiB

## [1.8.0] - 2026-12-02

### Added

- `scripts/release.sh`: releases a service by image digest on the VPS (check out the tag, pull, migrate in a one-off container, swap, smoke test) and rolls back to the previous release, automatically when the smoke test fails or by hand with `release.sh rollback`
- `make test-release`: tests the release script against a fake docker, also in CI
- Encrypted backups with restic: `make backup` now puts the MySQL dump, the RabbitMQ definitions, the MinIO, ntfy and Grafana data and every checkout's `.env` into one snapshot (7 daily, 4 weekly, 6 monthly kept, a weekly integrity check), in a local repository or an off-site one (SFTP, S3) set in `.env`
- `make restore`: restores a snapshot into the running stack (dry run unless `YES=--yes`), with `make backup-init`, `make backup-snapshots`, `make backup-check` and `make test-backup`

## [1.7.0] - 2026-10-18

### Added

- Published under the Apache License 2.0, with NOTICE, SECURITY.md, CONTRIBUTING.md, a README and this changelog
- `make keycloak-services`: one Keycloak client per service and one audience per target
- Rate limits on every API router (per IP and per user), with a higher shared-IP limit on the bearer routers and `mcp.<domain>`
- Security headers on every router (HSTS, nosniff, Referrer-Policy, Permissions-Policy, framing)
- mcp-gate gets the request body and its own MySQL user (`make mysql-mcp-gate`)
- `make mysql-grants`: each service's MySQL user gets only its own schema, with the rights its migrations need; `make mysql-drop-retired` removes the schemas of retired services and the legacy `nexus_sharing` user; `make mysql-grants` flags every account it doesn't manage

### Changed

- Traefik passes the Keycloak access token to the services (`X-Auth-Request-Access-Token`)
- One internal backend network per app instead of the flat `nexus-net`
- Pinned images, no capabilities, non-root where possible, healthchecks; `make volume-owners` prepares a fresh install
- CI runs the shared workflows from nexus-packages, with a blocking dependency audit
- **Breaking:** MySQL 8.4 LTS (from 8.0). 8.4 no longer loads `mysql_native_password`: check `SELECT user, host, plugin FROM mysql.user` before upgrading; such a user can't log in until `make mysql-grants` has run right after the switch

### Fixed

- `scripts/backup.sh` works without root: backups go to `~/nexus-backups` (was `/opt/nexus/backups`), and a failed or cut-off dump exits 1 instead of being kept as a backup
- Tailscale keeps only `NET_ADMIN` and `NET_RAW`
- `services-realm.sh` works on a realm without the AI connector

### Security

- Only `docker-api-proxy` mounts the Docker socket, read-only for Alloy; Traefik uses the file provider alone
- The access token goes only to the platform's services, not to Home Assistant, Grafana or RabbitMQ
- Encoded slashes in paths are refused in production
- MySQL users lose `ALL PRIVILEGES` and keep data and migration rights on their own schema; root logs in only locally

## [1.6.3] - 2026-10-09

### Fixed

- Keycloak hostname as a full URL so it starts with hostname-admin

## [1.6.2] - 2026-10-09

### Added

- Deny /api/<svc>/internal at the edge
- Close debugging and admin surfaces at the edge

### Fixed

- No default passwords or secrets; compose fails closed

## [1.6.1] - 2026-10-06

### Fixed

- Publish Keycloak's dev port in the dev override only

## [1.6.0] - 2026-10-06

### Added

- Public route for the ntfy approval buttons

## [1.5.0] - 2026-10-06

### Added

- Infrastructure for the AI connector (nexus-mcp)
- Bearer path for AI tool calls (oauth2-proxy-bearer, token exchange)
- Mcp-gate forwardAuth on the todos bearer router
- Todos:write client scope for the AI connector
- Meals for AI tool calls
- Meals:write consent mentions recipes
- Trips for AI tool calls
- Route the Connected AI page API to nexus-mcp

## [1.4.0] - 2026-10-06

### Added

- Upgrade Keycloak 24 to 26.8.0

## [1.3.0] - 2026-10-03

### Added

- Wire up nexus-meals database and Traefik routes

## [1.2.5] - 2026-09-30

### Fixed

- Redirect /rabbitmq to /rabbitmq/ so the management UI renders

## [1.2.4] - 2026-09-30

### Added

- RabbitMQ broker for service-to-service messaging

## [1.2.3] - 2026-09-30

### Added

- Remove nexus-plants routes and database provisioning
- Remove nexus-devices routes and InfluxDB

## [1.2.2] - 2026-08-24

### Added

- Route the realtime hub and chat

## [1.2.1] - 2026-08-23

### Added

- Flush the vacations stream without buffering

## [1.2.0] - 2026-08-22

### Added

- Wire nexus-vacations into the platform

### Fixed

- Show quiet services in the Grafana logs dashboard

## [1.1.11] - 2026-07-12

### Added

- Centralized log aggregation (Loki + Alloy + Grafana)

## [1.1.10] - 2026-07-12

### Added

- Add "remember me" for 7-day sessions

## [1.1.9] - 2026-07-09

### Added

- Route and provision nexus-todos service
- Self-host ntfy server behind Traefik for phone push

## [1.1.8] - 2026-07-04

### Added

- Route and provision nexus-todos service

## [1.1.7] - 2026-06-14

### Changed

- Align session lifetimes between Keycloak and oauth2-proxy

## [1.1.6] - 2026-06-14

### Added

- Route /api/devices/openapi.json to the devices service

## [1.1.5] - 2026-06-13

### Added

- Add custom Keycloak login theme matching the frontend

## [1.1.4] - 2026-06-13

### Fixed

- Send logged-out HA visitors to the frontend /login, returning to HA after login

## [1.1.3] - 2026-06-13

### Fixed

- Redirect logged-out HA visitors instead of dead-ending on 401
- Add 'groups' client scope for the home-assistant client

## [1.1.2] - 2026-06-12

### Fixed

- Exempt Home Assistant /auth/ endpoints from the forwardAuth gate

## [1.1.1] - 2026-06-12

### Fixed

- Pass X-Forwarded-* to Home Assistant on the main router

## [1.1.0] - 2026-06-12

### Added

- Initial release
- Develop
- Develop
- Add public svc-b route to Traefik for health endpoint
- Develop
- Feature/service health
- Develop
- Develop
- Fix/servers transports nesting
- Develop
- Add Traefik routes for nexus-sharing and shared file access
- Feature/user share jwt route
- Add routing and DB init for sharing, notifications, devices and plants
- Add InfluxDB service and reroute device telemetry endpoint
- Add Tailscale service and Home Assistant routing via Traefik
- Feature/tailscale ha
- Strip X-Forwarded-For for HA to enable auto-login via trusted_networks
- Add alexa routes
- Replace nexus-auth JWT stack with OAuth2 Proxy forward auth

### Changed

- Add public health bypass routes and --remove-orphans on deploy
- Deploy on v* tags instead of every merge to main

### Fixed

- Pass ACME email via Traefik env var instead of unsupported static config substitution
- Use git reset --hard on deploy to avoid untracked file conflicts
- Update keycloak realm mount path after moving to keycloak/import/
- Add proxy-headers and hostname-strict=false to Keycloak dev command
- Move serversTransports under http in routers.yml
- Add missing tls block to ha-health router
- Pass HA upstream env vars to Traefik container
- Stop sourcing .env in backfill script

[Unreleased]: https://github.com/JanikGeist/nexus-infra/compare/v1.12.0...HEAD
[1.12.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.11.2...v1.12.0
[1.11.2]: https://github.com/JanikGeist/nexus-infra/compare/v1.11.1...v1.11.2
[1.11.1]: https://github.com/JanikGeist/nexus-infra/compare/v1.11.0...v1.11.1
[1.11.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.10.0...v1.11.0
[1.10.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.9.0...v1.10.0
[1.9.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.8.0...v1.9.0
[1.8.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.7.0...v1.8.0
[1.7.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.6.3...v1.7.0
[1.6.3]: https://github.com/JanikGeist/nexus-infra/compare/v1.6.2...v1.6.3
[1.6.2]: https://github.com/JanikGeist/nexus-infra/compare/v1.6.1...v1.6.2
[1.6.1]: https://github.com/JanikGeist/nexus-infra/compare/v1.6.0...v1.6.1
[1.6.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.5.0...v1.6.0
[1.5.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.2.5...v1.3.0
[1.2.5]: https://github.com/JanikGeist/nexus-infra/compare/v1.2.4...v1.2.5
[1.2.4]: https://github.com/JanikGeist/nexus-infra/compare/v1.2.3...v1.2.4
[1.2.3]: https://github.com/JanikGeist/nexus-infra/compare/v1.2.2...v1.2.3
[1.2.2]: https://github.com/JanikGeist/nexus-infra/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/JanikGeist/nexus-infra/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.11...v1.2.0
[1.1.11]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.10...v1.1.11
[1.1.10]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.9...v1.1.10
[1.1.9]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.8...v1.1.9
[1.1.8]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.7...v1.1.8
[1.1.7]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.6...v1.1.7
[1.1.6]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.5...v1.1.6
[1.1.5]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.4...v1.1.5
[1.1.4]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.3...v1.1.4
[1.1.3]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.2...v1.1.3
[1.1.2]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.1...v1.1.2
[1.1.1]: https://github.com/JanikGeist/nexus-infra/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/JanikGeist/nexus-infra/releases/tag/v1.1.0
