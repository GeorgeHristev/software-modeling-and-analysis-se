# ADR 0008: ON DELETE RESTRICT; deactivate, never delete

*Status:* accepted · *Date:* 2026-12-03

## Context
Accounts, transactions and fills are financial records. Deleting a user or an account must
never silently remove (CASCADE) or orphan (SET NULL) them.

## Decision
- Every foreign key is `ON DELETE RESTRICT` (tested: `05_procedures.sql`, "definitions").
- Accounts are closed with a history row, never deleted. Transactions cannot be deleted
  (`trg_transactions_immutable`); history and fills are append-only.
- The application role has no DELETE right on users or the four money tables.

## Consequences
- A "delete my profile" request is handled by closing accounts (and, outside this
  coursework, anonymising personal data), not by `DELETE`.

## Alternatives considered
- **CASCADE:** convenient for tests, dangerous for a ledger.
- **Soft-delete flags:** the history table already expresses "closed".
