# ADR 0004: Balance computed by functions, not stored

*Status:* accepted · *Date:* 2026-12-03

## Context
The earlier design had `accounts.balance`, kept in sync by a planned trigger. Every deposit,
withdrawal and fill would have to update it.

## Decision
- No balance column. `get_balance(account_id)` computes completed deposits − completed
  withdrawals + cash from sell fills − cash for buy fills.
- A fill moves `round(quantity * price, 2)` of cash, so balances always have two decimals
  and an account can be emptied to exactly 0 before closing.
- `get_available_balance` subtracts what open BUY orders reserve
  (remaining quantity × limit price). `get_holdings` / `get_available_holdings` do the same
  for shares.

## Consequences
- The system is write-heavy (every fill touches two accounts); not storing the balance
  removes a hot row update and any chance of drift.
- Reads cost an aggregate over the account's transactions and fills, served by the FK
  indexes. Fine for this data size; a cache (or a materialised view for reports) can be
  added later, invalidated by the same events.
- The data warehouse should snapshot balances in its own fact table.

## Alternatives considered
- **Stored balance kept by a trigger:** fast reads, but more write contention and a
  second source of truth.
