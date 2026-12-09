# Trading 212 Database — Reference

PostgreSQL 17 implementation of the logical model in
`diagrams/CourseWork-Logical-Model-Diagram.drawio` (Page-2), with the changes recorded in the
[architecture decision records](adr/README.md). This file documents every table,
constraint, index, trigger, function, procedure, role and permission. How the data is
seeded is described in `SEEDING.md`; installation and running are in `README.md`.

## Files

| File | Contents |
|---|---|
| `docker-compose.yml` | PostgreSQL 17 container (`trading212-db`) |
| `.env.example` | Settings template (copy to `.env`, which is gitignored) |
| `db/init/01_schema.sql` | Tables, constraints, indexes, `lookup_*` helper functions |
| `db/init/02_lookup_data.sql` | Lookup values and candle intervals |
| `db/init/03_functions.sql` | Derived values: state, balance, holdings, reservations, candle buckets |
| `db/init/04_triggers.sql` | Triggers T1–T7, normalisation, ledger rules |
| `db/init/05_procedures.sql` | Stored procedures (the only write path for the app) |
| `db/init/06_access_control.sql` | Roles, change-request table and procedures, permissions, lock-down |
| `db/init/07_sample_data.sql` | Deterministic 15-month simulation (see `SEEDING.md`) |
| `db/init/08_dw_schema.sql` | Data warehouse schema `dw`: dimensions, facts, views, reporting login (see `DATA_WAREHOUSE.md`) |
| `db/init/09_dw_etl.sql` | `dw.refresh_warehouse()` and its first run |
| `db/tests/0*.sql` | Tests per area; `db/tests/lib/` holds the shared prelude, fixture and report |
| `scripts/reset-db.sh` | Rebuilds the database from `db/init/` (deletes all data) |
| `scripts/test-db.sh` | Runs `db/tests/` and the concurrency test from the host |
| `docs/adr/` | Architecture decision records (ADR 0001–0026) |
| `docs/SEEDING.md` | How the sample data is generated and what it contains |
| `docs/DATA_WAREHOUSE.md` | The data warehouse |
| `docs/POWERBI.md`, `powerbi/` | The Power BI report |
| `diagrams/` | Chen, Crow's Foot and data warehouse (UML) diagrams |

## Type mapping

The diagram uses SQL Server types. They are translated as follows:

| Diagram (SQL Server) | PostgreSQL | Why |
|---|---|---|
| `INT` (PK) | `INTEGER GENERATED ALWAYS AS IDENTITY` | Ids are never typed by hand; rows come from the procedures |
| `NVARCHAR(n)` | `VARCHAR(n)` | PostgreSQL stores text as UTF-8, so Cyrillic works without `N` |
| `DATETIME2` | `TIMESTAMPTZ`, default `clock_timestamp()` | An exact moment; real statement time ([ADR 0007](adr/0007-clock-timestamp-for-history.md)) |
| `DECIMAL(p,s)`, `CHAR(3)` | unchanged | |

## Tables

### Lookup tables

Each has `<entity>_id INTEGER` identity as PK and `name VARCHAR(30) NOT NULL UNIQUE`
(`time_units.name` is `VARCHAR(20)`), except `transaction_types`, which is keyed by a text
code ([ADR 0005](adr/0005-text-code-transaction-types.md)). Code never uses numeric
lookup ids: it calls the helpers below, which find the id through the unique index
(`<table>_name_key`) and raise an error for an unknown name.

| Table | PK | Values |
|---|---|---|
| verification_states | verification_state_id | PENDING, VERIFIED, REJECTED |
| account_types | account_type_id | INVEST (stocks and ETFs), CFD, CRYPTO |
| account_states | account_state_id | ACTIVE, FROZEN, CLOSED |
| transaction_types | **transaction_type VARCHAR(10)**, CHECK `^[A-Z_]+$` | BUY, SELL, DEPOSIT, WITHDRAW (+ `name`: Buy, Sell, Deposit, Withdrawal) |
| transaction_states | transaction_state_id | PENDING, PARTIALLY_FILLED, FILLED, CANCELLED, REJECTED |
| investment_asset_types | asset_type_id | STOCK, ETF, CRYPTO, FOREX, COMMODITY, INDEX |
| time_units | time_unit_id | MINUTE, HOUR, DAY, WEEK, MONTH |

Lookup helpers (`01_schema.sql`, STABLE, case-insensitive): `lookup_verification_state`,
`lookup_account_type`, `lookup_account_state`, `lookup_transaction_state`,
`lookup_asset_type`, `lookup_time_unit` — each `(name VARCHAR) RETURNS INTEGER`.

### users

| Column | Type | Constraints |
|---|---|---|
| user_id | INTEGER identity | PK |
| first_name | VARCHAR(50) | NOT NULL |
| surname | VARCHAR(50) | NOT NULL |
| email | VARCHAR(255) | UNIQUE (NULL allowed), CHECK `LIKE '_%@_%'`, lower-cased by trigger (blank → NULL) |
| phone | VARCHAR(20) | UNIQUE (NULL allowed), normalised to E.164 by trigger, CHECK `^\+[1-9][0-9]{7,14}$` |
| password_hash | VARCHAR(255) | NOT NULL |
| id_document_number | VARCHAR(50) | |
| street | VARCHAR(100) | |
| city | VARCHAR(50) | |
| postcode | VARCHAR(20) | |
| id_verification_state_id | INTEGER | NOT NULL, DEFAULT `lookup_verification_state('PENDING')`, FK → verification_states |
| phone_verification_state_id | INTEGER | NOT NULL, DEFAULT PENDING (as above), FK → verification_states |
| registered_at | TIMESTAMPTZ | NOT NULL, DEFAULT clock_timestamp() — **new** (new users per month) |
| is_market_maker | BOOLEAN | NOT NULL, DEFAULT false — **new** ([ADR 0016](adr/0016-market-maker.md)) |

Table CHECK `ck_users_contact`: `email IS NOT NULL OR phone IS NOT NULL` — a user signs up
with an email, a phone number or both. See [Registering a user](#registering-a-user) for
every layer that enforces it.

#### Registering a user

The rule "a user needs an email or a phone number (or both)" is enforced in three layers
([ADR 0020](adr/0020-register-user-procedure.md)). Each one alone would stop a user
without contact; together they give a clear message and cannot be bypassed.

| # | Layer | Where | What it does when the rule is broken |
|---|---|---|---|
| 1 | **Procedure** `register_user` | `05_procedures.sql` | Treats blank values as missing; if both are missing it raises `a user needs an email or a phone number (or both)` **before** writing anything. Also turns a duplicate into `email … is already registered` / `phone number … is already registered` |
| 2 | **Triggers** `trg_users_normalize_email`, `trg_users_normalize_phone` | `04_triggers.sql` | Store the email lower-cased (blank → NULL) and the phone as E.164, so UNIQUE ignores case and spelling |
| 3 | **Table CHECKs** `ck_users_contact`, `users_email_check`, `users_phone_check` | `01_schema.sql` | Refuse the row whoever inserts or updates it (admin, approved change request, a later `UPDATE … SET phone = NULL`) |
| — | **Permissions** | `06_access_control.sql` | The application (`app_service`) has no `INSERT` on `users`: it must call `register_user` |

Flow of `CALL register_user(first_name, surname, email, phone, password_hash, …)`:

1. `email` / `phone` are trimmed; empty strings become NULL.
2. Both NULL → error, nothing is written (the caller's transaction rolls back).
3. `INSERT INTO users …` with `registered_at = p_at or clock_timestamp()`; both verification
   states start `PENDING`, `is_market_maker` stays false.
4. The triggers normalise email and phone; the CHECKs and UNIQUE constraints run.
5. A UNIQUE violation is re-raised with a readable message; any other error is passed on.
6. The new `user_id` is returned in `p_user_id`.

```sql
CALL register_user('Иван', 'Петров', 'ivan@example.com', NULL, '<hash>');       -- email only
CALL register_user('Ivan', 'Petrov', NULL, '0888 123 456', '<hash>');           -- phone only
CALL register_user('Ivan', 'Petrov', NULL, '  ', '<hash>');
-- ERROR:  a user needs an email or a phone number (or both)
```

### accounts

No balance column ([ADR 0004](adr/0004-balance-computed-not-stored.md)) and no state
column ([ADR 0003](adr/0003-account-state-from-history.md)).

| Column | Type | Constraints |
|---|---|---|
| account_id | INTEGER identity | PK |
| user_id | INTEGER | NOT NULL, FK → users; cannot change (T2) |
| account_type_id | INTEGER | NOT NULL, FK → account_types; cannot change (T2) |
| currency | CHAR(3) | NOT NULL, CHECK `^[A-Z]{3}$` |
| opening_date | TIMESTAMPTZ | NOT NULL, DEFAULT clock_timestamp() |

### account_state_history

The current state of an account is its newest row. Append-only.

| Column | Type | Constraints |
|---|---|---|
| account_id | INTEGER | PK, FK → accounts |
| account_state_id | INTEGER | PK, FK → account_states |
| changed_at | TIMESTAMPTZ | PK, DEFAULT clock_timestamp() |
| reason | VARCHAR(255) | indexed for analytics |

### investment_assets

| Column | Type | Constraints |
|---|---|---|
| asset_id | INTEGER identity | PK |
| name | VARCHAR(100) | NOT NULL, **UNIQUE** |
| asset_type_id | INTEGER | NOT NULL, FK → investment_asset_types |

### transactions

A transaction is an intention: an order (BUY/SELL) or a transfer (DEPOSIT/WITHDRAW)
([ADR 0001](adr/0001-orders-are-transactions-fills-are-matches.md),
[ADR 0002](adr/0002-nullable-asset-for-transfers.md)). Once written only its state can
change, along the allowed transitions.

| Column | Type | Constraints |
|---|---|---|
| transaction_id | INTEGER identity | PK |
| account_id | INTEGER | NOT NULL, FK → accounts |
| asset_id | INTEGER | NULL for transfers, FK → investment_assets |
| transaction_type | VARCHAR(10) | NOT NULL, FK → transaction_types |
| transaction_state_id | INTEGER | NOT NULL, FK → transaction_states |
| number_of_assets | DECIMAL(18,6) | CHECK > 0 (fractional shares) |
| limit_price | DECIMAL(18,4) | CHECK > 0; BUY: max price, SELL: min price |
| amount | DECIMAL(18,2) | CHECK > 0 |
| created_at | TIMESTAMPTZ | NOT NULL, DEFAULT clock_timestamp() |

Table CHECKs:
- `ck_transactions_asset_by_type`: `(transaction_type IN ('BUY','SELL')) = (asset_id IS NOT NULL)`
- `ck_transactions_columns_by_type`: orders have `number_of_assets` and `limit_price` and no
  `amount`; transfers have `amount` only. So every order is a limit order
  ([ADR 0015](adr/0015-deferred-market-orders-and-trading-hours.md)).

### transaction_matches

Each row is one fill: part of a BUY matched with part of a SELL. Append-only.

| Column | Type | Constraints |
|---|---|---|
| match_id | INTEGER identity | PK |
| buy_transaction_id | INTEGER | NOT NULL, FK → transactions |
| sell_transaction_id | INTEGER | NOT NULL, FK → transactions |
| quantity | DECIMAL(18,6) | NOT NULL, CHECK > 0 |
| price | DECIMAL(18,4) | NOT NULL, CHECK > 0 |
| matched_at | TIMESTAMPTZ | NOT NULL, DEFAULT clock_timestamp() |

Table CHECK `ck_matches_two_sides`: `buy_transaction_id <> sell_transaction_id`.

### candle_intervals

| Column | Type | Constraints |
|---|---|---|
| interval_id | INTEGER identity | PK |
| unit_count | INTEGER | NOT NULL, CHECK > 0 |
| time_unit_id | INTEGER | NOT NULL, FK → time_units |

`UNIQUE (time_unit_id, unit_count)`. Seeded: 1 MINUTE, 5 MINUTE, 1 HOUR, 1 DAY, 1 WEEK,
1 MONTH, 3 MONTH ([ADR 0009](adr/0009-candle-intervals-and-weak-candles.md)).

### candles

Weak entity, identified by asset + interval + start time.

| Column | Type | Constraints |
|---|---|---|
| asset_id | INTEGER | PK, FK → investment_assets |
| interval_id | INTEGER | PK, FK → candle_intervals |
| start_time | TIMESTAMPTZ | PK |
| open_price | DECIMAL(18,4) | NOT NULL, CHECK > 0 |
| high_price | DECIMAL(18,4) | NOT NULL |
| low_price | DECIMAL(18,4) | NOT NULL |
| close_price | DECIMAL(18,4) | NOT NULL, CHECK > 0 |
| volume | DECIMAL(18,6) | NOT NULL, CHECK >= 0 |

Table CHECK `ck_candles_ohlc`: `low_price <= LEAST(open_price, close_price)` and
`GREATEST(open_price, close_price) <= high_price`.

### change_requests

Writes that a staff user wants to make, waiting for an admin (see
[Access control](#access-control) and [ADR 0018](adr/0018-staff-change-requests.md)).
Defined in `06_access_control.sql`. It is an administrative approval queue and audit trail,
not part of the trading domain: it names its target table in a text column instead of a
foreign key and has no relationships. It is **not on the Chen diagram**; on the logical
diagram it is drawn on its own, without relationship lines, with an explanatory note.

| Column | Type | Constraints |
|---|---|---|
| request_id | INTEGER identity | PK |
| target_table | VARCHAR(63) | NOT NULL — a table in schema `public` |
| row_key | JSONB | Which row, e.g. `{"account_id": 5}`. NULL for INSERT |
| operation | VARCHAR(6) | NOT NULL, CHECK `INSERT` / `UPDATE` / `DELETE` |
| new_values | JSONB | Columns to write, e.g. `{"currency": "GBP"}`. NULL for DELETE |
| reason | VARCHAR(255) | Why the requester wants it |
| requested_by | VARCHAR(63) | NOT NULL — login that filed it |
| requested_at | TIMESTAMPTZ | NOT NULL, DEFAULT now() |
| status | VARCHAR(8) | NOT NULL, DEFAULT `pending`, CHECK `pending` / `approved` / `rejected` |
| reviewed_by | VARCHAR(63) | Admin who approved/rejected |
| reviewed_at | TIMESTAMPTZ | |
| review_note | VARCHAR(255) | |

Table CHECKs: INSERT has `new_values` and no `row_key`; UPDATE has both; DELETE has
`row_key` only. `reviewed_by` and `reviewed_at` are set exactly when `status` is not `pending`.

### Foreign keys

Every FK is `ON DELETE RESTRICT` ([ADR 0008](adr/0008-on-delete-restrict.md)):
nothing is deleted; accounts are closed through their history.

## Indexes

PostgreSQL does not index foreign keys automatically, so every FK column that is not the
first column of a PK or UNIQUE constraint gets its own index (a test checks this):

| Index | Table (columns) | Used by |
|---|---|---|
| ix_users_id_verification_state | users (id_verification_state_id) | FK, verification reports |
| ix_users_phone_verification_state | users (phone_verification_state_id) | FK |
| ix_accounts_user | accounts (user_id) | T1, joins |
| ix_accounts_account_type | accounts (account_type_id) | FK |
| ix_ash_account_changed | account_state_history (account_id, changed_at DESC) | `get_current_account_state` |
| ix_ash_account_state | account_state_history (account_state_id) | FK, reports |
| ix_ash_reason | account_state_history (reason) | analytics (not an FK) |
| ix_investment_assets_type | investment_assets (asset_type_id) | FK |
| ix_transactions_account | transactions (account_id) | balance, reservations, T4 |
| ix_transactions_asset | transactions (asset_id) | holdings, `build_candles` |
| ix_transactions_type | transactions (transaction_type) | FK |
| ix_transactions_state | transactions (transaction_state_id) | FK, open orders |
| ix_matches_buy | transaction_matches (buy_transaction_id) | fills of an order, balance |
| ix_matches_sell | transaction_matches (sell_transaction_id) | fills of an order, balance |
| ix_matches_matched_at | transaction_matches (matched_at) | `build_candles` time window |
| ix_candles_interval | candles (interval_id) | FK |
| ix_change_requests_status | change_requests (status) | finding pending requests |

Created automatically by constraints: every PK (the history PK also serves its
`account_id` FK, the candles PK its `asset_id` FK), every `<table>_name_key`,
`users_email_key`, `users_phone_key`, `investment_assets_name_key` and
`candle_intervals_time_unit_id_unit_count_key` (also serves the `time_unit_id` FK).

## Triggers

Each trigger calls a function of the same name with `fn_` instead of `trg_`. Triggers apply
to every user, including the admin, the procedures and approved change requests. Same-event
triggers fire in name order, hence the `1_`/`2_` prefixes.

| # | Trigger | Table / timing | Rule | Error (example) |
|---|---|---|---|---|
| | `trg_users_normalize_email` | users BEFORE INSERT / UPDATE OF email | Stores `lower(btrim(email))`, so UNIQUE ignores case and spaces; blank → NULL | — |
| | `trg_users_normalize_phone` | users BEFORE INSERT / UPDATE OF phone | Removes spaces and `( ) . -`; `00` → `+`; single leading `0` → `+359`; blank → NULL | — |
| T1 | `trg_accounts_one_active_per_type` | accounts BEFORE INSERT | One account per user and type whose current state is not CLOSED (FROZEN counts) | `user 7 already has an open CFD account (account 12); close it before opening another` |
| T2 | `trg_accounts_lock_owner` | accounts BEFORE UPDATE | `user_id` and `account_type_id` cannot change | `account 12: the owner (user_id) cannot be changed` |
| T3 | `trg_ash_1_closed_is_final` | account_state_history BEFORE INSERT | Nothing after CLOSED; first row ACTIVE; no repeated state; strictly later than the last row and not before `opening_date` | `account 12 is CLOSED; a closed account is final (open a new account instead)` |
| T4 | `trg_ash_2_close_needs_zero_balance` | account_state_history BEFORE INSERT | CLOSED only if `get_balance = 0`, no open orders and no assets held | `cannot close account 12: balance is 500.00 (must be 0)` / `it has 1 open order(s)` / `it still holds asset 3` |
| | `trg_ash_append_only` | account_state_history BEFORE UPDATE / DELETE | History is never changed | `account_state_history is append-only: rows cannot be updated or deleted` |
| T5 | `trg_transactions_trading_rules` | transactions BEFORE INSERT | Owner's ID VERIFIED; account ACTIVE; not before `opening_date`; orders start PENDING, transfers FILLED; BUY: available balance ≥ qty × limit; WITHDRAW: available balance ≥ amount; SELL: available holdings ≥ qty (not for the market maker) | `insufficient available balance on account 5: the order needs 500.00, available 400.00` |
| | `trg_transactions_immutable` | transactions BEFORE UPDATE / DELETE | No delete; only `transaction_state_id` may change, along PENDING → PARTIALLY_FILLED / FILLED / CANCELLED / REJECTED and PARTIALLY_FILLED → FILLED / CANCELLED; FILLED / PARTIALLY_FILLED must agree with the fills; transfers never change | `transaction 40 cannot move from FILLED to PENDING` |
| T6 | `trg_matches_1_validate` | transaction_matches BEFORE INSERT | BUY on the buy side, SELL on the sell side, same asset, different users (no self-trade), both orders PENDING / PARTIALLY_FILLED on ACTIVE accounts, quantity ≤ each remaining quantity, sell limit ≤ price ≤ buy limit, not earlier than either order | `price 100.0100 is above the buy limit 100.0000 of order 41` |
| T7 | `trg_matches_update_order_state` | transaction_matches AFTER INSERT | Sets both orders to FILLED (nothing left) or PARTIALLY_FILLED | — |
| | `trg_matches_append_only` | transaction_matches BEFORE UPDATE / DELETE | Fills are never changed | `transaction_matches is append-only: ...` |

"Available balance" = balance − Σ(remaining quantity × limit price) of the account's open
BUY orders. "Available holdings" = holdings − remaining quantity of open SELL orders.

## Functions

All in `03_functions.sql`, STABLE, executable by every role.

| Function | Returns | Purpose |
|---|---|---|
| `get_current_account_state(account_id)` | VARCHAR | Name of the newest history row's state, NULL if none |
| `get_balance(account_id)` | DECIMAL(18,2) | FILLED deposits − FILLED withdrawals + Σ round(qty × price, 2) of sell fills − same for buy fills |
| `get_reserved_balance(account_id)` | DECIMAL(18,2) | Σ round(remaining × limit, 2) of open BUY orders |
| `get_available_balance(account_id)` | DECIMAL(18,2) | balance − reserved |
| `get_holdings(account_id, asset_id)` | DECIMAL(18,6) | Shares bought − shares sold, from fills |
| `get_available_holdings(account_id, asset_id)` | DECIMAL(18,6) | holdings − remaining quantity of open SELL orders |
| `get_remaining_quantity(transaction_id)` | DECIMAL(18,6) | `number_of_assets` − Σ fills; NULL for transfers |
| `candle_bucket_start(ts, unit, count)` | TIMESTAMPTZ | Start of the candle containing `ts` (UTC; weeks start Monday; months are calendar months) |
| `lookup_*` (6 helpers) | INTEGER | Lookup id by unique name (see [Lookup tables](#lookup-tables)) |

## Stored procedures

All in `05_procedures.sql` (except the change-request ones), `SECURITY DEFINER` with
`SET search_path = public, pg_temp`. `p_at` (default `clock_timestamp()`) is the time of the
event; only the seeder passes it. `INOUT p_..._id` returns the new row's id (from PL/pgSQL
pass a variable for it, e.g. `CALL deposit(acc, 100, NULL, v)`).

| Procedure | Who can call it | What it does |
|---|---|---|
| `register_user(first_name, surname, email, phone, password_hash, id_document_number, street, city, postcode, p_at, INOUT user_id)` | admin, service | Creates a user; requires an email or a phone (or both), readable errors for duplicates. The application's only way to create users ([details](#registering-a-user)) |
| `create_account(user_id, account_type, currency, p_at, INOUT account_id)` | admin, service | Locks the user, inserts the account and its first ACTIVE history row ("Account opened") in one transaction. T1 checks it |
| `close_account(account_id, reason, p_at)` | admin, service | CLOSED history row; T3/T4 check it |
| `freeze_account(account_id, reason, p_at)` | admin, service, compliance | ACTIVE → FROZEN |
| `unfreeze_account(account_id, reason DEFAULT 'Unfrozen', p_at)` | admin, service, compliance | FROZEN → ACTIVE |
| `place_order(account_id, asset_id, side, quantity, limit_price, p_at, INOUT transaction_id)` | admin, service | Locks the account (`FOR UPDATE`), inserts a PENDING BUY/SELL; T5 checks it |
| `deposit(account_id, amount, p_at, INOUT transaction_id)` | admin, service | Locks the account, inserts a FILLED DEPOSIT |
| `withdraw(account_id, amount, p_at, INOUT transaction_id)` | admin, service | Locks the account, inserts a FILLED WITHDRAW; T5 checks the balance |
| `cancel_order(transaction_id)` | admin, service | PENDING / PARTIALLY_FILLED → CANCELLED (fills are kept, the rest is released) |
| `reject_order(transaction_id)` | admin, service | PENDING (no fills) → REJECTED: the platform refuses an order |
| `record_match(buy_id, sell_id, quantity, price, p_at, INOUT match_id)` | admin, service | Locks both orders (lower id first), inserts the fill; T6 validates, T7 updates states. Simulates the matching service |
| `build_candles(asset_id, interval_id, from, to, INOUT candles)` | admin, service | OHLC + volume from fills for one asset (NULL = all) and interval, for every bucket starting in [bucket(from), to). Whole buckets only, upsert, no candle without fills; returns the number written |
| `change_account_state(...)`, `end_order(...)` | (internal) | Shared by the procedures above; not granted |
| `request_change(table, row_key, operation, new_values, reason)` | admin, service, staff, compliance | Files a change request (see below) |
| `approve_change(request_id, note)` | admin | Runs the requested change with the admin's rights; triggers still apply |
| `reject_change(request_id, note)` | admin | Marks a pending request rejected |

Concurrency ([ADR 0011](adr/0011-concurrency-select-for-update.md)): the row lock makes
a second call for the same account wait; its balance check then sees the first order.
`scripts/test-db.sh` proves it with two simultaneous sessions.

`approve_change` details: column names are quoted (`%I`); values are passed as JSON and
converted by `jsonb_populate_record`, so a request cannot inject SQL. UPDATE/DELETE must hit
exactly one row. If the change fails, the call rolls back and the request stays `pending`.

```sql
-- as t212_service (the application)
CALL register_user('Ivan', 'Petrov', 'ivan@example.com', '0888 123 456', '<hash>');  -- returns p_user_id
CALL create_account(42, 'INVEST', 'EUR');          -- returns p_account_id
CALL deposit(120, 500.00);
CALL place_order(120, 7, 'BUY', 2.5, 101.20);      -- returns p_transaction_id
CALL record_match(9001, 9002, 1.5, 101.00);        -- matching service
CALL cancel_order(9001);
SELECT get_balance(120), get_available_balance(120), get_holdings(120, 7);

-- as t212_staff
CALL request_change('users', '{"user_id": 5}', 'UPDATE', '{"city": "Varna"}', 'Customer moved');
-- as the admin
CALL approve_change(4, 'Checked');
```

## Access control

### Roles

| Role | Can log in | Member of | Purpose |
|---|---|---|---|
| `app_admin` | no | — | Group: full rights, approves change requests |
| `app_service` | no | — | Group: **the application role**; writes money and state through procedures only |
| `app_staff` | no | — | Group: employees; read only, writes need approval |
| `app_compliance` | no | — | Group: compliance officers; read, set verification states, freeze / unfreeze ([ADR 0019](adr/0019-compliance-role.md)) |
| `app_report` | no | — | Group: reporting; `SELECT` on schema `dw` only, no USAGE on `public` ([ADR 0021](adr/0021-warehouse-schema-in-same-database.md)) |
| `$POSTGRES_USER` (default `trading212`) | yes | `app_admin` | The admin (also the database superuser; owns the SECURITY DEFINER procedures) |
| `t212_service` | yes | `app_service` | Service login, password `T212_SERVICE_PASSWORD` |
| `t212_staff` | yes | `app_staff` | Staff login, password `T212_STAFF_PASSWORD`; can also read `dw` |
| `t212_compliance` | yes | `app_compliance` | Compliance login, password `T212_COMPLIANCE_PASSWORD` |
| `t212_report` | yes | `app_report` | Power BI login, password `T212_REPORT_PASSWORD`; sees only the warehouse |

Roles belong to the whole PostgreSQL server, so they survive `./scripts/reset-db.sh`.

### Permissions

| | admin | service | staff | compliance |
|---|---|---|---|---|
| SELECT on all tables, EXECUTE functions | yes | yes | yes | yes |
| INSERT / UPDATE / DELETE `accounts`, `account_state_history`, `transactions`, `transaction_matches` | yes | **no** — procedures only ([ADR 0012](adr/0012-write-lockdown-security-definer.md)) | no | no |
| INSERT `users` | yes | **no** — `register_user` only | no | no |
| UPDATE `users` | yes | personal columns only (not `is_market_maker`, `user_id`, `registered_at`) | no | the two verification columns only |
| DELETE `users` | yes (FKs restrict) | no | no | no |
| Write `investment_assets`, `candles`, lookups | yes | yes | no — via `request_change` | no — via `request_change` |
| Write `change_requests` directly | yes | no | no | no |
| `freeze_account` / `unfreeze_account` | yes | yes | no | **yes** |
| Other trading / account procedures | yes | yes | no | no |
| `request_change` | yes | yes | yes | yes |
| `approve_change` / `reject_change` | yes | no | no | no |
| Bound by triggers and constraints | yes | yes | yes | yes |

- USAGE on schema `public` is revoked from `PUBLIC` and granted to the four roles above
  (`app_report` has none). The warehouse schema `dw`: `SELECT` for `app_staff` and
  `app_report`, everything for `app_admin`, nothing for service and compliance;
  `dw.refresh_warehouse()` is admin only (see `DATA_WAREHOUSE.md`).
- `EXECUTE` on every procedure (and `lock_account`) is revoked from `PUBLIC` and granted as shown.
- `ALTER DEFAULT PRIVILEGES` gives tables created later the default rights.
- `approve_change` / `reject_change` also check `pg_has_role(session_user, 'app_admin', 'MEMBER')`.

## Design decisions

The main decisions have their own ADR in [`docs/adr/`](adr/README.md):

| ADR | Decision |
|---|---|
| [0001](adr/0001-orders-are-transactions-fills-are-matches.md) | Orders folded into transactions; fills in `transaction_matches` |
| [0002](adr/0002-nullable-asset-for-transfers.md) | Nullable asset for transfers; type decides direction; positive amounts |
| [0003](adr/0003-account-state-from-history.md) | Account state derived from history |
| [0004](adr/0004-balance-computed-not-stored.md) | Balance computed by functions, not stored |
| [0005](adr/0005-text-code-transaction-types.md) | Text-code PK for `transaction_types`; other lookups by unique name |
| [0006](adr/0006-one-active-account-per-type-closed-is-final.md) | One open account per type; CLOSED is final |
| [0007](adr/0007-clock-timestamp-for-history.md) | `clock_timestamp()` for timestamps |
| [0008](adr/0008-on-delete-restrict.md) | `ON DELETE RESTRICT`; deactivate, never delete |
| [0009](adr/0009-candle-intervals-and-weak-candles.md) | Candle intervals as a lookup; candle is a weak entity |
| [0010](adr/0010-order-state-owned-by-database.md) | Order state maintained by trigger |
| [0011](adr/0011-concurrency-select-for-update.md) | Concurrency: `SELECT ... FOR UPDATE` |
| [0012](adr/0012-write-lockdown-security-definer.md) | Write lock-down: role + SECURITY DEFINER procedures |
| [0013](adr/0013-shared-verification-lookup.md) | Shared verification-state lookup |
| [0014](adr/0014-no-self-trading.md) | Self-trading is rejected |
| [0015](adr/0015-deferred-market-orders-and-trading-hours.md) | Market orders and trading hours deferred |
| [0016](adr/0016-market-maker.md) | Market maker as counterparty of last resort |
| [0017](adr/0017-transfer-states.md) | Deposits and withdrawals settle at once as FILLED |
| [0018](adr/0018-staff-change-requests.md) | Staff changes go through an approval queue (`change_requests`) |
| [0019](adr/0019-compliance-role.md) | Compliance officer role |
| [0020](adr/0020-register-user-procedure.md) | Users are created through `register_user` (email or phone required) |

Smaller decisions:

| Decision | Reason |
|---|---|
| Email or phone required (at least one); email lower-cased by trigger; phone stored as E.164 | `George@x.com` = `george@x.com`; one phone belongs to one user however it was typed. A single leading `0` is assumed Bulgarian (+359) |
| Index on `account_state_history.reason` | Rows never change; useful for `GROUP BY reason` and prefix searches |
| Fill cash rounded to cents | Balances stay at two decimals, so an account can be withdrawn to exactly 0 |
| History and fills are append-only | They record what happened |
| No SQL keywords as column names | Hence `unit_count`, `open_price`, `high_price`, `low_price`, `close_price` |
| Currency conversion out of scope | A price is the same number for EUR, GBP and USD accounts |
| Account type does not restrict assets | The seed keeps INVEST ↔ stocks/ETFs, CRYPTO ↔ crypto, CFD ↔ forex/commodities/indices, but nothing enforces it (possible extension: an account-type ↔ asset-type table) |

## Tests

`./scripts/test-db.sh` sends each `db/tests/0*.sql` file as `lib/begin.sql` + `lib/fixture.sql` +
file + `lib/end.sql`. Each file runs in one transaction that is rolled back, prints
PASS/FAIL per test, and the script exits non-zero if anything fails. `./scripts/test-db.sh 03` runs
one file.

| File | Tests | What is checked |
|---|---|---|
| `01_seed_data.sql` | 27 | The simulated history is consistent (states vs fills, limits, no self-trades, no negative balances or holdings, closed accounts empty, candles vs fills) and rich enough (users, assets, months, orders, freezes, closures) |
| `02_constraints.sql` | 45 | Lookups, users (email-or-phone rule, normalisation, defaults, Cyrillic), keys, GENERATED ALWAYS, ON DELETE RESTRICT, transaction CHECKs, match and candle CHECKs |
| `03_triggers.sql` | 59 | T1–T7, each with passing and failing cases; ledger rules (immutable transactions, valid state transitions, append-only history and fills) |
| `04_functions.sql` | 38 | Balance, reservations, holdings and remaining quantity on a hand-built scenario; current state; candle buckets (weeks, quarters, DST); `build_candles` OHLC/volume per interval, upsert, partial windows |
| `05_procedures.sql` | 51 | Every procedure: success and failure (incl. `register_user`: email only, phone only, both, neither, blanks, duplicates); SECURITY DEFINER + search_path; all FKs RESTRICT and indexed |
| `06_access_control.sql` | 60 | Service lock-down (no direct writes incl. users, procedures work, column grants), compliance rights, staff read-only, approval flow |
| `07_data_warehouse.sql` | 55 | Warehouse against the OLTP tables: counts, sums, daily balances = `get_balance`, unknown and role-playing members, candles vs trades, `dim_date` / `dim_time`, UTC keys, idempotent refresh, access |
| concurrency (in `scripts/test-db.sh`) | 1 | Two sessions buy 800 on an account with 1000 at once: exactly one succeeds |

Role tests use `SET SESSION AUTHORIZATION`, so permissions are tested for real.

## Open questions

1. **`reason` index limits.** It does not help `LIKE '%fraud%'` (no fixed prefix).
2. **Phone country.** A number starting with a single `0` is assumed Bulgarian.
3. **Request status as a lookup table?** `change_requests.status` uses a CHECK, unlike the
   other states in the model.
4. **Staff can read `users.password_hash`.** Column-level `GRANT SELECT (...)` could hide it.
5. **Freezing does not cancel open orders.** They stay open but cannot be matched (T6)
   until the account is unfrozen.
