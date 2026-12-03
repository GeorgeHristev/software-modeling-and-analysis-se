-- Triggers T1-T7 and the ledger rules. Each test group uses its own fresh trader, so
-- the groups do not depend on each other.

-- ---------------------------------------------------------------- T1 one open account per type

SELECT tests.new_trader('tina', 0);

SELECT tests.expect_ok('T1 one per type', 'a CFD account next to an INVEST account is fine',
    $sql$DO $d$ DECLARE v INTEGER; BEGIN
        CALL create_account(tests.id('tina_user'), 'CFD', 'EUR', NULL, v);
        INSERT INTO tests.fx VALUES ('tina_cfd', v);
      END $d$ $sql$);
SELECT tests.expect_error('T1 one per type', 'a second open CFD account fails',
    $$CALL create_account(tests.id('tina_user'), 'CFD', 'EUR')$$, 'user % already has an open CFD account%');
SELECT tests.expect_error('T1 one per type', 'a direct INSERT is checked too',
    $$INSERT INTO accounts (user_id, account_type_id, currency) VALUES (tests.id('tina_user'), lookup_account_type('CFD'), 'EUR')$$,
    'user % already has an open CFD account%');
SELECT tests.expect_error('T1 one per type', 'a FROZEN account still counts',
    $sql$DO $d$ DECLARE v INTEGER; BEGIN
        CALL freeze_account(tests.id('tina_acc'), 'test');
        CALL create_account(tests.id('tina_user'), 'INVEST', 'EUR', NULL, v);
      END $d$ $sql$, 'user % already has an open INVEST account%');
SELECT tests.expect_ok('T1 one per type', 'after closing the CFD account a new one can be opened',
    $sql$DO $d$ DECLARE v INTEGER; BEGIN
        CALL close_account(tests.id('tina_cfd'), 'Customer request');
        CALL create_account(tests.id('tina_user'), 'CFD', 'EUR', NULL, v);
      END $d$ $sql$);
SELECT tests.expect_true('T1 one per type', 'the old CFD account is kept, CLOSED',
    $$SELECT get_current_account_state(tests.id('tina_cfd')) = 'CLOSED'
         AND (SELECT count(*) FROM accounts WHERE user_id = tests.id('tina_user')) = 3$$);

-- ---------------------------------------------------------------- T2 lock owner

SELECT tests.new_trader('otto', 0);

SELECT tests.expect_error('T2 lock owner', 'changing accounts.user_id fails',
    $$UPDATE accounts SET user_id = tests.id('tina_user') WHERE account_id = tests.id('otto_acc')$$,
    'account %: the owner (user_id) cannot be changed');
SELECT tests.expect_error('T2 lock owner', 'changing the account type fails',
    $$UPDATE accounts SET account_type_id = lookup_account_type('CRYPTO') WHERE account_id = tests.id('otto_acc')$$,
    'account %: the account type cannot be changed');
SELECT tests.expect_ok('T2 lock owner', 'other columns can change',
    $$UPDATE accounts SET currency = 'GBP' WHERE account_id = tests.id('otto_acc')$$);

-- ---------------------------------------------------------------- T3 closed is final

SELECT tests.new_trader('cleo', 0);

SELECT tests.expect_ok('T3 closed is final', 'an empty account can be closed',
    $$CALL close_account(tests.id('cleo_acc'), 'Customer request')$$);
SELECT tests.expect_error('T3 closed is final', 'a history row after CLOSED fails',
    $$INSERT INTO account_state_history (account_id, account_state_id, reason)
      VALUES (tests.id('cleo_acc'), lookup_account_state('ACTIVE'), 'reopen')$$,
    'account % is CLOSED; a closed account is final%');
SELECT tests.expect_error('T3 closed is final', 'closing twice fails',
    $$CALL close_account(tests.id('cleo_acc'), 'again')$$, 'account % is CLOSED%');
SELECT tests.expect_error('T3 closed is final', 'the first state must be ACTIVE',
    $$WITH a AS (INSERT INTO accounts (user_id, account_type_id, currency)
                 VALUES (tests.id('cleo_user'), lookup_account_type('CRYPTO'), 'EUR') RETURNING account_id)
      INSERT INTO account_state_history (account_id, account_state_id) SELECT account_id, lookup_account_state('FROZEN') FROM a$$,
    'account %: the first state must be ACTIVE%');
SELECT tests.expect_error('T3 closed is final', 'a state cannot repeat',
    $$INSERT INTO account_state_history (account_id, account_state_id) VALUES (tests.id('otto_acc'), lookup_account_state('ACTIVE'))$$,
    'account % is already ACTIVE');
SELECT tests.expect_error('T3 closed is final', 'history cannot go back in time',
    $$INSERT INTO account_state_history (account_id, account_state_id, changed_at)
      VALUES (tests.id('otto_acc'), lookup_account_state('FROZEN'), '2020-01-01')$$,
    'account %: a state change at % must be later than the last one%');

-- ---------------------------------------------------------------- T4 close needs zero balance

SELECT tests.new_trader('zoe', 500);

SELECT tests.expect_error('T4 close needs 0', 'closing with a non-zero balance fails',
    $$CALL close_account(tests.id('zoe_acc'), 'bye')$$, 'cannot close account %: balance is 500.00 (must be 0)');
-- zoe buys 1 share for 100, withdraws the other 400 (balance 0) and offers the share
DO $$
DECLARE
    v INTEGER;
BEGIN
    PERFORM tests.give_shares(tests.id('zoe_acc'), tests.id('asset_a'), 1, 100);
    CALL withdraw(tests.id('zoe_acc'), 400, NULL, v);
    INSERT INTO tests.fx VALUES ('zoe_sell', tests.order(tests.id('zoe_acc'), tests.id('asset_a'), 'SELL', 1, 1000));
END;
$$;

SELECT tests.expect_error('T4 close needs 0', 'closing with an open order fails (balance 0)',
    $$CALL close_account(tests.id('zoe_acc'), 'bye')$$, 'cannot close account %: it has 1 open order(s)');
SELECT tests.expect_error('T4 close needs 0', 'closing while holding assets fails',
    $sql$DO $d$ BEGIN
        CALL cancel_order(tests.id('zoe_sell'));
        CALL close_account(tests.id('zoe_acc'), 'bye');
      END $d$ $sql$, 'cannot close account %: it still holds asset %');

-- ---------------------------------------------------------------- T5 trading rules

SELECT tests.new_trader('vera', 1000);
SELECT tests.new_trader('pete', 0, 'PENDING');
SELECT tests.new_trader('rita', 0, 'REJECTED');
SELECT tests.new_trader('fred', 1000);

SELECT tests.expect_error('T5 trading rules', 'an unverified (PENDING) user cannot deposit',
    $$CALL deposit(tests.id('pete_acc'), 100)$$, 'user % cannot transact: ID verification is PENDING%');
SELECT tests.expect_error('T5 trading rules', 'a REJECTED user cannot trade',
    $$CALL place_order(tests.id('rita_acc'), tests.id('asset_a'), 'BUY', 1, 1)$$,
    'user % cannot transact: ID verification is REJECTED%');
CALL freeze_account(tests.id('fred_acc'), 'AML review');
SELECT tests.expect_error('T5 trading rules', 'a FROZEN account cannot trade',
    $$SELECT tests.order(tests.id('fred_acc'), tests.id('asset_a'), 'BUY', 1, 10)$$,
    'account % cannot transact: it is FROZEN (must be ACTIVE)');
SELECT tests.expect_error('T5 trading rules', 'a FROZEN account cannot withdraw',
    $$CALL withdraw(tests.id('fred_acc'), 10)$$, 'account % cannot transact: it is FROZEN%');
SELECT tests.expect_ok('T5 trading rules', 'a BUY within the available balance is accepted',
    $$SELECT tests.order(tests.id('vera_acc'), tests.id('asset_a'), 'BUY', 6, 100)$$);
SELECT tests.expect_error('T5 trading rules', 'a BUY beyond the available balance fails (600 reserved)',
    $$SELECT tests.order(tests.id('vera_acc'), tests.id('asset_a'), 'BUY', 5, 100)$$,
    'insufficient available balance on account %: the order needs 500.00, available 400.00');
SELECT tests.expect_error('T5 trading rules', 'a WITHDRAW beyond the available balance fails',
    $$CALL withdraw(tests.id('vera_acc'), 400.01)$$,
    'insufficient available balance on account %: withdrawing 400.01, available 400.00');
SELECT tests.expect_ok('T5 trading rules', 'a WITHDRAW of exactly the available balance is accepted',
    $$CALL withdraw(tests.id('vera_acc'), 400)$$);
SELECT tests.expect_error('T5 trading rules', 'selling unowned shares fails',
    $$SELECT tests.order(tests.id('vera_acc'), tests.id('asset_b'), 'SELL', 1, 10)$$,
    'insufficient holdings of asset % on account %: selling 1.000000, available 0.000000');
SELECT tests.expect_error('T5 trading rules', 'shares reserved by an open SELL cannot be sold again',
    $sql$DO $d$ DECLARE v INTEGER; BEGIN
        CALL deposit(tests.id('vera_acc'), 100, NULL, v);
        PERFORM tests.give_shares(tests.id('vera_acc'), tests.id('asset_b'), 2.5, 10);
        PERFORM tests.order(tests.id('vera_acc'), tests.id('asset_b'), 'SELL', 2, 50);
        PERFORM tests.order(tests.id('vera_acc'), tests.id('asset_b'), 'SELL', 1, 50);
      END $d$ $sql$, 'insufficient holdings of asset % on account %: selling 1.000000, available 0.500000');
SELECT tests.expect_ok('T5 trading rules', 'the market maker may sell without holdings',
    $$SELECT tests.order(tests.id('mm_acc'), tests.id('asset_b'), 'SELL', 1000, 10)$$);
SELECT tests.expect_error('T5 trading rules', 'a new order must start PENDING',
    $$INSERT INTO transactions (account_id, asset_id, transaction_type, transaction_state_id, number_of_assets, limit_price)
      VALUES (tests.id('vera_acc'), tests.id('asset_a'), 'BUY', lookup_transaction_state('FILLED'), 1, 1)$$,
    'a new BUY order must be PENDING, not FILLED%');
SELECT tests.expect_error('T5 trading rules', 'a new deposit must be FILLED',
    $$INSERT INTO transactions (account_id, transaction_type, transaction_state_id, amount)
      VALUES (tests.id('vera_acc'), 'DEPOSIT', lookup_transaction_state('PENDING'), 1)$$,
    'a new DEPOSIT must be FILLED, not PENDING%');
SELECT tests.expect_error('T5 trading rules', 'no transaction before the account opened',
    $$CALL deposit(tests.id('vera_acc'), 1, '2020-01-01')$$, 'account %: a transaction at % is before the opening date%');

-- ---------------------------------------------------------------- T6 validate match / T7 order state

SELECT tests.new_trader('mia', 10000);
SELECT tests.new_trader('ned', 10000);

-- mia buys 10 @ <= 100; ned sells 6 (owned) @ >= 90
DO $$
BEGIN
    PERFORM tests.give_shares(tests.id('ned_acc'), tests.id('asset_a'), 6, 80);
    INSERT INTO tests.fx VALUES
        ('mia_buy',   tests.order(tests.id('mia_acc'), tests.id('asset_a'), 'BUY',  10, 100)),
        ('ned_sell',  tests.order(tests.id('ned_acc'), tests.id('asset_a'), 'SELL',  6,  90)),
        ('mia_buy_b', tests.order(tests.id('mia_acc'), tests.id('asset_b'), 'BUY',   1, 100)),
        ('ned_buy',   tests.order(tests.id('ned_acc'), tests.id('asset_a'), 'BUY',   1, 100));
    PERFORM tests.give_shares(tests.id('mia_acc'), tests.id('asset_a'), 1, 80);
    INSERT INTO tests.fx VALUES
        ('mia_sell',  tests.order(tests.id('mia_acc'), tests.id('asset_a'), 'SELL', 1, 90));
END;
$$;

SELECT tests.expect_error('T6 validate match', 'BUY-to-BUY match fails',
    $$SELECT tests.fill(tests.id('mia_buy'), tests.id('ned_buy'), 1, 95)$$,
    'sell_transaction_id % is a BUY transaction, expected SELL');
SELECT tests.expect_error('T6 validate match', 'a deposit on the buy side fails',
    $$SELECT tests.fill((SELECT min(transaction_id) FROM transactions WHERE account_id = tests.id('mia_acc')),
                        tests.id('ned_sell'), 1, 95)$$,
    'buy_transaction_id % is a DEPOSIT transaction, expected BUY');
SELECT tests.expect_error('T6 validate match', 'mismatched assets fail',
    $$SELECT tests.fill(tests.id('mia_buy_b'), tests.id('ned_sell'), 1, 95)$$,
    'buy (asset %) and sell (asset %) are for different assets');
SELECT tests.expect_error('T6 validate match', 'self-trade (same user) fails',
    $$SELECT tests.fill(tests.id('mia_buy'), tests.id('mia_sell'), 1, 95)$$,
    'self-trade: orders % and % both belong to user %');
SELECT tests.expect_error('T6 validate match', 'overfill (more than the sell has left) fails',
    $$SELECT tests.fill(tests.id('mia_buy'), tests.id('ned_sell'), 7, 95)$$,
    'quantity 7.000000 exceeds the remaining 6.000000 of order %');
SELECT tests.expect_error('T6 validate match', 'price above the buy limit fails',
    $$SELECT tests.fill(tests.id('mia_buy'), tests.id('ned_sell'), 1, 100.01)$$,
    'price 100.0100 is above the buy limit 100.0000 of order %');
SELECT tests.expect_error('T6 validate match', 'price below the sell limit fails',
    $$SELECT tests.fill(tests.id('mia_buy'), tests.id('ned_sell'), 1, 89.99)$$,
    'price 89.9900 is below the sell limit 90.0000 of order %');
SELECT tests.expect_error('T6 validate match', 'a fill before the orders were placed fails',
    $$SELECT tests.fill(tests.id('mia_buy'), tests.id('ned_sell'), 1, 95, '2020-01-01')$$,
    'a fill at % cannot be earlier than order %');

SELECT tests.expect_ok('T7 order state', 'a valid partial fill is accepted',
    $$SELECT tests.fill(tests.id('mia_buy'), tests.id('ned_sell'), 4, 95)$$);
SELECT tests.expect_true('T7 order state', 'partial fill sets both orders PARTIALLY_FILLED',
    $$SELECT tests.state(tests.id('mia_buy')) = 'PARTIALLY_FILLED' AND tests.state(tests.id('ned_sell')) = 'PARTIALLY_FILLED'$$);
SELECT tests.expect_ok('T7 order state', 'the rest of the sell is filled',
    $$SELECT tests.fill(tests.id('mia_buy'), tests.id('ned_sell'), 2, 90)$$);
SELECT tests.expect_true('T7 order state', 'full fill sets the sell FILLED, the buy stays PARTIALLY_FILLED',
    $$SELECT tests.state(tests.id('ned_sell')) = 'FILLED' AND tests.state(tests.id('mia_buy')) = 'PARTIALLY_FILLED'$$);
SELECT tests.expect_error('T6 validate match', 'a FILLED order cannot be matched again',
    $$SELECT tests.fill(tests.id('mia_buy'), tests.id('ned_sell'), 1, 95)$$,
    'order % is FILLED; only PENDING or PARTIALLY_FILLED orders can be matched');
SELECT tests.expect_ok('T7 order state', 'the market maker fills the rest of the buy',
    $$SELECT tests.fill(tests.id('mia_buy'), tests.order(tests.id('mm_acc'), tests.id('asset_a'), 'SELL', 4, 99), 4, 99.5)$$);
SELECT tests.expect_true('T7 order state', 'the buy is now FILLED',
    $$SELECT tests.state(tests.id('mia_buy')) = 'FILLED'$$);
SELECT tests.expect_error('T6 validate match', 'a CANCELLED order cannot be matched',
    $sql$DO $d$ BEGIN
        CALL cancel_order(tests.id('ned_buy'));
        PERFORM tests.fill(tests.id('ned_buy'), tests.order(tests.id('mm_acc'), tests.id('asset_a'), 'SELL', 1, 99), 1, 99);
      END $d$ $sql$, 'order % is CANCELLED; only PENDING or PARTIALLY_FILLED orders can be matched');
SELECT tests.expect_error('T6 validate match', 'orders of a FROZEN account cannot be matched',
    $sql$DO $d$ BEGIN
        CALL freeze_account(tests.id('mia_acc'), 'test');
        PERFORM tests.fill(tests.order(tests.id('ned_acc'), tests.id('asset_a'), 'BUY', 1, 95), tests.id('mia_sell'), 1, 95);
      END $d$ $sql$, 'order % cannot be matched: account % is FROZEN');

-- ---------------------------------------------------------------- ledger: transactions, history and fills

SELECT tests.expect_error('ledger', 'transaction type cannot change',
    $$UPDATE transactions SET transaction_type = 'SELL' WHERE transaction_id = tests.id('mia_buy')$$,
    'transaction % cannot be changed (only transaction_state_id can)');
SELECT tests.expect_error('ledger', 'transaction quantity cannot change',
    $$UPDATE transactions SET number_of_assets = 99 WHERE transaction_id = tests.id('mia_buy')$$,
    'transaction % cannot be changed%');
SELECT tests.expect_error('ledger', 'transactions cannot be deleted',
    $$DELETE FROM transactions WHERE transaction_id = tests.id('mia_buy_b')$$, 'transaction % cannot be deleted');
SELECT tests.expect_error('ledger', 'FILLED is final',
    $$UPDATE transactions SET transaction_state_id = lookup_transaction_state('PENDING') WHERE transaction_id = tests.id('mia_buy')$$,
    'transaction % cannot move from FILLED to PENDING');
SELECT tests.expect_error('ledger', 'FILLED cannot be set by hand without fills',
    $$UPDATE transactions SET transaction_state_id = lookup_transaction_state('FILLED') WHERE transaction_id = tests.id('mia_buy_b')$$,
    'transaction % cannot be FILLED with 1.000000 of 1.000000 still unfilled');
SELECT tests.expect_error('ledger', 'a deposit state cannot change',
    $$UPDATE transactions SET transaction_state_id = lookup_transaction_state('CANCELLED')
      WHERE transaction_id = (SELECT min(transaction_id) FROM transactions WHERE account_id = tests.id('mia_acc'))$$,
    'transaction % cannot move from FILLED to CANCELLED');
SELECT tests.expect_error('ledger', 'state history rows cannot be updated',
    $$UPDATE account_state_history SET reason = 'x' WHERE account_id = tests.id('mia_acc')$$,
    'account_state_history is append-only%');
SELECT tests.expect_error('ledger', 'state history rows cannot be deleted',
    $$DELETE FROM account_state_history WHERE account_id = tests.id('mia_acc')$$,
    'account_state_history is append-only%');
SELECT tests.expect_error('ledger', 'fills cannot be updated',
    $$UPDATE transaction_matches SET price = 1 WHERE buy_transaction_id = tests.id('mia_buy')$$,
    'transaction_matches is append-only%');
SELECT tests.expect_error('ledger', 'fills cannot be deleted',
    $$DELETE FROM transaction_matches WHERE buy_transaction_id = tests.id('mia_buy')$$,
    'transaction_matches is append-only%');
