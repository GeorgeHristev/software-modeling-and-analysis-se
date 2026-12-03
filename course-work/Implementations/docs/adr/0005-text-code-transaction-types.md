# ADR 0005: Text-code PK for transaction_types; other lookups found by unique name

*Status:* accepted · *Date:* 2026-12-03

## Context
CHECK constraints and triggers need to know a transaction's type. With an integer FK a
CHECK cannot look up the name (CHECKs cannot run subqueries), and hard-coded ids
(`transaction_type_id = 3`) break silently if the lookup order changes.

## Decision
- `transaction_types` uses a readable code as its primary key: `BUY`, `SELL`, `DEPOSIT`,
  `WITHDRAW` (plus a display `name`). `transactions.transaction_type` references it, so a
  plain CHECK can read the type.
- Every other lookup keeps an integer identity PK and a UNIQUE `name`. Code never uses
  their numeric ids: the helpers `lookup_account_state('CLOSED')`,
  `lookup_transaction_state(...)` etc. find the id by name and raise an error for an
  unknown name. Lookup names are upper-case.

## Consequences
- `ck_transactions_asset_by_type` and `ck_transactions_columns_by_type` are possible.
- The transaction type is readable in raw data and reports without a join.
- One lookup is shaped differently from the others; the reason is recorded here.

## Alternatives considered
- **Text codes for every lookup:** consistent, but the other lookups are not needed in
  CHECKs, and the diagrams already use integer ids.
- **Integer ids with hard-coded numbers in triggers:** fragile.
