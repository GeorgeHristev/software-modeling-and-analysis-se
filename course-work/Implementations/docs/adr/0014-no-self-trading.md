# ADR 0014: Self-trading is rejected

*Status:* accepted · *Date:* 2026-12-03

## Context
A fill where the buyer and the seller are the same person (a wash trade) moves no risk,
can fake volume, and is prohibited on regulated markets.

## Decision
T6 rejects a fill when both orders belong to the **same user**, even from two different
accounts of that user ("self-trade: orders .. and .. both belong to user ..").

## Consequences
- The matching service must skip a user's own orders when looking for a counterparty.
- The market maker is a user too, so it never trades with itself.

## Alternatives considered
- **Same account only:** would still allow wash trades between a user's accounts.
- **Allow it:** simpler, but distorts volume analytics.
