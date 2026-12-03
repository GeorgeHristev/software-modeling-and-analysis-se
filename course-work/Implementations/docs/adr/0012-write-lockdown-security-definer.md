# ADR 0012: Direct-write lock-down via role + SECURITY DEFINER procedures

*Status:* accepted · *Date:* 2026-12-03

## Context
The triggers check every row, but the row locks of ADR 0011 and the "account + first
history row" pairing of `create_account` only happen inside the procedures. A direct
INSERT would skip them.

## Decision
- The application role `app_service` (login `t212_service`) has no INSERT / UPDATE /
  DELETE on `accounts`, `account_state_history`, `transactions` and `transaction_matches`.
  It writes them only through procedures, which are `SECURITY DEFINER` with
  `SET search_path = public, pg_temp`.
- EXECUTE on procedures is revoked from PUBLIC and granted to `app_admin` and
  `app_service`. The internal helpers `change_account_state`, `end_order` and
  `lock_account` are not granted.
- On `users`, the service may insert/update the personal columns but not
  `is_market_maker`, `user_id` or `registered_at`, and may not delete.
- Staff stay read-only and use change requests. Triggers apply to everyone.

## Consequences
- Tested with `SET SESSION AUTHORIZATION` in `06_access_control.sql`.
- An admin-approved change request still writes directly (as the admin), but the triggers
  still check it.

## Alternatives considered
- **Row-level security:** controls which rows, not which code path.
- **A separate `trading_app` role:** the existing `app_service` role already is the
  application role, so it was reused.
