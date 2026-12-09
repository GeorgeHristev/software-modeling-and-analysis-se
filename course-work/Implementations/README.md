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
- **Data warehouse** (schema `dw`): a constellation of 5 fact tables (trades, transactions,
  account state changes, candles, daily balances) and 8 dimensions, reloaded by
  `dw.refresh_warehouse()`, read by Power BI through a login that sees only `dw`.

Course requirements: diagrams (`diagrams/CourseWork-Conceptual-diagram.drawio` — Chen,
`diagrams/CourseWork-Logical-Model-Diagram.drawio` — Crow's Foot,
`diagrams/CourseWork-DataWarehouse-Diagram.drawio` — UML), ≥ 1 stored procedure (16),
≥ 1 function (15), ≥ 1 trigger (12), populated with data; data warehouse with 5 fact
tables and 8 dimensions; Power BI report with 4 pages and 26 visuals (see below).

| Document | Contents |
|---|---|
| [`docs/SCHEMA.md`](docs/SCHEMA.md) | Every table, constraint, index, trigger, function, procedure, role and permission |
| [`docs/SEEDING.md`](docs/SEEDING.md) | How the sample data is generated and what it contains |
| [`docs/DATA_WAREHOUSE.md`](docs/DATA_WAREHOUSE.md) | The warehouse: grains, measures, unknown and role-playing members, ETL, refresh |
| [`docs/POWERBI.md`](docs/POWERBI.md) | The Power BI report: model, measures, pages, check numbers |
| [`docs/adr/`](docs/adr/README.md) | 26 architecture decision records (why things are the way they are) |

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
triggers → procedures → access control → sample data → warehouse schema → warehouse load;
about 25 seconds). This only happens when `pgdata/` is empty.

> **Upgrading an existing `.env`:** the warehouse added `T212_REPORT_PASSWORD`. Add it to
> `.env`, then `docker-compose up -d` (recreates the container, data is kept) and
> `./scripts/reset-db.sh`. With docker-compose 1.29 the recreate can fail with
> `KeyError: 'ContainerConfig'`; then `docker rm` the renamed old container
> (`docker ps -a`, `<id>_trading212-db`) and run `docker-compose up -d` again.

> **Port 5432 already taken?** If PostgreSQL is also installed directly in WSL (or on
> Windows), it may already listen on 5432; the container then starts but its port is
> **not** published, and clients reach the other server instead. Set `POSTGRES_PORT=5433`
> in `.env`, then `docker-compose down && docker-compose up -d` (data in `pgdata/` is kept).
> Check with `docker port trading212-db`.

## Running

```bash
./scripts/reset-db.sh     # rebuild the database and the warehouse from db/init/ (ALL DATA IS LOST, ~25 s)
./scripts/test-db.sh      # all tests; PASS/FAIL per test; exit code 0 = all passed
./scripts/test-db.sh 07   # only db/tests/07_*.sql (the warehouse)
```

`scripts/test-db.sh` runs 335 SQL tests (each file in a transaction that is rolled back, so the
data is unchanged; 55 of them reconcile the warehouse with the OLTP tables) and a
concurrency test with two simultaneous sessions in a throw-away database.

Reload only the warehouse after changing OLTP data (≈ 3 s, admin only):

```bash
docker exec -it trading212-db psql -U trading212 -d trading212 -c 'CALL dw.refresh_warehouse();'
```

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
| `t212_staff` | employee | reads (incl. the warehouse); asks for changes with `request_change` (an admin approves) |
| `t212_report` | reporting (Power BI) | reads the warehouse schema `dw` only; nothing else is visible |

Passwords are in `.env`. See `docs/SCHEMA.md` → Access control for the full permission table.

## Power BI

### 1. Check that Windows can reach the database

The container publishes `POSTGRES_PORT` (default 5432) on all interfaces, and WSL 2
forwards `localhost` to Windows. In WSL:

```bash
docker port trading212-db                 # 5432/tcp -> 0.0.0.0:5432
ss -ltnp | grep 5432                      # LISTEN 0.0.0.0:5432 and [::]:5432
psql -h localhost -U t212_report -d trading212 -c 'SELECT count(*) FROM dw.fact_trade'
```

In Windows PowerShell:

```powershell
Test-NetConnection localhost -Port 5432   # TcpTestSucceeded : True
```

If it says `False`: make sure no other PostgreSQL runs on 5432 (native WSL service:
`sudo systemctl disable --now postgresql`; on Windows: Services → postgresql-x64-NN), or
check that `localhostForwarding` is not set to `false` in `%UserProfile%\.wslconfig`
(then `wsl --shutdown`). As a last resort use the WSL address from `hostname -I` as server.

### 2. Connect

Power BI Desktop → **Get data → PostgreSQL database**:

| Setting | Value |
|---|---|
| Server | `localhost:5432` (or `localhost:<POSTGRES_PORT>`) |
| Database | `trading212` (`POSTGRES_DB`) |
| Data connectivity mode | **Import** |
| Authentication | *Database*: user `t212_report`, password `T212_REPORT_PASSWORD` from `.env` |

`t212_report` sees only schema `dw`, so the navigator lists just the warehouse.

**Encryption:** the local container runs without TLS. If Power BI says it cannot connect
with an encrypted connection, answer *OK* to connect unencrypted, or untick it under
*File → Options and settings → Data source settings → localhost:5432;trading212 → Edit
Permissions → Encrypt connections*. The traffic never leaves the machine; nothing else
needs to change. (Proper alternative: enable `ssl = on` in the container with a certificate
Windows trusts.)

### 3. Open the report

The finished report is a Power BI Project in `powerbi/`: open
`powerbi/trading212_powerbi_report.pbip` and click **Refresh** (credentials as above). The
model (relationships, date table, 18 measures) is already set up; details, measure types
and check numbers are in [`docs/POWERBI.md`](docs/POWERBI.md). Save as `.pbix` for an offline copy.

| Page | Visuals | Questions |
|---|---|---|
| 1. Trading overview | date / asset type / account type slicers; cards Trade value, Trades, Fill rate, Avg hours to fill; trade value per month by asset type (line); top 10 assets (bar); orders by state (donut) | how much is traded, in what, and what happens to orders |
| 2. Accounts & money (customers only) | cards Net deposits, Cash balance, Accounts opened; deposits vs withdrawals per month; accounts opened per month by type; freeze / closure reasons; month-end cash (line) | money flows, growth, compliance actions |
| 3. Prices (1-day candles) | asset slicer (Bitcoin); daily close price (line) over daily volume (column) | price history of one asset |
| 4. Trading mix (bonus) | matrix asset type × buyer account type; trades by hour of day | who trades what, and when |

![Trading overview](docs/img/powerbi-page1.png)
![Accounts & money](docs/img/powerbi-page2.png)
![Prices](docs/img/powerbi-page3.png)

*(Screenshots: take them in Power BI Desktop after a refresh and save them under `docs/img/`.)*

## Project structure

```
course-work/Implementations/
├── README.md                     this file
├── docker-compose.yml            PostgreSQL 17 container (trading212-db)
├── .env.example                  settings template → copy to .env (gitignored)
├── diagrams/
│   ├── CourseWork-Conceptual-diagram.drawio      conceptual model (Chen) + logical page
│   ├── CourseWork-Logical-Model-Diagram.drawio   logical model (Crow's Foot) + Chen page
│   └── CourseWork-DataWarehouse-Diagram.drawio   data warehouse (UML)
├── db/
│   ├── init/      01_schema … 07_sample_data, 08_dw_schema, 09_dw_etl  (run in order)
│   └── tests/     01_seed_data … 07_data_warehouse, lib/ (prelude, fixture, report)
├── scripts/
│   ├── reset-db.sh               rebuild database + warehouse
│   └── test-db.sh                run all tests
├── powerbi/                      Power BI Project (.pbip: TMDL model + PBIR report)
└── docs/
    ├── SCHEMA.md, SEEDING.md, DATA_WAREHOUSE.md, POWERBI.md
    ├── adr/                      0001 … 0026 architecture decision records
    └── img/                      report screenshots
```

## Possible extensions

Market orders and exchange trading hours ([ADR 0015](docs/adr/0015-deferred-market-orders-and-trading-hours.md)),
pending deposits/withdrawals ([ADR 0017](docs/adr/0017-transfer-states.md)), currency
conversion, restricting which asset types each account type may trade, and a cached
balance if reads ever become a bottleneck.
