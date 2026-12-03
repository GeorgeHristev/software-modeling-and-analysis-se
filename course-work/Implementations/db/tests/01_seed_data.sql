-- Sample data (07_sample_data.sql): the simulated history is consistent, and rich enough
-- for the data warehouse and Power BI. Runs before any other test changes data.

-- ---------------------------------------------------------------- consistency

SELECT tests.expect_none('seed data', 'every account has a history row',
    $$SELECT a.account_id FROM accounts a
      WHERE NOT EXISTS (SELECT 1 FROM account_state_history h WHERE h.account_id = a.account_id)$$);
SELECT tests.expect_none('seed data', 'first history row is ACTIVE at opening_date',
    $$SELECT a.account_id FROM accounts a
      CROSS JOIN LATERAL (SELECT h.changed_at, s.name FROM account_state_history h JOIN account_states s USING (account_state_id)
                          WHERE h.account_id = a.account_id ORDER BY h.changed_at LIMIT 1) f
      WHERE f.changed_at <> a.opening_date OR f.name <> 'ACTIVE'$$);
SELECT tests.expect_none('seed data', 'no state change after CLOSED',
    $$SELECT h.account_id FROM account_state_history h
      WHERE h.changed_at > (SELECT min(c.changed_at) FROM account_state_history c
                            WHERE c.account_id = h.account_id
                              AND c.account_state_id = lookup_account_state('CLOSED'))$$);
SELECT tests.expect_none('seed data', 'at most one open account per user and type',
    $$SELECT user_id, account_type_id FROM accounts
      WHERE get_current_account_state(account_id) <> 'CLOSED'
      GROUP BY user_id, account_type_id HAVING count(*) > 1$$);
SELECT tests.expect_none('seed data', 'order state agrees with its fills',
    $$SELECT t.transaction_id FROM transactions t
      JOIN transaction_states ts USING (transaction_state_id)
      CROSS JOIN LATERAL (SELECT coalesce(sum(m.quantity), 0) AS filled FROM transaction_matches m
                          WHERE t.transaction_id IN (m.buy_transaction_id, m.sell_transaction_id)) f
      WHERE t.transaction_type IN ('BUY', 'SELL')
        AND NOT CASE ts.name
                WHEN 'FILLED'           THEN f.filled = t.number_of_assets
                WHEN 'PARTIALLY_FILLED' THEN f.filled > 0 AND f.filled < t.number_of_assets
                WHEN 'CANCELLED'        THEN f.filled < t.number_of_assets
                ELSE f.filled = 0
            END$$);
SELECT tests.expect_none('seed data', 'transfers are FILLED',
    $$SELECT transaction_id FROM transactions
      WHERE transaction_type IN ('DEPOSIT', 'WITHDRAW') AND transaction_state_id <> lookup_transaction_state('FILLED')$$);
SELECT tests.expect_none('seed data', 'fills respect limit prices',
    $$SELECT m.match_id FROM transaction_matches m
      JOIN transactions b ON b.transaction_id = m.buy_transaction_id
      JOIN transactions s ON s.transaction_id = m.sell_transaction_id
      WHERE m.price > b.limit_price OR m.price < s.limit_price$$);
SELECT tests.expect_none('seed data', 'fills happen after both orders were placed',
    $$SELECT m.match_id FROM transaction_matches m
      JOIN transactions b ON b.transaction_id = m.buy_transaction_id
      JOIN transactions s ON s.transaction_id = m.sell_transaction_id
      WHERE m.matched_at < b.created_at OR m.matched_at < s.created_at$$);
SELECT tests.expect_none('seed data', 'no self-trades',
    $$SELECT m.match_id FROM transaction_matches m
      JOIN transactions b ON b.transaction_id = m.buy_transaction_id JOIN accounts ab ON ab.account_id = b.account_id
      JOIN transactions s ON s.transaction_id = m.sell_transaction_id JOIN accounts asl ON asl.account_id = s.account_id
      WHERE ab.user_id = asl.user_id$$);
SELECT tests.expect_none('seed data', 'customers never hold a negative quantity',
    $$SELECT t.account_id, t.asset_id FROM transactions t
      JOIN accounts a USING (account_id) JOIN users u USING (user_id)
      WHERE t.asset_id IS NOT NULL AND NOT u.is_market_maker
      GROUP BY t.account_id, t.asset_id HAVING get_holdings(t.account_id, t.asset_id) < 0$$);
SELECT tests.expect_none('seed data', 'no negative balances',
    $$SELECT account_id FROM accounts WHERE get_balance(account_id) < 0$$);
SELECT tests.expect_none('seed data', 'closed accounts are empty',
    $$SELECT a.account_id FROM accounts a
      WHERE get_current_account_state(a.account_id) = 'CLOSED'
        AND (get_balance(a.account_id) <> 0
             OR EXISTS (SELECT 1 FROM transactions t WHERE t.account_id = a.account_id AND t.asset_id IS NOT NULL
                        AND get_holdings(a.account_id, t.asset_id) <> 0))$$);
SELECT tests.expect_none('seed data', 'transactions only while the account was ACTIVE',
    $$SELECT t.transaction_id FROM transactions t
      CROSS JOIN LATERAL (SELECT s.name FROM account_state_history h JOIN account_states s USING (account_state_id)
                          WHERE h.account_id = t.account_id AND h.changed_at <= t.created_at
                          ORDER BY h.changed_at DESC LIMIT 1) st
      WHERE st.name <> 'ACTIVE'$$);
SELECT tests.expect_none('seed data', 'only VERIFIED users have transactions',
    $$SELECT t.transaction_id FROM transactions t JOIN accounts a USING (account_id) JOIN users u USING (user_id)
      WHERE u.id_verification_state_id <> lookup_verification_state('VERIFIED')$$);
SELECT tests.expect_none('seed data', 'users with a rejected ID have no open account',
    $$SELECT a.account_id FROM accounts a JOIN users u USING (user_id)
      WHERE u.id_verification_state_id = lookup_verification_state('REJECTED')
        AND get_current_account_state(a.account_id) <> 'CLOSED'$$);
SELECT tests.expect_none('seed data', 'accounts open after the user registered',
    $$SELECT a.account_id FROM accounts a JOIN users u USING (user_id) WHERE a.opening_date < u.registered_at$$);
SELECT tests.expect_none('seed data', 'daily candles agree with the fills',
    $$SELECT c.asset_id, c.start_time FROM candles c
      CROSS JOIN LATERAL (SELECT max(m.price) AS hi, min(m.price) AS lo, sum(m.quantity) AS vol
                          FROM transaction_matches m JOIN transactions b ON b.transaction_id = m.buy_transaction_id
                          WHERE b.asset_id = c.asset_id AND m.matched_at >= c.start_time
                            AND m.matched_at < c.start_time + interval '1 day') f
      WHERE c.interval_id = (SELECT interval_id FROM candle_intervals
                             WHERE time_unit_id = lookup_time_unit('DAY') AND unit_count = 1)
        AND (c.high_price <> f.hi OR c.low_price <> f.lo OR c.volume <> f.vol OR f.vol IS NULL)$$);
SELECT tests.expect_none('seed data', 'monthly volume = sum of daily volumes',
    $$SELECT mo.asset_id, mo.start_time FROM candles mo
      CROSS JOIN LATERAL (SELECT sum(d.volume) AS vol FROM candles d
                          WHERE d.asset_id = mo.asset_id
                            AND d.interval_id = (SELECT interval_id FROM candle_intervals
                                                 WHERE time_unit_id = lookup_time_unit('DAY') AND unit_count = 1)
                            AND date_trunc('month', d.start_time, 'UTC') = mo.start_time) agg
      WHERE mo.interval_id = (SELECT interval_id FROM candle_intervals
                              WHERE time_unit_id = lookup_time_unit('MONTH') AND unit_count = 1)
        AND mo.volume IS DISTINCT FROM agg.vol$$);

-- ---------------------------------------------------------------- volume and variety

SELECT tests.expect_true('seed data', '60-100 users, Latin and Cyrillic names',
    $$SELECT count(*) BETWEEN 60 AND 100 AND bool_or(first_name ~ '[А-Яа-я]') AND bool_or(first_name ~ '^[A-Za-z]+$')
      FROM users$$);
SELECT tests.expect_true('seed data', 'users with email only, phone only and both',
    $$SELECT bool_or(email IS NULL) AND bool_or(phone IS NULL) AND bool_or(email IS NOT NULL AND phone IS NOT NULL)
      FROM users$$);
SELECT tests.expect_true('seed data', 'mostly VERIFIED, some PENDING and REJECTED',
    $$SELECT count(*) FILTER (WHERE vs.name = 'VERIFIED') > count(*) / 2
         AND count(*) FILTER (WHERE vs.name = 'PENDING') > 0 AND count(*) FILTER (WHERE vs.name = 'REJECTED') > 0
      FROM users u JOIN verification_states vs ON vs.verification_state_id = u.id_verification_state_id$$);
SELECT tests.expect_true('seed data', '25-40 assets of every asset type',
    $$SELECT count(*) BETWEEN 25 AND 40 AND count(DISTINCT asset_type_id) = (SELECT count(*) FROM investment_asset_types)
      FROM investment_assets WHERE name NOT LIKE 'Test Asset%'$$);
SELECT tests.expect_true('seed data', 'at least 12 months of activity',
    $$SELECT count(DISTINCT date_trunc('month', created_at)) >= 12 FROM transactions$$);
SELECT tests.expect_true('seed data', 'thousands of orders, partial fills, CANCELLED and REJECTED orders',
    $$SELECT (SELECT count(*) FROM transactions WHERE transaction_type IN ('BUY', 'SELL')) > 2000
         AND (SELECT count(*) FROM transaction_matches) > 2000
         AND EXISTS (SELECT 1 FROM transaction_matches GROUP BY buy_transaction_id HAVING count(*) > 1)
         AND EXISTS (SELECT 1 FROM transactions WHERE transaction_state_id = lookup_transaction_state('CANCELLED'))
         AND EXISTS (SELECT 1 FROM transactions WHERE transaction_state_id = lookup_transaction_state('REJECTED'))$$);
SELECT tests.expect_true('seed data', 'several currencies and all account types',
    $$SELECT count(DISTINCT currency) >= 3 AND count(DISTINCT account_type_id) = 3 FROM accounts$$);
SELECT tests.expect_true('seed data', 'frozen accounts (some unfrozen) and closed accounts (some reopened)',
    $$SELECT EXISTS (SELECT 1 FROM accounts WHERE get_current_account_state(account_id) = 'FROZEN')
         AND EXISTS (SELECT 1 FROM account_state_history h JOIN account_states s USING (account_state_id)
                     WHERE s.name = 'ACTIVE' AND h.reason <> 'Account opened')
         AND EXISTS (SELECT 1 FROM accounts c JOIN accounts n ON n.user_id = c.user_id
                         AND n.account_type_id = c.account_type_id AND n.opening_date > c.opening_date
                     WHERE get_current_account_state(c.account_id) = 'CLOSED')$$);
SELECT tests.expect_true('seed data', 'candles for every interval',
    $$SELECT count(DISTINCT interval_id) = (SELECT count(*) FROM candle_intervals) FROM candles$$);
