# ADR 0021: Data warehouse in its own schema of the same database

*Status:* accepted · *Date:* 2026-12-07

## Context
The course asks for a data warehouse (≥ 3 fact tables, ≥ 6 dimensions) and a Power BI
report on it. The OLTP data lives in schema `public` of database `trading212`. The
warehouse needs to read every OLTP table and must be easy to rebuild with the rest.

## Decision
- The warehouse is schema `dw` in the same database (`db/init/08_dw_schema.sql`).
- It is a constellation: five fact tables share eight dimensions (see `docs/DATA_WAREHOUSE.md`).
- `dw.refresh_warehouse()` (`09_dw_etl.sql`) reads `public` with plain SQL, no copying
  between servers, and `scripts/reset-db.sh` builds OLTP → sample data → warehouse in one run.
- Power BI connects with its own login `t212_report` (`app_report`), which has USAGE on
  `dw` only, so its navigator lists nothing else. Staff may read `dw` as well; the
  application role (`app_service`) has no access.
- `06_access_control.sql` revokes USAGE on `public` from `PUBLIC`, so a role must be
  granted it explicitly (a fresh container and `scripts/reset-db.sh` now behave the same).

## Consequences
- One container, one backup, one set of scripts; the ETL is ordinary SQL in a transaction.
- Heavy report queries would compete with the OLTP load on the same server; for a
  coursework-sized data set (≈ 40 000 warehouse rows) this does not matter.

## Alternatives considered
- **A separate database or server:** closer to a production setup, but needs `dblink` /
  `postgres_fdw` or an external ETL tool, and a second connection to manage.
- **Views over the OLTP tables only:** no ETL, but no surrogate keys, no daily snapshots,
  and every report query recomputes balances.
