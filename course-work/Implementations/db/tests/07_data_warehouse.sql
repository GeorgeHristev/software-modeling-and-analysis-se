-- Data warehouse (schema dw): reconciliation with the OLTP tables, unknown members,
-- role-playing keys, the date and time dimensions, the UTC rule, idempotent refresh
-- and access. The warehouse is refreshed inside this (rolled-back) transaction, so it
-- also contains the fixture rows and the small scenario below.
--
--   wendy deposits 500, BUYs 2 @ limit 50, filled 1 @ 40 and 1 @ 45   balance 415.00
--         then is frozen and unfrozen                                 3 state changes
--   zoe   deposits 100, withdraws 100 and closes her account           balance 0, last day = closing day

SELECT tests.new_trader('wendy', 500);
SELECT tests.new_trader('zoe', 100);

DO $$
DECLARE
    v INTEGER;
BEGIN
    INSERT INTO tests.fx VALUES
        ('wendy_buy', tests.order(tests.id('wendy_acc'), tests.id('asset_a'), 'BUY', 2, 50)),
        ('mm_sell',   tests.order(tests.id('mm_acc'),    tests.id('asset_a'), 'SELL', 2, 40));
    PERFORM tests.fill(tests.id('wendy_buy'), tests.id('mm_sell'), 1, 40);
    PERFORM tests.fill(tests.id('wendy_buy'), tests.id('mm_sell'), 1, 45);
    CALL freeze_account(tests.id('wendy_acc'), 'Suspicious login');
    CALL unfreeze_account(tests.id('wendy_acc'), 'Identity confirmed');

    CALL withdraw(tests.id('zoe_acc'), 100, NULL, v);
    CALL close_account(tests.id('zoe_acc'), 'Customer request');
END;
$$;

SELECT tests.expect_ok('refresh', 'refresh_warehouse() runs inside a transaction', $$CALL dw.refresh_warehouse()$$);

-- ---------------------------------------------------------------- row counts

SELECT tests.expect_true('counts', 'fact_trade = transaction_matches',
    $$SELECT (SELECT count(*) FROM dw.fact_trade) = (SELECT count(*) FROM transaction_matches)$$);
SELECT tests.expect_true('counts', 'fact_transaction = transactions',
    $$SELECT (SELECT count(*) FROM dw.fact_transaction) = (SELECT count(*) FROM transactions)$$);
SELECT tests.expect_true('counts', 'fact_account_state_change = account_state_history',
    $$SELECT (SELECT count(*) FROM dw.fact_account_state_change) = (SELECT count(*) FROM account_state_history)$$);
SELECT tests.expect_true('counts', 'fact_candle = candles',
    $$SELECT (SELECT count(*) FROM dw.fact_candle) = (SELECT count(*) FROM candles)$$);
SELECT tests.expect_true('counts', 'dim_account = accounts',
    $$SELECT (SELECT count(*) FROM dw.dim_account) = (SELECT count(*) FROM accounts)$$);
SELECT tests.expect_true('counts', 'dim_asset = assets + the N/A member',
    $$SELECT (SELECT count(*) FROM dw.dim_asset) = (SELECT count(*) FROM investment_assets) + 1$$);
SELECT tests.expect_true('counts', 'dim_account_state = states + NONE',
    $$SELECT (SELECT count(*) FROM dw.dim_account_state) = (SELECT count(*) FROM account_states) + 1$$);
SELECT tests.expect_true('counts', 'dim_transaction_type, dim_transaction_state, dim_candle_interval = their lookups',
    $$SELECT (SELECT count(*) FROM dw.dim_transaction_type)  = (SELECT count(*) FROM transaction_types)
         AND (SELECT count(*) FROM dw.dim_transaction_state) = (SELECT count(*) FROM transaction_states)
         AND (SELECT count(*) FROM dw.dim_candle_interval)   = (SELECT count(*) FROM candle_intervals)$$);

-- ---------------------------------------------------------------- sums

SELECT tests.expect_true('sums', 'SUM(fact_trade.quantity) = SUM(transaction_matches.quantity)',
    $$SELECT (SELECT sum(quantity) FROM dw.fact_trade) = (SELECT sum(quantity) FROM transaction_matches)$$);
SELECT tests.expect_true('sums', 'SUM(trade_value) = SUM(round(quantity x price, 2)) of the fills',
    $$SELECT (SELECT sum(trade_value) FROM dw.fact_trade) = (SELECT sum(round(quantity * price, 2)) FROM transaction_matches)$$);
SELECT tests.expect_true('sums', 'SUM(fact_transaction.amount) = SUM(transactions.amount)',
    $$SELECT (SELECT sum(amount) FROM dw.fact_transaction) = (SELECT sum(amount) FROM transactions)$$);
SELECT tests.expect_true('sums', 'filled quantity / value / count = each fill counted once per side',
    $$SELECT (SELECT sum(filled_quantity) FROM dw.fact_transaction) = 2 * (SELECT sum(quantity) FROM transaction_matches)
         AND (SELECT sum(filled_value) FROM dw.fact_transaction) = (SELECT 2 * sum(trade_value) FROM dw.fact_trade)
         AND (SELECT sum(fill_count) FROM dw.fact_transaction) = 2 * (SELECT count(*) FROM transaction_matches)$$);
SELECT tests.expect_none('sums', 'transactions per state match the OLTP',
    $$SELECT ts.name FROM transactions t JOIN transaction_states ts USING (transaction_state_id) GROUP BY ts.name
      HAVING count(*) <> (SELECT count(*) FROM dw.fact_transaction f
                          JOIN dw.dim_transaction_state s USING (transaction_state_key) WHERE s.state_name = ts.name)$$);
SELECT tests.expect_true('sums', 'SUM(fact_candle.volume) = SUM(candles.volume)',
    $$SELECT (SELECT sum(volume) FROM dw.fact_candle) = (SELECT sum(volume) FROM candles)$$);

-- ---------------------------------------------------------------- daily balance

SELECT tests.expect_none('daily balance', 'every account''s last row = get_balance()',
    $$SELECT a.account_id FROM dw.dim_account a
      JOIN LATERAL (SELECT cash_balance FROM dw.fact_daily_balance f
                    WHERE f.account_key = a.account_key ORDER BY date_key DESC LIMIT 1) b ON true
      WHERE b.cash_balance <> get_balance(a.account_id)$$);
SELECT tests.expect_none('daily balance', 'one row per day from the opening day, no gaps',
    $$SELECT a.account_key FROM dw.dim_account a
      JOIN dw.fact_daily_balance f USING (account_key) JOIN dw.dim_date d USING (date_key)
      GROUP BY a.account_key, a.opened_date
      HAVING min(d.full_date) <> a.opened_date OR count(*) <> max(d.full_date) - min(d.full_date) + 1$$);
SELECT tests.expect_none('daily balance', 'open accounts run to the last date, closed ones stop on the closing day',
    $$SELECT a.account_id FROM dw.dim_account a
      JOIN LATERAL (SELECT max(d.full_date) AS last_day FROM dw.fact_daily_balance f
                    JOIN dw.dim_date d USING (date_key) WHERE f.account_key = a.account_key) l ON true
      WHERE l.last_day <> CASE get_current_account_state(a.account_id)
                              WHEN 'CLOSED' THEN (SELECT dw.utc_date(max(changed_at)) FROM account_state_history h
                                                  WHERE h.account_id = a.account_id)
                              ELSE (SELECT max(full_date) FROM dw.dim_date) END$$);
SELECT tests.expect_true('daily balance', 'daily flows add up to the OLTP totals',
    $$SELECT (SELECT sum(deposits) FROM dw.fact_daily_balance)
               = (SELECT sum(amount) FROM transactions WHERE transaction_type = 'DEPOSIT')
         AND (SELECT sum(withdrawals) FROM dw.fact_daily_balance)
               = (SELECT sum(amount) FROM transactions WHERE transaction_type = 'WITHDRAW')
         AND (SELECT sum(buy_value) FROM dw.fact_daily_balance) = (SELECT sum(trade_value) FROM dw.fact_trade)
         AND (SELECT sum(sell_value) FROM dw.fact_daily_balance) = (SELECT sum(trade_value) FROM dw.fact_trade)$$);
SELECT tests.expect_true('daily balance', 'wendy''s day: balance 415, deposits 500, bought 85',
    $$SELECT (cash_balance, deposits, withdrawals, buy_value, sell_value) = (415.00, 500.00, 0.00, 85.00, 0.00)
      FROM dw.fact_daily_balance f JOIN dw.dim_account a USING (account_key)
      WHERE a.account_id = tests.id('wendy_acc')$$);
SELECT tests.expect_true('daily balance', 'zoe''s closed account: one day, balance 0',
    $$SELECT count(*) = 1 AND sum(cash_balance) = 0
      FROM dw.fact_daily_balance f JOIN dw.dim_account a USING (account_key)
      WHERE a.account_id = tests.id('zoe_acc')$$);

-- ---------------------------------------------------------------- keys, unknown and role-playing members

SELECT tests.expect_none('keys', 'no fact row has a NULL dimension key',
    $$SELECT 1 FROM dw.fact_trade WHERE num_nulls(date_key, time_key, asset_key, buyer_account_key, seller_account_key) > 0
      UNION ALL SELECT 1 FROM dw.fact_transaction
      WHERE num_nulls(date_key, time_key, account_key, asset_key, transaction_type_key, transaction_state_key) > 0
      UNION ALL SELECT 1 FROM dw.fact_account_state_change
      WHERE num_nulls(account_key, account_state_key, previous_state_key, date_key, time_key) > 0
      UNION ALL SELECT 1 FROM dw.fact_candle WHERE num_nulls(asset_key, interval_key, date_key, time_key) > 0
      UNION ALL SELECT 1 FROM dw.fact_daily_balance WHERE num_nulls(date_key, account_key) > 0$$);
SELECT tests.expect_true('keys', 'every fact column ending in _key has a foreign key',
    $$SELECT count(*) = 0 FROM information_schema.columns c
      WHERE c.table_schema = 'dw' AND c.table_name LIKE 'fact\_%' AND c.column_name LIKE '%\_key'
        AND NOT EXISTS (SELECT 1 FROM information_schema.key_column_usage k
                        JOIN information_schema.table_constraints tc USING (constraint_schema, constraint_name)
                        WHERE tc.constraint_type = 'FOREIGN KEY' AND k.table_schema = 'dw'
                          AND k.table_name = c.table_name AND k.column_name = c.column_name)$$);
SELECT tests.expect_true('unknown members', 'asset 0 is N/A, account state 0 is NONE',
    $$SELECT (SELECT asset_name FROM dw.dim_asset WHERE asset_key = 0) = 'N/A'
         AND (SELECT state_name FROM dw.dim_account_state WHERE account_state_key = 0) = 'NONE'$$);
SELECT tests.expect_none('unknown members', 'deposits and withdrawals point to asset 0, orders never do',
    $$SELECT 1 FROM dw.fact_transaction f JOIN dw.dim_transaction_type t USING (transaction_type_key)
      WHERE (t.type_code IN ('DEPOSIT', 'WITHDRAW')) <> (f.asset_key = 0)$$);
SELECT tests.expect_none('unknown members', 'only an account''s first state change has previous state 0 and no duration',
    $$SELECT 1 FROM (SELECT f.*, row_number() OVER (PARTITION BY account_key ORDER BY changed_at) AS n
                     FROM dw.fact_account_state_change f) x
      WHERE (n = 1) <> (previous_state_key = 0) OR (n = 1) <> (days_in_previous_state IS NULL)$$);
SELECT tests.expect_true('role-playing', 'wendy: NONE -> ACTIVE, ACTIVE -> FROZEN, FROZEN -> ACTIVE',
    $$SELECT string_agg(p.state_name || '->' || s.state_name, ',' ORDER BY f.changed_at)
             = 'NONE->ACTIVE,ACTIVE->FROZEN,FROZEN->ACTIVE'
      FROM dw.fact_account_state_change f
      JOIN dw.dim_account a        USING (account_key)
      JOIN dw.dim_account_state s  ON s.account_state_key = f.account_state_key
      JOIN dw.dim_account_state p  ON p.account_state_key = f.previous_state_key
      WHERE a.account_id = tests.id('wendy_acc')$$);
SELECT tests.expect_none('role-playing', 'buyer and seller keys are the accounts of the buy and sell orders',
    $$SELECT 1 FROM dw.fact_trade f
      JOIN transactions b ON b.transaction_id = f.buy_transaction_id
      JOIN transactions s ON s.transaction_id = f.sell_transaction_id
      JOIN dw.dim_account ba ON ba.account_key = f.buyer_account_key
      JOIN dw.dim_account sa ON sa.account_key = f.seller_account_key
      WHERE ba.account_id <> b.account_id OR sa.account_id <> s.account_id$$);
SELECT tests.expect_true('fact_transaction', 'wendy''s BUY: 2 fills, quantity 2, value 85, FILLED',
    $$SELECT (f.fill_count, f.filled_quantity, f.filled_value, s.state_name) = (2, 2.000000, 85.00, 'FILLED')
      FROM dw.fact_transaction f JOIN dw.dim_transaction_state s USING (transaction_state_key)
      WHERE f.transaction_id = tests.id('wendy_buy')$$);
SELECT tests.expect_none('fact_trade', 'seconds_to_fill is never negative',
    $$SELECT 1 FROM dw.fact_trade WHERE seconds_to_fill < 0$$);
SELECT tests.expect_true('dimensions', 'DEPOSIT and SELL bring cash in, WITHDRAW and BUY take it out',
    $$SELECT string_agg(type_code || '=' || direction, ',' ORDER BY type_code)
             = 'BUY=OUT,DEPOSIT=IN,SELL=IN,WITHDRAW=OUT' FROM dw.dim_transaction_type$$);
SELECT tests.expect_true('dimensions', 'interval labels',
    $$SELECT string_agg(label, ',' ORDER BY interval_key)
             = '1 minute,5 minutes,1 hour,1 day,1 week,1 month,3 months' FROM dw.dim_candle_interval$$);

-- ---------------------------------------------------------------- candles against the trades

SELECT tests.expect_none('fact_candle', '1-day candles: trade_count and volume = that day''s trades of the asset',
    $$SELECT 1 FROM dw.fact_candle c
      JOIN dw.dim_candle_interval i USING (interval_key)
      LEFT JOIN (SELECT asset_key, date_key, count(*) AS n, sum(quantity) AS q
                 FROM dw.fact_trade GROUP BY 1, 2) t USING (asset_key, date_key)
      WHERE i.label = '1 day' AND (c.time_key <> 0 OR c.trade_count <> t.n OR c.volume <> t.q)$$);
SELECT tests.expect_none('fact_candle', '1-hour candles: trade_count = that hour''s trades of the asset',
    $$SELECT 1 FROM dw.fact_candle c
      JOIN dw.dim_candle_interval i USING (interval_key)
      LEFT JOIN (SELECT asset_key, date_key, time_key / 100 AS hour, count(*) AS n
                 FROM dw.fact_trade GROUP BY 1, 2, 3) t
             ON t.asset_key = c.asset_key AND t.date_key = c.date_key AND t.hour = c.time_key / 100
      WHERE i.label = '1 hour' AND c.trade_count IS DISTINCT FROM t.n$$);

-- ---------------------------------------------------------------- date and time dimensions

SELECT tests.expect_true('dim_date', 'no gaps between the first and the last day',
    $$SELECT count(*) = max(full_date) - min(full_date) + 1 FROM dw.dim_date$$);
SELECT tests.expect_true('dim_date', 'starts and ends with the first and last date in the data',
    $$SELECT (SELECT (min(full_date), max(full_date)) FROM dw.dim_date)
           = (SELECT (min(dw.utc_date(ts)), max(dw.utc_date(ts))) FROM
              (SELECT opening_date FROM accounts UNION ALL SELECT changed_at FROM account_state_history
               UNION ALL SELECT created_at FROM transactions UNION ALL SELECT matched_at FROM transaction_matches
               UNION ALL SELECT start_time FROM candles) AS x(ts))$$);
SELECT tests.expect_true('dim_date', '2025-12-27: Saturday, weekend, ISO week 52, Q4',
    $$SELECT (date_key, day_of_week, is_weekend, week_of_year, quarter, month_name)
             = (20251227, 6::SMALLINT, true, 52::SMALLINT, 4::SMALLINT, 'December')
      FROM dw.dim_date WHERE full_date = '2025-12-27'$$);
SELECT tests.expect_true('dim_time', '1,440 rows, 0000 .. 2359',
    $$SELECT count(*) = 1440 AND min(time_key) = 0 AND max(time_key) = 2359 FROM dw.dim_time$$);
SELECT tests.expect_true('dim_time', '14:35 is afternoon, 05:59 night, 06:00 morning, 18:00 evening',
    $$SELECT string_agg(part_of_day, ',' ORDER BY time_key) = 'Night,Morning,Afternoon,Evening'
      FROM dw.dim_time WHERE time_key IN (559, 600, 1435, 1800)$$);

-- ---------------------------------------------------------------- time zone (UTC, ADR 0023)

SELECT tests.expect_true('time zone', 'keys are taken in UTC, whatever the input offset',
    $$SELECT dw.date_key('2026-03-05 23:30-05') = 20260306 AND dw.time_key('2026-03-05 23:30-05') = 430
         AND dw.date_key('2026-03-06 01:15+02') = 20260305 AND dw.time_key('2026-03-06 01:15+02') = 2315$$);

CREATE TABLE tests.dw_snapshot (name TEXT PRIMARY KEY, checksum TEXT NOT NULL);

-- One md5 per warehouse table over all its rows in a fixed order.
CREATE FUNCTION tests.dw_checksums() RETURNS TABLE (name TEXT, checksum TEXT)
LANGUAGE plpgsql AS $$
DECLARE
    t TEXT;
BEGIN
    FOR t IN SELECT table_name FROM information_schema.tables
             WHERE table_schema = 'dw' AND table_type = 'BASE TABLE' ORDER BY 1
    LOOP
        name := t;
        EXECUTE format('SELECT md5(coalesce(string_agg(x::text, ''|'' ORDER BY x::text), '''')) FROM dw.%I AS x', t)
        INTO checksum;
        RETURN NEXT;
    END LOOP;
END;
$$;

INSERT INTO tests.dw_snapshot SELECT * FROM tests.dw_checksums();

SET TimeZone = 'America/Los_Angeles';
SELECT tests.expect_ok('time zone', 'refresh under a session time zone of Los Angeles', $$CALL dw.refresh_warehouse()$$);
SET TimeZone = 'UTC';
SELECT tests.expect_none('time zone', 'the session time zone does not change any row',
    $$SELECT name FROM tests.dw_checksums() c FULL JOIN tests.dw_snapshot s USING (name)
      WHERE c.checksum IS DISTINCT FROM s.checksum$$);

-- ---------------------------------------------------------------- idempotency

SELECT tests.expect_ok('idempotency', 'second refresh', $$CALL dw.refresh_warehouse()$$);
SELECT tests.expect_none('idempotency', 'every table (keys included) identical after another refresh',
    $$SELECT name FROM tests.dw_checksums() c FULL JOIN tests.dw_snapshot s USING (name)
      WHERE c.checksum IS DISTINCT FROM s.checksum$$);
SELECT tests.expect_true('idempotency', 'all 13 tables were compared',
    $$SELECT count(*) = 13 FROM tests.dw_snapshot$$);

-- ---------------------------------------------------------------- access

SET SESSION AUTHORIZATION t212_report;
SELECT tests.expect_ok   ('report', 'reads the facts and dimensions', $$SELECT count(*) FROM dw.fact_trade JOIN dw.dim_asset USING (asset_key)$$);
SELECT tests.expect_ok   ('report', 'reads the role-playing views', $$SELECT count(*) FROM dw.v_buyer_account, dw.v_seller_account, dw.v_previous_account_state$$);
SELECT tests.expect_error('report', 'cannot read the OLTP tables', $$SELECT count(*) FROM public.transactions$$,
    'permission denied for schema public');
SELECT tests.expect_true ('report', 'lists only dw tables (what Power BI''s navigator shows)',
    $$SELECT bool_and(table_schema = 'dw') AND count(*) = 16 FROM information_schema.tables
      WHERE table_schema NOT IN ('pg_catalog', 'information_schema', 'tests')$$);
SELECT tests.expect_error('report', 'cannot write', $$DELETE FROM dw.fact_trade$$, 'permission denied for table fact_trade');
SELECT tests.expect_error('report', 'cannot refresh', $$CALL dw.refresh_warehouse()$$, 'permission denied for procedure refresh_warehouse');
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION t212_staff;
SELECT tests.expect_ok   ('staff', 'reads the warehouse', $$SELECT count(*) FROM dw.fact_daily_balance$$);
SELECT tests.expect_error('staff', 'cannot write the warehouse', $$UPDATE dw.dim_asset SET asset_name = 'x'$$,
    'permission denied for table dim_asset');
SELECT tests.expect_error('staff', 'cannot refresh', $$CALL dw.refresh_warehouse()$$, 'permission denied for procedure refresh_warehouse');
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION t212_service;
SELECT tests.expect_error('service', 'the application has no access to the warehouse', $$SELECT count(*) FROM dw.fact_trade$$,
    'permission denied for schema dw');
RESET SESSION AUTHORIZATION;
