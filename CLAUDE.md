# Trading 212 Database — Coursework Context

## About this project
University database course work by George. The topic is an online platform modelled
after **Trading 212** (a stock / CFD trading app). The design was worked out in a
separate Claude chat; this file carries over every decision and the reasoning behind it.

Diagrams in this folder:
- `CourseWork-Conceptual-diagram.drawio` — conceptual model, **Chen notation**
- `CourseWork-Logical-Model-Diagram.drawio` — logical model, **Crow's Foot notation**

## How to work with George
George is learning. He prefers **hints, clues and guiding questions** over finished
answers, then writes things himself and asks for review. Explain the *why*. When he
asks directly for something to be generated, do it, but point out decisions he should
check. Keep explanations short and conversational.

## Course requirements (summary)
1. Pick an online platform (done: Trading 212).
2. Conceptual (Chen) + logical (Crow's Foot) diagrams. Logical model needs
   **≥ 6 entities, ≥ 30 attributes, ≥ 1 many-to-many**. (All met.)
3. Build the database in MS SQL Server *or another relational DB*:
   - **at least one stored procedure, one function, one trigger**
   - populate it with data
4. Data Warehouse diagram: **≥ 3 fact tables, ≥ 6 dimension tables** (UML notation).
5. Power BI (or similar) report on the database data: **≥ 3 visualisations**.
6. Extras earn bonus points. Upload to GitHub under a fork of the course repo, in
   `course-work/implementations`, with a `README.md` (faculty number, project name,
   short description, install + run instructions).

**Engine: PostgreSQL 17 in Docker on WSL** (`course-work/Implementations/docker-compose.yml`,
container `trading212-db`, port 5432 published to the host, credentials in gitignored `.env`).
The old native PostgreSQL install in WSL is stopped (it used to hold 5432); keep it off.
Faculty number: 2401321047. Requirements as submitted: `course-work/project-template.md`.

### Files (all under `course-work/Implementations/`)
- `db/init/` runs in order: `01_schema` (tables, constraints, indexes, `lookup_*` helpers),
  `02_lookup_data` (+ candle intervals), `03_functions`, `04_triggers`, `05_procedures`,
  `06_access_control`, `07_sample_data` (deterministic 15-month simulation via procedures).
- `db/tests/0*.sql` per area; `db/tests/lib/` = begin (helpers) + fixture + end (report).
- Docs: `README.md` (course README: install/run/Power BI), `SCHEMA.md` (full reference),
  `SEEDING.md`, `docs/adr/0001-…0020` (one decision each; index in `docs/adr/README.md`).

### Scripts (run from `course-work/Implementations/`)
- `./reset-db.sh` — drop schema, rerun all `db/init/*.sql` (~20 s). Init scripts also run
  automatically on `docker-compose up -d` with an empty `pgdata/`.
- `./test-db.sh` — 280 SQL tests (rolled back) + a two-session concurrency test in a
  throw-away DB. `./test-db.sh 03` runs one file; `SKIP_CONCURRENCY=1` skips the race test.
  Keep them all passing.

### Current rules (changed since the original design chat — see ADRs)
- **No balance column.** `get_balance`, `get_available_balance` (minus open-BUY
  reservations), `get_holdings`, `get_available_holdings`, `get_remaining_quantity`,
  `get_current_account_state`. Fill cash = round(qty × price, 2).
- **One open account per type** (T1; FROZEN counts, CLOSED doesn't), not "max 3 incl. closed".
  **CLOSED is final** (T3); come back = new account. Close needs balance 0, no open orders,
  no holdings (T4).
- **`transaction_types` PK is a text code** (`BUY/SELL/DEPOSIT/WITHDRAW`); column
  `transactions.transaction_type`. Other lookups: integer id + UNIQUE upper-case `name`,
  always found via `lookup_*('NAME')`, never numeric ids.
- History PK `(account_id, account_state_id, changed_at)`; all timestamps default
  **`clock_timestamp()`**; history and fills are append-only; every FK ON DELETE RESTRICT;
  identities GENERATED ALWAYS.
- **Triggers own order states** (T7 after each fill); T6 validates fills (no self-trade by
  user, open orders, ACTIVE accounts, limits, remaining qty); T5 trading rules (VERIFIED,
  ACTIVE, orders start PENDING, transfers FILLED, balance/holdings checks).
- Every order needs a limit price (market orders deferred). Deposits/withdrawals settle at
  once as FILLED. `users.is_market_maker` may sell without holdings (seed: "Liquidity Desk").
- **Lock-down:** `app_service` (login t212_service, = the app role) cannot write accounts,
  account_state_history, transactions, transaction_matches directly; it calls the
  SECURITY DEFINER procedures (`create_account`, `close/freeze/unfreeze_account`,
  `place_order`, `deposit`, `withdraw`, `cancel_order`, `reject_order`, `record_match`,
  `build_candles`), which lock rows `FOR UPDATE`. Staff (t212_staff) read-only + change
  requests approved by admin (`approve_change`; `change_requests` is drawn on the logical
  diagram only, unconnected, with a note — ADR 0018). Compliance (t212_compliance): read, update the two verification
  columns, freeze/unfreeze (ADR 0019).
- Users need an email or a phone (or both): `ck_users_contact`; email is nullable. The app
  creates users only with `register_user` (no INSERT grant on users; ADR 0020).
- From PL/pgSQL, procedures with an INOUT id need a variable: `CALL deposit(acc, 100, NULL, v)`.
  CALL arguments cannot contain subqueries.

Next: data warehouse diagram, Power BI report, diagram updates (George does the diagrams).

## Tables, keys and relationships

Lookup tables (each: `<entity>_id` PK + `name` UNIQUE; `transaction_types` is keyed by the text code `transaction_type`):
`verification_states`, `account_types`, `account_states`, `transaction_types`,
`transaction_states`, `investment_asset_types`, `time_units`.

| Table | Keys | Other columns |
|---|---|---|
| users | PK user_id; email UNIQUE (lower-cased by trigger), phone UNIQUE; FK id_verification_state_id, FK phone_verification_state_id → verification_states (default PENDING) | first_name, surname, email, phone, password_hash, id_document_number, street, city, postcode, registered_at, is_market_maker |
| accounts | PK account_id; FK user_id (NOT NULL, locked by T2); FK account_type_id | currency, opening_date (no balance column) |
| account_state_history | PK (account_id, account_state_id, changed_at); index (account_id, changed_at DESC) | reason (indexed for analytics) |
| investment_assets | PK asset_id; FK asset_type_id; name UNIQUE | name |
| transactions | PK transaction_id; FK account_id (NOT NULL); FK asset_id (**NULLABLE**); FK transaction_type (text code); FK transaction_state_id | number_of_assets, limit_price, amount, created_at |
| transaction_matches | PK match_id; FK buy_transaction_id, FK sell_transaction_id → transactions | quantity, price, matched_at |
| candle_intervals | PK interval_id; FK time_unit_id; **UNIQUE (time_unit_id, unit_count)** | unit_count (CHECK > 0) |
| candles | PK (asset_id, interval_id, start_time); asset_id and interval_id are FKs | open_price, high_price, low_price, close_price, volume |

All relationships are one-to-many; the two many-to-many links are resolved by
`account_state_history` and `transaction_matches`.

Participation (mandatory unless noted): every account needs a user and a type; every
account has ≥ 1 state history row; every transaction needs an account, type and state;
a transaction's asset is **optional** (deposits/withdrawals); every candle needs an
asset and an interval. A user may have 0 accounts (Trading 212 limits to 0..3).

## Key design decisions and why
- **No separate orders table.** A transaction row is the *intention* (buy/sell N
  shares, limit price, state). Each *fill* is a row in `transaction_matches`, linking a
  buy transaction and a sell transaction with its own quantity and price. One order can
  fill in several chunks at different prices, so price lives per match, not on the
  transaction. Matching itself is a back-end service; the DB only records results.
- **Deposits/withdrawals** are transactions with `asset_id = NULL` and `amount` set.
  Transaction type (deposit / withdraw / buy / sell) tells them apart; nullness of the
  asset alone does not.
- **limit_price** (not "price ceiling"): max for buys, min for sells. Market orders
  have no limit. The fill price comes from the match.
- **Fractional shares** → quantities are `DECIMAL(18,6)`.
- **Account state** is NOT stored on accounts. Current state = newest row in
  `account_state_history` (`get_current_account_state`, index `ix_ash_account_changed`).
  No cache unless needed (if added, invalidate on every new history write).
- **opening_date** is stored on accounts even though it could be derived from the first
  history row — it never changes, so no drift risk. Write both in one DB transaction.
- **balance** is derived from transactions and fills by `get_balance` — not stored
  (ADR 0004).
- **Holdings / inventory** is NOT a table; derived from fills (could become a view).
- **Verification**: one shared `verification_states` lookup (pending / verified /
  rejected) used by two FKs on users — booleans can't express "pending" vs "rejected".
- **Candles** are a weak entity: identified by asset + interval + start_time. Interval
  lives in `candle_intervals` (count + time_unit), so only defined intervals can exist
  and calendar months work (unit = month, count = 1). Windows with no trades have no
  candle row. Past candles are computed once and stored (they never change).
- **Current/live price** is the last fill or best waiting offer; candles give history.
- Market open/close hours and exchanges were deliberately left out — mention in the
  README as a possible extension.

## Required objects (done)
- Triggers: T1–T7 + normalisation + ledger (12 in total) — `04_triggers.sql`.
- Functions: `get_*` + `candle_bucket_start` + lookup helpers — `03_functions.sql`, `01_schema.sql`.
- Procedures: 13 in `05_procedures.sql` + change-request procedures in `06_access_control.sql`.

## Data types
- MS SQL Server: NVARCHAR for human text (Cyrillic names/addresses!), VARCHAR for ASCII
  (password_hash, currency, phone, postcode, lookup names); DATETIME2; INT IDENTITY.
- PostgreSQL: VARCHAR/TEXT everywhere (UTF-8), TIMESTAMPTZ, GENERATED ALWAYS AS
  IDENTITY; trigger = trigger function + trigger; **FKs are not auto-indexed**.

## Known loose ends
- Diagrams are out of date with the implementation (George updates them himself; never
  edit the .drawio files unless he asks). Changes to draw: `transaction_types` PK → text code
  `transaction_type`, `transactions.transaction_type` FK; remove `accounts.balance`;
  history PK (account_id, account_state_id, changed_at); add `users.registered_at`,
  `users.is_market_maker`; UQ on `investment_assets.name` and `users.phone`; UNIQUE
  (time_unit_id, unit_count); renamed columns (`unit_count`, `open/high/low/close_price`);
  PostgreSQL types. (Done by request on 2026-12-03, logical page of
  `CourseWork-Logical-Model-Diagram.drawio` only: `change_requests` table + note, and a
  `ck_users_contact` note above `users`. Both .drawio files hold the same two pages;
  only the logical file was changed.)
- Chen diagram is missing some logical-model columns: transaction `amount`, candle
  `volume`, history `reason`, match `match_id` / `matched_at`; address should be drawn
  as composite (street, city, postcode). `start_time` needs a dashed underline (partial
  key); the "Requires" diamond (candle interval ↔ time unit) needs cardinalities.
- Data warehouse not started. Natural fact candidates: transaction matches (fills),
  transactions, account state history, candles, daily balance snapshots.
