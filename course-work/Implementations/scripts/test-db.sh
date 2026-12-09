#!/usr/bin/env bash
# Runs every db/tests/*.sql file inside the database container and prints PASS/FAIL per
# test. Each file is sent as lib/begin.sql + lib/fixture.sql + <file> + lib/end.sql and
# runs in one transaction that is rolled back, so no data is changed.
# Then runs a concurrency test (two psql sessions buying at once) in a throw-away
# database built from db/init/01..06 (no sample data), which is dropped afterwards.
#
# Expects the sample data from db/init/07_sample_data.sql (run ./scripts/reset-db.sh first if
# the data was changed). Exits with a non-zero code if any test fails.
#
# Usage (from the host):  ./scripts/test-db.sh            all tests
#                         ./scripts/test-db.sh 03         only files whose name starts with 03
#                         SKIP_CONCURRENCY=1 ./scripts/test-db.sh
set -euo pipefail
cd "$(dirname "$0")/.."   # run from course-work/Implementations

CONTAINER=trading212-db
FILTER=${1:-}

if ! docker exec "$CONTAINER" true 2>/dev/null; then
    echo "Container $CONTAINER is not running. Start it with: docker-compose up -d" >&2
    exit 1
fi

# psql inside the container; database name as first argument, the rest passed on.
psql_in_container() {
    local db=$1; shift
    docker exec -i "$CONTAINER" sh -c \
        'db=$1; shift; psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "${db:-$POSTGRES_DB}" "$@"' psql "$db" "$@"
}

failed_files=()

for f in db/tests/[0-9]*.sql; do
    [[ -n "$FILTER" && "$(basename "$f")" != "$FILTER"* ]] && continue
    echo "== $f"
    if ! cat db/tests/lib/begin.sql db/tests/lib/fixture.sql "$f" db/tests/lib/end.sql | psql_in_container ""; then
        failed_files+=("$f")
    fi
done

# ---------------------------------------------------------------------------
# Concurrency: two sessions place a BUY for 800 on an account with 1000 at the same
# moment. place_order locks the account row (SELECT ... FOR UPDATE), so the second
# session waits for the first to commit and its balance check then fails.
# ---------------------------------------------------------------------------
if [[ -z "$FILTER" && -z "${SKIP_CONCURRENCY:-}" ]]; then
    echo "== concurrency (two sessions buy at once)"
    TEST_DB=trading212_concurrency_test
    psql_in_container "" -c "SET client_min_messages = warning" -c "DROP DATABASE IF EXISTS $TEST_DB" -c "CREATE DATABASE $TEST_DB"
    for f in db/init/0[1-6]_*.sql; do
        psql_in_container "$TEST_DB" -1 < "$f" 2>&1 | grep -v 'already been granted' || true
    done
    psql_in_container "$TEST_DB" <<'SQL'
INSERT INTO investment_assets (name, asset_type_id) VALUES ('Race Asset', lookup_asset_type('STOCK'));
INSERT INTO users (first_name, surname, email, password_hash, id_verification_state_id)
VALUES ('Race', 'Tester', 'race@tests.example.com', 'x', lookup_verification_state('VERIFIED'));
DO $$
DECLARE usr INTEGER := (SELECT user_id FROM users); acc INTEGER; tx INTEGER;
BEGIN
    CALL create_account(usr, 'INVEST', 'EUR', NULL, acc);
    CALL deposit(acc, 1000, NULL, tx);
END $$;
SQL
    # Fresh database: the account and the asset both have id 1.
    buy="BEGIN; CALL place_order(1, 1, 'BUY', 8, 100); SELECT pg_sleep(1); COMMIT;"
    log_a=$(mktemp); log_b=$(mktemp)
    set +e
    echo "$buy" | psql_in_container "$TEST_DB" >"$log_a" 2>&1 &
    pid_a=$!
    echo "$buy" | psql_in_container "$TEST_DB" >"$log_b" 2>&1 &
    pid_b=$!
    wait $pid_a; rc_a=$?
    wait $pid_b; rc_b=$?
    set -e
    orders=$(psql_in_container "$TEST_DB" -At -c "SELECT count(*) FROM transactions WHERE transaction_type = 'BUY'")
    errors=$(cat "$log_a" "$log_b" | grep -c 'insufficient available balance' || true)
    rm -f "$log_a" "$log_b"
    psql_in_container "" -c "DROP DATABASE $TEST_DB"
    if [[ "$orders" == 1 && "$errors" == 1 && $((rc_a + rc_b)) -ne 0 && ( $rc_a -eq 0 || $rc_b -eq 0 ) ]]; then
        echo "PASS  only one of two simultaneous buys passed; the other failed with 'insufficient available balance'"
    else
        echo "FAIL  expected 1 order and 1 balance error, got $orders order(s), $errors error(s) (exit codes $rc_a, $rc_b)"
        failed_files+=("concurrency")
    fi
fi

if (( ${#failed_files[@]} )); then
    echo "FAILED: ${failed_files[*]}" >&2
    exit 1
fi
echo "All tests passed."
