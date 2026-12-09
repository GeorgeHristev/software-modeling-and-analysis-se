#!/usr/bin/env bash
# Rebuilds the database from db/init/*.sql: drops every table, function and procedure
# (schemas public and dw), then runs the init scripts again in order: OLTP schema ->
# sample data -> data warehouse (filled by its first refresh). ALL DATA IS LOST.
# Roles (users) are server-wide and survive; 06_access_control.sql and 08_dw_schema.sql reuse them.
#
# Usage (from the host):  ./scripts/reset-db.sh
set -euo pipefail
cd "$(dirname "$0")/.."   # run from course-work/Implementations

CONTAINER=trading212-db

if ! docker exec "$CONTAINER" true 2>/dev/null; then
    echo "Container $CONTAINER is not running. Start it with: docker-compose up -d" >&2
    exit 1
fi

psql_in_container() {
    docker exec -i "$CONTAINER" sh -c \
        'psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"' psql "$@"
}

echo "Dropping schemas dw and public..."
psql_in_container -c 'SET client_min_messages = warning; DROP SCHEMA IF EXISTS dw CASCADE; DROP SCHEMA public CASCADE; CREATE SCHEMA public;'

for f in db/init/*.sql; do
    echo "Running $f"
    psql_in_container -1 < "$f"
done

echo "Done."
