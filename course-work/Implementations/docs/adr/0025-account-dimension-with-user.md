# ADR 0025: dim_account carries the user's attributes (star, not snowflake)

*Status:* accepted · *Date:* 2026-12-07

## Context
Facts reference accounts; reports also group by user attributes (city, verification,
market maker). A `dim_user` linked from `dim_account` would make a snowflake.

## Decision
- `dim_account` holds `user_id`, `user_city` ('Unknown' when empty), `user_verification`
  (ID verification state) and `is_market_maker` next to the account's type, currency and
  opening date.
- No user dimension; counting customers is `DISTINCTCOUNT(dim_account[user_id])`.

## Consequences
- One join from any fact to every account and user attribute; simpler Power BI model.
- User attributes repeat on each of a user's accounts (at most three), a negligible cost.
- The account's current state is not an attribute here: it changes often and is a fact
  (`fact_account_state_change`).

## Alternatives considered
- **Separate dim_user (snowflake):** less repetition, one more join and one more
  relationship to maintain, no benefit at this size.
