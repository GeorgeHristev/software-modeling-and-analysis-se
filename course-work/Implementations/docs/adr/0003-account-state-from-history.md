# ADR 0003: Account state derived from history (no state column)

*Status:* accepted · *Date:* 2026-12-03

## Context
Accounts move between ACTIVE, FROZEN and CLOSED. The platform must be able to show when and
why that happened (support, compliance, analytics of freezes and closures).

## Decision
- `accounts` has no state column. Every change is a row in `account_state_history`
  (`account_id`, `account_state_id`, `changed_at`, `reason`).
- The current state is the newest row: `get_current_account_state(account_id)`, served by
  the index `ix_ash_account_changed (account_id, changed_at DESC)`.
- The table is append-only (trigger `trg_ash_append_only`), and T3 makes sure rows only move
  forward in time, so "newest" really is "current".
- The PK is `(account_id, account_state_id, changed_at)`.

## Consequences
- Full history with reasons, for free.
- Reading the current state costs one index lookup; triggers call it often, which is fine
  at this size. If it ever becomes a bottleneck, a cached column can be added and
  maintained by a trigger on this table.

## Alternatives considered
- **State column + history table:** faster reads but two sources of truth that can drift.
