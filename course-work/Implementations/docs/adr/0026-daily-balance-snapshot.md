# ADR 0026: Daily balance periodic snapshot

*Status:* accepted · *Date:* 2026-12-07

## Context
The OLTP database stores no balance (ADR 0004); `get_balance` computes the current one.
Reports want balances over time ("cash held on the platform per month", "balance of an
account on a date"), which would mean replaying the ledger in every query.

## Decision
- `fact_daily_balance`: one row per account per UTC day, from its opening day to its
  closing day (CLOSED is final, ADR 0006) or to the last date in the data, **including
  quiet days**.
- `deposits`, `withdrawals`, `buy_value`, `sell_value` are that day's flows (additive);
  fills count on the day they were matched, at `round(quantity × price, 2)` like
  `get_balance`.
- `cash_balance` is the running total of the flows (semi-additive: sum across accounts on
  one day, never across days; use the last day of a period).
- The last row of every account equals `get_balance(account_id)` (tested).

## Consequences
- Balance-over-time visuals are a simple filter + sum.
- About 25 000 rows for 120 accounts over 15 months; grows with accounts × days.
- Open-order reservations (available balance) and holdings are not in the snapshot.

## Alternatives considered
- **Only days with activity:** fewer rows, but "balance on a date" would need a
  last-non-empty lookup in DAX.
- **Monthly snapshot:** smaller, but too coarse for daily charts and freeze analysis.
