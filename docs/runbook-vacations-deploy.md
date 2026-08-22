# Deploying nexus-vacations

First deploy of a new service, plus a fix to `nexus-user` that affects the whole
platform. Six repos are involved. Work top to bottom — several steps depend on
earlier ones.

Budget ~45 minutes, most of it waiting on builds.

---

## 0. Before you start

You need SSH access to the VPS and admin on the GitHub repos.

**Read step 2 first.** It contains a fix to `nexus-user` that has been silently
breaking *file and folder* sharing, not just trips. Deploying it repairs new
shares but leaves existing broken rows — decide up front whether you want the
data repair in step 8.

---

## 1. Merge the PR chain — order matters

Eleven PRs, six of them stacked (each targets the branch below it, not `main`,
because the work was built before the earlier PR merged).

| # | Repo | PR | Merge into |
|---|------|----|-----------|
| 1 | nexus-user | #20 `Return the Keycloak sub from the internal user lookup` | `main` |
| 2 | nexus-notifications | #7 `Allow nexus-vacations as a delegation caller` | `main` |
| 3 | nexus-sharing | #8 `Allow 'trip' as a share resourceType` | `main` |
| 4 | nexus-sharing | #9 `Internal, resource-scoped share listing` | `main` (retarget after #8) |
| 5 | nexus-vacations | #1 `Flight time + comments` | `main` |
| 6 | nexus-vacations | #2 `Notifications + access` | `main` (retarget after #1) |
| 7 | nexus-vacations | #3 `Rename + delete` | `main` (retarget after #2) |
| 8 | nexus-vacations | #4 `Offline destination info` | `main` (retarget after #3) |
| 9 | nexus-infra | #42 `Wire nexus-vacations into the platform` | `main` |
| 10 | nexus-frontend | #40 `Add vacations UI` | `main` |
| 11 | nexus-frontend | #41 `Country, distance and search link` | `main` (retarget after #40) |

After each stacked PR merges, GitHub retargets the next at `main` automatically.
**Verify that happened** before merging the next one; if the base still points at
a deleted branch, retarget it by hand.

Retargeting is also what makes CI run at all: every workflow here triggers on
`pull_request: branches: [main]`, so a PR aimed at a sibling branch shows no
checks whatsoever. Treat each retarget as the real gate and wait for it to go
green before merging.

Why the order is not negotiable:

- `sharing#9` adds validation that only exists once `#8` is in.
- `vacations#2` calls `GET /internal/shares`, which `sharing#9` introduces.
  Merged first, the access roster and every notification fan-out return 500.
- `vacations#4` replaces `#1`'s flight-time estimate with offline country and
  distance data, and `frontend#41` reads those fields.
- `frontend` calls rename/delete from `vacations#3`, reads `lockedProposal` from
  the list endpoint added in the same chain, and invites people by calling
  `POST /api/sharing/shares` with `resourceType: "trip"` — which is exactly what
  `sharing#8` permits.

---

## 2. Deploy nexus-user first — it unblocks all sharing

`/internal/users/lookup` was returning nexus-user's **local row id** instead of
the Keycloak sub. `nexus-sharing` stores that as `grantee_user_id`, which is then
compared against `X-Auth-Request-User` — so it never matched. Shares were created
successfully (201, UI said "shared"), and the recipient silently never gained
access. **This affected file and folder shares too, not just trips.**

Deploy it the normal way — `nexus-user` has a tag-triggered workflow that
rebuilds, recreates, runs `doctrine:migrations:migrate` and waits on `/health`:

```bash
git checkout main && git pull
git tag v1.1.2 && git push origin v1.1.2
```

Verify the lookup now returns the sub (a Keycloak UUID, not a UUIDv7 starting
`019…`):

```bash
docker exec nexus-sharing node -e '
const jwt=require("/app/node_modules/jsonwebtoken");
const t=jwt.sign({caller:"nexus-sharing"},process.env.INTERNAL_JWT_SECRET,
 {algorithm:"HS256",issuer:process.env.INTERNAL_JWT_ISSUER,expiresIn:60});
fetch((process.env.NEXUS_USER_INTERNAL_URL||"http://nexus-user")+"/internal/users/lookup?username=admin",
 {headers:{Authorization:"Bearer "+t}}).then(r=>r.text()).then(console.log)'
```

Cross-check the `id` against `SELECT idp_id FROM nexus_user.user WHERE username='admin'`.

---

## 3. Config — the feature is silently broken without this

Four `.env` changes. None of them are applied by any deploy.

Three services gate their `/internal/*` endpoints on `ALLOWED_CALLERS` and reject
anything not listed. **Append** to whatever each deployed file already holds
rather than pasting a literal list — the values below are what the `.env.example`
files carry, and a deployment may legitimately differ:

**`nexus-sharing/.env`** — nexus-vacations reads `GET /internal/shares` and
`GET /shares/members`:
```
ALLOWED_CALLERS=<existing>,nexus-vacations
```

**`nexus-user/.env`** — nexus-vacations resolves a trip owner's display name via
`GET /internal/users/{sub}`:
```
ALLOWED_CALLERS=<existing>,nexus-vacations
```

**`nexus-notifications/.env`** — nexus-vacations pushes six event types through
`POST /internal/notifications`. Miss this one and the failure is near-silent: the
fan-out path in nexus-vacations catches and logs the rejection rather than
failing the request, so the only symptom is that no notification ever arrives:
```
ALLOWED_CALLERS=<existing>,nexus-vacations
```

**`nexus-infra/.env`** — add the DB password:
```
NEXUS_VACATIONS_DB_PW=<generate: openssl rand -base64 24>
```

> **`docker compose restart` does NOT re-read `.env`.** It reuses the existing
> container's environment. After any `.env` edit you must
> `docker compose up -d --force-recreate`. This cost me a debugging cycle: the
> symptom was a 401 that looked exactly like a secret mismatch, when the
> allowlist change simply hadn't been applied.

---

## 4. Create the database

`mysql/init/init-services.sh` **only runs on a fresh MySQL volume**, so on an
existing deployment it will never fire. Create the database by hand:

```bash
docker exec -i mysql mysql -u root -p"$MYSQL_ROOT_PASSWORD" <<'SQL'
CREATE DATABASE IF NOT EXISTS `nexus_vacations`;
CREATE USER IF NOT EXISTS 'nexus_vacations_user'@'%' IDENTIFIED BY '<NEXUS_VACATIONS_DB_PW>';
GRANT ALL PRIVILEGES ON `nexus_vacations`.* TO 'nexus_vacations_user'@'%';
FLUSH PRIVILEGES;
SQL
```

The schema itself is applied by `prisma migrate deploy`, which the service's
Dockerfile runs on start — no manual migration needed.

---

## 5. Set up the nexus-vacations repo on the VPS

New repo, so it needs a one-time clone and secrets:

```bash
cd <parent dir>
git clone https://github.com/JanikGeist/nexus-vacations
cd nexus-vacations
cp .env.example .env
```

Fill in `.env`:

```
PORT=3000
DATABASE_URL=mysql://nexus_vacations_user:<NEXUS_VACATIONS_DB_PW>@mysql:3306/nexus_vacations
SHARING_URL=http://nexus-sharing:3000
SHARING_TIMEOUT_MS=5000
NOTIFICATIONS_URL=http://nexus-notifications:3000
NOTIFICATIONS_TIMEOUT_MS=5000
USER_URL=http://nexus-user
USER_TIMEOUT_MS=5000
INTERNAL_JWT_SECRET=<must be byte-identical to nexus-sharing and nexus-user>
INTERNAL_JWT_ISSUER=<same as the others, e.g. https://auth.nexusofconstructs.de>
```

`INTERNAL_JWT_SECRET` and `INTERNAL_JWT_ISSUER` must match the other services
exactly. Copy them rather than retyping:

```bash
grep -E '^INTERNAL_JWT_(SECRET|ISSUER)=' ../nexus-sharing/.env >> .env
```

**GitHub secrets** for the new repo (Settings → Secrets → Actions), same values
as the other services: `VPS_HOST`, `VPS_USER`, `VPS_SSH_KEY`, `VPS_DEPLOY_PATH`
(the path you just cloned into).

---

## 6. Deploy, in this order

```
nexus-user  →  nexus-sharing  →  nexus-vacations  →  nexus-infra  →  nexus-frontend
```

Every one of them follows the existing tag flow, and every one is fully
automated — there is no step here that needs you to SSH in and run compose by
hand:

```bash
git checkout main && git pull
git tag v1.x.y && git push origin v1.x.y
```

Suggested versions: `nexus-user` v1.1.2, `nexus-sharing` v1.2.0,
`nexus-vacations` v1.0.0, `nexus-infra` v1.2.0, `nexus-frontend` v1.2.0.
`nexus-notifications` gets **no tag** — its change is the `.env` edit from step 3
plus a `--force-recreate`; do that before nexus-vacations starts sending.

Two things differ from a normal deploy:

**nexus-infra** carries the Traefik routing for `/api/vacations`. Its deploy
workflow runs `compose up -d --remove-orphans`, and Traefik reads
`traefik/dynamic/` from a mounted volume and hot-reloads, so the route appears
without restarting Traefik. Gate the frontend on it:
```bash
curl -s -o /dev/null -w '%{http_code}\n' https://<domain>/api/vacations/health   # expect 200
```

**nexus-frontend** needs no `--build` on the VPS, despite the new `maplibre-gl`
dependency. Its pipeline builds the image in CI, pushes it to GHCR, and the VPS
only pulls:
```
docker compose -f compose.yaml -f compose.prod.yaml pull nexus-frontend
docker compose -f compose.yaml -f compose.prod.yaml up -d --no-build --force-recreate nexus-frontend
```
That is what the workflow runs for you — reproduced here only so a manual
recovery uses the right compose files and does not try to build on the box.

---

## 7. Smoke test

Steps 1–8 are all covered by automated tests; run them live for the two things
tests cannot reach — real map tiles and the real Keycloak/oauth2-proxy chain.

1. Open `https://<domain>/vacations` → create a trip
2. **Confirm the map renders streets and city labels**, not just terrain (see
   "Known issues" if it doesn't)
3. Invite a second user under **Access** → confirm they appear, and the owner is
   listed with an "Owner" badge
4. As that second user: the trip appears in their list and opens
5. Both propose a location from the map; vote both ways
6. Comment → confirm the proposal's author gets a notification
7. Toggle anonymous voting → the voter breakdown disappears, counts remain
8. Lock the trip → proposing and voting are refused, commenting still works, and
   the **trip card on `/vacations` names the chosen destination**
9. Revoke the second user → they immediately lose access

---

## 8. Optional: repair historic broken shares

The step-2 fix corrects **new** shares only. Rows created before it still hold a
local row id as `grantee_user_id` and will never grant access. Find them:

```sql
SELECT s.id, s.resource_type, s.grantee_username, s.grantee_user_id
FROM nexus_sharing.shares s
LEFT JOIN nexus_user.user u
       ON u.idp_id COLLATE utf8mb4_unicode_ci = s.grantee_user_id COLLATE utf8mb4_unicode_ci
WHERE s.revoked_at IS NULL AND u.idp_id IS NULL;
```

Anything listed is a share that silently grants nothing. Where
`grantee_username` is populated the row can be repaired by re-resolving the
username to the correct sub. Rows with a blank `grantee_username` predate that
column and **cannot be recovered automatically** — recreate those shares by hand.

Take a database backup first (`scripts/backup.sh`).

---

## Known issues, and what to do about them

**Map tiles come from `tiles.openfreemap.org`.** The only asset in the stack the
browser fetches from outside the VPS; that host can see roughly which area is
being viewed. It is a free community service with no uptime guarantee. The style
URL is runtime config, so switching later needs no code change:
```
NUXT_PUBLIC_MAP_STYLE_URL=https://<your-own>/style.json
```
Self-hosting is realistic here — destination-picking needs no street-level zoom,
so a world basemap capped around z8 is ~1–2GB as a single PMTiles file served as
a static asset.

**If the map shows terrain but no streets or labels**, the MapLibre web worker
failed to load. That is what `optimizeDeps.exclude: ['maplibre-gl']` in
`nuxt.config.ts` fixes; the symptom is near-silent because raster layers still
draw on the main thread.

**Lucide icons render blank without Iconify API access.** Pre-existing and
app-wide: only `@iconify-json/simple-icons` is installed locally, so lucide is
resolved at runtime. Installing `@iconify-json/lucide` fixes it everywhere and is
worth its own small PR.

**Not covered by any test:** actual notification delivery to a device, and real
tile rendering.

---

## Rollback

Each service deploys from a tag, so rolling back is checking out the previous one
and recreating:

```bash
cd <service> && git checkout v<previous> && docker compose up -d --build --force-recreate
```

`nexus-vacations` is additive — nothing else calls it, so reverting it cannot
break another service. **The exception is `nexus-user`:** rolling that back
re-breaks sharing platform-wide. If something goes wrong elsewhere, roll back the
other service and leave the nexus-user fix in place.
