-- Trading 212 coursework database — data warehouse ETL (PostgreSQL 17)
--
-- dw.refresh_warehouse() reloads the whole warehouse from the OLTP tables (full reload,
-- SCD type 1, ADR 0022):
--
--     1. truncate facts and dimensions (one TRUNCATE, identities restart at 1)
--     2. load dimensions, unknown members first (key 0)
--     3. load facts
--
-- A procedure that does not COMMIT runs inside the caller's transaction, so a CALL is
-- all or nothing, and readers see either the old or the new warehouse. Surrogate keys
-- are handed out in natural-key order, so two runs on the same data give identical rows.
--
-- Time zone: every date / time key is derived from the timestamp converted to UTC,
-- explicitly, so the session's TimeZone setting does not matter (ADR 0023).

-- =====================================================================
-- Key helpers
-- =====================================================================

-- 2026-03-05 14:35:59+00 -> 20260305
CREATE FUNCTION dw.date_key(p_ts TIMESTAMPTZ) RETURNS INTEGER
LANGUAGE sql IMMUTABLE STRICT AS $$
    SELECT to_char(p_ts AT TIME ZONE 'UTC', 'YYYYMMDD')::INTEGER;
$$;

-- 2026-03-05 14:35:59+00 -> 1435 (seconds are dropped)
CREATE FUNCTION dw.time_key(p_ts TIMESTAMPTZ) RETURNS INTEGER
LANGUAGE sql IMMUTABLE STRICT AS $$
    SELECT (extract(hour FROM p_ts AT TIME ZONE 'UTC') * 100
          + extract(minute FROM p_ts AT TIME ZONE 'UTC'))::INTEGER;
$$;

-- The UTC calendar day of a moment.
CREATE FUNCTION dw.utc_date(p_ts TIMESTAMPTZ) RETURNS DATE
LANGUAGE sql IMMUTABLE STRICT AS $$
    SELECT (p_ts AT TIME ZONE 'UTC')::DATE;
$$;

-- =====================================================================
-- Refresh
-- =====================================================================

CREATE PROCEDURE dw.refresh_warehouse()
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
    v_first DATE;   -- first and last day that appear anywhere in the data
    v_last  DATE;
    -- (DATE -> TIMESTAMP casts below keep generate_series away from the session time zone)
BEGIN
    -- -----------------------------------------------------------------
    -- 1. Empty everything. Facts and dimensions in one statement: PostgreSQL refuses to
    --    truncate a referenced table unless its referencing tables go in the same command.
    -- -----------------------------------------------------------------
    TRUNCATE dw.fact_trade, dw.fact_transaction, dw.fact_account_state_change,
             dw.fact_candle, dw.fact_daily_balance,
             dw.dim_date, dw.dim_time, dw.dim_account, dw.dim_asset,
             dw.dim_transaction_type, dw.dim_transaction_state,
             dw.dim_account_state, dw.dim_candle_interval
    RESTART IDENTITY;

    -- -----------------------------------------------------------------
    -- 2a. dim_date: every day between the first and the last date in the data
    -- -----------------------------------------------------------------
    SELECT min(d), max(d) INTO v_first, v_last
    FROM (SELECT dw.utc_date(opening_date) FROM accounts
          UNION ALL SELECT dw.utc_date(changed_at) FROM account_state_history
          UNION ALL SELECT dw.utc_date(created_at) FROM transactions
          UNION ALL SELECT dw.utc_date(matched_at) FROM transaction_matches
          UNION ALL SELECT dw.utc_date(start_time) FROM candles) AS all_dates(d);

    INSERT INTO dw.dim_date (date_key, full_date, day, month, month_name, quarter, year,
                             week_of_year, day_of_week, is_weekend)
    SELECT to_char(d, 'YYYYMMDD')::INTEGER, d,
           extract(day FROM d), extract(month FROM d), to_char(d, 'FMMonth'),
           extract(quarter FROM d), extract(year FROM d),
           extract(week FROM d), extract(isodow FROM d), extract(isodow FROM d) IN (6, 7)
    FROM generate_series(v_first::TIMESTAMP, v_last::TIMESTAMP, interval '1 day') AS g(day_ts),
         LATERAL (SELECT g.day_ts::DATE AS d) AS x
    ORDER BY d;

    -- -----------------------------------------------------------------
    -- 2b. dim_time: 1,440 minutes
    -- -----------------------------------------------------------------
    INSERT INTO dw.dim_time (time_key, hour, minute, part_of_day)
    SELECT h * 100 + m, h, m,
           CASE WHEN h < 6 THEN 'Night' WHEN h < 12 THEN 'Morning'
                WHEN h < 18 THEN 'Afternoon' ELSE 'Evening' END
    FROM generate_series(0, 23) AS h, generate_series(0, 59) AS m
    ORDER BY 1;

    -- -----------------------------------------------------------------
    -- 2c. dim_account: account + owner (star, not snowflake)
    -- -----------------------------------------------------------------
    INSERT INTO dw.dim_account (account_id, account_type, currency, opened_date,
                                user_id, user_city, user_verification, is_market_maker)
    SELECT a.account_id, at.name, a.currency, dw.utc_date(a.opening_date),
           u.user_id, coalesce(u.city, 'Unknown'), vs.name, u.is_market_maker
    FROM accounts a
    JOIN account_types at       USING (account_type_id)
    JOIN users u                USING (user_id)
    JOIN verification_states vs ON vs.verification_state_id = u.id_verification_state_id
    ORDER BY a.account_id;

    -- -----------------------------------------------------------------
    -- 2d. dim_asset: unknown member 0 = 'N/A' (deposits and withdrawals have no asset)
    -- -----------------------------------------------------------------
    INSERT INTO dw.dim_asset (asset_key, asset_id, asset_name, asset_type)
    OVERRIDING SYSTEM VALUE VALUES (0, NULL, 'N/A', 'N/A');

    INSERT INTO dw.dim_asset (asset_id, asset_name, asset_type)
    SELECT ia.asset_id, ia.name, iat.name
    FROM investment_assets ia
    JOIN investment_asset_types iat USING (asset_type_id)
    ORDER BY ia.asset_id;

    -- -----------------------------------------------------------------
    -- 2e. dim_transaction_type: direction of the cash flow
    -- -----------------------------------------------------------------
    INSERT INTO dw.dim_transaction_type (type_code, type_name, direction)
    SELECT transaction_type, name,
           CASE WHEN transaction_type IN ('DEPOSIT', 'SELL') THEN 'IN' ELSE 'OUT' END
    FROM transaction_types
    ORDER BY transaction_type;

    -- -----------------------------------------------------------------
    -- 2f. dim_transaction_state: a final state never changes again
    -- -----------------------------------------------------------------
    INSERT INTO dw.dim_transaction_state (state_name, is_final)
    SELECT name, name IN ('FILLED', 'CANCELLED', 'REJECTED')
    FROM transaction_states
    ORDER BY transaction_state_id;

    -- -----------------------------------------------------------------
    -- 2g. dim_account_state: member 0 = 'NONE' (before the first state)
    -- -----------------------------------------------------------------
    INSERT INTO dw.dim_account_state (account_state_key, state_name)
    OVERRIDING SYSTEM VALUE VALUES (0, 'NONE');

    INSERT INTO dw.dim_account_state (state_name)
    SELECT name FROM account_states ORDER BY account_state_id;

    -- -----------------------------------------------------------------
    -- 2h. dim_candle_interval: '1 minute', '5 minutes', '1 month', '3 months', ...
    -- -----------------------------------------------------------------
    INSERT INTO dw.dim_candle_interval (label, time_unit, unit_count)
    SELECT ci.unit_count || ' ' || lower(tu.name) || CASE WHEN ci.unit_count > 1 THEN 's' ELSE '' END,
           tu.name, ci.unit_count
    FROM candle_intervals ci
    JOIN time_units tu USING (time_unit_id)
    ORDER BY ci.interval_id;

    -- -----------------------------------------------------------------
    -- 3a. fact_trade: one row per fill
    --     trade_value = round(quantity x price, 2), the cash that moved (same as get_balance)
    -- -----------------------------------------------------------------
    INSERT INTO dw.fact_trade (match_id, date_key, time_key, asset_key,
                               buyer_account_key, seller_account_key,
                               buy_transaction_id, sell_transaction_id,
                               quantity, price, trade_value, seconds_to_fill)
    SELECT m.match_id, dw.date_key(m.matched_at), dw.time_key(m.matched_at), da.asset_key,
           buyer.account_key, seller.account_key,
           m.buy_transaction_id, m.sell_transaction_id,
           m.quantity, m.price, round(m.quantity * m.price, 2),
           floor(extract(epoch FROM m.matched_at - b.created_at))::INTEGER
    FROM transaction_matches m
    JOIN transactions b          ON b.transaction_id = m.buy_transaction_id
    JOIN transactions s          ON s.transaction_id = m.sell_transaction_id
    JOIN dw.dim_asset da         ON da.asset_id = b.asset_id
    JOIN dw.dim_account buyer    ON buyer.account_id = b.account_id
    JOIN dw.dim_account seller   ON seller.account_id = s.account_id
    ORDER BY m.match_id;

    -- -----------------------------------------------------------------
    -- 3b. fact_transaction: one row per transaction with its fills summed up
    --     (a transaction is either the buy or the sell side of a match, never both)
    -- -----------------------------------------------------------------
    INSERT INTO dw.fact_transaction (transaction_id, date_key, time_key, account_key, asset_key,
                                     transaction_type_key, transaction_state_key,
                                     requested_quantity, limit_price, amount,
                                     filled_quantity, filled_value, fill_count)
    SELECT t.transaction_id, dw.date_key(t.created_at), dw.time_key(t.created_at),
           dac.account_key, coalesce(das.asset_key, 0),
           dtt.transaction_type_key, dts.transaction_state_key,
           t.number_of_assets, t.limit_price, t.amount,
           coalesce(f.quantity, 0), coalesce(f.value, 0), coalesce(f.fills, 0)
    FROM transactions t
    JOIN transaction_states ts          USING (transaction_state_id)
    JOIN dw.dim_account dac             ON dac.account_id = t.account_id
    LEFT JOIN dw.dim_asset das          ON das.asset_id = t.asset_id
    JOIN dw.dim_transaction_type dtt    ON dtt.type_code = t.transaction_type
    JOIN dw.dim_transaction_state dts   ON dts.state_name = ts.name
    LEFT JOIN (SELECT tx, sum(quantity) AS quantity, sum(round(quantity * price, 2)) AS value,
                      count(*) AS fills
               FROM (SELECT buy_transaction_id AS tx, quantity, price FROM transaction_matches
                     UNION ALL
                     SELECT sell_transaction_id, quantity, price FROM transaction_matches) AS sides
               GROUP BY tx) AS f ON f.tx = t.transaction_id
    ORDER BY t.transaction_id;

    -- -----------------------------------------------------------------
    -- 3c. fact_account_state_change: one row per history row, with the state before it
    -- -----------------------------------------------------------------
    INSERT INTO dw.fact_account_state_change (account_key, account_state_key, changed_at,
                                              previous_state_key, date_key, time_key,
                                              reason, days_in_previous_state)
    SELECT dac.account_key, cur.account_state_key, h.changed_at,
           coalesce(prev.account_state_key, 0), dw.date_key(h.changed_at), dw.time_key(h.changed_at),
           h.reason,
           round((extract(epoch FROM h.changed_at - h.previous_changed_at) / 86400)::NUMERIC, 2)
    FROM (SELECT ash.*, s.name AS state_name,
                 lag(s.name)          OVER w AS previous_state_name,
                 lag(ash.changed_at)  OVER w AS previous_changed_at
          FROM account_state_history ash
          JOIN account_states s USING (account_state_id)
          WINDOW w AS (PARTITION BY ash.account_id ORDER BY ash.changed_at)) AS h
    JOIN dw.dim_account dac             ON dac.account_id = h.account_id
    JOIN dw.dim_account_state cur       ON cur.state_name = h.state_name
    LEFT JOIN dw.dim_account_state prev ON prev.state_name = h.previous_state_name
    ORDER BY h.account_id, h.changed_at;

    -- -----------------------------------------------------------------
    -- 3d. fact_candle: one row per candle; trade_count = fills in the same bucket,
    --     found with the same candle_bucket_start() that build_candles uses
    -- -----------------------------------------------------------------
    INSERT INTO dw.fact_candle (asset_key, interval_key, date_key, time_key,
                                open_price, high_price, low_price, close_price, volume, trade_count)
    SELECT da.asset_key, dci.interval_key, dw.date_key(c.start_time), dw.time_key(c.start_time),
           c.open_price, c.high_price, c.low_price, c.close_price, c.volume, coalesce(f.fills, 0)
    FROM candles c
    JOIN candle_intervals ci           USING (interval_id)
    JOIN time_units tu                 USING (time_unit_id)
    JOIN dw.dim_asset da               ON da.asset_id = c.asset_id
    JOIN dw.dim_candle_interval dci    ON dci.time_unit = tu.name AND dci.unit_count = ci.unit_count
    LEFT JOIN (SELECT b.asset_id, ci2.interval_id,
                      candle_bucket_start(m.matched_at, tu2.name, ci2.unit_count) AS bucket,
                      count(*) AS fills
               FROM transaction_matches m
               JOIN transactions b ON b.transaction_id = m.buy_transaction_id
               CROSS JOIN candle_intervals ci2
               JOIN time_units tu2 ON tu2.time_unit_id = ci2.time_unit_id
               GROUP BY 1, 2, 3) AS f
           ON f.asset_id = c.asset_id AND f.interval_id = c.interval_id AND f.bucket = c.start_time
    ORDER BY da.asset_key, dci.interval_key, c.start_time;

    -- -----------------------------------------------------------------
    -- 3e. fact_daily_balance: one row per account per day, opening day .. closing day
    --     (or v_last while open), quiet days included. cash_balance is the running total
    --     of the day's cash flows, so the last row equals get_balance(account_id).
    -- -----------------------------------------------------------------
    INSERT INTO dw.fact_daily_balance (date_key, account_key, cash_balance,
                                       deposits, withdrawals, buy_value, sell_value)
    WITH flows AS (
        -- settled deposits and withdrawals
        SELECT t.account_id, dw.utc_date(t.created_at) AS day,
               CASE t.transaction_type WHEN 'DEPOSIT'  THEN t.amount ELSE 0 END AS deposits,
               CASE t.transaction_type WHEN 'WITHDRAW' THEN t.amount ELSE 0 END AS withdrawals,
               0::DECIMAL AS buy_value, 0::DECIMAL AS sell_value
        FROM transactions t
        JOIN transaction_states ts USING (transaction_state_id)
        WHERE t.transaction_type IN ('DEPOSIT', 'WITHDRAW') AND ts.name = 'FILLED'
        UNION ALL
        -- fills, on the day they happened, for the buyer ...
        SELECT b.account_id, dw.utc_date(m.matched_at), 0, 0, round(m.quantity * m.price, 2), 0
        FROM transaction_matches m JOIN transactions b ON b.transaction_id = m.buy_transaction_id
        UNION ALL
        -- ... and for the seller
        SELECT s.account_id, dw.utc_date(m.matched_at), 0, 0, 0, round(m.quantity * m.price, 2)
        FROM transaction_matches m JOIN transactions s ON s.transaction_id = m.sell_transaction_id
    ),
    daily AS (
        SELECT account_id, day, sum(deposits) AS deposits, sum(withdrawals) AS withdrawals,
               sum(buy_value) AS buy_value, sum(sell_value) AS sell_value
        FROM flows GROUP BY account_id, day
    ),
    span AS (
        -- an account's days: from opening to closing (CLOSED is final, ADR 0006) or v_last
        SELECT dac.account_key, dac.account_id, dac.opened_date AS first_day,
               coalesce((SELECT dw.utc_date(min(h.changed_at))
                         FROM account_state_history h
                         JOIN account_states s USING (account_state_id)
                         WHERE h.account_id = dac.account_id AND s.name = 'CLOSED'), v_last) AS last_day
        FROM dw.dim_account dac
    )
    SELECT to_char(g.day_ts, 'YYYYMMDD')::INTEGER, sp.account_key,
           sum(coalesce(d.deposits, 0) - coalesce(d.withdrawals, 0)
               - coalesce(d.buy_value, 0) + coalesce(d.sell_value, 0))
               OVER (PARTITION BY sp.account_key ORDER BY g.day_ts),
           coalesce(d.deposits, 0), coalesce(d.withdrawals, 0),
           coalesce(d.buy_value, 0), coalesce(d.sell_value, 0)
    FROM span sp
    CROSS JOIN LATERAL generate_series(sp.first_day::TIMESTAMP, sp.last_day::TIMESTAMP, interval '1 day') AS g(day_ts)
    LEFT JOIN daily d ON d.account_id = sp.account_id AND d.day = g.day_ts::DATE
    ORDER BY sp.account_key, g.day_ts;
END;
$$;

-- Only the admin reloads the warehouse.
REVOKE EXECUTE ON PROCEDURE dw.refresh_warehouse() FROM PUBLIC;
GRANT  EXECUTE ON PROCEDURE dw.refresh_warehouse() TO app_admin;

-- =====================================================================
-- First load (scripts/reset-db.sh and a fresh container end with a filled warehouse)
-- =====================================================================
CALL dw.refresh_warehouse();
