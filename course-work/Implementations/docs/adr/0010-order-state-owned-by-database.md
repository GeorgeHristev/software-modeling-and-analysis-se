# ADR 0010: Order state maintained by trigger, not the back-end service

*Status:* accepted · *Date:* 2026-12-03

## Context
After a fill, the BUY and SELL orders must become PARTIALLY_FILLED or FILLED. If the
matching service did this, a bug or crash between "insert fill" and "update orders" would
leave states that disagree with the fills.

## Decision
- **T7** (`AFTER INSERT` on `transaction_matches`) sets both orders' state from their
  summed fills, in the same statement as the fill.
- **T6** validates every fill before it is written (types, same asset, different users,
  open orders on ACTIVE accounts, remaining quantity, limit prices, time).
- `trg_transactions_immutable` allows only valid transitions
  (PENDING → PARTIALLY_FILLED / FILLED / CANCELLED / REJECTED; PARTIALLY_FILLED → FILLED /
  CANCELLED) and refuses FILLED / PARTIALLY_FILLED unless the fills agree.
- The service still decides **which** orders match; `record_match` stands in for it.

## Consequences
- Order states cannot drift from fills, whoever writes.
- Users end orders only through `cancel_order`; the platform refuses them with `reject_order`.

## Alternatives considered
- **State set by the service:** simpler database, weaker guarantee.
- **No stored state, derive it from fills:** CANCELLED and REJECTED cannot be derived.
