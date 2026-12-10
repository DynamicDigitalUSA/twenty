# Dynamic Digital Twenty deploy

This fork builds its own Twenty image and runs it as a **new Dokploy compose service** next to production. Production stays on `twentycrm/twenty` images. Nothing here changes application behavior, and nothing here connects to the production database except the optional read-only copy in [Copying production data](#copying-production-data).

Twenty is AGPL-3.0. See [License](#license).

## What you get

| Piece | Where |
| --- | --- |
| Image build | `.github/workflows/dda-build-image.yaml` |
| Upstream sync | `.github/workflows/dda-sync-upstream.yaml`, `scripts/dda/sync-upstream.sh` |
| Dokploy stack | `deploy/dokploy/docker-compose.yml`, `deploy/dokploy/.env.example` |
| Prod copy (optional) | `scripts/dda/copy-prod-database.sh` |
| Backup of the new database | `scripts/dda/backup-database.sh` |

Image:

```text
ghcr.io/dynamicdigitalusa/twenty:<tag>
```

Every build pushes two tags and never pushes `latest`:

- `sha-<40-character commit sha>` — immutable rollback target
- version tag:
  - push to `dda`: `<TWENTY_CURRENT_VERSION>-dda.<12-character sha>`, for example `2.72.0-dda.175bcce16fab`
  - git tag: the tag name with `/` replaced by `-`, for example `dda-v2.72.0` or `twenty-v2.72.0`

`APP_VERSION` inside the image is the upstream `TWENTY_CURRENT_VERSION` (currently `2.72.0`), not the Docker tag. Dokploy's `IMAGE_TAG` is the Docker tag.

The build uses upstream's Dockerfile unchanged:

- file: `packages/twenty-docker/twenty/Dockerfile`
- target: `twenty` (server and frontend; the stage that `FROM twenty-server AS twenty`)
- build-arg: `APP_VERSION` (declared on the `twenty-server` stage and inherited by `twenty`)

Equivalent local command, for inspection only. Do not run this on the Dokploy host; the build needs more memory than that machine should spend:

```bash
docker build \
  --target twenty \
  -f packages/twenty-docker/twenty/Dockerfile \
  --build-arg APP_VERSION=2.72.0 \
  .
```

The frontend stage sets `NODE_OPTIONS=--max-old-space-size=8192`. The workflow frees runner disk, adds 8 GiB of swap when the runner has under 14 GiB of RAM (private `ubuntu-latest`), and caches BuildKit layers in GitHub Actions cache. Set the repository variable `DDA_RUNNER` (for example `ubuntu-latest-8-cores`) if a standard runner still runs out of memory. Larger runners have to be enabled on the GitHub org.

## Branch strategy

`main` is a fast-forward mirror of [twentyhq/twenty](https://github.com/twentyhq/twenty) `main`. Do not commit customizations to it and do not open feature pull requests against it. The sync workflow fast-forwards it and refuses to force-push if it has diverged.

`dda` is the long-lived customization branch and the branch Dokploy deploys. It started from this fork's `main`. Feature branches come off `dda` and merge back into `dda`.

Upstream ships a release tag (`twenty/v*`) almost every day. Merging those tags into `dda` keeps the conflict set smaller than merging every commit on upstream `main`. The scheduled workflow opens that pull request. Merge it, let the image build, back up the new database, then change `IMAGE_TAG`.

Set the GitHub **default branch to `dda`** after this pull request merges. Scheduled workflows run only from the default branch. Pushing to `dda` still builds the image either way. Until the default branch is `dda`, run **DDA sync upstream** from the Actions tab with the branch selector on `dda`.

### Where custom code lives

1. Prefer a Twenty app (the SDK) over editing `twenty-server` or `twenty-front`. Apps stay out of the upgrade diff. The AGPL application exception covers an app that only uses Twenty's published interfaces; it does not cover a modified Twenty server.
2. Fork-only files stay in paths upstream does not have: `deploy/`, `scripts/dda/`, `DDA-DEPLOY.md`, `.github/workflows/dda-*.yaml`. Release merges do not touch them.
3. A core patch, when one is actually required, stays as small as possible, in its own commit. List it here so the next upstream pull request has a checklist.

Core patches: none yet.

Do not commit secrets. Do not commit translation catalogs (`lingui extract` churns thousands of lines that the i18n pipeline owns).

## Manual setup (once)

1. Merge the setup pull request into `dda`.
2. GitHub → Settings → General → Default branch → `dda`.
3. GitHub → Settings → Actions → General → Workflow permissions → **Read and write**. The image job's `packages: write` and the sync job's `contents: write` / `pull-requests: write` cannot exceed this repository setting. Leave "Allow GitHub Actions to create and approve pull requests" off; the sync job only opens pull requests.
4. Actions → **DDA build image** → Run workflow, branch `dda`. The job summary prints both tags.
5. GHCR visibility. This repository is public, and a package published with `GITHUB_TOKEN` is created under `ghcr.io/dynamicdigitalusa/twenty`.
   - **Private package:** GitHub → the package → Package settings → Change visibility → Private, and link it to `DynamicDigitalUSA/twenty` if GitHub did not. In Dokploy, add a registry: URL `ghcr.io`, username a GitHub user that can read the package, password a personal access token with `read:packages` (classic) or a fine-grained token with package read on this repository. Dokploy → Settings → Registry (or the compose service's registry section). The compose file does not contain credentials.
   - **Public package:** Package settings → Public. Dokploy pulls anonymously. Anyone can pull the image. Do this only if the image may be public.
6. DNS: `A` record `crm-dev.dyndigit.com` → `209.208.27.116` (the existing Dokploy server). The hostname is only an example; `SERVER_DOMAIN` is the variable. Create the record before enabling HTTPS.
7. Secrets, generated on your machine, stored only in Dokploy:
   - `openssl rand -hex 32` → `PG_DATABASE_PASSWORD` (hex so the URL has no reserved characters)
   - `openssl rand -base64 32` → `ENCRYPTION_KEY` for a **fresh** database
   - If you will copy production data, `ENCRYPTION_KEY` must be production's key. A new key cannot decrypt copied tokens or connected accounts.

## Create the Dokploy service

Create a **new** Compose service. Do not replace the compose file on the production service. Dokploy keeps a directory per service (`/etc/dokploy/compose/<app>/code` and `files`). This stack bind-mounts `../../../files` relative to `deploy/dokploy/docker-compose.yml`, which is that service's own `files` directory. Pointed at the production service, the same relative path is production's `files` directory.

1. Open the existing Dokploy project. Leave the production Twenty service as it is.
2. **Create Service** → **Compose**. Name it `dda-twenty` (the name only has to be unique; it is not the Docker DNS name).
3. Source **GitHub**: repository `DynamicDigitalUSA/twenty`, branch `dda`, compose path `deploy/dokploy/docker-compose.yml`.
   - Or source **Raw**: paste `deploy/dokploy/docker-compose.yml` and set `DDA_FILES_DIR=../files`. Raw files live directly in `code/`, so `../files` is the persistent directory. The default `../../../files` is for the Git path, two directories down.
4. Environment: paste `deploy/dokploy/.env.example` and fill the blanks. `IMAGE_TAG` is one of the tags from the build, not `latest`. `SERVER_DOMAIN` is the hostname only (`crm-dev.dyndigit.com`). `SERVER_URL` is `https://` plus that hostname.
5. Deploy. The first deploy pulls the image, starts Postgres 16 and Redis 7, chowns the server volumes to uid 1000, then starts the server. The server entrypoint runs database setup and migrations before it listens. The worker starts after the server healthcheck passes and does not run migrations (`DISABLE_DB_MIGRATIONS=true`).
6. Domains (Dokploy UI, not the compose file): service `dda-twenty-server`, container port `3000`, host `crm-dev.dyndigit.com`, HTTPS. Do not publish host port 3000 in compose; production may already bind it, and Traefik reaches the container on `dokploy-network`.

`PG_DATABASE_URL` and `REDIS_URL` are fixed in the compose file to `dda-twenty-db` and `dda-twenty-redis`. They are not environment overrides, so a typo cannot point this stack at production's hostnames (`twenty-db`, `twenty-redis`, `twenty-server`, `twenty-worker`).

Postgres and Redis ports are not published on the host. Each service has its own `../files` directories (`db-data`, `redis-data`, `server-local-data`, `docker-data`) inside this Dokploy app's folder, not named Docker volumes, so they do not collide with another compose project. The ownership helper chowns only this service's server directories. It does not chown Postgres or Redis; those images manage their own data directories, and chowning them to uid 1000 would break them.

Deleting the Dokploy service deletes its `files` directory, including the database. Back up first.

Twenty requires **PostgreSQL 15 or newer**. This stack uses `postgres:16-alpine` so a dump from production's Postgres 16 restores without a version jump. Migrations run on server startup (`packages/twenty-docker/twenty/entrypoint.sh`) unless `DISABLE_DB_MIGRATIONS=true`.

## Deploy a new tag

1. Merge to `dda` (or push a `dda-v*` / `v*` tag on a `dda` commit).
2. Wait for **DDA build image**. Copy the version tag or the `sha-` tag from the job summary.
3. Back up the new database ([Backups](#backups)).
4. In the new Dokploy service, set `IMAGE_TAG` to that tag and deploy.

A bookkeeping commit that only changes `deploy/dda/UPSTREAM_TAG` does not build an image.

## Roll back

Set `IMAGE_TAG` to the previous `sha-` or version tag and deploy. Those tags stay on GHCR; nothing retags them.

Rolling the image back does **not** roll the database back. The server runs upgrade commands on startup, and there is no automatic down migration for a workspace. If the new version migrated, restore the pre-deploy `pg_dump` into `dda-twenty-db` (stop `dda-twenty-server` and `dda-twenty-worker` first) and then start the older image.

## Backups

`scripts/dda/backup-database.sh` dumps the new database only. It refuses production container names.

```bash
CONFIRM_TARGET=<dda-twenty-db-container> \
  TARGET_CONTAINER=<dda-twenty-db-container> \
  ./scripts/dda/backup-database.sh /var/backups/dda-twenty-$(date -u +%Y%m%dT%H%M%SZ).dump
```

`docker ps --format '{{.Names}}'` shows the container name Dokploy assigned (project name plus service name). Take a dump before every image upgrade. Dokploy's Volume Backups feature applies to named Docker volumes, not to these `../files` bind mounts, so the script is the backup.

Copy the dump off the server. A dump left next to the compose app is deleted if the service is deleted.

## Copying production data

Optional. The script `pg_dump`s production and writes only to a container whose name contains `dda-twenty`. `CONFIRM_TARGET` must repeat the target name, and `--replace-target` is required because the restore drops and recreates the database on the target.

Stop `dda-twenty-server` and `dda-twenty-worker` first. Leave `dda-twenty-db` running. Do not stop production.

```bash
CONFIRM_TARGET=<new-db-container> \
  SOURCE_CONTAINER=<prod-db-container> \
  TARGET_CONTAINER=<new-db-container> \
  ./scripts/dda/copy-prod-database.sh --replace-target
```

The script then runs `scripts/dda/disarm-copied-database.sql` on the copy:

- `core."messageChannel"` and `core."calendarChannel"`: `isSyncEnabled = false` (Gmail and calendar crons select on this flag)
- `core."workflowVersion"`: `ACTIVE` → `DEACTIVATED`
- server config rows in `core."keyValuePair"`: messaging, calendar, and SSO flags false, `EMAIL_DRIVER` set to `LOGGER`

That disarm step matters. A copied database will otherwise sync connected Gmail accounts and run active workflows, including ones that send email, as soon as the server registers cron jobs. Environment variables do not win when the same key is stored in `core."keyValuePair"` (`IS_CONFIG_VARIABLES_IN_DB_ENABLED` defaults to true).

`ENCRYPTION_KEY` on the new service must equal production's key. Connected-account tokens and other encrypted columns are `enc:v2:` ciphertext. A different key leaves them unreadable. If this database is fresh and you are not copying, generate a new key; do not reuse production's.

`server-local-data` holds local uploads (`STORAGE_TYPE=local`, path `.local-storage`). Copy it or attachment files 404. Pass both paths; the destination must contain `dda` and must not be the source directory:

```bash
  --local-storage-source /etc/dokploy/compose/<prod-app>/files/server-local-data \
  --local-storage-dest /etc/dokploy/compose/<dda-app>/files/server-local-data
```

Do not copy `redis-data`. Redis holds the job queue; restoring it would replay production jobs. `docker-data` is mounted for layout parity and is not referenced by the current server. Leave it empty.

Start the server only after the script exits 0. Startup runs migrations against the restored database.

## Upstream upgrades

`scripts/dda/sync-upstream.sh` (and the daily 06:17 UTC Action) does two things:

1. Fast-forwards `main` to `twentyhq/twenty` `main` when that is a fast-forward. It does not force-push.
2. Finds the newest `twenty/v*` tag (or `REQUESTED_TAG` from the manual run). If that commit is not already in `dda`, it opens a pull request `dda/upstream-twenty-vX.Y.Z` → `dda`. A clean merge records the tag in `deploy/dda/UPSTREAM_TAG`. A conflict opens a draft pull request that points at the upstream tag so the conflicts are visible.

`deploy/dda/UPSTREAM_TAG` currently says `twenty/v2.71.2`, the newest release tag when this branch was cut. Fork `main` was already on unreleased `2.72.0`, so the first run should not open a pull request until `twenty/v2.72.0` (or later) exists and is not contained in `dda`.

Dry-run locally:

```bash
./scripts/dda/sync-upstream.sh
```

The Action sets `PUSH=1`.

After the upgrade pull request merges, the image workflow runs. Back up, then move `IMAGE_TAG`. Read the core-patch list above before resolving conflicts.

## Local development

Twenty needs **PostgreSQL 15+** and Node `^26.5.1` (see the root `package.json` engines). From a checkout of `dda`:

```bash
bash packages/twenty-utils/setup-dev-env.sh
yarn start
```

`setup-dev-env.sh` starts local Postgres and Redis and initializes the dev database. `yarn start` runs the front end, server, and worker. In the production image, migrations run from `packages/twenty-docker/twenty/entrypoint.sh` before the server listens (`yarn database:init:prod` on an empty database, then `yarn command:prod upgrade`). The worker container sets `DISABLE_DB_MIGRATIONS=true` because the server already applied them.

Upstream's local-setup guide: [docs.twenty.com local setup](https://docs.twenty.com/developers/contribute/capabilities/local-setup).

## License

The server and front end are AGPL-3.0 (`LICENSE`). If a modified build is offered to users over a network, AGPL section 13 requires that those users be able to get the corresponding source. Shipping this image to a client, or letting a client use a modified `crm-dev` (or any later hostname) as their CRM, means offering them the source of that exact build, including these deploy files and any later patches.

The Twenty application exception in `LICENSE` lets a separate app talk to Twenty through the published APIs and SDKs under its own license. Editing Twenty itself and running that build for someone else does not fall under that exception.

Some files in the upstream tree are marked `/* @license Enterprise */` and are not AGPL. This deploy setup does not change them.
