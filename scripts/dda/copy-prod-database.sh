#!/usr/bin/env bash
# Read-only dump of the production database, restore into the new service, then
# disarm sync, workflows, and outbound email on the copy.
#
# Production is only ever pg_dump'd. Writes require a target container whose
# name contains "dda-twenty", and CONFIRM_TARGET must repeat that name.
#
# Usage, on the Dokploy host, with the new Postgres already up and the new
# server and worker stopped:
#
#   CONFIRM_TARGET=dda-twenty-dda-twenty-db-1 \
#     SOURCE_CONTAINER=twenty-db-1 \
#     TARGET_CONTAINER=dda-twenty-dda-twenty-db-1 \
#     ./scripts/dda/copy-prod-database.sh --replace-target
#
# Find names with: docker ps --format '{{.Names}}'
# Container names come from Dokploy's project name plus the service name.
# The DNS name on dokploy-network is the service name (dda-twenty-db).
#
# Optional file copy (local uploads). Do not copy Redis: its queue would replay
# production jobs. docker-data is unused by the current server; leave it.
#
#   ... --local-storage-source /etc/dokploy/compose/<prod>/files/server-local-data \
#       --local-storage-dest /etc/dokploy/compose/<dda-app>/files/server-local-data

set -euo pipefail

SOURCE_CONTAINER="${SOURCE_CONTAINER:-}"
TARGET_CONTAINER="${TARGET_CONTAINER:-}"
CONFIRM_TARGET="${CONFIRM_TARGET:-}"
PGUSER="${PGUSER:-postgres}"
DATABASE="${DATABASE:-default}"
REPLACE_TARGET=0
LOCAL_SOURCE=""
LOCAL_DEST=""

usage() {
  echo "See the header of scripts/dda/copy-prod-database.sh" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --replace-target) REPLACE_TARGET=1 ;;
    --local-storage-source)
      LOCAL_SOURCE="${2:-}"
      shift
      ;;
    --local-storage-dest)
      LOCAL_DEST="${2:-}"
      shift
      ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
  shift
done

if [ -z "$SOURCE_CONTAINER" ] || [ -z "$TARGET_CONTAINER" ]; then
  echo "Set SOURCE_CONTAINER and TARGET_CONTAINER." >&2
  exit 1
fi

if ! printf '%s' "$SOURCE_CONTAINER" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_.-]+$'; then
  echo "SOURCE_CONTAINER is not a container name." >&2
  exit 1
fi
if ! printf '%s' "$TARGET_CONTAINER" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_.-]+$'; then
  echo "TARGET_CONTAINER is not a container name." >&2
  exit 1
fi
if ! printf '%s' "$DATABASE" | grep -Eq '^[A-Za-z][A-Za-z0-9_]*$'; then
  echo "DATABASE must be a plain identifier." >&2
  exit 1
fi
if ! printf '%s' "$PGUSER" | grep -Eq '^[A-Za-z][A-Za-z0-9_]*$'; then
  echo "PGUSER must be a plain identifier." >&2
  exit 1
fi

case "$TARGET_CONTAINER" in
  twenty-db|twenty-redis|twenty-server|twenty-worker|twenty-change-vol-ownership)
    echo "Refusing to write to production container ${TARGET_CONTAINER}." >&2
    exit 1
    ;;
esac

case "$TARGET_CONTAINER" in
  *dda-twenty*) ;;
  *)
    echo "Refusing: TARGET_CONTAINER must contain dda-twenty." >&2
    exit 1
    ;;
esac

if [ "$SOURCE_CONTAINER" = "$TARGET_CONTAINER" ]; then
  echo "Refusing: source and target are the same container." >&2
  exit 1
fi

if [ "$CONFIRM_TARGET" != "$TARGET_CONTAINER" ]; then
  echo "Refusing. Re-run with CONFIRM_TARGET=${TARGET_CONTAINER} to write to that container." >&2
  exit 1
fi

if [ "$REPLACE_TARGET" -ne 1 ]; then
  echo "Refusing to restore without --replace-target (drops and recreates ${DATABASE} on the target only)." >&2
  exit 1
fi

# Substring match. Production containers are named twenty-server / twenty-worker
# and do not contain dda-twenty-.
RUNNING=$(docker ps --format '{{.Names}}' | grep -E 'dda-twenty-server|dda-twenty-worker' || true)
if [ -n "$RUNNING" ]; then
  echo "Stop the new server and worker before restoring. Still running:" >&2
  echo "$RUNNING" >&2
  exit 1
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DUMP=$(mktemp)
trap 'rm -f "$DUMP"' EXIT

echo "Dumping ${DATABASE} from ${SOURCE_CONTAINER} (read-only pg_dump)."
docker exec "$SOURCE_CONTAINER" \
  pg_dump -U "$PGUSER" -d "$DATABASE" --format=custom --no-owner --no-acl > "$DUMP"

echo "Replacing database ${DATABASE} on ${TARGET_CONTAINER}."
docker exec "$TARGET_CONTAINER" \
  psql -U "$PGUSER" -d postgres -v ON_ERROR_STOP=1 \
  -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${DATABASE}' AND pid <> pg_backend_pid();"
docker exec "$TARGET_CONTAINER" \
  psql -U "$PGUSER" -d postgres -v ON_ERROR_STOP=1 \
  -c "DROP DATABASE IF EXISTS \"${DATABASE}\";"
docker exec "$TARGET_CONTAINER" \
  psql -U "$PGUSER" -d postgres -v ON_ERROR_STOP=1 \
  -c "CREATE DATABASE \"${DATABASE}\" OWNER \"${PGUSER}\";"

echo "Restoring into ${TARGET_CONTAINER}."
docker exec -i "$TARGET_CONTAINER" \
  pg_restore -U "$PGUSER" -d "$DATABASE" --no-owner --no-acl --exit-on-error < "$DUMP"

echo "Disarming mail sync, calendar sync, active workflows, and SMTP on the copy."
docker exec -i "$TARGET_CONTAINER" \
  psql -U "$PGUSER" -d "$DATABASE" -v ON_ERROR_STOP=1 < "${SCRIPT_DIR}/disarm-copied-database.sql"

if [ -n "$LOCAL_SOURCE" ] || [ -n "$LOCAL_DEST" ]; then
  if [ -z "$LOCAL_SOURCE" ] || [ -z "$LOCAL_DEST" ]; then
    echo "Pass both --local-storage-source and --local-storage-dest." >&2
    exit 1
  fi
  SRC_REAL=$(realpath "$LOCAL_SOURCE")
  DEST_REAL=$(realpath -m "$LOCAL_DEST")
  case "$DEST_REAL" in
    "$SRC_REAL"|"$SRC_REAL"/*)
      echo "Refusing: destination is inside the source tree." >&2
      exit 1
      ;;
  esac
  case "$SRC_REAL" in
    "$DEST_REAL"/*)
      echo "Refusing: source is inside the destination tree." >&2
      exit 1
      ;;
  esac
  case "$DEST_REAL" in
    *dda*) ;;
    *)
      echo "Refusing: destination path must contain dda so it is not the production files directory." >&2
      exit 1
      ;;
  esac
  mkdir -p "$DEST_REAL"
  echo "Copying server-local-data from ${SRC_REAL} to ${DEST_REAL}."
  if command -v rsync >/dev/null 2>&1; then
    rsync -a "${SRC_REAL}/" "${DEST_REAL}/"
  else
    cp -a "${SRC_REAL}/." "${DEST_REAL}/"
  fi
  chown -R 1000:1000 "$DEST_REAL" || echo "Could not chown the copy. dda-twenty-change-vol-ownership fixes it on the next deploy."
else
  echo "Skipped server-local-data. Pass --local-storage-source and --local-storage-dest if STORAGE_TYPE=local and uploads must open."
fi

echo "Done. ENCRYPTION_KEY on the new service must equal production's or encrypted fields stay unreadable."
echo "Do not copy Redis. Start dda-twenty-server only after this script exits 0. Migrations run on its startup."
