# ADR 0006: One active account per type; CLOSED is final; closed accounts kept

*Status:* accepted · *Date:* 2026-12-03

## Context
Trading 212 lets a customer hold one account of each type (Invest, CFD, Crypto). The
earlier rule was "at most 3 accounts, counting closed ones", which would stop a customer
from ever reopening.

## Decision
- **T1:** a user may have one account per type whose current state is not CLOSED (FROZEN
  counts as open). With three types this also caps a user at three open accounts.
- **T3:** CLOSED is final. No history row may follow it; there is no reopening. A customer
  who comes back opens a **new** account of the same type, and the old one stays.
- **T4:** closing requires balance 0, no open orders, and no assets left (shares would
  otherwise be stranded in an account that can never trade again).
- Accounts are never deleted (ADR 0008).

## Consequences
- The full history of every account stays visible (transparency, audits, analytics such as
  "closed accounts and reasons" and "customers who came back").
- `create_account` locks the user row, so two simultaneous calls cannot both pass T1.

## Alternatives considered
- **Reopen by adding an ACTIVE row after CLOSED:** blurs two customer relationships into
  one account and complicates every "was it open at time X" question.
- **Max 3 accounts including closed:** customers could never return.
