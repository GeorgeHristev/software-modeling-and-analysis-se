# Trading 212 Database — Seeding

How the database is filled with data. For tables, triggers and permissions see
`SCHEMA.md`.

## Seed files

Init files live in `db/init/` and run in file-name order, so the number prefix sets the
order. A file must run after every table it inserts into (and every table those
reference) exists.

| File | Contents |
|---|---|
| `01_schema.sql` | Tables, indexes, triggers (not a seeder, runs first) |
| `02_lookup_data.sql` | Values for the 7 lookup tables |
| `03_access_control.sql` | Roles and permissions (not a seeder; must run before 04 because 04 fills `change_requests`) |
| `04_sample_data.sql` | Arbitrary users, accounts, state history, assets, transactions, fills, candles and change requests |

## When seeders run

- **Automatically:** on `docker-compose up -d`, but **only when `pgdata/` is empty**
  (the first start). The PostgreSQL image skips `db/init/` otherwise.
- **Rebuild:** `./reset-db.sh` (from the host) drops everything and runs all
  `db/init/*.sql` files again. **All data is lost.** No `sudo` needed.
- **One file by hand:**

  ```bash
  docker exec -i trading212-db sh -c \
    'psql -v ON_ERROR_STOP=1 -1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < db/init/02_lookup_data.sql
  ```

  `-1` runs the whole file in one transaction, and `ON_ERROR_STOP=1` stops at the first
  error, so a failing file changes nothing.

## Seeders are not re-runnable

Running a seeder a second time fails: lookup names are `UNIQUE`, and the sample data
uses fixed ids. Because of `-1`, the failed run is rolled back and nothing changes. To
seed again, use `./reset-db.sh`.

## Lookup values (`02_lookup_data.sql`)

The seeder does not give ids, so **ids follow the insert order**. Changing the order in
the file changes the ids.

| Table | id → name |
|---|---|
| verification_states | 1 pending, 2 verified, 3 rejected |
| account_types | 1 invest, 2 cfd, 3 crypto |
| account_states | 1 pending, 2 active, 3 suspended, 4 closed |
| transaction_types | 1 deposit, 2 withdrawal, 3 buy, 4 sell |
| transaction_states | 1 pending, 2 partially_filled, 3 filled, 4 cancelled, 5 rejected |
| investment_asset_types | 1 stock, 2 etf, 3 crypto, 4 forex, 5 commodity |
| time_units | 1 minute, 2 hour, 3 day, 4 week, 5 month |

## Resolving lookup ids by name

Tables store the lookup **id** (the FK), but seeders never hard-code id numbers. They
find the id by its name:

```sql
INSERT INTO transactions (account_id, asset_id, transaction_type_id, transaction_state_id, number_of_assets)
VALUES (
    1, 1,
    (SELECT transaction_type_id  FROM transaction_types  WHERE name = 'buy'),
    (SELECT transaction_state_id FROM transaction_states WHERE name = 'filled'),
    2
);
```

Why: the ids depend on the insert order in `02_lookup_data.sql`. A hard-coded `3` would
silently point to a different type if that order changed; a name either finds the right
row or fails loudly (NULL → `NOT NULL` violation).

This lookup is indexed: every lookup `name` is `UNIQUE`, and PostgreSQL backs each
UNIQUE constraint with a unique B-tree index (`<table>_name_key`, e.g.
`transaction_types_name_key`). No extra index is needed.

`04_sample_data.sql` writes rows as `VALUES` lists with names and converts each name with
a subquery like the one above.

## Sample data (`04_sample_data.sql`)

Data **rows** (users, accounts, transactions...) use explicit ids, so fills can say
"match buy 18 with sell 19". At the end, the identity counters are moved past the
highest id with `setval`, so the next normal INSERT does not collide.

| Table | Rows | What is in it |
|---|---|---|
| users | 10 | User 1 is the market maker. Bulgarian (Cyrillic) and UK customers. Phones written in different formats (`0888 123 456`, `00359 ...`, `+44 ...`) and one mixed-case email, to show the triggers. User 8 has ID verification pending, user 9 rejected, user 10 has no phone and no accounts |
| accounts | 13 | invest / cfd / crypto in EUR and GBP. User 6 has the maximum of 3 accounts |
| account_state_history | 17 | Every account opens at its `opening_date`. Account 5 suspended then active again (margin call), account 7 suspended (suspicious login), account 12 pending, account 13 closed (ID rejected) |
| investment_assets | 10 | 4 stocks, 2 ETFs, Bitcoin, Ethereum, EUR/USD, Gold |
| transactions | 47 | Deposits, withdrawals (one rejected), filled buys and sells, one partially filled sell, plus pending, cancelled and rejected orders. Fractional quantities (0.025 BTC, 2.5 Tesla) |
| transaction_matches | 15 | One order filled in two chunks at different prices (18 ↔ 19). Customer-to-customer trades (32 ↔ 33, 34 ↔ 35, 43 ↔ 44) |
| candle_intervals | 5 | 15 minute, 1 hour, 1 day, 1 week, 1 month |
| candles | 1 710 | Daily candles 2026-01-01 → 2026-07-31 for every asset (crypto every day, others Monday–Friday), plus monthly candles built from them. 15 minute / hour / week have no candles yet |
| change_requests | 3 | One approved, one rejected, one pending (filed by `t212_staff`) |

How the values are made:
- **Market maker.** Account 1 sells the first shares to customers, so its sells are
  not backed by earlier buys. Customers only sell what they bought.
- **Candle prices** are two sine waves around a base price per asset, so they look
  like a market but are the same on every run. High/low are a little above/below
  open/close, so the candle CHECK always holds.
- **Monthly candles** take the first open, highest high, lowest low, last close and
  total volume of that month's daily candles.
- **Balances** are calculated at the end:
  filled deposits − filled withdrawals − value bought + value sold.
  Currency conversion is ignored. Once the balance trigger exists, this step can go.
- Passwords are placeholders (`demo-hash-<md5 of email>`), not real hashes.

## Rules for seed data

The schema enforces these, so rows that break them are rejected:

| Rule | Enforced by |
|---|---|
| Emails are stored lower-case; two emails differing only in case clash | `trg_users_normalize_email` + UNIQUE |
| Phones are stored as E.164 (`0888 123 456` → `+359888123456`) and must be unique; several NULLs are fine | `trg_users_normalize_phone` + UNIQUE + CHECK |
| Transactions cannot be updated (except `transaction_state_id`) or deleted — insert them with their final values | `trg_transactions_immutable` |
| `currency` is three uppercase letters (`EUR`, `GBP`, `BGN`) | CHECK |
| One account state per account per moment (`changed_at`) | PK |
| A match's buy side must be a `buy`, its sell side a `sell`, both for the same asset | `trg_matches_check_sides` |
| Quantities, prices and amounts are > 0 | CHECK |
| Candle low ≤ open/close ≤ high; volume ≥ 0 | CHECK |
| Only one interval per (time unit, count), e.g. one "15 minute" | UNIQUE |
| Request columns match the operation; reviewer set only when reviewed | CHECK on `change_requests` |

These are **not** enforced by the schema. The seeder gets them right itself, and
`./test-db.sh` checks each one:

- Every account has at least one `account_state_history` row, and the first one is at
  its `opening_date`.
- A user has at most 3 accounts.
- Deposits/withdrawals have `amount` only; buys/sells have `asset_id` and
  `number_of_assets` only.
- A transaction's fills add up to no more than its `number_of_assets`.
- An order's state agrees with its fills (`filled` = fully matched, `partially_filled`
  = some, `pending` / `rejected` = none, `cancelled` = less than all).
- Fill prices respect limit prices (buy: price ≤ limit; sell: price ≥ limit).
- Fills happen after both orders were created.
- Customers only sell what they bought (market maker excluded).
- Orders are only placed while the account is `active`.
- Users with a rejected ID have no active account.
- `accounts.balance` matches transactions and fills, and is never negative.
- Monthly candles agree with the daily candles.
