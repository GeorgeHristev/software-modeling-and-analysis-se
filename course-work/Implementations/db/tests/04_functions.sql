-- Functions on a small hand-built scenario whose numbers can be worked out on paper,
-- and build_candles on a known set of fills.

-- ---------------------------------------------------------------- balance, holdings, reservations
--
--   carol deposits 1000, withdraws 100                      balance 900.00
--   BUY 3 @ limit 50                                        reserved 150, available 750
--   fill 1 @ 45      (cash 45.00)                           balance 855.00, holdings 1
--   fill 2 @ 47.1234 (cash round(94.2468, 2) = 94.25)       balance 760.75, holdings 3, BUY FILLED
--   SELL 1.5 @ limit 60                                     available holdings 1.5
--   fill 1 @ 60.5    (cash 60.50)                           balance 821.25, holdings 2
--   fill 0.123456 @ 60 (cash round(7.40736, 2) = 7.41)      balance 828.66, holdings 1.876544

SELECT tests.new_trader('carol', 1000);

DO $$
DECLARE
    v INTEGER;
BEGIN
    CALL withdraw(tests.id('carol_acc'), 100, NULL, v);
    INSERT INTO tests.fx VALUES
        ('carol_buy', tests.order(tests.id('carol_acc'), tests.id('asset_a'), 'BUY', 3, 50)),
        ('mm_sell',   tests.order(tests.id('mm_acc'),    tests.id('asset_a'), 'SELL', 10, 40));
END;
$$;

SELECT tests.expect_true('get_balance', 'deposits - withdrawals', $$SELECT get_balance(tests.id('carol_acc')) = 900.00$$);
SELECT tests.expect_true('get_available_balance', 'an open BUY reserves quantity x limit',
    $$SELECT get_available_balance(tests.id('carol_acc')) = 750.00$$);

SELECT tests.fill(tests.id('carol_buy'), tests.id('mm_sell'), 1, 45);

SELECT tests.expect_true('get_balance', 'after the first fill: 900 - 45', $$SELECT get_balance(tests.id('carol_acc')) = 855.00$$);
SELECT tests.expect_true('get_holdings', 'after the first fill: 1', $$SELECT get_holdings(tests.id('carol_acc'), tests.id('asset_a')) = 1$$);
SELECT tests.expect_true('get_remaining_quantity', 'BUY has 2 left', $$SELECT get_remaining_quantity(tests.id('carol_buy')) = 2$$);
SELECT tests.expect_true('get_available_balance', 'reservation shrinks with the fill: 855 - 2 x 50',
    $$SELECT get_available_balance(tests.id('carol_acc')) = 755.00$$);

SELECT tests.fill(tests.id('carol_buy'), tests.id('mm_sell'), 2, 47.1234);

SELECT tests.expect_true('get_balance', 'fill cash is rounded to cents: 855 - 94.25', $$SELECT get_balance(tests.id('carol_acc')) = 760.75$$);
SELECT tests.expect_true('get_available_balance', 'nothing reserved once the BUY is FILLED',
    $$SELECT get_available_balance(tests.id('carol_acc')) = 760.75 AND tests.state(tests.id('carol_buy')) = 'FILLED'$$);
SELECT tests.expect_true('get_holdings', 'after both fills: 3', $$SELECT get_holdings(tests.id('carol_acc'), tests.id('asset_a')) = 3$$);
SELECT tests.expect_true('get_holdings', 'another asset: 0', $$SELECT get_holdings(tests.id('carol_acc'), tests.id('asset_b')) = 0$$);

INSERT INTO tests.fx VALUES
    ('carol_sell', tests.order(tests.id('carol_acc'), tests.id('asset_a'), 'SELL', 1.5, 60));

SELECT tests.expect_true('get_available_holdings', 'an open SELL reserves its shares: 3 - 1.5',
    $$SELECT get_available_holdings(tests.id('carol_acc'), tests.id('asset_a')) = 1.5
         AND get_holdings(tests.id('carol_acc'), tests.id('asset_a')) = 3$$);
SELECT tests.expect_true('get_available_balance', 'a SELL reserves no money', $$SELECT get_available_balance(tests.id('carol_acc')) = 760.75$$);

SELECT tests.fill(tests.order(tests.id('mm_acc'), tests.id('asset_a'), 'BUY', 1, 61), tests.id('carol_sell'), 1, 60.5);
SELECT tests.fill(tests.order(tests.id('mm_acc'), tests.id('asset_a'), 'BUY', 0.123456, 60), tests.id('carol_sell'), 0.123456, 60);

SELECT tests.expect_true('get_balance', 'sells add cash: 760.75 + 60.50 + 7.41', $$SELECT get_balance(tests.id('carol_acc')) = 828.66$$);
SELECT tests.expect_true('get_holdings', 'fractional holdings: 3 - 1 - 0.123456',
    $$SELECT get_holdings(tests.id('carol_acc'), tests.id('asset_a')) = 1.876544$$);
SELECT tests.expect_true('get_available_holdings', 'the SELL still reserves 0.376544',
    $$SELECT get_available_holdings(tests.id('carol_acc'), tests.id('asset_a')) = 1.5$$);
SELECT tests.expect_true('get_remaining_quantity', 'SELL has 0.376544 left, PARTIALLY_FILLED',
    $$SELECT get_remaining_quantity(tests.id('carol_sell')) = 0.376544 AND tests.state(tests.id('carol_sell')) = 'PARTIALLY_FILLED'$$);
SELECT tests.expect_true('get_remaining_quantity', 'NULL for a deposit',
    $$SELECT get_remaining_quantity(min(transaction_id)) IS NULL FROM transactions WHERE account_id = tests.id('carol_acc')$$);
SELECT tests.expect_true('get_balance', 'the counterparty side adds up (market maker paid 60.50 + 7.41 here)',
    $$SELECT sum(round(m.quantity * m.price, 2)) = 67.91 FROM transaction_matches m WHERE m.sell_transaction_id = tests.id('carol_sell')$$);

-- ---------------------------------------------------------------- current account state

SELECT tests.expect_true('get_current_account_state', 'a new account is ACTIVE',
    $$SELECT get_current_account_state(tests.id('carol_acc')) = 'ACTIVE'$$);
CALL freeze_account(tests.id('carol_acc'), 'test');
SELECT tests.expect_true('get_current_account_state', 'the newest row wins: FROZEN',
    $$SELECT get_current_account_state(tests.id('carol_acc')) = 'FROZEN'$$);
SELECT tests.expect_true('get_current_account_state', 'two changes in one transaction keep their order (clock_timestamp)',
    $$SELECT count(DISTINCT changed_at) = count(*) FROM account_state_history WHERE account_id = tests.id('carol_acc')$$);
CALL unfreeze_account(tests.id('carol_acc'));
SELECT tests.expect_true('get_current_account_state', 'ACTIVE again after unfreeze',
    $$SELECT get_current_account_state(tests.id('carol_acc')) = 'ACTIVE'$$);
SELECT tests.expect_true('get_current_account_state', 'NULL for an unknown account',
    $$SELECT get_current_account_state(-1) IS NULL$$);

-- ---------------------------------------------------------------- candle buckets

SELECT tests.expect_true('candle_bucket_start', 'weeks start on Monday',
    $$SELECT candle_bucket_start('2026-12-03 15:00+00', 'WEEK', 1) = '2026-11-30 00:00+00'$$);
SELECT tests.expect_true('candle_bucket_start', '3 x MONTH gives calendar quarters',
    $$SELECT candle_bucket_start('2026-05-15 12:00+00', 'MONTH', 3) = '2026-04-01 00:00+00'
         AND candle_bucket_start('2026-12-31 23:59+00', 'MONTH', 3) = '2026-10-01 00:00+00'$$);
SELECT tests.expect_true('candle_bucket_start', '5 x MINUTE',
    $$SELECT candle_bucket_start('2026-12-03 10:07:59+00', 'MINUTE', 5) = '2026-12-03 10:05+00'$$);
SET TimeZone = 'Europe/Sofia';
SELECT tests.expect_true('candle_bucket_start', 'months are UTC months whatever the session time zone (DST)',
    $$SELECT candle_bucket_start('2026-04-01 00:30+00', 'MONTH', 1) = '2026-04-01 00:00+00'
         AND candle_bucket_start('2026-03-31 23:30+00', 'MONTH', 1) = '2026-03-01 00:00+00'$$);
SET TimeZone = 'UTC';

-- ---------------------------------------------------------------- build_candles
--
-- erin buys 10 of asset B from the market maker in four fills:
--   2027-01-30 10:05  1 @ 100        2027-01-31 15:00  3 @  95
--   2027-01-30 10:20  2 @ 110        2027-02-01 09:00  4 @ 105

CREATE FUNCTION tests.interval_id(p_unit TEXT, p_count INTEGER) RETURNS INTEGER
LANGUAGE sql STABLE AS $$
    SELECT interval_id FROM candle_intervals WHERE time_unit_id = lookup_time_unit(p_unit) AND unit_count = p_count
$$;

-- "open/high/low/close/volume" of one candle of asset B. VOLATILE, so that it sees the
-- candles a tests.build() call earlier in the same statement has just written (a STABLE
-- function would read the statement's starting snapshot).
CREATE FUNCTION tests.candle(p_unit TEXT, p_count INTEGER, p_start TIMESTAMPTZ) RETURNS TEXT
LANGUAGE sql VOLATILE AS $$
    SELECT concat_ws('/', open_price::numeric(18,2), high_price::numeric(18,2), low_price::numeric(18,2),
                     close_price::numeric(18,2), volume::numeric(18,2))
    FROM candles
    WHERE asset_id = tests.id('asset_b') AND interval_id = tests.interval_id(p_unit, p_count) AND start_time = p_start
$$;

-- builds one interval for asset B over Jan-Feb 2027 and returns the number of candles
CREATE FUNCTION tests.build(p_unit TEXT, p_count INTEGER,
                            p_from TIMESTAMPTZ DEFAULT '2027-01-01', p_to TIMESTAMPTZ DEFAULT '2027-03-01')
RETURNS INTEGER
LANGUAGE plpgsql AS $$
DECLARE
    n INTEGER;
BEGIN
    CALL build_candles(tests.id('asset_b'), tests.interval_id(p_unit, p_count), p_from, p_to, n);
    RETURN n;
END;
$$;

SELECT tests.new_trader('erin', 5000);
DO $$
DECLARE
    buy  INTEGER := tests.order(tests.id('erin_acc'), tests.id('asset_b'), 'BUY', 10, 120, '2027-01-30 10:00+00');
    sell INTEGER := tests.order(tests.id('mm_acc'),   tests.id('asset_b'), 'SELL', 10, 90, '2027-01-30 10:00+00');
BEGIN
    PERFORM tests.fill(buy, sell, 1, 100, '2027-01-30 10:05+00');
    PERFORM tests.fill(buy, sell, 2, 110, '2027-01-30 10:20+00');
    PERFORM tests.fill(buy, sell, 3,  95, '2027-01-31 15:00+00');
    PERFORM tests.fill(buy, sell, 4, 105, '2027-02-01 09:00+00');
END;
$$;

SELECT tests.expect_true('build_candles', 'monthly: 2 candles',          $$SELECT tests.build('MONTH', 1) = 2$$);
SELECT tests.expect_true('build_candles', 'monthly: January OHLC/volume',
    $$SELECT tests.candle('MONTH', 1, '2027-01-01') = '100.00/110.00/95.00/95.00/6.00'$$);
SELECT tests.expect_true('build_candles', 'monthly: February OHLC/volume',
    $$SELECT tests.candle('MONTH', 1, '2027-02-01') = '105.00/105.00/105.00/105.00/4.00'$$);
SELECT tests.expect_true('build_candles', 'quarterly: one Q1 candle with all four fills',
    $$SELECT tests.build('MONTH', 3) = 1 AND tests.candle('MONTH', 3, '2027-01-01') = '100.00/110.00/95.00/105.00/10.00'$$);
SELECT tests.expect_true('build_candles', 'weekly: Monday 25 Jan (Sat+Sun fills) and Monday 1 Feb',
    $$SELECT tests.build('WEEK', 1) = 2
         AND tests.candle('WEEK', 1, '2027-01-25') = '100.00/110.00/95.00/95.00/6.00'
         AND tests.candle('WEEK', 1, '2027-02-01') = '105.00/105.00/105.00/105.00/4.00'$$);
SELECT tests.expect_true('build_candles', 'daily: 3 candles, 30 Jan = 100/110/100/110/3',
    $$SELECT tests.build('DAY', 1) = 3 AND tests.candle('DAY', 1, '2027-01-30') = '100.00/110.00/100.00/110.00/3.00'$$);
SELECT tests.expect_true('build_candles', 'hourly: the 10:00 candle holds two fills',
    $$SELECT tests.build('HOUR', 1) = 3 AND tests.candle('HOUR', 1, '2027-01-30 10:00') = '100.00/110.00/100.00/110.00/3.00'$$);
SELECT tests.expect_true('build_candles', '5-minute: one candle per fill',
    $$SELECT tests.build('MINUTE', 5) = 4 AND tests.candle('MINUTE', 5, '2027-01-30 10:20') = '110.00/110.00/110.00/110.00/2.00'$$);
SELECT tests.expect_true('build_candles', 're-running is safe (upsert, no duplicates)',
    $$SELECT tests.build('MONTH', 1) = 2
         AND (SELECT count(*) FROM candles WHERE asset_id = tests.id('asset_b')
                                             AND interval_id = tests.interval_id('MONTH', 1)) = 2$$);
SELECT tests.expect_true('build_candles', 'a window starting mid-month still builds the whole month',
    $$SELECT tests.build('MONTH', 1, '2027-01-31', '2027-02-01') = 1
         AND tests.candle('MONTH', 1, '2027-01-01') = '100.00/110.00/95.00/95.00/6.00'$$);
SELECT tests.expect_true('build_candles', 'a window without fills builds nothing',
    $$SELECT tests.build('DAY', 1, '2027-06-01', '2027-07-01') = 0$$);
