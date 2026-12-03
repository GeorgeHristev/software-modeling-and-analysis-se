# ADR 0015: Market orders and exchange trading hours deferred

*Status:* accepted · *Date:* 2026-12-03

## Context
Real brokers offer market orders (no limit, fill at the best price) and follow exchange
opening hours.

## Decision
Both are **future extensions**:
- Every BUY and SELL needs a `limit_price` (CHECK). A market order needs a different
  reservation rule (unknown cost), e.g. limit = last price + a safety margin.
- No exchanges or trading hours are modelled. The seed only trades stocks, ETFs and CFDs
  on weekdays, and crypto every day, but nothing enforces it.

## Consequences
- T5's reservation is exact: quantity × limit.
- Adding market orders later: allow `limit_price IS NULL` for orders, add a reservation
  price column or rule, and adjust T5/T6.
- Adding hours later: `exchanges` and `trading_sessions` tables, an `exchange_id` on assets,
  and a check in T5 or in the matching service.

## Alternatives considered
- **Implement both now:** more scope than the coursework needs.
