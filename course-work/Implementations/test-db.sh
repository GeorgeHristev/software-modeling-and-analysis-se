#!/usr/bin/env bash
# Runs every db/tests/*.sql file inside the database container and prints PASS/FAIL per
# test. Tests run in a transaction that is rolled back, so no data is changed.
# Expects the sample data from db/init/04_sample_data.sql (run ./reset-db.sh first if
# the data was changed). Exits with a non-zero code if any test fails.
#
# Usage (from the host):  ./test-db.sh
set -euo pipefail
cd "$(dirname "$0")"

CONTAINER=trading212-db

if ! docker exec "$CONTAINER" true 2>/dev/null; then
    echo "Container $CONTAINER is not running. Start it with: docker-compose up -d" >&2
    exit 1
fi

for f in db/tests/*.sql; do
    echo "== $f"
    docker exec -i "$CONTAINER" sh -c \
        'psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < "$f"
done

echo "All tests passed."
