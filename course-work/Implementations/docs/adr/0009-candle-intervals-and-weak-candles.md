# ADR 0009: Candle intervals as a lookup; candle is a weak entity

*Status:* accepted · *Date:* 2026-12-03

## Context
Charts need OHLC candles at several resolutions: 1 and 5 minutes, 1 hour, 1 day, 1 week,
1 month, quarters. Months have different lengths, so an interval cannot just be a number
of seconds.

## Decision
- `candle_intervals` = `unit_count` × `time_unit` with `UNIQUE (time_unit_id, unit_count)`,
  so only defined intervals can have candles and each exists once. Quarters are 3 × MONTH.
- `candles` is a weak entity, identified by `(asset_id, interval_id, start_time)`.
- `build_candles(asset, interval, from, to)` builds them from fills with
  `candle_bucket_start`: fixed-length buckets from Monday 2000-01-03 for minutes, hours,
  days and weeks, calendar months (in UTC) for MONTH. It builds whole buckets, upserts
  (safe to re-run), and creates no candle for a window without fills.

## Consequences
- Past candles never change, so they are computed once and stored.
- Fine-grained candles are only built for a recent window to keep the size reasonable.

## Alternatives considered
- **An `interval` column (PostgreSQL INTERVAL):** cannot be made UNIQUE in a meaningful way
  (30 days vs 1 month) and is not in the logical model.
- **Compute candles on the fly:** heavy for long charts.
