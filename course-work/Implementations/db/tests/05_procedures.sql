-- Procedures: each one succeeds in a normal case and fails with a clear error otherwise.

SELECT tests.new_trader('pam', 1000);

-- ---------------------------------------------------------------- create_account

SELECT tests.expect_ok('create_account', 'opens an account (type and currency in any case)',
    $sql$DO $d$ DECLARE v INTEGER; BEGIN
        CALL create_account(tests.id('pam_user'), 'crypto', 'gbp', NULL, v);
        INSERT INTO tests.fx VALUES ('pam_crypto', v);
      END $d$ $sql$);
SELECT tests.expect_true('create_account', 'with one ACTIVE history row at opening_date',
    $$SELECT a.currency = 'GBP' AND h.changed_at = a.opening_date AND h.reason = 'Account opened'
             AND get_current_account_state(a.account_id) = 'ACTIVE'
             AND (SELECT count(*) FROM account_state_history WHERE account_id = a.account_id) = 1
      FROM accounts a JOIN account_state_history h USING (account_id)
      WHERE a.account_id = tests.id('pam_crypto')$$);
SELECT tests.expect_error('create_account', 'an unknown user fails',
    $$CALL create_account(-1, 'INVEST', 'EUR')$$, 'user -1 does not exist');
SELECT tests.expect_error('create_account', 'an unknown account type fails',
    $$CALL create_account(tests.id('pam_user'), 'SAVINGS', 'EUR')$$, 'unknown account type "SAVINGS"');
SELECT tests.expect_error('create_account', 'a bad currency fails (CHECK)',
    $$CALL create_account(tests.id('pam_user'), 'CFD', 'EURO')$$, '%character(3)%');

-- ---------------------------------------------------------------- freeze / unfreeze / close

SELECT tests.expect_ok('freeze_account', 'an ACTIVE account can be frozen',
    $$CALL freeze_account(tests.id('pam_crypto'), 'Suspicious login activity')$$);
SELECT tests.expect_true('freeze_account', 'the reason is recorded',
    $$SELECT reason = 'Suspicious login activity' FROM account_state_history
      WHERE account_id = tests.id('pam_crypto') ORDER BY changed_at DESC LIMIT 1$$);
SELECT tests.expect_error('freeze_account', 'a FROZEN account cannot be frozen again',
    $$CALL freeze_account(tests.id('pam_crypto'), 'again')$$, 'only an ACTIVE account can be frozen; account % is FROZEN');
SELECT tests.expect_ok('unfreeze_account', 'a FROZEN account can be unfrozen',
    $$CALL unfreeze_account(tests.id('pam_crypto'), 'Customer confirmed identity')$$);
SELECT tests.expect_error('unfreeze_account', 'an ACTIVE account cannot be unfrozen',
    $$CALL unfreeze_account(tests.id('pam_crypto'))$$, 'only a FROZEN account can be unfrozen; account % is ACTIVE');
SELECT tests.expect_error('close_account', 'closing with money left fails',
    $$CALL close_account(tests.id('pam_acc'), 'bye')$$, 'cannot close account %: balance is 1000.00%');
CALL freeze_account(tests.id('pam_crypto'), 'Fraud confirmed');
SELECT tests.expect_ok('close_account', 'a FROZEN empty account can be closed',
    $$CALL close_account(tests.id('pam_crypto'), 'Fraud confirmed')$$);
SELECT tests.expect_true('close_account', 'the account is CLOSED with its reason',
    $$SELECT get_current_account_state(tests.id('pam_crypto')) = 'CLOSED'
         AND (SELECT reason FROM account_state_history WHERE account_id = tests.id('pam_crypto')
              ORDER BY changed_at DESC LIMIT 1) = 'Fraud confirmed'$$);
SELECT tests.expect_error('close_account', 'an unknown account fails',
    $$CALL close_account(-1, 'x')$$, 'account -1 does not exist');

-- ---------------------------------------------------------------- deposit / withdraw

SELECT tests.expect_ok('deposit', 'a deposit is accepted',
    $sql$DO $d$ DECLARE v INTEGER; BEGIN
        CALL deposit(tests.id('pam_acc'), 250.50, NULL, v);
        INSERT INTO tests.fx VALUES ('pam_deposit', v);
      END $d$ $sql$);
SELECT tests.expect_true('deposit', 'it is FILLED and adds to the balance',
    $$SELECT get_balance(tests.id('pam_acc')) = 1250.50 AND tests.state(tests.id('pam_deposit')) = 'FILLED'$$);
SELECT tests.expect_error('deposit', 'a negative amount fails (CHECK)',
    $$CALL deposit(tests.id('pam_acc'), -5)$$, '%transactions_amount_check%');
SELECT tests.expect_ok('withdraw', 'a withdrawal within the balance is accepted',
    $$CALL withdraw(tests.id('pam_acc'), 250.50)$$);
SELECT tests.expect_error('withdraw', 'a withdrawal beyond the balance fails',
    $$CALL withdraw(tests.id('pam_acc'), 1000.01)$$, 'insufficient available balance on account %');

-- ---------------------------------------------------------------- place_order / cancel_order / reject_order

INSERT INTO tests.fx VALUES ('pam_buy', tests.order(tests.id('pam_acc'), tests.id('asset_a'), 'buy', 4, 100));

SELECT tests.expect_true('place_order', 'a BUY is stored PENDING with its limit',
    $$SELECT tests.state(tests.id('pam_buy')) = 'PENDING' AND t.transaction_type = 'BUY' AND t.limit_price = 100
      FROM transactions t WHERE t.transaction_id = tests.id('pam_buy')$$);
SELECT tests.expect_error('place_order', 'only BUY or SELL',
    $$CALL place_order(tests.id('pam_acc'), tests.id('asset_a'), 'HOLD', 1, 1)$$, 'place_order handles BUY and SELL, not HOLD');
SELECT tests.expect_error('place_order', 'an unknown account fails',
    $$CALL place_order(-1, tests.id('asset_a'), 'BUY', 1, 1)$$, 'account -1 does not exist');
SELECT tests.expect_error('place_order', 'an order without a limit price fails',
    $$CALL place_order(tests.id('pam_acc'), tests.id('asset_a'), 'BUY', 1, NULL)$$, '%ck_transactions_columns_by_type%');

SELECT tests.expect_ok('cancel_order', 'a PENDING order can be cancelled',
    $$CALL cancel_order(tests.id('pam_buy'))$$);
SELECT tests.expect_true('cancel_order', 'cancelling releases the reservation',
    $$SELECT tests.state(tests.id('pam_buy')) = 'CANCELLED' AND get_available_balance(tests.id('pam_acc')) = 1000.00$$);
SELECT tests.expect_error('cancel_order', 'a CANCELLED order cannot be cancelled again',
    $$CALL cancel_order(tests.id('pam_buy'))$$, 'order % is CANCELLED; only open orders can be cancelled');
SELECT tests.expect_error('cancel_order', 'a deposit is not an order',
    $$CALL cancel_order(tests.id('pam_deposit'))$$, 'transaction % is a DEPOSIT, not an order');
SELECT tests.expect_error('cancel_order', 'an unknown order fails',
    $$CALL cancel_order(-1)$$, 'order -1 does not exist');

DO $$
BEGIN
    INSERT INTO tests.fx VALUES ('pam_buy2', tests.order(tests.id('pam_acc'), tests.id('asset_a'), 'BUY', 4, 100));
    PERFORM tests.fill(tests.id('pam_buy2'), tests.order(tests.id('mm_acc'), tests.id('asset_a'), 'SELL', 1, 99), 1, 99);
    INSERT INTO tests.fx VALUES ('pam_buy3', tests.order(tests.id('pam_acc'), tests.id('asset_a'), 'BUY', 1, 1));
END;
$$;

SELECT tests.expect_error('reject_order', 'a partly filled order cannot be rejected',
    $$CALL reject_order(tests.id('pam_buy2'))$$, 'order % is PARTIALLY_FILLED; only a PENDING order without fills can be rejected');
SELECT tests.expect_ok('reject_order', 'a PENDING order can be rejected',
    $$CALL reject_order(tests.id('pam_buy3'))$$);
SELECT tests.expect_true('reject_order', 'the order is REJECTED', $$SELECT tests.state(tests.id('pam_buy3')) = 'REJECTED'$$);
SELECT tests.expect_ok('cancel_order', 'a PARTIALLY_FILLED order can be cancelled',
    $$CALL cancel_order(tests.id('pam_buy2'))$$);
SELECT tests.expect_true('cancel_order', 'it keeps its fill, the rest is released',
    $$SELECT tests.state(tests.id('pam_buy2')) = 'CANCELLED' AND get_holdings(tests.id('pam_acc'), tests.id('asset_a')) = 1
         AND get_available_balance(tests.id('pam_acc')) = 901.00$$);

-- ---------------------------------------------------------------- record_match

SELECT tests.expect_ok('record_match', 'a valid fill is recorded',
    $$SELECT tests.fill(tests.order(tests.id('pam_acc'), tests.id('asset_a'), 'BUY', 2, 50),
                        tests.order(tests.id('mm_acc'),  tests.id('asset_a'), 'SELL', 2, 50), 2, 50)$$);
SELECT tests.expect_error('record_match', 'an overfill is refused',
    $$SELECT tests.fill(tests.order(tests.id('pam_acc'), tests.id('asset_a'), 'BUY', 1, 50),
                        tests.order(tests.id('mm_acc'),  tests.id('asset_a'), 'SELL', 2, 50), 2, 50)$$,
    'quantity 2.000000 exceeds the remaining 1.000000 of order %');

-- ---------------------------------------------------------------- build_candles

SELECT tests.expect_error('build_candles', 'an unknown interval fails',
    $$CALL build_candles(NULL, -1, '2026-01-01', '2026-02-01')$$, 'candle interval -1 does not exist');
SELECT tests.expect_error('build_candles', 'from must be before to',
    format('CALL build_candles(NULL, %s, %L, %L)', (SELECT min(interval_id) FROM candle_intervals), '2026-02-01', '2026-01-01'),
    'build_candles needs p_from < p_to%');

-- ---------------------------------------------------------------- definitions

SELECT tests.expect_none('definitions', 'every granted procedure is SECURITY DEFINER with a fixed search_path',
    $$SELECT p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.prokind = 'p'
        AND p.proname IN ('create_account', 'close_account', 'freeze_account', 'unfreeze_account', 'place_order',
                          'deposit', 'withdraw', 'cancel_order', 'reject_order', 'record_match', 'build_candles')
        AND NOT (p.prosecdef AND 'search_path=public, pg_temp' = ANY (p.proconfig))$$);
SELECT tests.expect_none('definitions', 'every foreign key is ON DELETE RESTRICT',
    $$SELECT conname FROM pg_constraint WHERE contype = 'f' AND connamespace = 'public'::regnamespace
        AND confdeltype <> 'r'$$);
SELECT tests.expect_none('definitions', 'every foreign key column is indexed',
    $$SELECT c.conrelid::regclass, c.conname FROM pg_constraint c
      WHERE c.contype = 'f' AND c.connamespace = 'public'::regnamespace
        AND NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = c.conrelid AND i.indkey[0] = c.conkey[1])$$);

-- ---------------------------------------------------------------- register_user (ADR 0020)

SELECT tests.expect_error('register_user', 'no email and no phone is refused',
    $$CALL register_user('A', 'B', NULL, NULL, 'x')$$, 'a user needs an email or a phone number (or both)');
SELECT tests.expect_error('register_user', 'blank email and blank phone count as missing',
    $$CALL register_user('A', 'B', '   ', '', 'x')$$, 'a user needs an email or a phone number (or both)');
SELECT tests.expect_ok   ('register_user', 'email only',
    $$CALL register_user('A', 'B', 'reg.email@tests.example.com', NULL, 'x')$$);
SELECT tests.expect_ok   ('register_user', 'phone only',
    $$CALL register_user('A', 'B', NULL, '0877 123 456', 'x')$$);
SELECT tests.expect_ok   ('register_user', 'email and phone',
    $$CALL register_user('A', 'B', 'reg.both@tests.example.com', '+44 7700 900 123', 'x')$$);
SELECT tests.expect_true ('register_user', 'stored normalised, PENDING, not a market maker',
    $$SELECT email = 'reg.both@tests.example.com' AND phone = '+447700900123'
         AND id_verification_state_id = lookup_verification_state('PENDING')
         AND phone_verification_state_id = lookup_verification_state('PENDING')
         AND NOT is_market_maker
      FROM users WHERE email = 'reg.both@tests.example.com'$$);
SELECT tests.expect_ok   ('register_user', 'returns the new user id',
    $sql$DO $d$ DECLARE v INTEGER; BEGIN
        CALL register_user('A', 'B', 'reg.id@tests.example.com', NULL, 'x', NULL, NULL, NULL, NULL, NULL, v);
        IF v IS NULL OR NOT EXISTS (SELECT 1 FROM users WHERE user_id = v AND email = 'reg.id@tests.example.com') THEN
            RAISE EXCEPTION 'no id returned';
        END IF;
      END $d$ $sql$);
SELECT tests.expect_error('register_user', 'duplicate email (any case) gets a clear error',
    $$CALL register_user('A', 'B', 'REG.Email@tests.example.com', NULL, 'x')$$,
    'email reg.email@tests.example.com is already registered');
SELECT tests.expect_error('register_user', 'duplicate phone (other spelling) gets a clear error',
    $$CALL register_user('A', 'B', NULL, '+359877123456', 'x')$$, 'phone number % is already registered');
SELECT tests.expect_error('register_user', 'invalid email still refused by the CHECK',
    $$CALL register_user('A', 'B', 'not-an-email', NULL, 'x')$$, '%users_email_check%');
SELECT tests.expect_true ('register_user', 'failed registrations wrote nothing',
    $$SELECT NOT EXISTS (SELECT 1 FROM users WHERE email = 'not-an-email' OR (email IS NULL AND phone IS NULL))$$);
