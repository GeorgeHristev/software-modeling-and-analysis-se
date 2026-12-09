# Trading 212 — Data Warehouse

The analytical side of the project: a star / constellation schema `dw` in the same
PostgreSQL database as the OLTP tables, reloaded from them by one procedure, and read by
Power BI. Files: `db/init/08_dw_schema.sql` (tables, views, access) and
`db/init/09_dw_etl.sql` (`dw.refresh_warehouse()`); tests in `db/tests/07_data_warehouse.sql`.
Decisions: [ADR 0021–0026](adr/README.md).

## Purpose

The OLTP schema is normalised and stores no derived values (no balance, no holdings, no
current state). Questions such as "trading value per month by asset type", "how long do
orders wait for a fill" or "cash held on the platform at the end of each month" would mean
large joins and ledger replays on every query. The warehouse answers them with one join
from a fact to its dimensions, with names instead of ids, and with a date dimension that
Power BI can slice by month, quarter, week or weekday.

## The constellation

Five fact tables share eight dimensions (≥ 3 facts and ≥ 6 dimensions required).

```
                      dim_date   dim_time
                          \         /
  dim_candle_interval — fact_candle — dim_asset — fact_trade — dim_account (buyer)
                                          |            \
  dim_transaction_type — fact_transaction             dim_account (seller)
  dim_transaction_state —/      |
                          dim_account — fact_daily_balance
                                |
                     fact_account_state_change — dim_account_state (current)
                                               — dim_account_state (previous)
```

Every fact also references `dim_date` and `dim_time` (`fact_daily_balance`: date only).

| Fact | dim_date | dim_time | dim_account | dim_asset | dim_transaction_type | dim_transaction_state | dim_account_state | dim_candle_interval |
|---|---|---|---|---|---|---|---|---|
| fact_trade | ✓ | ✓ | buyer, seller | ✓ | | | | |
| fact_transaction | ✓ | ✓ | ✓ | ✓ (0 = N/A) | ✓ | ✓ | | |
| fact_account_state_change | ✓ | ✓ | ✓ | | | | current, previous | |
| fact_candle | ✓ | ✓ | | ✓ | | | | ✓ |
| fact_daily_balance | ✓ | | ✓ | | | | | |

## Dimensions

| Table | Key | Columns | Rows* | Notes |
|---|---|---|---|---|
| `dim_date` | `date_key` = yyyymmdd | full_date, day, month, month_name, quarter, year, week_of_year (ISO), day_of_week (1 = Monday), is_weekend | 518 | Every day from the first to the last date in the data, gaps included |
| `dim_time` | `time_key` = hhmm | hour, minute, part_of_day (Night 0–5, Morning 6–11, Afternoon 12–17, Evening 18–23) | 1 440 | One row per minute |
| `dim_account` | `account_key` | account_id, account_type, currency, opened_date, user_id, user_city, user_verification, is_market_maker | 120 | User folded in: star, not snowflake (ADR 0025) |
| `dim_asset` | `asset_key` | asset_id, asset_name, asset_type | 37 | **0 = 'N/A'** for deposits / withdrawals |
| `dim_transaction_type` | `transaction_type_key` | type_code, type_name, direction | 4 | direction: DEPOSIT, SELL = IN; WITHDRAW, BUY = OUT |
| `dim_transaction_state` | `transaction_state_key` | state_name, is_final | 5 | FILLED, CANCELLED, REJECTED are final |
| `dim_account_state` | `account_state_key` | state_name | 4 | **0 = 'NONE'** = previous state of a first row |
| `dim_candle_interval` | `interval_key` | label ('5 minutes', '1 month'), time_unit, unit_count | 7 | |

\* with the sample data.

## Facts

| Table | Grain | Key | Measures | Rows* |
|---|---|---|---|---|
| `fact_trade` | one fill (`transaction_matches` row) | `match_id` | quantity (A), price (N), trade_value = round(quantity × price, 2) (A), seconds_to_fill = matched_at − buy order's created_at (A**) | 3 082 |
| `fact_transaction` | one transaction (order, deposit, withdrawal) as placed, with its current state | `transaction_id` | requested_quantity (A), limit_price (N), amount (A), filled_quantity (A), filled_value (A), fill_count (A) | 5 581 |
| `fact_account_state_change` | one state change of one account | (account_key, account_state_key, changed_at) | days_in_previous_state (A**) | 155 |
| `fact_candle` | one asset × interval × start moment (periodic snapshot) | (asset_key, interval_key, date_key, time_key) | open/high/low/close_price (N), volume (A†), trade_count (A†) | 5 740 |
| `fact_daily_balance` | one account per day, opening day → closing day or last date (periodic snapshot) | (date_key, account_key) | cash_balance (**S**), deposits, withdrawals, buy_value, sell_value (A) | 25 531 |

A = additive, S = semi-additive, N = non-additive.
\*\* Summable, but usually averaged. † Additive within one interval only: the same trade is
in a 1-hour, a 1-day and a 1-month candle, so always filter on one interval.

### Measure types
- **Additive** — can be summed over every dimension: quantities, values, counts, flows.
- **Semi-additive** — `cash_balance` can be summed across accounts on one day ("cash on the
  platform on 30 Nov"), but **never across days**; for a month take the last day
  (DAX: `CALCULATE(SUM(fact_daily_balance[cash_balance]), LASTDATE(dim_date[full_date]))`).
- **Non-additive** — prices and limit prices: use average, min, max, first or last, never sum.
  An average fill price weighted by quantity is `SUM(trade_value) / SUM(quantity)`.

### Degenerate dimensions
`fact_trade.match_id`, `buy_transaction_id`, `sell_transaction_id`,
`fact_transaction.transaction_id` and `fact_account_state_change.reason` are kept on the
fact without a dimension table: they identify or describe a single event.

### Role-playing dimensions
- `dim_account` plays **buyer** and **seller** in `fact_trade`.
- `dim_account_state` plays **current** and **previous** state in `fact_account_state_change`.

Power BI allows only one active relationship between two tables. Either relate the second
role as inactive and use `USERELATIONSHIP` in a measure, or load the views
`dw.v_buyer_account`, `dw.v_seller_account` and `dw.v_previous_account_state` as separate
tables (each with a readable label such as `#42 INVEST EUR (Sofia)`), so every relationship
is active. The report in `powerbi/` uses the first way (see `POWERBI.md`).

### Unknown members (ADR 0024)
- `dim_asset` 0 = 'N/A': deposits and withdrawals have no asset.
- `dim_account_state` 0 = 'NONE': the state before an account's first history row.

Fact keys are never NULL, so no row is lost in a join or shown as "(Blank)".

## Time zone (ADR 0023)

Every date key, time key and calendar day is taken in **UTC**, explicitly
(`dw.date_key`, `dw.time_key`, `dw.utc_date`), whatever the session's `TimeZone`. This
matches the server, the seed and the candle buckets. Times shown in reports are UTC.

## ETL: `dw.refresh_warehouse()` (ADR 0022)

A full reload, SCD type 1, in one transaction:

1. `TRUNCATE` every fact and dimension in one statement, `RESTART IDENTITY`.
2. Dimensions: `dim_date` (range = first..last date found in accounts, history,
   transactions, fills and candles), `dim_time`, then the others from the OLTP tables and
   lookups. Unknown members are inserted first with key 0.
3. Facts, each in its own commented section:
   - `fact_trade` — fills joined to both orders; asset from the buy order.
   - `fact_transaction` — transactions plus their fills summed per side (0 if none).
   - `fact_account_state_change` — history with `lag()` for the previous state and its duration.
   - `fact_candle` — candles plus a fill count per bucket, using the same
     `candle_bucket_start()` as `build_candles`.
   - `fact_daily_balance` — one row per account and day (`generate_series`), flows per day,
     `cash_balance` as a running total; the last row equals `get_balance()`.

Surrogate keys are given in natural-key order, so running it twice on the same data gives
identical tables (tested with an md5 checksum per table).

### Refreshing

```bash
./scripts/reset-db.sh       # rebuilds everything; the warehouse is filled at the end
# or, after OLTP changes, only the warehouse (about 2–3 s):
docker exec -it trading212-db psql -U trading212 -d trading212 -c 'CALL dw.refresh_warehouse();'
```

Then *Refresh* in Power BI. Only the admin may run the refresh.

## Access

| Login | Warehouse rights |
|---|---|
| `trading212` (admin) | everything, runs the refresh |
| `t212_report` (`app_report`) | `SELECT` on `dw` only — no access to `public`; for Power BI |
| `t212_staff` (`app_staff`) | `SELECT` on `dw` (and on `public`, as before) |
| `t212_service`, `t212_compliance` | none |

`ALTER DEFAULT PRIVILEGES` gives tables and views added to `dw` later the same rights.

## Tests

`./scripts/test-db.sh 07` — 55 tests. It refreshes the warehouse inside the rolled-back transaction
(so the fixture and a small hand-worked scenario are included) and checks: row counts and sums
against the OLTP tables; every account's last daily balance against `get_balance`; no gaps
in the daily series; open / closed account ranges; no NULL fact keys and an FK on every
`*_key`; unknown and role-playing members; 1-day and 1-hour candles against the trades of
that day / hour; `dim_date` without gaps and covering all data; `dim_time` = 1 440; UTC keys
regardless of the session time zone; idempotency (md5 of all 13 tables); and access for the
report, staff and service logins.
