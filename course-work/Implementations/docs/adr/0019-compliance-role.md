# ADR 0019: Compliance officer role

*Status:* accepted · *Date:* 2026-12-03

## Context
The requirements (`project-template.md` §4.1) name a compliance officer who checks users'
identity and freezes and unfreezes accounts with a reason. Staff are read-only (ADR 0018),
and the application role should not be used by people.

## Decision
- New group role `app_compliance` with login `t212_compliance` (password
  `T212_COMPLIANCE_PASSWORD` in `.env`).
- It can read every table and call the `get_*` functions.
- It can `UPDATE` only `users.id_verification_state_id` and
  `users.phone_verification_state_id` (column-level grant).
- It can call `freeze_account` and `unfreeze_account` (the reason is required by the
  procedure signature and stored in the history).
- It cannot trade, move money, open or close accounts, or approve change requests; for
  anything else it uses `request_change` like staff.

## Consequences
- Freezes by compliance pass the same triggers (T3) and leave a reasoned history row.
- Tested with `SET SESSION AUTHORIZATION t212_compliance` in `06_access_control.sql`.

## Alternatives considered
- **Let staff freeze accounts:** mixes support and compliance duties.
- **Compliance through change requests only:** a freeze is urgent (suspected fraud) and
  should not wait for an admin.
