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

**Engine: PostgreSQL 17 in Docker** (`course-work/Implementations/docker-compose.yml`, port 5432,
credentials in gitignored `.env`). Schema in `db/init/01_schema.sql`, lookup values in
`02_lookup_data.sql` (identity is BY DEFAULT; lookup ids follow insert order). Init scripts
only run on an empty `pgdata/`. Avoid SQL keywords as column names (hence `unit_count`,
`open_price`...). Done triggers: email lower-case, phone → E.164 (single leading 0 = +359),
transactions immutable except transaction_state_id (no delete), match buy/sell/same-asset.
Seeders store lookup ids but resolve them by name (subquery on the UNIQUE `name`, already
indexed) — never hard-code ids. Docs: `SCHEMA.md` (full reference), `SEEDING.md`.
`03_access_control.sql`: roles app_admin / app_service / app_staff, logins t212_service and
t212_staff (passwords in .env); staff are read-only and write via `request_change`, admin runs
`approve_change` / `reject_change` (change_requests table). `04_sample_data.sql`: sample data
with explicit row ids + setval; balance computed at the end. Host scripts: `./reset-db.sh`
(rebuild, no sudo), `./test-db.sh` (76 tests in db/tests/, rolled back; keep them passing).
Next: balance trigger, a function, data warehouse, Power BI.

## Tables, keys and relationships

Lookup tables (each: `<entity>_id` PK + `name` UNIQUE):
`verification_states`, `account_types`, `account_states`, `transaction_types`,
`transaction_states`, `investment_asset_types`, `time_units`.

| Table | Keys | Other columns |
|---|---|---|
| users | PK user_id; email UNIQUE (lower-cased by trigger), phone UNIQUE; FK id_verification_state_id, FK phone_verification_state_id → verification_states | first_name, surname, email (UNIQUE), phone, password_hash, id_document_number, street, city, postcode |
| accounts | PK account_id; FK user_id (NOT NULL); FK account_type_id | currency, opening_date, balance (derived) |
| account_state_history | PK (account_id, changed_at); account_state_id is a plain FK (one state per moment) | reason (indexed for analytics) |
| investment_assets | PK asset_id; FK asset_type_id | name |
| transactions | PK transaction_id; FK account_id (NOT NULL); FK asset_id (**NULLABLE**); FK transaction_type_id; FK transaction_state_id | number_of_assets, limit_price, amount, created_at |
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
  `account_state_history`. The PK `(account_id, changed_at)` serves that lookup (scanned backwards). No cache unless needed
  (if added, invalidate on every new history write).
- **opening_date** is stored on accounts even though it could be derived from the first
  history row — it never changes, so no drift risk. Write both in one DB transaction.
- **balance** is derived from transactions. If stored as a cache, keep it in sync with
  a **trigger** (planned use of the required trigger) and write inside DB transactions.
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

## Planned required objects
- **Trigger**: keep `accounts.balance` in sync when transactions/matches are written.
- **Function**: e.g. current account state, account balance, or holdings per asset.
- **Stored procedure**: e.g. build candles from matches for an asset/interval/period,
  or place an order.

## Data types
- MS SQL Server: NVARCHAR for human text (Cyrillic names/addresses!), VARCHAR for ASCII
  (password_hash, currency, phone, postcode, lookup names); DATETIME2; INT IDENTITY.
- PostgreSQL: VARCHAR/TEXT everywhere (UTF-8), TIMESTAMPTZ, GENERATED ALWAYS AS
  IDENTITY; trigger = trigger function + trigger; **FKs are not auto-indexed**.

## Known loose ends
- Chen diagram is missing some logical-model columns: transaction `amount`, candle
  `volume`, history `reason`, match `match_id` / `matched_at`; address should be drawn
  as composite (street, city, postcode). Keep both diagrams in sync.
- Chen: `start_time` needs a dashed underline (partial key); the "Requires" diamond
  (candle interval ↔ time unit) needs cardinalities.
- Logical: mark the UNIQUE (time_unit_id, count) constraint; update types once the DB
  engine is chosen.
- Data warehouse not started. Natural fact candidates: transaction matches (fills),
  transactions, account state history, candles.
