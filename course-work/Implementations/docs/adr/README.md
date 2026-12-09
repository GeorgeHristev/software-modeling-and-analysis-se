# Architecture decision records

One file per decision: Context / Decision / Consequences / Alternatives considered.

| ADR | Decision |
|---|---|
| [0001](0001-orders-are-transactions-fills-are-matches.md) | Orders folded into transactions; fills in transaction_matches |
| [0002](0002-nullable-asset-for-transfers.md) | Nullable asset for deposits and withdrawals; type decides direction; positive amounts |
| [0003](0003-account-state-from-history.md) | Account state derived from history (no state column) |
| [0004](0004-balance-computed-not-stored.md) | Balance computed by functions, not stored |
| [0005](0005-text-code-transaction-types.md) | Text-code PK for transaction_types; other lookups found by unique name |
| [0006](0006-one-active-account-per-type-closed-is-final.md) | One active account per type; CLOSED is final; closed accounts kept |
| [0007](0007-clock-timestamp-for-history.md) | clock_timestamp() for history timestamps |
| [0008](0008-on-delete-restrict.md) | ON DELETE RESTRICT; deactivate, never delete |
| [0009](0009-candle-intervals-and-weak-candles.md) | Candle intervals as a lookup; candle is a weak entity |
| [0010](0010-order-state-owned-by-database.md) | Order state maintained by trigger, not the back-end service |
| [0011](0011-concurrency-select-for-update.md) | Concurrency: SELECT ... FOR UPDATE in the procedures |
| [0012](0012-write-lockdown-security-definer.md) | Direct-write lock-down via role + SECURITY DEFINER procedures |
| [0013](0013-shared-verification-lookup.md) | Shared verification-state lookup for ID and phone |
| [0014](0014-no-self-trading.md) | Self-trading is rejected |
| [0015](0015-deferred-market-orders-and-trading-hours.md) | Market orders and exchange trading hours deferred |
| [0016](0016-market-maker.md) | Market maker as the counterparty of last resort |
| [0017](0017-transfer-states.md) | Deposits and withdrawals settle at once as FILLED |
| [0018](0018-staff-change-requests.md) | Staff changes go through an approval queue (`change_requests`) |
| [0019](0019-compliance-role.md) | Compliance officer role |
| [0020](0020-register-user-procedure.md) | Users are created through `register_user` (email or phone required) |
| [0021](0021-warehouse-schema-in-same-database.md) | Data warehouse in its own schema `dw` of the same database; reporting login sees only `dw` |
| [0022](0022-full-reload-scd1.md) | Full reload in one transaction, SCD type 1 |
| [0023](0023-utc-time-zone.md) | All warehouse dates and times in UTC |
| [0024](0024-unknown-members.md) | Unknown members (asset 0 'N/A', account state 0 'NONE') instead of NULL keys |
| [0025](0025-account-dimension-with-user.md) | dim_account carries the user's attributes (star, not snowflake) |
| [0026](0026-daily-balance-snapshot.md) | Daily balance periodic snapshot |
