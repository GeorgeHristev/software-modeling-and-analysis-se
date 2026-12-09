# ADR 0018: Staff changes go through an approval queue (change_requests)

*Status:* accepted · *Date:* 2026-12-03

## Context
Employees (support staff) sometimes need to correct data: a customer moved, a phone
number changed, an asset name has a typo. Giving them write access would let one person
change customer data with no second pair of eyes and no record of why.

## Decision
- Staff (`app_staff`, login `t212_staff`) are read-only.
- They file a wish with `request_change(table, row_key, operation, new_values, reason)`. It
  becomes a `change_requests` row: target table, which row (`row_key` JSON), INSERT / UPDATE /
  DELETE, the new values (JSON), the reason, who asked and when. Status `pending`.
- An admin applies it with `approve_change(id, note)` or refuses it with
  `reject_change(id, note)`; the row records who reviewed it and when.
- `approve_change` runs the change with the admin's rights, so every constraint and trigger
  still applies. Values are passed as JSON (`jsonb_populate_record`), never pasted into SQL.
  If the change fails, it rolls back and the request stays pending.

## Consequences
- Every staff change has a four-eyes check and an audit trail.
- `change_requests` names its target table in a text column instead of a foreign key (one
  request can point at any table), so it has **no relationships** to other tables.
- It is an administrative mechanism, not part of the trading domain, so it is **not on the
  conceptual (Chen) diagram**. The logical (Crow's Foot) diagram shows it as a separate table
  with no relationship lines and a note explaining why. Documented in `docs/SCHEMA.md`.

## Alternatives considered
- **Give staff direct write access:** simple, no control or audit.
- **A generic audit-log trigger on every table:** records changes but does not prevent them.
