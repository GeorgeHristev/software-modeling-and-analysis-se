# ADR 0007: clock_timestamp() for history timestamps

*Status:* accepted · *Date:* 2026-12-03

## Context
`now()` returns the start time of the current transaction. `create_account` writes the
account and its first history row in one transaction; freezing and closing in the same
transaction would give two history rows with the **same** `changed_at`, and "newest row" would
be ambiguous.

## Decision
Every timestamp default (`changed_at`, `created_at`, `matched_at`, `opening_date`,
`registered_at`) is `clock_timestamp()`, the actual time of the statement. T3 also rejects a
history row that is not later than the account's last one.

## Consequences
- Rows written in one transaction keep their real order (tested in `04_functions.sql`).
- Timestamps inside one transaction differ slightly; that is the point.

## Alternatives considered
- **A sequence number per account:** exact ordering, but an extra column and still
  needs a time for reporting.
