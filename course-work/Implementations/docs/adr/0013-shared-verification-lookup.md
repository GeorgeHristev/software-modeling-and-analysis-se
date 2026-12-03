# ADR 0013: Shared verification-state lookup for ID and phone

*Status:* accepted · *Date:* 2026-12-03

## Context
A user's identity document and phone number are verified separately, and each can be
pending, verified or rejected. A boolean cannot tell "not checked yet" from "rejected".

## Decision
One `verification_states` lookup (PENDING, VERIFIED, REJECTED) referenced by two FKs on
`users`: `id_verification_state_id` and `phone_verification_state_id`. Both default to
PENDING. T5 requires the **ID** verification to be VERIFIED for any transaction.

## Consequences
- One list of states for both checks; reports can compute verification rates.

## Alternatives considered
- **Two booleans:** cannot express rejected.
- **Two lookup tables:** the same three values twice.
