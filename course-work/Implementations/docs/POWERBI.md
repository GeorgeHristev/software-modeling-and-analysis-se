# Trading 212 — Power BI report

The report on the data warehouse (schema `dw`, see `DATA_WAREHOUSE.md`). It is saved as a
**Power BI Project** in `powerbi/`, so the model and the report are text files that git can
diff:

```
powerbi/
├── trading212_powerbi_report.pbip              open this in Power BI Desktop
├── trading212_powerbi_report.SemanticModel/    the model (TMDL): tables, relationships, measures
└── trading212_powerbi_report.Report/           the report (PBIR JSON): pages and visuals
```

`.pbi/cache.abf` (the imported data) and `.pbi/localSettings.json` are not in git: the
first *Refresh* after cloning loads the data again.

## Opening and refreshing

1. Start the database (`docker-compose up -d` in `course-work/Implementations/`); the
   warehouse is filled by the build (`./scripts/reset-db.sh` or a fresh container).
2. In Windows PowerShell: `Test-NetConnection localhost -Port 5432` → `TcpTestSucceeded : True`.
3. Open `powerbi/trading212_powerbi_report.pbip` in Power BI Desktop (a recent version: the
   project uses the PBIR report format). From the repository inside WSL the path is
   `\\wsl.localhost\<distro>\home\<user>\…\course-work\Implementations\powerbi\`; if Desktop
   refuses a `\\wsl…` path, copy the `powerbi` folder to a Windows folder and open it there.
4. **Home → Refresh**. On first use, Power BI asks for credentials for `localhost:5432;trading212`:
   choose **Database**, user `t212_report`, password `T212_REPORT_PASSWORD` from `.env`
   (type the user name; a pasted leading space makes the login fail). Accept the
   *unencrypted connection* prompt (the local container has no TLS; see README → Power BI).
5. To present without the database: **File → Save as → Power BI file (.pbix)**; the .pbix
   carries the imported data.

`t212_report` is read-only and sees only schema `dw`. (`t212_staff` can read `dw` too, but
it also sees all OLTP tables, so the navigator is cluttered.)

## Model

13 tables (`dim_*`, `fact_*`, the `dw.` prefix removed), imported. Auto date/time is off;
`dim_date` is **marked as the date table** on `full_date`.

**Relationships** (22): every fact → dimension, many-to-one, single direction (the
dimension filters the fact). No fact ↔ fact or dimension ↔ dimension links.

| Fact | Dimensions |
|---|---|
| fact_trade | dim_date, dim_time, dim_asset, dim_account (**buyer: active**, seller: inactive) |
| fact_transaction | dim_date, dim_time, dim_asset, dim_account, dim_transaction_type, dim_transaction_state |
| fact_account_state_change | dim_date, dim_time, dim_account, dim_account_state (**current: active**, previous: inactive) |
| fact_candle | dim_date, dim_time, dim_asset, dim_candle_interval |
| fact_daily_balance | dim_date, dim_account |

**dim_date extras:** `month_name` sorted by `month`; calculated column
`year_month = FORMAT(dim_date[full_date], "yyyy-MM")` (the month axis of the charts: sorts
correctly as text and never mixes up years); hierarchy *Year-Month* (year → quarter →
month_name) for drilling.

**Hidden** from report view: every `*_key` column and the raw non-additive / semi-additive
columns (`price`, `limit_price`, `open/high/low/close_price`, `cash_balance`), so a report
author uses the measures below instead of an accidental *Sum of price*. IDs (`match_id`,
`account_id`, …) and date parts never summarise.

## Measures

On the fact tables, in display folders. Money is shown with 2 decimals but **without a
currency sign**: accounts are in EUR, GBP or USD and the project has no currency conversion
(the sample data uses the same price numbers for all), so the totals are "amounts in
account currency".

| Folder | Measure | DAX (short) | Type / why |
|---|---|---|---|
| Trading | **Trade Value** | `SUM(trade_value)` | additive: cash moved by the fills |
| | **Shares Traded** | `SUM(quantity)` | additive |
| | **Trades** | `COUNTROWS(fact_trade)` | additive: number of fills |
| | **Avg Fill Price** | `DIVIDE([Trade Value], [Shares Traded])` | price is **non-additive**: a volume-weighted average instead of a sum (only meaningful for one asset) |
| | **Avg Seconds to Fill** | `AVERAGE(seconds_to_fill)` | an average, not a sum |
| | **Avg Hours to Fill** | `[Avg Seconds to Fill] / 3600` | same in hours (≈ 16 h), for the card |
| | **Trade Value as Seller** | `CALCULATE([Trade Value], USERELATIONSHIP(seller_account_key, dim_account[account_key]))` | **role-playing**: account slicers filter the buyer by default; this measure switches to the inactive seller relationship |
| Orders & cash | **Orders** | rows with `type_code IN {"BUY","SELL"}` | additive; excludes deposits / withdrawals |
| | **Fill Rate** | filled orders ÷ orders | ratio: computed from two sums, never averaged |
| | **Deposits**, **Withdrawals** | `SUM(amount)` for DEPOSIT / WITHDRAW in state FILLED | additive (all transfers are FILLED, ADR 0017; the filter keeps it correct if pending ones are added) |
| | **Net Deposits** | `[Deposits] - [Withdrawals]` | additive |
| Balances | **Cash Balance** | `CALCULATE(SUM(cash_balance), LASTDATE(dim_date[full_date]))` | **semi-additive**: summed over accounts, but only on the last day of the selected period (a month shows its month-end balance, not 30 balances added up) |
| Accounts | **State Changes** | `COUNTROWS(fact_account_state_change)` | additive |
| | **Accounts Opened** | state changes with `previous_state_key = 0` (NONE) | uses the unknown member 0 = an account's first row |
| | **Freezes & Closures** | state changes into FROZEN or CLOSED | additive |
| Prices | **Close Price** | `AVERAGE(close_price)` | non-additive; use with one asset and one interval |
| | **Candle Volume** | `SUM(volume)` | additive within one interval (a trade is in the 1-hour, 1-day and 1-month candle) — page 3 filters to 1 day |

## Pages

All pages are 1280 × 720 with a title, 16 px margins and the default Fluent 2 theme. Dates
and times are UTC (ADR 0023).

### 1. Trading overview
| Visual | Fields | Question |
|---|---|---|
| Slicers | `dim_date[full_date]` (range), `dim_asset[asset_type]`, `dim_account[account_type]` (buyer) | narrow every visual to a period, asset type or account type |
| 4 cards | Trade Value · Trades · Fill Rate · Avg Hours to Fill | how much was traded, how often, how many orders filled, how long they waited |
| Line chart | Trade Value by `year_month`, legend `asset_type` | how trading value develops per month and which asset types drive it |
| Bar chart (Top N = 10) | Trade Value by `asset_name` | which assets are traded most |
| Donut | Orders by `dim_transaction_state[state_name]` | what happens to orders: filled, cancelled, rejected, still open |

### 2. Accounts & money — page filter `dim_account[is_market_maker] = False`
The market maker ("Liquidity Desk", ADR 0016) holds a 1.5 billion liquidity deposit; without
this filter it would flatten every money chart.

| Visual | Fields | Question |
|---|---|---|
| 3 cards | Net Deposits · Cash Balance · Accounts Opened | how much customer money came in, how much is held now, how many accounts |
| Clustered column | Deposits and Withdrawals by `year_month` | money in vs out per month |
| Clustered column | Accounts Opened by `year_month`, legend `account_type` | growth per month and product (Invest / CFD / Crypto) |
| Stacked bar | Freezes & Closures by `fact_account_state_change[reason]`, legend new state | why accounts get frozen or closed (compliance view) |
| Line chart | Cash Balance by `year_month` | customer cash at each month end — the semi-additive measure in action |

### 3. Prices — page filter `dim_candle_interval[label] = '1 day'`
| Visual | Fields | Question |
|---|---|---|
| Slicer (single select, default Bitcoin) | `dim_asset[asset_name]` | choose one asset |
| Line chart | Close Price by `dim_date[full_date]` | its price history |
| Column chart (same width and x position) | Candle Volume by `full_date` | traded volume under the price, day by day |

### 4. Trading mix (bonus)
| Visual | Fields | Question |
|---|---|---|
| Matrix | Trade Value, rows `asset_type`, columns `dim_account[account_type]` (buyer) | which products are traded from which account type |
| Column chart | Trades by `dim_time[hour]`, legend `part_of_day` | when (UTC) customers trade |

## Check numbers

With the sample data and no slicer selection; compare after a refresh.

| Where | Value | SQL |
|---|---|---|
| p1 Trade value | 546,993.47 | `SELECT sum(trade_value) FROM dw.fact_trade` |
| p1 Trades | 3,082 | `SELECT count(*) FROM dw.fact_trade` |
| p1 Order fill rate | 93.3 % (4,373 of 4,689) | orders = BUY + SELL rows of `fact_transaction` |
| p1 Avg hours to fill | 16.2 | `SELECT avg(seconds_to_fill) / 3600 FROM dw.fact_trade` |
| p1 Top 3 assets | Bitcoin 120,851.00 · Ethereum 72,038.12 · XRP 30,256.55 | |
| p1 Donut | FILLED 4,373 · CANCELLED 232 · REJECTED 57 · PENDING 25 · PARTIALLY_FILLED 2 | |
| p2 Net deposits | 331,341.61 (deposits 415,856.53 − withdrawals 84,514.92) | customers only |
| p2 Cash balance | 127,011.84 (Nov 2026 month end; Oct 123,806.13) | customers only |
| p2 Accounts opened | 117 (+ 3 market-maker accounts = 120) | |
| p2 Net deposits 2025-09 / 2026-10 | 18,937.11 / 40,403.47 | |
| p2 Freezes & closures | 30 | |
| p3 Bitcoin close on 2026-11-30 | 33,395.96 | |
| p4 CRYPTO × CRYPTO | 301,778.39 | |

## Screenshots

`docs/img/powerbi-page1.png` … `powerbi-page3.png` (see README).
