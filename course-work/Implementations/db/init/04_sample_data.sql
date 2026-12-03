-- Trading 212 coursework database — sample data (PostgreSQL 17)
--
-- Arbitrary but consistent data for every table. Rules this file follows (see SEEDING.md):
--   * lookup ids are always found by name, never typed as numbers
--   * data rows use explicit ids so matches can name their transactions;
--     the identity counters are moved past them at the end
--   * transactions are inserted with their final values (they cannot be changed later)
--   * every account starts with a state-history row at its opening_date
--   * fills never exceed an order's quantity and respect its limit price
--   * accounts.balance is calculated from transactions and fills at the end
--
-- User 1 / account 1 is a market maker: the counterparty that sells the first shares
-- to customers. Its sells are not backed by earlier buys.

SET TimeZone = 'UTC';

-- =====================================================================
-- Users (emails and phones are normalised by triggers on insert)
-- =====================================================================

INSERT INTO users (user_id, first_name, surname, email, phone, password_hash,
                   id_document_number, street, city, postcode,
                   id_verification_state_id, phone_verification_state_id)
SELECT v.user_id, v.first_name, v.surname, v.email, v.phone,
       'demo-hash-' || md5(v.email),   -- placeholder, not a real password hash
       v.id_document, v.street, v.city, v.postcode,
       (SELECT verification_state_id FROM verification_states WHERE name = v.id_state),
       (SELECT verification_state_id FROM verification_states WHERE name = v.phone_state)
FROM (VALUES
    ( 1, 'Market',  'Maker',      'market.maker@example.com',   '+44 20 7946 0000', 'GB0000001', '1 Liquidity Lane',      'London',     'EC1A 1BB', 'verified', 'verified'),
    ( 2, 'Георги',  'Иванов',     'Georgi.Ivanov@Example.com',  '0888 123 456',     '645123987', 'ул. Главна 12',         'Пловдив',    '4000',     'verified', 'verified'),
    ( 3, 'Мария',   'Петрова',    'maria.petrova@example.com',  '+359 887 222 333', '645222111', 'бул. Витоша 45',        'София',      '1000',     'verified', 'verified'),
    ( 4, 'Иван',    'Димитров',   'ivan.dimitrov@example.com',  '0899-444-555',     '645333222', 'ул. Морска 3',          'Варна',      '9000',     'verified', 'verified'),
    ( 5, 'Елена',   'Николова',   'elena.nikolova@example.com', '00359 878 666 777','645444333', 'ул. Александровска 8',  'Бургас',     '8000',     'verified', 'pending'),
    ( 6, 'James',   'Smith',      'james.smith@example.com',    '+44 7700 900123',  'GB1234567', '221 Baker Street',      'London',     'NW1 6XE',  'verified', 'verified'),
    ( 7, 'Emily',   'Clarke',     'emily.clarke@example.com',   '+44 7700 900456',  'GB7654321', '10 Deansgate',          'Manchester', 'M3 2BW',   'verified', 'verified'),
    ( 8, 'Петър',   'Стоянов',    'petar.stoyanov@example.com', '(0888) 999 000',   '645555444', 'ул. Капитан Райчо 20',  'Пловдив',    '4000',     'pending',  'verified'),
    ( 9, 'Анна',    'Георгиева',  'anna.georgieva@example.com', '0877 111 222',     '645666555', 'ул. Борисова 5',        'Русе',       '7000',     'rejected', 'rejected'),
    (10, 'Oliver',  'Brown',      'oliver.brown@example.com',   NULL,               NULL,        NULL,                    'Bristol',    NULL,       'pending',  'pending')
) AS v(user_id, first_name, surname, email, phone, id_document, street, city, postcode, id_state, phone_state);

-- =====================================================================
-- Accounts (max 3 per user; user 10 has none)
-- =====================================================================

INSERT INTO accounts (account_id, user_id, account_type_id, currency, opening_date)
SELECT v.account_id, v.user_id,
       (SELECT account_type_id FROM account_types WHERE name = v.account_type),
       v.currency, v.opening_date::timestamptz
FROM (VALUES
    ( 1,  1, 'invest', 'EUR', '2026-01-02 08:00'),
    ( 2,  2, 'invest', 'EUR', '2026-01-10 09:00'),
    ( 3,  2, 'crypto', 'EUR', '2026-02-01 09:00'),
    ( 4,  3, 'invest', 'EUR', '2026-01-15 10:00'),
    ( 5,  3, 'cfd',    'EUR', '2026-03-01 11:00'),
    ( 6,  4, 'invest', 'EUR', '2026-02-10 09:00'),
    ( 7,  5, 'invest', 'EUR', '2026-02-20 13:00'),
    ( 8,  6, 'invest', 'GBP', '2026-01-20 15:00'),
    ( 9,  6, 'cfd',    'GBP', '2026-04-01 09:00'),
    (10,  6, 'crypto', 'GBP', '2026-04-15 09:00'),
    (11,  7, 'invest', 'GBP', '2026-03-05 08:00'),
    (12,  8, 'invest', 'EUR', '2026-06-01 12:00'),
    (13,  9, 'invest', 'EUR', '2026-05-01 12:00')
) AS v(account_id, user_id, account_type, currency, opening_date);

-- =====================================================================
-- Account state history (first row of every account = its opening_date)
-- =====================================================================

INSERT INTO account_state_history (account_id, account_state_id, changed_at, reason)
SELECT v.account_id,
       (SELECT account_state_id FROM account_states WHERE name = v.state),
       v.changed_at::timestamptz, v.reason
FROM (VALUES
    ( 1, 'active',    '2026-01-02 08:00', 'Account opened'),
    ( 2, 'active',    '2026-01-10 09:00', 'Account opened'),
    ( 3, 'active',    '2026-02-01 09:00', 'Account opened'),
    ( 4, 'active',    '2026-01-15 10:00', 'Account opened'),
    ( 5, 'active',    '2026-03-01 11:00', 'Account opened'),
    ( 5, 'suspended', '2026-05-01 09:00', 'Margin call not met'),
    ( 5, 'active',    '2026-05-08 10:00', 'Margin restored'),
    ( 6, 'active',    '2026-02-10 09:00', 'Account opened'),
    ( 7, 'active',    '2026-02-20 13:00', 'Account opened'),
    ( 7, 'suspended', '2026-07-01 08:00', 'Suspicious login activity'),
    ( 8, 'active',    '2026-01-20 15:00', 'Account opened'),
    ( 9, 'active',    '2026-04-01 09:00', 'Account opened'),
    (10, 'active',    '2026-04-15 09:00', 'Account opened'),
    (11, 'active',    '2026-03-05 08:00', 'Account opened'),
    (12, 'pending',   '2026-06-01 12:00', 'Awaiting ID verification'),
    (13, 'pending',   '2026-05-01 12:00', 'Awaiting ID verification'),
    (13, 'closed',    '2026-05-10 09:00', 'ID verification rejected')
) AS v(account_id, state, changed_at, reason);

-- =====================================================================
-- Investment assets
-- =====================================================================

INSERT INTO investment_assets (asset_id, name, asset_type_id)
SELECT v.asset_id, v.name,
       (SELECT asset_type_id FROM investment_asset_types WHERE name = v.asset_type)
FROM (VALUES
    ( 1, 'Apple Inc',                    'stock'),
    ( 2, 'Tesla Inc',                    'stock'),
    ( 3, 'NVIDIA Corp',                  'stock'),
    ( 4, 'Microsoft Corp',               'stock'),
    ( 5, 'Vanguard S&P 500 UCITS ETF',   'etf'),
    ( 6, 'iShares Core MSCI World ETF',  'etf'),
    ( 7, 'Bitcoin',                      'crypto'),
    ( 8, 'Ethereum',                     'crypto'),
    ( 9, 'EUR/USD',                      'forex'),
    (10, 'Gold',                         'commodity')
) AS v(asset_id, name, asset_type);

-- =====================================================================
-- Transactions (deposits / withdrawals have no asset; orders have no amount)
-- =====================================================================

INSERT INTO transactions (transaction_id, account_id, asset_id, transaction_type_id,
                          transaction_state_id, number_of_assets, limit_price, amount, created_at)
SELECT v.transaction_id, v.account_id, v.asset_id,
       (SELECT transaction_type_id  FROM transaction_types  WHERE name = v.type),
       (SELECT transaction_state_id FROM transaction_states WHERE name = v.state),
       v.number_of_assets, v.limit_price, v.amount, v.created_at::timestamptz
FROM (VALUES
    -- deposits and withdrawals
    ( 1,  1, NULL, 'deposit',    'filled',           NULL,   NULL, 1000000.00, '2026-01-02 08:30'),
    ( 2,  2, NULL, 'deposit',    'filled',           NULL,   NULL,    5000.00, '2026-01-10 09:30'),
    ( 3,  3, NULL, 'deposit',    'filled',           NULL,   NULL,    2000.00, '2026-02-01 09:30'),
    ( 4,  4, NULL, 'deposit',    'filled',           NULL,   NULL,   10000.00, '2026-01-15 10:30'),
    ( 5,  5, NULL, 'deposit',    'filled',           NULL,   NULL,    3000.00, '2026-03-01 11:30'),
    ( 6,  6, NULL, 'deposit',    'filled',           NULL,   NULL,    4000.00, '2026-02-10 09:30'),
    ( 7,  7, NULL, 'deposit',    'filled',           NULL,   NULL,    1500.00, '2026-02-20 13:30'),
    ( 8,  8, NULL, 'deposit',    'filled',           NULL,   NULL,    8000.00, '2026-01-20 15:30'),
    ( 9,  9, NULL, 'deposit',    'filled',           NULL,   NULL,    2500.00, '2026-04-01 09:30'),
    (10, 10, NULL, 'deposit',    'filled',           NULL,   NULL,    1000.00, '2026-04-15 09:30'),
    (11, 11, NULL, 'deposit',    'filled',           NULL,   NULL,    6000.00, '2026-03-05 08:30'),
    (12, 12, NULL, 'deposit',    'pending',          NULL,   NULL,     500.00, '2026-06-01 12:30'),
    (13,  4, NULL, 'withdrawal', 'filled',           NULL,   NULL,    1500.00, '2026-06-15 10:00'),
    (14,  8, NULL, 'withdrawal', 'filled',           NULL,   NULL,     500.00, '2026-07-01 11:00'),
    (15,  2, NULL, 'withdrawal', 'rejected',         NULL,   NULL,  100000.00, '2026-07-10 12:00'),
    (47, 10, NULL, 'deposit',    'filled',           NULL,   NULL,    1000.00, '2026-07-19 09:00'),
    -- customers buying from the market maker
    (16,  2,    1, 'buy',        'filled',             10,   NULL,       NULL, '2026-01-12 10:00'),
    (17,  1,    1, 'sell',       'filled',             10,   NULL,       NULL, '2026-01-12 10:00'),
    (18,  4,    3, 'buy',        'filled',             20, 125.00,       NULL, '2026-01-16 15:30'),
    (19,  1,    3, 'sell',       'filled',             20, 118.00,       NULL, '2026-01-16 15:30'),
    (20,  8,    4, 'buy',        'filled',              5,   NULL,       NULL, '2026-01-21 14:45'),
    (21,  1,    4, 'sell',       'filled',              5,   NULL,       NULL, '2026-01-21 14:45'),
    (22,  6,    5, 'buy',        'filled',             30,  92.00,       NULL, '2026-02-11 09:35'),
    (23,  1,    5, 'sell',       'filled',             30,   NULL,       NULL, '2026-02-11 09:35'),
    (24,  3,    7, 'buy',        'filled',          0.025,   NULL,       NULL, '2026-02-02 11:00'),
    (25,  1,    7, 'sell',       'filled',          0.025,   NULL,       NULL, '2026-02-02 11:00'),
    (26, 10,    8, 'buy',        'filled',            0.3,   NULL,       NULL, '2026-04-16 12:00'),
    (27,  1,    8, 'sell',       'filled',            0.3,   NULL,       NULL, '2026-04-16 12:00'),
    (28, 11,    6, 'buy',        'filled',             40, 101.00,       NULL, '2026-03-06 09:05'),
    (29,  1,    6, 'sell',       'filled',             40,   NULL,       NULL, '2026-03-06 09:05'),
    (30,  7,    2, 'buy',        'filled',            2.5,   NULL,       NULL, '2026-02-21 15:00'),
    (31,  1,    2, 'sell',       'filled',            2.5,   NULL,       NULL, '2026-02-21 15:00'),
    (36,  5,   10, 'buy',        'filled',            0.5,   NULL,       NULL, '2026-03-02 10:00'),
    (37,  1,   10, 'sell',       'filled',            0.5,   NULL,       NULL, '2026-03-02 10:00'),
    (38,  9,    9, 'buy',        'filled',           1000,   NULL,       NULL, '2026-04-02 10:00'),
    (39,  1,    9, 'sell',       'filled',           1000,   NULL,       NULL, '2026-04-02 10:00'),
    (45, 10,    7, 'buy',        'filled',           0.01,   NULL,       NULL, '2026-07-20 18:00'),
    (46,  1,    7, 'sell',       'filled',           0.01,   NULL,       NULL, '2026-07-20 18:00'),
    -- customers trading with each other (sellers only sell what they bought)
    (32,  2,    1, 'sell',       'filled',              4, 195.00,       NULL, '2026-04-02 12:55'),
    (33,  8,    1, 'buy',        'filled',              4, 200.00,       NULL, '2026-04-02 13:00'),
    (34,  4,    3, 'sell',       'partially_filled',   10, 135.00,       NULL, '2026-05-05 16:00'),
    (35,  6,    3, 'buy',        'filled',              6, 140.00,       NULL, '2026-05-05 16:20'),
    (43,  8,    4, 'sell',       'filled',              2, 430.00,       NULL, '2026-06-10 10:00'),
    (44, 11,    4, 'buy',        'filled',              2, 435.00,       NULL, '2026-06-10 10:15'),
    -- orders that never filled
    (40, 11,    2, 'buy',        'pending',             5, 200.00,       NULL, '2026-07-15 09:00'),
    (41,  3,    8, 'buy',        'cancelled',           1, 2500.00,      NULL, '2026-05-20 10:00'),
    (42,  2,    3, 'buy',        'rejected',          100,   NULL,       NULL, '2026-06-20 11:00')
) AS v(transaction_id, account_id, asset_id, type, state, number_of_assets, limit_price, amount, created_at);

-- =====================================================================
-- Transaction matches (fills)
-- =====================================================================

INSERT INTO transaction_matches (match_id, buy_transaction_id, sell_transaction_id, quantity, price, matched_at)
SELECT v.match_id, v.buy_id, v.sell_id, v.quantity, v.price, v.matched_at::timestamptz
FROM (VALUES
    ( 1, 16, 17,    10,   185.50, '2026-01-12 10:00:02'),
    ( 2, 18, 19,    12,   118.40, '2026-01-16 15:30:05'),
    ( 3, 18, 19,     8,   119.10, '2026-01-16 15:31:40'),   -- one order, two fills
    ( 4, 20, 21,     5,   410.00, '2026-01-21 14:45:01'),
    ( 5, 24, 25, 0.025, 58000.00, '2026-02-02 11:00:01'),
    ( 6, 22, 23,    30,    91.20, '2026-02-11 09:35:02'),
    ( 7, 30, 31,   2.5,   240.00, '2026-02-21 15:00:01'),
    ( 8, 36, 37,   0.5,  2350.00, '2026-03-02 10:00:01'),
    ( 9, 28, 29,    40,    99.80, '2026-03-06 09:05:03'),
    (10, 33, 32,     4,   196.00, '2026-04-02 13:00:10'),
    (11, 38, 39,  1000,   1.0850, '2026-04-02 10:00:01'),
    (12, 26, 27,   0.3,  3050.00, '2026-04-16 12:00:01'),
    (13, 35, 34,     6,   135.50, '2026-05-05 16:20:00'),   -- sell 34 stays partially filled (6 of 10)
    (14, 44, 43,     2,   432.00, '2026-06-10 10:15:00'),
    (15, 45, 46,  0.01, 64000.00, '2026-07-20 18:00:01')
) AS v(match_id, buy_id, sell_id, quantity, price, matched_at);

-- =====================================================================
-- Candle intervals and candles
-- =====================================================================

INSERT INTO candle_intervals (interval_id, unit_count, time_unit_id)
SELECT v.interval_id, v.unit_count,
       (SELECT time_unit_id FROM time_units WHERE name = v.unit)
FROM (VALUES
    (1, 15, 'minute'),
    (2,  1, 'hour'),
    (3,  1, 'day'),
    (4,  1, 'week'),
    (5,  1, 'month')
) AS v(interval_id, unit_count, unit);

-- Daily candles 2026-01-01 .. 2026-07-31 for every asset (crypto trades every day,
-- everything else only Monday to Friday). Prices follow two sine waves around a base
-- price, so the data is arbitrary but the same on every run.
INSERT INTO candles (asset_id, interval_id, start_time, open_price, high_price, low_price, close_price, volume)
SELECT b.asset_id,
       (SELECT ci.interval_id FROM candle_intervals ci JOIN time_units tu USING (time_unit_id)
        WHERE tu.name = 'day' AND ci.unit_count = 1),
       d.day,
       p.open_price,
       round(greatest(p.open_price, p.close_price) * (1.004 + 0.006 * abs(sin(n.i * 1.3 + b.asset_id)))::numeric, 4),
       round(least(p.open_price, p.close_price)    * (0.996 - 0.006 * abs(cos(n.i * 1.7 + b.asset_id)))::numeric, 4),
       p.close_price,
       round(((1000 + 800 * sin(n.i * 0.9 + b.asset_id)) * b.volume_scale)::numeric, 6)
FROM (VALUES
    ( 1,   190.0,  50.0),
    ( 2,   245.0,  80.0),
    ( 3,   125.0, 120.0),
    ( 4,   420.0,  30.0),
    ( 5,    92.0,  10.0),
    ( 6,   100.0,  10.0),
    ( 7, 60000.0,   0.5),
    ( 8,  3000.0,   5.0),
    ( 9,    1.08, 10000.0),
    (10,  2350.0,   2.0)
) AS b(asset_id, base_price, volume_scale)
JOIN investment_assets a USING (asset_id)
JOIN investment_asset_types t USING (asset_type_id)
CROSS JOIN generate_series(timestamptz '2026-01-01', timestamptz '2026-07-31', interval '1 day') AS d(day)
CROSS JOIN LATERAL (SELECT d.day::date - date '2026-01-01' AS i) AS n
CROSS JOIN LATERAL (
    SELECT round((b.base_price * (1 + 0.12 * sin(n.i / 25.0 + b.asset_id)
                                    + 0.03 * sin(n.i / 4.0 + 2 * b.asset_id)))::numeric, 4) AS open_price,
           round((b.base_price * (1 + 0.12 * sin((n.i + 0.8) / 25.0 + b.asset_id)
                                    + 0.03 * sin((n.i + 0.8) / 4.0 + 2 * b.asset_id)))::numeric, 4) AS close_price
) AS p
WHERE t.name = 'crypto' OR extract(isodow FROM d.day) < 6;

-- Monthly candles built from the daily ones: first open, highest high, lowest low,
-- last close, total volume.
INSERT INTO candles (asset_id, interval_id, start_time, open_price, high_price, low_price, close_price, volume)
SELECT c.asset_id,
       (SELECT ci.interval_id FROM candle_intervals ci JOIN time_units tu USING (time_unit_id)
        WHERE tu.name = 'month' AND ci.unit_count = 1),
       date_trunc('month', c.start_time),
       (array_agg(c.open_price  ORDER BY c.start_time))[1],
       max(c.high_price),
       min(c.low_price),
       (array_agg(c.close_price ORDER BY c.start_time DESC))[1],
       sum(c.volume)
FROM candles c
JOIN candle_intervals ci USING (interval_id)
JOIN time_units tu USING (time_unit_id)
WHERE tu.name = 'day' AND ci.unit_count = 1
GROUP BY c.asset_id, date_trunc('month', c.start_time);

-- =====================================================================
-- Change requests (as if filed by the staff user and reviewed by the admin)
-- =====================================================================

INSERT INTO change_requests (request_id, target_table, row_key, operation, new_values, reason,
                             requested_by, requested_at, status, reviewed_by, reviewed_at, review_note)
VALUES
    (1, 'users', '{"user_id": 7}', 'UPDATE', '{"city": "Manchester"}', 'Customer moved',
     't212_staff', '2026-03-01 10:00', 'approved', CURRENT_USER, '2026-03-01 11:00', 'Address proof checked'),
    (2, 'users', '{"user_id": 6}', 'DELETE', NULL, 'Customer asked to delete profile',
     't212_staff', '2026-05-02 09:00', 'rejected', CURRENT_USER, '2026-05-02 15:00', 'User still has open accounts'),
    (3, 'users', '{"user_id": 10}', 'UPDATE', '{"phone": "+44 7700 900789"}', 'New phone number',
     't212_staff', '2026-07-25 14:00', 'pending', NULL, NULL, NULL);

-- =====================================================================
-- Derived values and identity counters
-- =====================================================================

-- balance = filled deposits - filled withdrawals - bought value + sold value
UPDATE accounts a
SET balance =
      (SELECT coalesce(sum(CASE tt.name WHEN 'deposit' THEN t.amount ELSE -t.amount END), 0)
       FROM transactions t
       JOIN transaction_types  tt USING (transaction_type_id)
       JOIN transaction_states ts USING (transaction_state_id)
       WHERE t.account_id = a.account_id
         AND tt.name IN ('deposit', 'withdrawal')
         AND ts.name = 'filled')
    - (SELECT coalesce(sum(m.quantity * m.price), 0)
       FROM transaction_matches m
       JOIN transactions t ON t.transaction_id = m.buy_transaction_id
       WHERE t.account_id = a.account_id)
    + (SELECT coalesce(sum(m.quantity * m.price), 0)
       FROM transaction_matches m
       JOIN transactions t ON t.transaction_id = m.sell_transaction_id
       WHERE t.account_id = a.account_id);

-- Explicit ids do not move the identity counters; move them past the highest id so
-- the next normal INSERT does not collide.
DO $$
DECLARE
    tbl TEXT;
    col TEXT;
BEGIN
    FOR tbl, col IN VALUES
        ('users', 'user_id'), ('accounts', 'account_id'), ('investment_assets', 'asset_id'),
        ('transactions', 'transaction_id'), ('transaction_matches', 'match_id'),
        ('candle_intervals', 'interval_id'), ('change_requests', 'request_id')
    LOOP
        EXECUTE format('SELECT setval(pg_get_serial_sequence(%L, %L), max(%I)) FROM %I',
                       tbl, col, col, tbl);
    END LOOP;
END;
$$;
