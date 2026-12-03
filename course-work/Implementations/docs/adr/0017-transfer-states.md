# ADR 0017: Deposits and withdrawals settle at once as FILLED

*Status:* accepted · *Date:* 2026-12-03

## Context
Transaction states are designed for orders (PENDING, PARTIALLY_FILLED, FILLED, CANCELLED,
REJECTED). Deposits and withdrawals also need a "completed" state, and `get_balance` must
count only completed ones.

## Decision
- A completed deposit or withdrawal uses **FILLED**; no extra state was added.
- In this version transfers settle immediately: `deposit` / `withdraw` insert them as
  FILLED (T5 requires it), and their state never changes afterwards.
- `get_balance` still filters on FILLED, so pending transfers can be added later without
  changing it.

## Consequences
- Card payments that fail are not recorded (the payment provider is outside the database).
- To add pending transfers later: allow PENDING on insert, count PENDING withdrawals as
  reserved in `get_available_balance`, and add `complete_transfer` / `reject_transfer`.

## Alternatives considered
- **A separate COMPLETED state:** clearer word, but a second "done" state for reports to
  combine.
