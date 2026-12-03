-- Constraints: lookups, users, keys, CHECKs, ON DELETE RESTRICT, candles.
-- Data that breaks a CHECK is inserted with the state T5 expects, so the trigger lets
-- it through and the CHECK is what rejects it.

SELECT tests.new_trader('cara', 1000);

-- ---------------------------------------------------------------- lookups

SELECT tests.expect_error('lookups', 'lookup names are unique',
    $$INSERT INTO account_states (name) VALUES ('ACTIVE')$$, '%account_states_name_key%');
SELECT tests.expect_error('lookups', 'transaction type codes are upper-case',
    $$INSERT INTO transaction_types VALUES ('buy', 'Buy again')$$, '%transaction_types_transaction_type_check%');
SELECT tests.expect_error('lookups', 'transaction type must exist (text FK)',
    $$INSERT INTO transactions (account_id, transaction_type, transaction_state_id, amount)
      VALUES (tests.id('cara_acc'), 'GIFT', lookup_transaction_state('FILLED'), 5)$$, '%foreign key%');
SELECT tests.expect_error('lookups', 'an unknown lookup name fails loudly',
    $$SELECT lookup_account_state('SUSPENDED')$$, 'unknown account state "SUSPENDED"');
SELECT tests.expect_true('lookups', 'lookup helpers ignore case',
    $$SELECT lookup_account_state('active') = lookup_account_state('ACTIVE')$$);

-- ---------------------------------------------------------------- users

SELECT tests.expect_true('users', 'email is lower-cased and trimmed',
    $$WITH i AS (INSERT INTO users (first_name, surname, email, password_hash)
                 VALUES ('T', 'T', '  New.User@Example.COM ', 'x') RETURNING email)
      SELECT email = 'new.user@example.com' FROM i$$);
SELECT tests.expect_error('users', 'email differing only in case is a duplicate',
    $$INSERT INTO users (first_name, surname, email, password_hash) VALUES ('T', 'T', 'CARA@tests.example.COM', 'x')$$,
    '%users_email_key%');
SELECT tests.expect_error('users', 'email must look like an email',
    $$INSERT INTO users (first_name, surname, email, password_hash) VALUES ('T', 'T', 'not-an-email', 'x')$$,
    '%users_email_check%');
SELECT tests.expect_error('users', 'email or phone is required',
    $$INSERT INTO users (first_name, surname, password_hash) VALUES ('T', 'T', 'x')$$,
    '%ck_users_contact%');
SELECT tests.expect_error('users', 'a blank email counts as no email',
    $$INSERT INTO users (first_name, surname, email, password_hash) VALUES ('T', 'T', '   ', 'x')$$,
    '%ck_users_contact%');
SELECT tests.expect_ok('users', 'phone only is enough',
    $$INSERT INTO users (first_name, surname, phone, password_hash) VALUES ('T', 'T', '0899 111 222', 'x')$$);
SELECT tests.expect_ok('users', 'email only is enough',
    $$INSERT INTO users (first_name, surname, email, password_hash) VALUES ('T', 'T', 'only.email@example.com', 'x')$$);
SELECT tests.expect_error('users', 'cannot remove the last contact',
    $$UPDATE users SET phone = NULL WHERE phone = '+359899111222'$$, '%ck_users_contact%');
SELECT tests.expect_true('users', 'new users default to PENDING verification',
    $$WITH i AS (INSERT INTO users (first_name, surname, email, password_hash)
                 VALUES ('T', 'T', 'default.state@example.com', 'x')
                 RETURNING id_verification_state_id, phone_verification_state_id, registered_at, is_market_maker)
      SELECT id_verification_state_id = lookup_verification_state('PENDING')
         AND phone_verification_state_id = lookup_verification_state('PENDING')
         AND registered_at IS NOT NULL AND NOT is_market_maker FROM i$$);
SELECT tests.expect_true('users', 'Cyrillic text is stored as typed',
    $$WITH i AS (INSERT INTO users (first_name, surname, email, password_hash, city)
                 VALUES ('Йордан', 'Щерев', 'yordan@example.com', 'x', 'Велико Търново') RETURNING first_name, city)
      SELECT first_name = 'Йордан' AND city = 'Велико Търново' FROM i$$);
SELECT tests.expect_true('users', 'national phone 0... becomes +359...',
    $$WITH i AS (INSERT INTO users (first_name, surname, email, phone, password_hash)
                 VALUES ('T', 'T', 'p1@example.com', '0888 765 432', 'x') RETURNING phone)
      SELECT phone = '+359888765432' FROM i$$);
SELECT tests.expect_true('users', 'phone 00 prefix becomes +, punctuation removed',
    $$WITH i AS (INSERT INTO users (first_name, surname, email, phone, password_hash)
                 VALUES ('T', 'T', 'p2@example.com', '0044 (20) 7946-0999', 'x') RETURNING phone)
      SELECT phone = '+442079460999' FROM i$$);
SELECT tests.expect_true('users', 'blank phone becomes NULL',
    $$WITH i AS (INSERT INTO users (first_name, surname, email, phone, password_hash)
                 VALUES ('T', 'T', 'p3@example.com', '   ', 'x') RETURNING phone)
      SELECT phone IS NULL FROM i$$);
SELECT tests.expect_error('users', 'same phone in another format is a duplicate',
    $$INSERT INTO users (first_name, surname, email, phone, password_hash) VALUES ('T', 'T', 'p4@example.com', '+359 888 765 432', 'x')$$,
    '%users_phone_key%');
SELECT tests.expect_error('users', 'phone with letters is rejected',
    $$INSERT INTO users (first_name, surname, email, phone, password_hash) VALUES ('T', 'T', 'p5@example.com', '0888-CALL-ME', 'x')$$,
    '%users_phone_check%');

-- ---------------------------------------------------------------- accounts and keys

SELECT tests.expect_error('accounts', 'currency must be 3 upper-case letters',
    $$INSERT INTO accounts (user_id, account_type_id, currency) VALUES (tests.id('cara_user'), lookup_account_type('CFD'), 'eur')$$,
    '%accounts_currency_check%');
SELECT tests.expect_error('accounts', 'account needs an existing user',
    $$INSERT INTO accounts (user_id, account_type_id, currency) VALUES (-1, lookup_account_type('CFD'), 'EUR')$$,
    '%foreign key%');
SELECT tests.expect_error('accounts', 'ids are GENERATED ALWAYS',
    $$INSERT INTO accounts (account_id, user_id, account_type_id, currency)
      VALUES (999999, tests.id('cara_user'), lookup_account_type('CFD'), 'EUR')$$,
    '%cannot insert a non-DEFAULT value into column "account_id"%');
SELECT tests.expect_error('accounts', 'ON DELETE RESTRICT: a user with accounts cannot be deleted',
    $$DELETE FROM users WHERE user_id = tests.id('cara_user')$$, '%violates foreign key constraint%');
SELECT tests.expect_error('accounts', 'ON DELETE RESTRICT: a used lookup row cannot be deleted',
    $$DELETE FROM account_types WHERE name = 'INVEST'$$, '%violates foreign key constraint%');
SELECT tests.expect_error('accounts', 'ON DELETE RESTRICT: an account with history cannot be deleted',
    $$DELETE FROM accounts WHERE account_id = tests.id('cara_acc')$$, '%violates foreign key constraint%');

-- ---------------------------------------------------------------- transactions

SELECT tests.expect_error('transactions', 'a deposit with an asset fails (CHECK)',
    $$INSERT INTO transactions (account_id, asset_id, transaction_type, transaction_state_id, amount)
      VALUES (tests.id('cara_acc'), tests.id('asset_a'), 'DEPOSIT', lookup_transaction_state('FILLED'), 100)$$,
    '%ck_transactions_asset_by_type%');
SELECT tests.expect_error('transactions', 'a BUY without an asset fails (CHECK)',
    $$INSERT INTO transactions (account_id, transaction_type, transaction_state_id, number_of_assets, limit_price)
      VALUES (tests.id('cara_acc'), 'BUY', lookup_transaction_state('PENDING'), 1, 10)$$,
    '%ck_transactions_asset_by_type%');
SELECT tests.expect_error('transactions', 'a BUY needs a limit price (no market orders yet)',
    $$INSERT INTO transactions (account_id, asset_id, transaction_type, transaction_state_id, number_of_assets)
      VALUES (tests.id('cara_acc'), tests.id('asset_a'), 'BUY', lookup_transaction_state('PENDING'), 1)$$,
    '%ck_transactions_columns_by_type%');
SELECT tests.expect_error('transactions', 'a BUY cannot carry an amount',
    $$INSERT INTO transactions (account_id, asset_id, transaction_type, transaction_state_id, number_of_assets, limit_price, amount)
      VALUES (tests.id('cara_acc'), tests.id('asset_a'), 'BUY', lookup_transaction_state('PENDING'), 1, 10, 10)$$,
    '%ck_transactions_columns_by_type%');
SELECT tests.expect_error('transactions', 'a deposit needs an amount',
    $$INSERT INTO transactions (account_id, transaction_type, transaction_state_id)
      VALUES (tests.id('cara_acc'), 'DEPOSIT', lookup_transaction_state('FILLED'))$$,
    '%ck_transactions_columns_by_type%');
SELECT tests.expect_error('transactions', 'quantity must be > 0',
    $$INSERT INTO transactions (account_id, asset_id, transaction_type, transaction_state_id, number_of_assets, limit_price)
      VALUES (tests.id('cara_acc'), tests.id('asset_a'), 'BUY', lookup_transaction_state('PENDING'), -1, 10)$$,
    '%transactions_number_of_assets_check%');
SELECT tests.expect_error('transactions', 'limit price must be > 0',
    $$INSERT INTO transactions (account_id, asset_id, transaction_type, transaction_state_id, number_of_assets, limit_price)
      VALUES (tests.id('cara_acc'), tests.id('asset_a'), 'BUY', lookup_transaction_state('PENDING'), 1, -10)$$,
    '%transactions_limit_price_check%');
SELECT tests.expect_error('transactions', 'amount must be > 0',
    $$CALL deposit(tests.id('cara_acc'), 0)$$, '%transactions_amount_check%');
SELECT tests.expect_ok('transactions', 'a valid deposit row is accepted',
    $$INSERT INTO transactions (account_id, transaction_type, transaction_state_id, amount)
      VALUES (tests.id('cara_acc'), 'DEPOSIT', lookup_transaction_state('FILLED'), 1)$$);

-- ---------------------------------------------------------------- matches

SELECT tests.expect_error('matches', 'quantity must be > 0',
    $$SELECT tests.fill(tests.order(tests.id('cara_acc'), tests.id('asset_a'), 'BUY', 1, 10),
                        tests.order(tests.id('mm_acc'),   tests.id('asset_a'), 'SELL', 1, 10), 0, 10)$$,
    '%transaction_matches_quantity_check%');
SELECT tests.expect_error('matches', 'a transaction cannot be both sides',
    $$WITH o AS (SELECT tests.order(tests.id('cara_acc'), tests.id('asset_a'), 'BUY', 1, 10) AS id)
      SELECT tests.fill(id, id, 1, 10) FROM o$$,
    '%expected SELL%');

-- ---------------------------------------------------------------- candles

SELECT tests.expect_error('candles', 'an interval can exist only once',
    $$INSERT INTO candle_intervals (unit_count, time_unit_id) VALUES (5, lookup_time_unit('MINUTE'))$$,
    '%candle_intervals_time_unit_id_unit_count_key%');
SELECT tests.expect_ok('candles', 'a new interval is accepted',
    $$INSERT INTO candle_intervals (unit_count, time_unit_id) VALUES (15, lookup_time_unit('MINUTE'))$$);
SELECT tests.expect_error('candles', 'interval count must be > 0',
    $$INSERT INTO candle_intervals (unit_count, time_unit_id) VALUES (0, lookup_time_unit('HOUR'))$$,
    '%candle_intervals_unit_count_check%');
SELECT tests.expect_error('candles', 'high cannot be below open/close',
    $$INSERT INTO candles VALUES (tests.id('asset_a'), (SELECT min(interval_id) FROM candle_intervals), '2030-01-01', 10, 9, 8, 9.5, 100)$$,
    '%ck_candles_ohlc%');
SELECT tests.expect_error('candles', 'low cannot be above open/close',
    $$INSERT INTO candles VALUES (tests.id('asset_a'), (SELECT min(interval_id) FROM candle_intervals), '2030-01-01', 10, 11, 9.8, 9.5, 100)$$,
    '%ck_candles_ohlc%');
SELECT tests.expect_error('candles', 'volume cannot be negative',
    $$INSERT INTO candles VALUES (tests.id('asset_a'), (SELECT min(interval_id) FROM candle_intervals), '2030-01-01', 10, 11, 8, 9.5, -1)$$,
    '%candles_volume_check%');
SELECT tests.expect_ok('candles', 'a valid candle is accepted',
    $$INSERT INTO candles VALUES (tests.id('asset_a'), (SELECT min(interval_id) FROM candle_intervals), '2030-01-01', 10, 11, 8, 9.5, 0)$$);
SELECT tests.expect_error('candles', 'one candle per asset, interval and start time',
    $$INSERT INTO candles SELECT * FROM candles LIMIT 1$$, '%candles_pkey%');
