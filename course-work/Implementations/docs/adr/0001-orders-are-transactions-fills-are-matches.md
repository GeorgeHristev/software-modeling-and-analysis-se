# ADR 0001: Orders folded into transactions; fills in transaction_matches

*Status:* accepted · *Date:* 2026-12-03

## Context
A trading platform needs orders (the intention: buy 10 shares at no more than 50) and
fills (what actually happened: 4 shares at 49.80, then 6 at 49.95). One order can fill in
several chunks, at different prices, against different counterparties.

## Decision
- There is no separate `orders` table. A row in `transactions` with type `BUY` or `SELL`
  **is** the order: account, asset, `number_of_assets`, `limit_price`, state.
- Every fill is a row in `transaction_matches` that links one BUY and one SELL with its own
  `quantity`, `price` and `matched_at`. This also resolves the many-to-many between buy
  orders and sell orders.
- The price lives on the fill, not on the order; the order only has its limit.

## Consequences
- Partial fills, several counterparties and different prices need no extra structure.
- Order state, remaining quantity, balance and holdings are all derived from the fills
  (`get_remaining_quantity`, `get_balance`, `get_holdings`).
- T6 must check that a fill pairs a BUY with a SELL of the same asset, because a foreign
  key alone cannot (see ADR 0010).

## Alternatives considered
- **Separate `orders` and `trades` tables:** cleaner names, but deposits/withdrawals would
  then need a third table, and the course model already had `transactions`.
- **Price on the order:** cannot express one order filled at several prices.
