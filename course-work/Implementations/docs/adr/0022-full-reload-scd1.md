# ADR 0022: Full reload, slowly changing dimensions type 1

*Status:* accepted · *Date:* 2026-12-07

## Context
The warehouse must be refreshed from the OLTP data. An incremental load needs change
tracking (watermarks, late-arriving fills that change an order's state, closures that end
a daily-balance series). Dimension attributes can change (a user moves city, a
verification state changes).

## Decision
- `dw.refresh_warehouse()` truncates every fact and dimension in **one** `TRUNCATE ...
  RESTART IDENTITY` (PostgreSQL refuses to truncate a referenced dimension on its own),
  then loads the dimensions (unknown members first) and then the facts.
- A procedure that does not `COMMIT` runs in the caller's transaction: a `CALL` is all or
  nothing, and readers see the old or the new warehouse, never half of it.
- SCD type 1: a dimension row always shows the current values; no history is kept.
- Surrogate keys come from identities, handed out in natural-key order. The same OLTP data
  therefore always gives byte-identical tables (tested with an md5 per table).
- The build calls it once at the end (`09_dw_etl.sql`); refresh again with
  `CALL dw.refresh_warehouse();` as the admin (≈ 2–3 s).

## Consequences
- Simple and always consistent with the source; idempotent by construction.
- A report shows, for example, the city a user lives in now, also for past trades.
- `TRUNCATE` takes an exclusive lock: readers wait for the few seconds of a refresh.
- Fine at this size; a large warehouse would need incremental loads.

## Alternatives considered
- **Incremental load with watermarks:** faster for big data, much more logic and more ways
  to drift from the source.
- **SCD type 2 for dim_account:** would keep address and verification history; the source
  keeps no such history for users (only for account states, which are a fact here).
