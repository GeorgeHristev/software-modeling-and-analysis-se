# ADR 0020: Users are created through register_user

*Status:* accepted · *Date:* 2026-12-03

## Context
A user signs up with an email, a phone number, or both; at least one is mandatory. The
table CHECK `ck_users_contact` already refuses a row without either, but:
- its error (`violates check constraint "ck_users_contact"`) is not something the app can
  show a customer, and duplicates give raw `users_email_key` errors;
- the application could insert users directly, so the rule lived only at the lowest layer.

## Decision
- New SECURITY DEFINER procedure `register_user(first_name, surname, email, phone,
  password_hash, id_document_number, street, city, postcode, p_at, INOUT user_id)`:
  blank values count as missing; neither email nor phone → error
  `a user needs an email or a phone number (or both)` before anything is written; a
  duplicate email or phone → `… is already registered`; returns the new id.
- `app_service` loses `INSERT` on `users`; registering is only possible through the
  procedure (same pattern as accounts and transactions, ADR 0012). It keeps the column
  `UPDATE` grant for editing details.
- The CHECK stays as the last line of defence: it also covers admin inserts, approved
  change requests and updates that would remove the last contact.
- The seed registers its customers through the procedure.

## Consequences
- Three layers (procedure, triggers, CHECK) plus permissions; documented in `docs/SCHEMA.md` →
  Registering a user. Tested in `05_procedures.sql` and `06_access_control.sql`.
- New users always start PENDING and can never be created as market makers by the app.

## Alternatives considered
- **CHECK only:** correct, but unfriendly errors and no single registration entry point.
- **A BEFORE INSERT trigger with a nicer message:** works, but still lets the app write
  any column directly (e.g. verification states at sign-up).
