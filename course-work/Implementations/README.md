# Trading 212 Database

| | |
|---|---|
| **Student** | George Hristev |
| **Faculty number** | 2401321047 |
| **Project** | Database for an online trading platform modelled after Trading 212 |
| **Engine** | PostgreSQL 17 (Docker on WSL) |

## Description

Trading 212 is an app for buying and selling stocks, ETFs, crypto currencies and CFDs.
This project models its core as a relational database:

- **Users** (signed up with an email, a phone number or both) with identity and phone verification, and up to one open account per type
  (Invest, CFD, Crypto). Accounts are never deleted; their state (ACTIVE, FROZEN, CLOSED) is
  a history with reasons.
- **Transactions**: deposits, withdrawals and limit orders (BUY / SELL, fractional
  quantities). **Fills** (`transaction_matches`) link a buy order with a sell order at their
  own quantity and price, so one order can fill in several parts.
- **Derived values**, never stored: balance, available balance, holdings
  (functions `get_balance`, `get_available_balance`, `get_holdings`, ...).
- **Candles** (OHLC + volume) per asset and interval, built from the fills.
- **Business rules in the database**: 7 rule triggers (T1–T7) plus ledger triggers,
  stored procedures as the only write path for the application, row locks against double
  spending, roles for the application, staff, compliance officers and admin, and an
  approval queue for staff changes.
- **Sample data**: a deterministic 15-month simulation (91 users, 120 accounts, 36 assets,
  ~5 600 transactions, ~3 100 fills, ~5 700 candles) for the data warehouse and Power BI.

Course requirements: diagrams (`CourseWork-Conceptual-diagram.drawio` — Chen,
`CourseWork-Logical-Model-Diagram.drawio` — Crow's Foot), ≥ 1 stored procedure (16),
≥ 1 function (15), ≥ 1 trigger (12), populated with data.

| Document | Contents |
|---|---|
| [`SCHEMA.md`](SCHEMA.md) | Every table, constraint, index, trigger, function, procedure, role and permission |
| [`SEEDING.md`](SEEDING.md) | How the sample data is generated and what it contains |
| [`docs/adr/`](docs/adr/README.md) | 20 architecture decision records (why things are the way they are) |

## Installation (Windows + WSL 2)

Requirements: WSL 2 (Ubuntu), Docker (Docker Desktop with WSL integration, or Docker
Engine inside WSL) and `docker-compose`.

```bash
git clone <your fork of the course repository>
cd software-modeling-and-analysis-se/course-work/Implementations
cp .env.example .env          # then edit .env and set real passwords
docker-compose up -d          # first start creates the database and runs db/init/*.sql
docker logs -f trading212-db  # wait for "database system is ready to accept connections"
```

The first start runs every script in `db/init/` in order (schema → lookups → functions →
triggers → procedures → access control → sample data; about 20 seconds). This only
happens when `pgdata/` is empty.

> **Port 5432 already taken?** If PostgreSQL is also installed directly in WSL (or on
> Windows), it may already listen on 5432; the container then starts but its port is
> **not** published, and clients reach the other server instead. Set `POSTGRES_PORT=5433`
> in `.env`, then `docker-compose down && docker-compose up -d` (data in `pgdata/` is kept).
> Check with `docker port trading212-db`.

## Running

```bash
./reset-db.sh     # rebuild the database from db/init/ (ALL DATA IS LOST, ~20 s)
./test-db.sh      # all tests; PASS/FAIL per test; exit code 0 = all passed
./test-db.sh 03   # only db/tests/03_*.sql
```

`test-db.sh` runs 280 SQL tests (each file in a transaction that is rolled back, so the
data is unchanged) and a concurrency test with two simultaneous sessions in a throw-away
database.

Open a SQL shell:

```bash
docker exec -it trading212-db psql -U trading212 -d trading212
```

```sql
-- a few things to try
SELECT get_current_account_state(5), get_balance(5), get_available_balance(5);
SELECT a.name, round(sum(m.quantity * m.price), 2) AS turnover
FROM transaction_matches m
JOIN transactions b ON b.transaction_id = m.buy_transaction_id
JOIN investment_assets a ON a.asset_id = b.asset_id
GROUP BY a.name ORDER BY turnover DESC LIMIT 5;
```

### Without Docker (PostgreSQL installed in WSL)

Not used by the scripts above, but the init files are plain psql scripts (tested on
PostgreSQL 17; they need ≥ 14 for `date_bin`):

```bash
export T212_SERVICE_PASSWORD='...' T212_STAFF_PASSWORD='...' T212_COMPLIANCE_PASSWORD='...'
createdb trading212
for f in db/init/*.sql; do psql -X -q -v ON_ERROR_STOP=1 -1 -d trading212 -f "$f" || break; done
```

## Logins

| Login | Role | Can do |
|---|---|---|
| `trading212` (`POSTGRES_USER`) | admin | everything; approves staff change requests |
| `t212_service` | application | reads; writes money and account state only through the procedures |
| `t212_compliance` | compliance officer | reads; sets ID / phone verification; freezes and unfreezes accounts |
| `t212_staff` | employee | reads; asks for changes with `request_change` (an admin approves) |

Passwords are in `.env`. See `SCHEMA.md` → Access control for the full permission table.

## Connecting Power BI (or another client)

| Setting | Value |
|---|---|
| Connector | PostgreSQL database (Power BI Desktop → Get data → PostgreSQL) |
| Server | `localhost:5432` (or `localhost:<POSTGRES_PORT>`; WSL 2 forwards localhost to Windows) |
| Database | `trading212` (`POSTGRES_DB`) |
| User | `t212_staff` — read-only login, can read every table and call the `get_*` functions |
| Password | `T212_STAFF_PASSWORD` from `.env` |
| Data connectivity mode | Import |
| Encryption | Off (local container without TLS) |

Useful for reports: filter customers with `NOT users.is_market_maker` (the market maker is
the platform's own counterparty). Current account state comes from
`get_current_account_state(account_id)`, balances from `get_balance(account_id)`.

## Project structure

```
course-work/Implementations/
├── README.md, SCHEMA.md, SEEDING.md
├── CourseWork-Conceptual-diagram.drawio      Chen
├── CourseWork-Logical-Model-Diagram.drawio   Crow's Foot
├── docker-compose.yml, .env.example
├── reset-db.sh, test-db.sh
├── db/init/        01_schema … 07_sample_data  (run in order)
├── db/tests/       01_seed_data … 06_access_control, lib/ (prelude, fixture, report)
└── docs/adr/       0001 … 0020
```

## Possible extensions

Market orders and exchange trading hours ([ADR 0015](docs/adr/0015-deferred-market-orders-and-trading-hours.md)),
pending deposits/withdrawals ([ADR 0017](docs/adr/0017-transfer-states.md)), currency
conversion, restricting which asset types each account type may trade, and a cached
balance if reads ever become a bottleneck.
