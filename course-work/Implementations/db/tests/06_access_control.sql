-- Roles and permissions, tested for real with SET SESSION AUTHORIZATION:
--   service  = the application: writes money and state only through the procedures
--   staff    = read only; writes go through change requests approved by an admin

SELECT tests.new_trader('sam', 1000);

-- ---------------------------------------------------------------- service (the application role)

SET SESSION AUTHORIZATION t212_service;

SELECT tests.expect_ok   ('service', 'can read every table', $$SELECT count(*) FROM transactions$$);
SELECT tests.expect_error('service', 'cannot INSERT accounts directly',
    $$INSERT INTO accounts (user_id, account_type_id, currency) VALUES (tests.id('sam_user'), lookup_account_type('CFD'), 'EUR')$$,
    'permission denied for table accounts');
SELECT tests.expect_error('service', 'cannot INSERT account history directly',
    $$INSERT INTO account_state_history (account_id, account_state_id) VALUES (tests.id('sam_acc'), lookup_account_state('FROZEN'))$$,
    'permission denied for table account_state_history');
SELECT tests.expect_error('service', 'cannot INSERT transactions directly',
    $$INSERT INTO transactions (account_id, transaction_type, transaction_state_id, amount)
      VALUES (tests.id('sam_acc'), 'DEPOSIT', lookup_transaction_state('FILLED'), 1)$$,
    'permission denied for table transactions');
SELECT tests.expect_error('service', 'cannot UPDATE transactions directly',
    $$UPDATE transactions SET transaction_state_id = transaction_state_id WHERE account_id = tests.id('sam_acc')$$,
    'permission denied for table transactions');
SELECT tests.expect_error('service', 'cannot INSERT fills directly',
    $$INSERT INTO transaction_matches (buy_transaction_id, sell_transaction_id, quantity, price) VALUES (1, 2, 1, 1)$$,
    'permission denied for table transaction_matches');
SELECT tests.expect_ok   ('service', 'can deposit through the procedure', $$CALL deposit(tests.id('sam_acc'), 50)$$);
SELECT tests.expect_ok   ('service', 'can place an order through the procedure',
    $$CALL place_order(tests.id('sam_acc'), tests.id('asset_a'), 'BUY', 1, 10)$$);
SELECT tests.expect_ok   ('service', 'can open and freeze accounts through the procedures',
    $sql$DO $d$ DECLARE v INTEGER; BEGIN
        CALL create_account(tests.id('sam_user'), 'CFD', 'EUR', NULL, v);
        CALL freeze_account(v, 'test');
      END $d$ $sql$);
SELECT tests.expect_error('service', 'triggers still apply inside the procedures',
    $$CALL withdraw(tests.id('sam_acc'), 5000)$$, 'insufficient available balance%');
SELECT tests.expect_error('service', 'cannot call internal procedures',
    $$CALL end_order(1, 'FILLED')$$, 'permission denied for procedure end_order');
SELECT tests.expect_error('service', 'cannot call the internal state-change procedure',
    $$CALL change_account_state(tests.id('sam_acc'), 'CLOSED', 'x')$$, 'permission denied for procedure change_account_state');
SELECT tests.expect_ok   ('service', 'can read the derived values', $$SELECT get_available_balance(tests.id('sam_acc'))$$);
SELECT tests.expect_ok   ('service', 'can register a user through register_user',
    $$CALL register_user('New', 'User', 'new.user@tests.example.com', NULL, 'x')$$);
SELECT tests.expect_error('service', 'cannot INSERT users directly (register_user only)',
    $$INSERT INTO users (first_name, surname, email, password_hash) VALUES ('New', 'User', 'direct@tests.example.com', 'x')$$,
    'permission denied for table users');
SELECT tests.expect_error('service', 'register_user refuses a user without email and phone',
    $$CALL register_user('No', 'Contact', NULL, NULL, 'x')$$, 'a user needs an email or a phone number (or both)');
SELECT tests.expect_ok   ('service', 'can update a user''s details',
    $$UPDATE users SET city = 'Varna' WHERE user_id = tests.id('sam_user')$$);
SELECT tests.expect_error('service', 'cannot make a user the market maker',
    $$UPDATE users SET is_market_maker = true WHERE user_id = tests.id('sam_user')$$, 'permission denied for table users');
SELECT tests.expect_error('service', 'cannot delete users',
    $$DELETE FROM users WHERE user_id = tests.id('sam_user')$$, 'permission denied for table users');
SELECT tests.expect_ok   ('service', 'can add assets', $$INSERT INTO investment_assets (name, asset_type_id) VALUES ('Amazon Test', lookup_asset_type('STOCK'))$$);
SELECT tests.expect_error('service', 'cannot write change_requests directly',
    $$UPDATE change_requests SET status = 'approved'$$, 'permission denied%');
SELECT tests.expect_error('service', 'cannot approve change requests',
    $$CALL approve_change(1)$$, 'permission denied for procedure approve_change');

-- ---------------------------------------------------------------- compliance officer

SET SESSION AUTHORIZATION t212_compliance;

SELECT tests.expect_ok   ('compliance', 'can read every table', $$SELECT count(*) FROM account_state_history$$);
SELECT tests.expect_ok   ('compliance', 'can set a user''s ID verification',
    $$UPDATE users SET id_verification_state_id = lookup_verification_state('REJECTED') WHERE user_id = tests.id('sam_user')$$);
SELECT tests.expect_ok   ('compliance', 'can set a user''s phone verification',
    $$UPDATE users SET phone_verification_state_id = lookup_verification_state('VERIFIED') WHERE user_id = tests.id('sam_user')$$);
SELECT tests.expect_error('compliance', 'cannot change other user details',
    $$UPDATE users SET city = 'Sofia' WHERE user_id = tests.id('sam_user')$$, 'permission denied for table users');
SELECT tests.expect_ok   ('compliance', 'can freeze an account with a reason',
    $$CALL freeze_account(tests.id('sam_acc'), 'AML review')$$);
SELECT tests.expect_ok   ('compliance', 'can unfreeze it',
    $$CALL unfreeze_account(tests.id('sam_acc'), 'Review completed')$$);
SELECT tests.expect_error('compliance', 'cannot close accounts',
    $$CALL close_account(tests.id('sam_acc'), 'x')$$, 'permission denied for procedure close_account');
SELECT tests.expect_error('compliance', 'cannot trade or move money',
    $$CALL deposit(tests.id('sam_acc'), 1)$$, 'permission denied for procedure deposit');
SELECT tests.expect_error('compliance', 'cannot write account history directly',
    $$INSERT INTO account_state_history (account_id, account_state_id) VALUES (tests.id('sam_acc'), lookup_account_state('FROZEN'))$$,
    'permission denied for table account_state_history');
SELECT tests.expect_error('compliance', 'cannot approve change requests',
    $$CALL approve_change(1)$$, 'permission denied for procedure approve_change');

RESET SESSION AUTHORIZATION;
UPDATE users SET id_verification_state_id = lookup_verification_state('VERIFIED') WHERE user_id = tests.id('sam_user');

-- ---------------------------------------------------------------- staff (read only)

SET SESSION AUTHORIZATION t212_staff;

SELECT tests.expect_ok   ('staff', 'can read data',            $$SELECT count(*) FROM accounts$$);
SELECT tests.expect_ok   ('staff', 'can read the derived values', $$SELECT get_balance(tests.id('sam_acc'))$$);
SELECT tests.expect_error('staff', 'cannot UPDATE',            $$UPDATE accounts SET currency = 'GBP' WHERE account_id = tests.id('sam_acc')$$, 'permission denied%');
SELECT tests.expect_error('staff', 'cannot DELETE',            $$DELETE FROM candles WHERE asset_id = tests.id('asset_a')$$, 'permission denied%');
SELECT tests.expect_error('staff', 'cannot INSERT',            $$INSERT INTO investment_assets (name, asset_type_id) VALUES ('X', 1)$$, 'permission denied%');
SELECT tests.expect_error('staff', 'cannot freeze accounts (compliance can)',
    $$CALL freeze_account(tests.id('sam_acc'), 'x')$$, 'permission denied for procedure freeze_account');
SELECT tests.expect_error('staff', 'cannot call the trading procedures',
    $$CALL deposit(tests.id('sam_acc'), 1)$$, 'permission denied for procedure deposit');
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

-- the three requests below are approved / rejected by the admin further down
SELECT tests.expect_ok('staff', 'can file an UPDATE request',
    format($$CALL request_change('users', '{"user_id": %s}', 'UPDATE', '{"city": "Bath"}', 'Customer moved')$$, tests.id('sam_user')));
SELECT tests.expect_ok('staff', 'can file a DELETE request (for a missing row)',
    $$CALL request_change('users', '{"user_id": -1}', 'DELETE')$$);
SELECT tests.expect_ok('staff', 'can file a request that breaks a trigger',
    format($$CALL request_change('accounts', '{"account_id": %s}', 'UPDATE', '{"user_id": 1}')$$, tests.id('sam_acc')));
SELECT tests.expect_true('staff', 'requests are pending, filed by t212_staff',
    $$SELECT count(*) = 3 AND bool_and(status = 'pending' AND requested_by = 't212_staff' AND reviewed_by IS NULL)
      FROM change_requests WHERE requested_at = now()$$);

-- ---------------------------------------------------------------- approval flow (admin)

RESET SESSION AUTHORIZATION;

SELECT min(request_id) AS req_update, min(request_id) + 1 AS req_missing, min(request_id) + 2 AS req_trigger
FROM change_requests WHERE requested_at = now()
\gset

SELECT tests.expect_ok('approval', 'admin approves the UPDATE request', format('CALL approve_change(%s, %L)', :req_update, 'ok'));
SELECT tests.expect_true('approval', 'approved change was applied',
    $$SELECT city = 'Bath' FROM users WHERE user_id = tests.id('sam_user')$$);
SELECT tests.expect_true('approval', 'request marked approved with reviewer',
    format($$SELECT status = 'approved' AND reviewed_by = current_user AND reviewed_at IS NOT NULL
             FROM change_requests WHERE request_id = %s$$, :req_update));
SELECT tests.expect_error('approval', 'cannot approve twice',
    format('CALL approve_change(%s)', :req_update), '%already approved%');
SELECT tests.expect_error('approval', 'request matching 0 rows is not applied',
    format('CALL approve_change(%s)', :req_missing), '%matches 0 rows%');
SELECT tests.expect_error('approval', 'approved changes still obey triggers (T2: owner is locked)',
    format('CALL approve_change(%s)', :req_trigger), 'account %: the owner (user_id) cannot be changed');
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
          CALL request_change('investment_assets', NULL, 'INSERT',
                              jsonb_build_object('name', 'Meta Test', 'asset_type_id', lookup_asset_type('STOCK')));
          SELECT max(request_id) INTO new_request FROM change_requests;
          CALL approve_change(new_request);
      END $$$sql$);
SELECT tests.expect_true('approval', 'inserted row exists',
    $$SELECT count(*) = 1 FROM investment_assets WHERE name = 'Meta Test'$$);
