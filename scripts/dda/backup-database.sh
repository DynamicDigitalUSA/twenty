#!/usr/bin/env bash
# pg_dump the new service's database. Refuses production container names.
#
#   CONFIRM_TARGET=dda-twenty-dda-twenty-db-1 \
#     TARGET_CONTAINER=dda-twenty-dda-twenty-db-1 \
#     ./scripts/dda/backup-database.sh /var/backups/dda-twenty-$(date -u +%Y%m%dT%H%M%SZ).dump

set -euo pipefail

TARGET_CONTAINER="${TARGET_CONTAINER:-}"
CONFIRM_TARGET="${CONFIRM_TARGET:-}"
PGUSER="${PGUSER:-postgres}"
DATABASE="${DATABASE:-default}"
OUTPUT="${1:-}"

if [ -z "$OUTPUT" ] || [ -z "$TARGET_CONTAINER" ]; then
  echo "Usage: TARGET_CONTAINER=... CONFIRM_TARGET=... $0 <output.dump>" >&2
  exit 1
fi

case "$TARGET_CONTAINER" in
  twenty-db|twenty-redis|twenty-server|twenty-worker|twenty-change-vol-ownership)
    echo "Refusing to read a production container from this script. Use copy-prod-database.sh for the one-way copy." >&2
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

if [ "$CONFIRM_TARGET" != "$TARGET_CONTAINER" ]; then
  echo "Refusing. Re-run with CONFIRM_TARGET=${TARGET_CONTAINER}." >&2
  exit 1
fi

if ! printf '%s' "$DATABASE" | grep -Eq '^[A-Za-z][A-Za-z0-9_]*$'; then
  echo "DATABASE must be a plain identifier." >&2
  exit 1
fi

mkdir -p "$(dirname "$OUTPUT")"
docker exec "$TARGET_CONTAINER" \
  pg_dump -U "$PGUSER" -d "$DATABASE" --format=custom --no-owner --no-acl > "$OUTPUT"
echo "Wrote ${OUTPUT}"
