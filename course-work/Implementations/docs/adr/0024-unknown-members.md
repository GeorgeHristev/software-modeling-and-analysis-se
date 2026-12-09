# ADR 0024: Unknown members instead of NULL foreign keys

*Status:* accepted · *Date:* 2026-12-07

## Context
Deposits and withdrawals have no asset (`transactions.asset_id` is NULL, ADR 0002). An
account's first state change has no previous state. A NULL foreign key in a fact table
drops rows from inner joins and shows as "(Blank)" in Power BI.

## Decision
- `dim_asset` has member **0 = 'N/A'** (asset type 'N/A'); `fact_transaction.asset_key`
  is 0 for deposits and withdrawals.
- `dim_account_state` has member **0 = 'NONE'**; `fact_account_state_change.previous_state_key`
  is 0 for an account's first row (and `days_in_previous_state` is NULL there).
- Both are inserted with `OVERRIDING SYSTEM VALUE` before the real rows; real keys start at 1.
- Every fact key column is `NOT NULL` with a foreign key.

## Consequences
- Joins and Power BI relationships never lose rows; filters can exclude 'N/A' / 'NONE'.
- Tested: transfers ↔ asset 0, first change ↔ previous 0, no NULL keys anywhere.

## Alternatives considered
- **NULL foreign keys:** simpler loads, but rows vanish from inner joins.
- **A separate cash fact:** deposits/withdrawals would not sit next to orders for the
  "transactions by state" visuals.
