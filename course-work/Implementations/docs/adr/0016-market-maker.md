# ADR 0016: Market maker as the counterparty of last resort

*Status:* accepted · *Date:* 2026-12-03

## Context
T5 lets a customer sell only shares they own. Someone has to sell the first shares. On
Trading 212 the platform itself is the counterparty and sources shares on external
exchanges, which are outside this database.

## Decision
- `users.is_market_maker` (default false) marks the platform's liquidity provider. In the
  seed it is the user "Liquidity Desk" with one account per type.
- T5 skips the **holdings** check for a market maker's SELL (it is covered outside), but
  every other rule (verification, ACTIVE, balance for BUYs, T6) still applies.
- Only an admin can set the flag (column-level grants, ADR 0012).

## Consequences
- The market maker's holdings can be negative: that is its short position against the
  external exchange.
- Reports about customers filter `NOT is_market_maker`.

## Alternatives considered
- **A fourth account type:** would mix a platform role into a customer concept and
  break the "one per type" cap.
- **Seed shares with fake BUYs from nobody:** impossible under T6.
