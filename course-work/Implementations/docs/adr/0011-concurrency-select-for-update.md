# ADR 0011: Concurrency: SELECT ... FOR UPDATE in the procedures

*Status:* accepted · *Date:* 2026-12-03

## Context
T5 checks the available balance before a BUY. Two BUYs for the same account arriving at
the same moment would both see the same balance under READ COMMITTED and both pass,
overspending the account.

## Decision
- `place_order`, `deposit`, `withdraw` and the account-state procedures first lock the
  account row (`lock_account`: `SELECT ... FOR UPDATE`). A second call for the same
  account waits until the first commits; its INSERT then runs with a fresh snapshot and T5
  sees the first order's reservation.
- `create_account` locks the user row (T1). `record_match` locks both orders, lower id
  first, so two fills never deadlock.
- The derived-value functions are STABLE, so inside one statement they read one consistent
  snapshot.

## Consequences
- Proven by the concurrency test in `scripts/test-db.sh`: two sessions each buy 800 on an account
  with 1000; exactly one succeeds. Without the lock both succeed (checked by hand).
- Orders for **different** accounts do not block each other.

## Alternatives considered
- **SERIALIZABLE isolation:** also correct, but the application must retry on
  serialization failures.
- **Advisory locks:** work, but are invisible in the schema.
