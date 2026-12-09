# Trading 212 Database — Seeding

How the database is filled with data. For tables, triggers and permissions see
`SCHEMA.md`.

## Seed files

Init files live in `db/init/` and run in file-name order.

| File | Contents |
|---|---|
| `01_schema.sql` – `05_procedures.sql` | Tables, functions, triggers, procedures (not seeders) |
| `02_lookup_data.sql` | Values for the 7 lookup tables and the 7 candle intervals |
| `06_access_control.sql` | Roles and permissions (must run before 07, which fills `change_requests`) |
| `07_sample_data.sql` | A deterministic 15-month simulation (2025-09-01 → 2026-11-30) |

## When seeders run

- **Automatically:** on `docker-compose up -d`, but **only when `pgdata/` is empty**.
- **Rebuild:** `./scripts/reset-db.sh` drops everything and runs all `db/init/*.sql` files again
  (about 20 seconds). **All data is lost.**
- **One file by hand:**

  ```bash
  docker exec -i trading212-db sh -c \
    'psql -v ON_ERROR_STOP=1 -1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < db/init/02_lookup_data.sql
  ```

  `-1` runs the whole file in one transaction, so a failing file changes nothing.

Seeders are not re-runnable on their own (lookup names and asset names are `UNIQUE`);
use `./scripts/reset-db.sh`.

## Rules every seeder follows

- **Lookup ids are never typed.** `lookup_account_state('FROZEN')` and friends find the id
  by its unique name and fail loudly on a typo. `transaction_types` is keyed by its code
  (`'BUY'`), so that one is written directly.
- **Money and state go through the procedures.** Accounts, history, transactions and fills
  are written only with `create_account`, `deposit`, `withdraw`, `place_order`,
  `record_match`, `cancel_order`, `reject_order`, `freeze_account`, `unfreeze_account`,
  `close_account` and `build_candles`, so every row has passed T1–T7. Customers are
  created with `register_user` (email or phone required) and their verification outcome is
  set afterwards; the market maker (which needs `is_market_maker`), assets and change
  requests are plain INSERTs by the admin.
- **Events are replayed in time order.** Triggers judge "current state", "available
  balance" and "remaining quantity" from what is already stored, so the simulation walks
  forward day by day with a simulated clock (`seed.clock`). Procedures take an optional
  `p_at` time for this; the application leaves it out.
- **Deterministic.** `setseed(0.212)` fixes every `random()` call, and every loop has an
  `ORDER BY`, so each run produces exactly the same data.

## How the simulation works (`07_sample_data.sql`)

1. **Assets (36).** 16 stocks and 5 ETFs (traded from INVEST accounts), 6 crypto
   currencies (CRYPTO), 3 forex pairs, 3 commodities and 3 indices (CFD). Each has a start
   price, a daily volatility and a popularity weight.
2. **Prices.** A daily geometric random walk per asset (normal steps scaled by its
   volatility, small upward drift). Intraday prices add ±0.2 % noise.
3. **Users (1 + 90).** The market maker "Liquidity Desk" ([ADR 0016](adr/0016-market-maker.md))
   and 90 customers: ~55 % Bulgarian (Cyrillic names, Bulgarian cities, phones typed as
   `0888 123 456`, EUR), ~28 % UK (GBP), ~12 % Germany/Italy/Spain/Czechia (EUR), ~5 % US
   (USD). 12 sign up in September 2025, the rest spread over the period with growth
   towards the end. About 84 % VERIFIED, 8 % PENDING, 8 % REJECTED (recent sign-ups are
   more often still PENDING). Some emails are typed in mixed case; some users have no phone and a few signed up with a
   phone number only (no email).
4. **Account plan.** Verified users open a first account (75 % INVEST) 1–3 days after
   signing up, and maybe more types 5–150 days later (1–3 accounts each). 40 % of PENDING
   users open an INVEST account they cannot use yet. REJECTED users' accounts are closed
   after 3–10 days with reason "ID verification rejected".
5. **Each day**, in this order:
   - planned accounts open, with a first deposit;
   - planned closures and unfreezes happen;
   - every ACTIVE verified customer may: make the monthly deposit on their pay day; rarely
     withdraw 10–60 % of the available balance; place an order (stocks, ETFs and CFDs only on
     weekdays, crypto every day). Orders are 70 % marketable (filled at once, first against
     waiting customer orders, the rest by the market maker in 1–3 fills, sometimes only partly),
     ~27.5 % waiting limit orders 0.5–4 % away from the market, 2.5 % refused by a risk check
     (`reject_order`). BUY size is 5–35 % of the available balance; SELL size 30–100 % of the
     available holdings;
   - rarely an account is frozen (CFD: "Margin call not met"; others: suspicious login,
     AML review, chargeback, expired document); 65 % are unfrozen 2–27 days later;
   - rarely an account is closed: open orders cancelled, holdings sold to the market maker,
     the cash withdrawn, then `close_account`; 60 % of these customers open a new account of
     the same type 10–60 days later;
   - waiting customer orders are filled by the market maker at their limit when the day's
     price range reaches it (sometimes only half), or cancelled after a few days.
6. **Candles.** `build_candles` for every asset: 1 hour, 1 day, 1 week, 1 month and 3 months
   over the whole period; 1 and 5 minutes only for the last week (2026-11-24 → 2026-12-01).
7. **Change requests.** Three requests "filed by `t212_staff`": approved, rejected, pending.

Passwords are placeholders (`demo-hash-<md5 of email>`), not real hashes. Currency
conversion is ignored: a price is the same number for EUR, GBP and USD accounts.

## What it produces

| Table | Rows | Notes |
|---|---|---|
| users | 91 | 68 VERIFIED, 12 PENDING, 10 REJECTED customers + market maker |
| accounts | 120 | INVEST / CRYPTO / CFD; 78 EUR, 39 GBP, 3 USD |
| account_state_history | 155 | 15 freezes (5 later unfrozen, 10 still FROZEN), 15 closures (9 "ID verification rejected", 6 voluntary; 2 customers reopened) |
| investment_assets | 36 | every asset type |
| transactions | 5 581 | 716 deposits, 176 withdrawals, 4 689 orders (2 406 by customers: 2 090 FILLED, 232 CANCELLED, 57 REJECTED, 25 PENDING, 2 PARTIALLY_FILLED) |
| transaction_matches | 3 082 | 1 184 orders filled in more than one fill; 58 customer-to-customer fills |
| candles | 5 740 | 1 954 hourly, 1 952 daily, 1 106 weekly, 435 monthly, 185 quarterly, 108 minute |
| change_requests | 3 | approved / rejected / pending |

These support the planned analytics: trading volume per asset and period, net deposits per
month and currency, new users and accounts per month, order outcome ratios, most traded
assets, OHLC and volatility, frozen and closed accounts with reasons, verification rate.
Customer reports should filter `NOT users.is_market_maker`.

## Checked by the tests

`db/tests/01_seed_data.sql` checks after every rebuild that the generated history is
consistent: every account starts ACTIVE at `opening_date`; nothing follows CLOSED; at most
one open account per user and type; order states agree with fills; fills respect limits,
happen after their orders and are never self-trades; no negative balances or customer
holdings; closed accounts are empty; transactions happen only while ACTIVE and only for
VERIFIED users; daily and monthly candles agree with the fills; and that the volumes above
stay in the target ranges.
