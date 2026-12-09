# ADR 0023: All warehouse dates and times in UTC

*Status:* accepted · *Date:* 2026-12-07

## Context
OLTP timestamps are `TIMESTAMPTZ` (absolute moments). A date key or time key needs a
calendar day and a clock time, which depend on a time zone. If each query used the
session's time zone, the same fill could land on different days for different clients.

## Decision
- Every date key, time key and calendar day in `dw` is taken in **UTC**, explicitly
  (`AT TIME ZONE 'UTC'` in `dw.date_key`, `dw.time_key`, `dw.utc_date`), so the session
  setting of whoever runs the refresh does not matter.
- `fact_account_state_change.changed_at` keeps the full timestamp.

## Consequences
- Matches the rest of the system: the server runs in UTC, the seed is written in UTC, and
  candle buckets (`candle_bucket_start`) are aligned to UTC days, weeks and months. A
  1-day candle and the trades of that `date_key` cover the same 24 hours (tested).
- No daylight-saving gaps or double hours in `dim_time`.
- A trade made in Bulgaria between 00:00 and 02:00 local time (03:00 in summer) is
  counted on the previous UTC day; reports label their dates and times as UTC.

## Alternatives considered
- **Europe/Sofia:** friendlier for local users, but candles would not line up with the
  days and months of `dim_date`, and DST makes some days 23 or 25 hours long.
- **Session time zone:** results would depend on the client; rejected.
