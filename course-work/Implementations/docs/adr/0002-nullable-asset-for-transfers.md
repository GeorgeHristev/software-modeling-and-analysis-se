# ADR 0002: Nullable asset for deposits and withdrawals; type decides direction; positive amounts

*Status:* accepted · *Date:* 2026-12-03

## Context
Deposits and withdrawals move money but no asset. Orders move an asset.

## Decision
- `transactions.asset_id` is nullable. `CHECK ((transaction_type IN ('BUY','SELL')) = (asset_id IS NOT NULL))`
  ties it to the type: orders must have an asset, transfers must not.
- A second CHECK (`ck_transactions_columns_by_type`) fixes the other columns: orders have
  `number_of_assets` and `limit_price` and no `amount`; transfers have only `amount`.
- Amounts and quantities are always **positive**. The direction comes from the type
  (DEPOSIT adds, WITHDRAW subtracts, BUY spends, SELL receives), never from a sign.

## Consequences
- The nullness of `asset_id` is a consequence of the type, not the way to tell types apart.
- No negative numbers to misread in reports; sums use `CASE transaction_type`.

## Alternatives considered
- **Signed amounts:** one `SUM(amount)` gives the balance, but a negative deposit or a
  positive withdrawal would be possible and confusing.
- **Separate `transfers` table:** avoids the nullable column but splits the ledger.
