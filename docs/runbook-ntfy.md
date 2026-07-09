# Runbook: ntfy phone push provisioning

Self-hosted ntfy delivers phone push notifications for NexusOfConstructs. It runs
as the `ntfy` service (`docker-compose.yml`), config in `ntfy/server.yml`, exposed
at `ntfy.<domain>` via Traefik (see `traefik/dynamic/routers.yml`).

**Key design point:** the instance is a **private** ntfy (`auth-default-access:
deny-all`). It is guarded by ntfy's own token/user auth, **not** the oauth2-proxy
SSO gate — the ntfy phone app authenticates with an ntfy access token and cannot
carry the `_oauth2_proxy` cookie. Nothing is publishable or subscribable without an
explicit grant, so guessable topic names are not a risk.

## Model

- **nexus-notifications** publishes with a single **service access token** that has
  write access to all `nexus_*` topics. The token is set as `NTFY_TOKEN` on the
  nexus-notifications service.
- **Each human** subscribes to their own topic (e.g. `nexus_alice`) from the ntfy
  app, authenticated with a read grant (their own ntfy user login, or a personal
  access token).

All CLI commands run inside the container: `docker exec -it ntfy ntfy <...>`.

## One-time setup

```bash
# 1. Service account for nexus-notifications (publisher).
docker exec -it ntfy ntfy user add --role=user nexus-svc
#    Grant write (+read) on every nexus_* topic:
docker exec -it ntfy ntfy access nexus-svc 'nexus_*' write-only

# 2. Mint a token for that account — this is NTFY_TOKEN for nexus-notifications:
docker exec -it ntfy ntfy token add nexus-svc
#    -> prints tk_xxxxxxxxxxxxxxxxxxxxxxxxxxxxx  (starts with tk_, 32 chars)
```

Put the printed token into nexus-notifications' env as `NTFY_TOKEN`, and set
`NTFY_BASE_URL=http://ntfy` (internal Docker DNS) there.

## Per-user onboarding

```bash
# Create the person's ntfy account and give them read on their topic:
docker exec -it ntfy ntfy user add alice
docker exec -it ntfy ntfy access alice 'nexus_alice' read-only
```

Then the user, in the ntfy app (iOS/Android):

1. Settings → Manage users → add server `https://ntfy.<domain>` with their
   username/password (or a personal token from `ntfy token add alice`).
2. Subscribe to topic `nexus_alice`.
3. In the Nexus web app → **Settings → Phone push (ntfy)**, enter `nexus_alice`
   and save. Alerts now arrive on the phone.

## Verify

```bash
# Publish as the service token — should arrive on the subscribed phone:
curl -H "Authorization: Bearer tk_..." -H "Title: Test" \
  -d "hello from nexus" https://ntfy.<domain>/nexus_alice
```

A `200` with a JSON message body means the publish succeeded. Check the phone.

## Notes

- The message DB and auth DB persist on the `ntfy-cache` volume — back it up with
  the rest of the infra volumes.
- To rotate the service token: `ntfy token remove nexus-svc <old>` +
  `ntfy token add nexus-svc`, then update `NTFY_TOKEN` and redeploy notifications.
- Bump the pinned image tag (`binwiederhier/ntfy:vX.Y.Z` in `docker-compose.yml`)
  when upgrading; re-tag nexus-infra to deploy.
