-- Trading 212 coursework database — tests
--
-- First checks that the sample data (04_sample_data.sql) satisfies the rules the schema
-- cannot enforce, then tests every constraint, trigger, permission and the approval flow.
--
-- Everything runs in one transaction that is rolled back, so the database is unchanged.
-- Run it from the host with ./test-db.sh

\set ON_ERROR_STOP 1
SET client_min_messages = warning;
BEGIN;

-- =====================================================================
-- Test helpers (in a throw-away schema, removed by the final ROLLBACK)
-- =====================================================================

CREATE SCHEMA tests;
GRANT USAGE ON SCHEMA tests TO PUBLIC;

CREATE TABLE tests.results (
    run_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    area   TEXT NOT NULL,
    test   TEXT NOT NULL,
    passed BOOLEAN NOT NULL,
    detail TEXT
);
GRANT SELECT, INSERT ON tests.results TO PUBLIC;

-- The statement must fail with an error message LIKE p_pattern.
CREATE FUNCTION tests.expect_error(p_area TEXT, p_test TEXT, p_sql TEXT, p_pattern TEXT)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO tests.results (area, test, passed, detail)
        VALUES (p_area, p_test, SQLERRM LIKE p_pattern, SQLERRM);
        RETURN;
    END;
    INSERT INTO tests.results (area, test, passed, detail)
    VALUES (p_area, p_test, false, 'no error was raised');
END;
$$;

-- The statement must succeed.
CREATE FUNCTION tests.expect_ok(p_area TEXT, p_test TEXT, p_sql TEXT)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO tests.results (area, test, passed, detail) VALUES (p_area, p_test, false, SQLERRM);
        RETURN;
    END;
    INSERT INTO tests.results (area, test, passed) VALUES (p_area, p_test, true);
END;
$$;

-- The query must return true.
CREATE FUNCTION tests.expect_true(p_area TEXT, p_test TEXT, p_sql TEXT)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    result BOOLEAN;
BEGIN
    BEGIN
        EXECUTE p_sql INTO result;
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO tests.results (area, test, passed, detail) VALUES (p_area, p_test, false, SQLERRM);
        RETURN;
    END;
    INSERT INTO tests.results (area, test, passed, detail)
    VALUES (p_area, p_test, coalesce(result, false), 'returned ' || coalesce(result::text, 'NULL'));
END;
$$;

-- The query lists rows that break a rule; it must return none.
CREATE FUNCTION tests.expect_none(p_area TEXT, p_test TEXT, p_sql TEXT)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    violations BIGINT;
BEGIN
    EXECUTE format('SELECT count(*) FROM (%s) AS v', p_sql) INTO violations;
    INSERT INTO tests.results (area, test, passed, detail)
    VALUES (p_area, p_test, violations = 0, violations || ' violating row(s)');
END;
$$;

\o /dev/null

-- =====================================================================
-- Sample data rules (not enforced by the schema) — run first, before tests change data
-- =====================================================================

SELECT tests.expect_none('sample data', 'every account has a state history row',
    $$SELECT a.account_id FROM accounts a
      WHERE NOT EXISTS (SELECT 1 FROM account_state_history h WHERE h.account_id = a.account_id)$$);
SELECT tests.expect_none('sample data', 'first history row is at opening_date',
    $$SELECT a.account_id FROM accounts a
      WHERE a.opening_date <> (SELECT min(changed_at) FROM account_state_history h WHERE h.account_id = a.account_id)$$);
SELECT tests.expect_none('sample data', 'no user has more than 3 accounts',
    $$SELECT user_id FROM accounts GROUP BY user_id HAVING count(*) > 3$$);
SELECT tests.expect_none('sample data', 'deposits/withdrawals: amount only; orders: asset and quantity only',
    $$SELECT t.transaction_id FROM transactions t JOIN transaction_types tt USING (transaction_type_id)
      WHERE (tt.name IN ('deposit', 'withdrawal') AND (t.asset_id IS NOT NULL OR t.number_of_assets IS NOT NULL OR t.amount IS NULL))
         OR (tt.name IN ('buy', 'sell')          AND (t.asset_id IS NULL OR t.number_of_assets IS NULL OR t.amount IS NOT NULL))$$);
SELECT tests.expect_none('sample data', 'fills never exceed the order quantity',
    $$SELECT t.transaction_id FROM transactions t
      JOIN transaction_matches m ON t.transaction_id IN (m.buy_transaction_id, m.sell_transaction_id)
      GROUP BY t.transaction_id, t.number_of_assets HAVING sum(m.quantity) > t.number_of_assets$$);
SELECT tests.expect_none('sample data', 'order state agrees with its fills',
    $$SELECT t.transaction_id FROM transactions t
      JOIN transaction_types  tt USING (transaction_type_id)
      JOIN transaction_states ts USING (transaction_state_id)
      CROSS JOIN LATERAL (SELECT coalesce(sum(m.quantity), 0) AS filled FROM transaction_matches m
                          WHERE t.transaction_id IN (m.buy_transaction_id, m.sell_transaction_id)) f
      WHERE tt.name IN ('buy', 'sell')
        AND NOT CASE ts.name
                WHEN 'filled'           THEN f.filled = t.number_of_assets
                WHEN 'partially_filled' THEN f.filled > 0 AND f.filled < t.number_of_assets
                WHEN 'cancelled'        THEN f.filled < t.number_of_assets
                ELSE f.filled = 0
            END$$);
SELECT tests.expect_none('sample data', 'fills respect limit prices',
    $$SELECT m.match_id FROM transaction_matches m
      JOIN transactions b ON b.transaction_id = m.buy_transaction_id
      JOIN transactions s ON s.transaction_id = m.sell_transaction_id
      WHERE m.price > b.limit_price OR m.price < s.limit_price$$);
SELECT tests.expect_none('sample data', 'fills happen after both orders were created',
    $$SELECT m.match_id FROM transaction_matches m
      JOIN transactions b ON b.transaction_id = m.buy_transaction_id
      JOIN transactions s ON s.transaction_id = m.sell_transaction_id
      WHERE m.matched_at < b.created_at OR m.matched_at < s.created_at$$);
SELECT tests.expect_none('sample data', 'customers only sell what they bought (market maker excluded)',
    $$SELECT t.account_id, t.asset_id FROM transactions t
      JOIN transaction_types tt USING (transaction_type_id)
      JOIN transaction_matches m ON t.transaction_id IN (m.buy_transaction_id, m.sell_transaction_id)
      WHERE tt.name IN ('buy', 'sell') AND t.account_id <> 1
      GROUP BY t.account_id, t.asset_id
      HAVING sum(CASE tt.name WHEN 'sell' THEN m.quantity ELSE 0 END)
           > sum(CASE tt.name WHEN 'buy'  THEN m.quantity ELSE 0 END)$$);
SELECT tests.expect_none('sample data', 'orders are only placed while the account is active',
    $$SELECT t.transaction_id FROM transactions t
      JOIN transaction_types tt USING (transaction_type_id)
      CROSS JOIN LATERAL (SELECT s.name FROM account_state_history h JOIN account_states s USING (account_state_id)
                          WHERE h.account_id = t.account_id AND h.changed_at <= t.created_at
                          ORDER BY h.changed_at DESC LIMIT 1) st
      WHERE tt.name IN ('buy', 'sell') AND st.name <> 'active'$$);
SELECT tests.expect_none('sample data', 'users with rejected ID have no active account',
    $$SELECT a.account_id FROM accounts a
      JOIN users u USING (user_id)
      JOIN verification_states v ON v.verification_state_id = u.id_verification_state_id
      CROSS JOIN LATERAL (SELECT s.name FROM account_state_history h JOIN account_states s USING (account_state_id)
                          WHERE h.account_id = a.account_id ORDER BY h.changed_at DESC LIMIT 1) st
      WHERE v.name = 'rejected' AND st.name = 'active'$$);
SELECT tests.expect_none('sample data', 'balance matches transactions and fills',
    $$SELECT a.account_id FROM accounts a
      WHERE a.balance <>
            (SELECT coalesce(sum(CASE tt.name WHEN 'deposit' THEN t.amount ELSE -t.amount END), 0)
             FROM transactions t JOIN transaction_types tt USING (transaction_type_id)
             JOIN transaction_states ts USING (transaction_state_id)
             WHERE t.account_id = a.account_id AND tt.name IN ('deposit', 'withdrawal') AND ts.name = 'filled')
          - (SELECT coalesce(sum(m.quantity * m.price), 0) FROM transaction_matches m
             JOIN transactions t ON t.transaction_id = m.buy_transaction_id
             WHERE t.account_id = a.account_id)
          + (SELECT coalesce(sum(m.quantity * m.price), 0) FROM transaction_matches m
             JOIN transactions t ON t.transaction_id = m.sell_transaction_id
             WHERE t.account_id = a.account_id)$$);
SELECT tests.expect_none('sample data', 'no negative balances',
    $$SELECT account_id FROM accounts WHERE balance < 0$$);
SELECT tests.expect_none('sample data', 'monthly candles agree with daily candles',
    $$SELECT mo.asset_id, mo.start_time FROM candles mo
      JOIN candle_intervals mi ON mi.interval_id = mo.interval_id JOIN time_units mu ON mu.time_unit_id = mi.time_unit_id
      CROSS JOIN LATERAL (SELECT max(d.high_price) AS hi, min(d.low_price) AS lo, sum(d.volume) AS vol
                          FROM candles d JOIN candle_intervals di ON di.interval_id = d.interval_id
                          JOIN time_units du ON du.time_unit_id = di.time_unit_id
                          WHERE du.name = 'day' AND d.asset_id = mo.asset_id
                            AND date_trunc('month', d.start_time) = mo.start_time) agg
      WHERE mu.name = 'month' AND (mo.high_price <> agg.hi OR mo.low_price <> agg.lo OR mo.volume <> agg.vol)$$);

-- =====================================================================
-- Lookups
-- =====================================================================

SELECT tests.expect_error('lookups', 'lookup names are unique',
    $$INSERT INTO transaction_types (name) VALUES ('buy')$$, '%transaction_types_name_key%');
SELECT tests.expect_error('lookups', 'a misspelled lookup name fails loudly',
    $$INSERT INTO transactions (account_id, asset_id, transaction_type_id, transaction_state_id, number_of_assets)
      VALUES (2, 1, (SELECT transaction_type_id  FROM transaction_types  WHERE name = 'by'),
                    (SELECT transaction_state_id FROM transaction_states WHERE name = 'pending'), 1)$$,
    '%null value in column "transaction_type_id"%');

-- =====================================================================
-- Users
-- =====================================================================

SELECT tests.expect_true('users', 'email is lower-cased and trimmed',
    $$WITH i AS (INSERT INTO users (first_name, surname, email, password_hash, id_verification_state_id, phone_verification_state_id)
                 VALUES ('T', 'T', '  New.User@Example.COM ', 'x', 1, 1) RETURNING email)
      SELECT email = 'new.user@example.com' FROM i$$);
SELECT tests.expect_error('users', 'email differing only in case is a duplicate',
    $$INSERT INTO users (first_name, surname, email, password_hash, id_verification_state_id, phone_verification_state_id)
      VALUES ('T', 'T', 'GEORGI.IVANOV@example.com', 'x', 1, 1)$$, '%users_email_key%');
SELECT tests.expect_true('users', 'national phone 0... becomes +359...',
    $$WITH i AS (INSERT INTO users (first_name, surname, email, phone, password_hash, id_verification_state_id, phone_verification_state_id)
                 VALUES ('T', 'T', 'p1@example.com', '0888 765 432', 'x', 1, 1) RETURNING phone)
      SELECT phone = '+359888765432' FROM i$$);
SELECT tests.expect_true('users', 'phone 00 prefix becomes +, punctuation removed',
    $$WITH i AS (INSERT INTO users (first_name, surname, email, phone, password_hash, id_verification_state_id, phone_verification_state_id)
                 VALUES ('T', 'T', 'p2@example.com', '0044 (20) 7946-0999', 'x', 1, 1) RETURNING phone)
      SELECT phone = '+442079460999' FROM i$$);
SELECT tests.expect_true('users', 'blank phone becomes NULL',
    $$WITH i AS (INSERT INTO users (first_name, surname, email, phone, password_hash, id_verification_state_id, phone_verification_state_id)
                 VALUES ('T', 'T', 'p3@example.com', '   ', 'x', 1, 1) RETURNING phone)
      SELECT phone IS NULL FROM i$$);
SELECT tests.expect_error('users', 'same phone in another format is a duplicate',
    $$INSERT INTO users (first_name, surname, email, phone, password_hash, id_verification_state_id, phone_verification_state_id)
      VALUES ('T', 'T', 'p4@example.com', '+359 888 123 456', 'x', 1, 1)$$, '%users_phone_key%');
SELECT tests.expect_error('users', 'phone with letters is rejected',
    $$INSERT INTO users (first_name, surname, email, phone, password_hash, id_verification_state_id, phone_verification_state_id)
      VALUES ('T', 'T', 'p5@example.com', '0888-CALL-ME', 'x', 1, 1)$$, '%users_phone_check%');
SELECT tests.expect_error('users', 'verification state is required',
    $$INSERT INTO users (first_name, surname, email, password_hash, phone_verification_state_id)
      VALUES ('T', 'T', 'p6@example.com', 'x', 1)$$, '%null value in column "id_verification_state_id"%');

-- =====================================================================
-- Accounts and state history
-- =====================================================================

SELECT tests.expect_error('accounts', 'currency must be 3 uppercase letters',
    $$INSERT INTO accounts (user_id, account_type_id, currency) VALUES (2, 1, 'eur')$$, '%accounts_currency_check%');
SELECT tests.expect_error('accounts', 'account needs an existing user',
    $$INSERT INTO accounts (user_id, account_type_id, currency) VALUES (999, 1, 'EUR')$$, '%foreign key%');
SELECT tests.expect_error('accounts', 'one state per account per moment',
    $$INSERT INTO account_state_history (account_id, account_state_id, changed_at)
      VALUES (5, 3, '2026-05-01 09:00+00')$$, '%account_state_history_pkey%');
SELECT tests.expect_true('accounts', 'current state = newest history row (account 5 active again)',
    $$SELECT s.name = 'active' FROM account_state_history h JOIN account_states s USING (account_state_id)
      WHERE h.account_id = 5 ORDER BY h.changed_at DESC LIMIT 1$$);
SELECT tests.expect_true('accounts', 'current state = newest history row (account 13 closed)',
    $$SELECT s.name = 'closed' FROM account_state_history h JOIN account_states s USING (account_state_id)
      WHERE h.account_id = 13 ORDER BY h.changed_at DESC LIMIT 1$$);

-- =====================================================================
-- Transactions
-- =====================================================================

SELECT tests.expect_error('transactions', 'quantity must be > 0',
    $$INSERT INTO transactions (account_id, asset_id, transaction_type_id, transaction_state_id, number_of_assets)
      VALUES (2, 1, 3, 1, -1)$$, '%transactions_number_of_assets_check%');
SELECT tests.expect_error('transactions', 'amount must be > 0',
    $$INSERT INTO transactions (account_id, transaction_type_id, transaction_state_id, amount)
      VALUES (2, 1, 1, 0)$$, '%transactions_amount_check%');
SELECT tests.expect_error('transactions', 'type cannot be changed',
    $$UPDATE transactions SET transaction_type_id = 1 WHERE transaction_id = 16$$, 'transaction % cannot be changed%');
SELECT tests.expect_error('transactions', 'quantity cannot be changed',
    $$UPDATE transactions SET number_of_assets = 99 WHERE transaction_id = 16$$, 'transaction % cannot be changed%');
SELECT tests.expect_error('transactions', 'cannot be deleted',
    $$DELETE FROM transactions WHERE transaction_id = 40$$, 'transaction % cannot be deleted');
SELECT tests.expect_ok('transactions', 'state can still change',
    $$UPDATE transactions SET transaction_state_id = (SELECT transaction_state_id FROM transaction_states WHERE name = 'cancelled')
      WHERE transaction_id = 40$$);

-- =====================================================================
-- Transaction matches
-- =====================================================================

SELECT tests.expect_error('matches', 'buy side must be a buy',
    $$INSERT INTO transaction_matches (buy_transaction_id, sell_transaction_id, quantity, price) VALUES (17, 16, 1, 1)$$,
    '%expected buy%');
SELECT tests.expect_error('matches', 'sell side must be a sell',
    $$INSERT INTO transaction_matches (buy_transaction_id, sell_transaction_id, quantity, price) VALUES (16, 2, 1, 1)$$,
    '%expected sell%');
SELECT tests.expect_error('matches', 'both sides must be the same asset',
    $$INSERT INTO transaction_matches (buy_transaction_id, sell_transaction_id, quantity, price) VALUES (16, 19, 1, 1)$$,
    '%different assets%');
SELECT tests.expect_error('matches', 'a transaction cannot match itself (trigger fires before the CHECK)',
    $$INSERT INTO transaction_matches (buy_transaction_id, sell_transaction_id, quantity, price) VALUES (16, 16, 1, 1)$$,
    '%expected sell%');
SELECT tests.expect_error('matches', 'quantity must be > 0',
    $$INSERT INTO transaction_matches (buy_transaction_id, sell_transaction_id, quantity, price) VALUES (16, 17, 0, 1)$$,
    '%transaction_matches_quantity_check%');
SELECT tests.expect_ok('matches', 'a valid buy/sell pair is accepted',
    $$INSERT INTO transaction_matches (buy_transaction_id, sell_transaction_id, quantity, price) VALUES (40, 31, 1, 199)$$);

-- =====================================================================
-- Candles
-- =====================================================================

SELECT tests.expect_error('candles', 'an interval can exist only once',
    $$INSERT INTO candle_intervals (unit_count, time_unit_id) VALUES (15, (SELECT time_unit_id FROM time_units WHERE name = 'minute'))$$,
    '%candle_intervals_time_unit_id_unit_count_key%');
SELECT tests.expect_error('candles', 'interval count must be > 0',
    $$INSERT INTO candle_intervals (unit_count, time_unit_id) VALUES (0, 1)$$, '%candle_intervals_unit_count_check%');
SELECT tests.expect_error('candles', 'high cannot be below open/close',
    $$INSERT INTO candles VALUES (1, 2, '2026-01-01', 10, 9, 8, 9.5, 100)$$, '%candles_check%');
SELECT tests.expect_error('candles', 'volume cannot be negative',
    $$INSERT INTO candles VALUES (1, 2, '2026-01-01', 10, 11, 8, 9.5, -1)$$, '%candles_volume_check%');
SELECT tests.expect_error('candles', 'one candle per asset, interval and start time',
    $$INSERT INTO candles SELECT * FROM candles LIMIT 1$$, '%candles_pkey%');

-- =====================================================================
-- Permissions: staff (read only, writes go through change requests)
-- =====================================================================

SET SESSION AUTHORIZATION t212_staff;

SELECT tests.expect_ok   ('staff', 'can read data',            $$SELECT count(*) FROM accounts$$);
SELECT tests.expect_error('staff', 'cannot UPDATE',            $$UPDATE accounts SET currency = 'GBP' WHERE account_id = 2$$, 'permission denied%');
SELECT tests.expect_error('staff', 'cannot DELETE',            $$DELETE FROM candles WHERE asset_id = 1$$, 'permission denied%');
SELECT tests.expect_error('staff', 'cannot INSERT',            $$INSERT INTO investment_assets (name, asset_type_id) VALUES ('X', 1)$$, 'permission denied%');
SELECT tests.expect_error('staff', 'cannot write change_requests directly',
    $$INSERT INTO change_requests (target_table, operation, new_values, requested_by, status)
      VALUES ('users', 'INSERT', '{"a": 1}', 'someone', 'approved')$$, 'permission denied%');
SELECT tests.expect_error('staff', 'cannot approve',           $$CALL approve_change(3)$$, 'permission denied for procedure%');
SELECT tests.expect_error('staff', 'cannot reject',            $$CALL reject_change(3)$$,  'permission denied for procedure%');
SELECT tests.expect_error('staff', 'request for unknown table is refused',
    $$CALL request_change('nope', '{"id": 1}', 'DELETE')$$, 'unknown table%');
SELECT tests.expect_error('staff', 'request on change_requests itself is refused',
    $$CALL request_change('change_requests', '{"request_id": 1}', 'DELETE')$$, 'unknown table%');
SELECT tests.expect_error('staff', 'request with empty key is refused',
    $$CALL request_change('accounts', '{}', 'DELETE')$$, 'row key must be%');
SELECT tests.expect_ok('staff', 'can file an UPDATE request',
    $$CALL request_change('users', '{"user_id": 10}', 'UPDATE', '{"city": "Bath"}', 'Customer moved')$$);
SELECT tests.expect_ok('staff', 'can file a DELETE request (for a missing row)',
    $$CALL request_change('users', '{"user_id": 999}', 'DELETE')$$);
SELECT tests.expect_ok('staff', 'can file a request that breaks a trigger',
    $$CALL request_change('transactions', '{"transaction_id": 16}', 'UPDATE', '{"number_of_assets": 99}')$$);
SELECT tests.expect_true('staff', 'request is recorded as pending, filed by t212_staff',
    $$SELECT bool_and(status = 'pending' AND requested_by = 't212_staff' AND reviewed_by IS NULL)
      FROM change_requests WHERE request_id > 3$$);

-- =====================================================================
-- Permissions: service (direct writes, no approvals)
-- =====================================================================

SET SESSION AUTHORIZATION t212_service;

SELECT tests.expect_ok   ('service', 'can UPDATE data',        $$UPDATE accounts SET balance = balance WHERE account_id = 2$$);
SELECT tests.expect_ok   ('service', 'can INSERT data',        $$INSERT INTO investment_assets (name, asset_type_id) VALUES ('Amazon.com Inc', 1)$$);
SELECT tests.expect_error('service', 'cannot write change_requests directly',
    $$UPDATE change_requests SET status = 'approved' WHERE request_id = 3$$, 'permission denied%');
SELECT tests.expect_error('service', 'cannot approve',         $$CALL approve_change(3)$$, 'permission denied for procedure%');
SELECT tests.expect_error('service', 'transaction triggers still apply',
    $$UPDATE transactions SET amount = 1 WHERE transaction_id = 2$$, 'transaction % cannot be changed%');

-- =====================================================================
-- Approval flow: admin reviews the staff requests
-- =====================================================================

RESET SESSION AUTHORIZATION;

SELECT min(request_id) AS req_update, min(request_id) + 1 AS req_missing, min(request_id) + 2 AS req_trigger
FROM change_requests WHERE request_id > 3
\gset

SELECT tests.expect_ok('approval', 'admin approves the UPDATE request', format('CALL approve_change(%s, %L)', :req_update, 'ok'));
SELECT tests.expect_true('approval', 'approved change was applied',
    $$SELECT city = 'Bath' FROM users WHERE user_id = 10$$);
SELECT tests.expect_true('approval', 'request marked approved with reviewer',
    format($$SELECT status = 'approved' AND reviewed_by = current_user AND reviewed_at IS NOT NULL
             FROM change_requests WHERE request_id = %s$$, :req_update));
SELECT tests.expect_error('approval', 'cannot approve twice',
    format('CALL approve_change(%s)', :req_update), '%already approved%');
SELECT tests.expect_error('approval', 'request matching 0 rows is not applied',
    format('CALL approve_change(%s)', :req_missing), '%matches 0 rows%');
SELECT tests.expect_error('approval', 'approved changes still obey triggers',
    format('CALL approve_change(%s)', :req_trigger), 'transaction % cannot be changed%');
SELECT tests.expect_true('approval', 'failed approvals stay pending',
    format($$SELECT bool_and(status = 'pending') FROM change_requests WHERE request_id IN (%s, %s)$$, :req_missing, :req_trigger));
SELECT tests.expect_ok('approval', 'admin rejects a request',
    format('CALL reject_change(%s, %L)', :req_missing, 'no such user'));
SELECT tests.expect_error('approval', 'cannot reject a reviewed request',
    format('CALL reject_change(%s)', :req_missing), '%not pending%');
SELECT tests.expect_ok('approval', 'admin approves an INSERT request',
    $sql$DO $$
      DECLARE
          new_request INTEGER;
      BEGIN
          CALL request_change('investment_assets', NULL, 'INSERT', '{"name": "Meta Platforms", "asset_type_id": 1}');
          SELECT max(request_id) INTO new_request FROM change_requests;
          CALL approve_change(new_request);
      END $$$sql$);
SELECT tests.expect_true('approval', 'inserted row got a new id',
    $$SELECT asset_id > 10 FROM investment_assets WHERE name = 'Meta Platforms'$$);

-- =====================================================================
-- Report
-- =====================================================================

\o
\pset footer off
SELECT area, test,
       CASE WHEN passed THEN 'PASS' ELSE 'FAIL' END AS result,
       CASE WHEN NOT passed THEN detail END AS detail
FROM tests.results ORDER BY run_at;

SELECT count(*) FILTER (WHERE passed) AS passed, count(*) FILTER (WHERE NOT passed) AS failed
FROM tests.results;

DO $$
DECLARE
    failed BIGINT := (SELECT count(*) FROM tests.results WHERE NOT passed);
BEGIN
    IF failed > 0 THEN
        RAISE EXCEPTION '% test(s) failed', failed;
    END IF;
END;
$$;

ROLLBACK;
