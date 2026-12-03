-- Trading 212 coursework database — triggers (PostgreSQL 17)
--
-- Each trigger calls a function with the same name, fn_ instead of trg_. Triggers apply
-- to everyone, including the admin and the SECURITY DEFINER procedures. Lookup rows are
-- found by their unique name (lookup_* helpers), never by a numeric id.
--
-- PostgreSQL fires triggers of the same event in name order, hence the 1_, 2_ prefixes
-- where the order matters.
--
--   Rule  Trigger                                   Table / timing
--   ----  ----------------------------------------  -------------------------------------
--         trg_users_normalize_email                 users BEFORE INSERT/UPDATE OF email
--         trg_users_normalize_phone                 users BEFORE INSERT/UPDATE OF phone
--   T1    trg_accounts_one_active_per_type          accounts BEFORE INSERT
--   T2    trg_accounts_lock_owner                   accounts BEFORE UPDATE
--   T3    trg_ash_1_closed_is_final                 account_state_history BEFORE INSERT
--   T4    trg_ash_2_close_needs_zero_balance        account_state_history BEFORE INSERT
--         trg_ash_append_only                       account_state_history BEFORE UPDATE/DELETE
--   T5    trg_transactions_trading_rules            transactions BEFORE INSERT
--         trg_transactions_immutable                transactions BEFORE UPDATE/DELETE
--   T6    trg_matches_1_validate                    transaction_matches BEFORE INSERT
--   T7    trg_matches_update_order_state            transaction_matches AFTER INSERT
--         trg_matches_append_only                   transaction_matches BEFORE UPDATE/DELETE

-- =====================================================================
-- users
-- =====================================================================

-- Emails are stored lower-cased, so the UNIQUE constraint is case-insensitive.
-- A blank email becomes NULL (the user then needs a phone, ck_users_contact).
CREATE FUNCTION fn_users_normalize_email() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    NEW.email := NULLIF(lower(btrim(NEW.email)), '');
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_users_normalize_email
    BEFORE INSERT OR UPDATE OF email ON users
    FOR EACH ROW EXECUTE FUNCTION fn_users_normalize_email();

-- Phones are stored in E.164 form (+359888123456), so the UNIQUE constraint compares
-- the number, not its formatting. A leading single 0 is a Bulgarian national number.
CREATE FUNCTION fn_users_normalize_phone() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    digits VARCHAR(40);
BEGIN
    digits := regexp_replace(NEW.phone, '[[:space:]().-]', '', 'g');

    IF digits LIKE '00%' THEN
        digits := '+' || substr(digits, 3);
    ELSIF digits LIKE '0%' THEN
        digits := '+359' || substr(digits, 2);
    END IF;

    NEW.phone := NULLIF(digits, '');
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_users_normalize_phone
    BEFORE INSERT OR UPDATE OF phone ON users
    FOR EACH ROW EXECUTE FUNCTION fn_users_normalize_phone();

-- =====================================================================
-- accounts
-- =====================================================================

-- T1. A user may have one account per type that is not CLOSED. With three types this
-- also caps a user at three open accounts. Closed accounts do not count (ADR 0006).
-- An account without any history row yet counts as open.
CREATE FUNCTION fn_accounts_one_active_per_type() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    existing_id INTEGER;
BEGIN
    SELECT a.account_id INTO existing_id
    FROM accounts a
    WHERE a.user_id = NEW.user_id
      AND a.account_type_id = NEW.account_type_id
      AND coalesce(get_current_account_state(a.account_id), 'ACTIVE') <> 'CLOSED'
    LIMIT 1;

    IF existing_id IS NOT NULL THEN
        RAISE EXCEPTION 'user % already has an open % account (account %); close it before opening another',
            NEW.user_id, (SELECT name FROM account_types WHERE account_type_id = NEW.account_type_id),
            existing_id;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_accounts_one_active_per_type
    BEFORE INSERT ON accounts
    FOR EACH ROW EXECUTE FUNCTION fn_accounts_one_active_per_type();

-- T2. An account belongs to one user for ever. Its type is locked too, otherwise a type
-- change could bypass T1.
CREATE FUNCTION fn_accounts_lock_owner() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.user_id IS DISTINCT FROM OLD.user_id THEN
        RAISE EXCEPTION 'account %: the owner (user_id) cannot be changed', OLD.account_id;
    END IF;
    IF NEW.account_type_id IS DISTINCT FROM OLD.account_type_id THEN
        RAISE EXCEPTION 'account %: the account type cannot be changed', OLD.account_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_accounts_lock_owner
    BEFORE UPDATE ON accounts
    FOR EACH ROW EXECUTE FUNCTION fn_accounts_lock_owner();

-- =====================================================================
-- account_state_history
-- =====================================================================

-- T3. CLOSED is final: no row may follow it (ADR 0006). Also keeps the history a valid
-- sequence: the first row is ACTIVE, a row never repeats the current state, and rows
-- only move forward in time, so "newest row" really is the current state.
CREATE FUNCTION fn_ash_closed_is_final() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    current_state VARCHAR(30) := get_current_account_state(NEW.account_id);
    new_state     VARCHAR(30) := (SELECT name FROM account_states WHERE account_state_id = NEW.account_state_id);
    last_change   TIMESTAMPTZ;
    opened_at     TIMESTAMPTZ;
BEGIN
    IF current_state = 'CLOSED' THEN
        RAISE EXCEPTION 'account % is CLOSED; a closed account is final (open a new account instead)',
            NEW.account_id;
    END IF;

    IF current_state IS NULL AND new_state <> 'ACTIVE' THEN
        RAISE EXCEPTION 'account %: the first state must be ACTIVE, not %', NEW.account_id, new_state;
    END IF;

    IF current_state = new_state THEN
        RAISE EXCEPTION 'account % is already %', NEW.account_id, new_state;
    END IF;

    SELECT max(changed_at) INTO last_change FROM account_state_history WHERE account_id = NEW.account_id;
    IF NEW.changed_at <= last_change THEN
        RAISE EXCEPTION 'account %: a state change at % must be later than the last one (%)',
            NEW.account_id, NEW.changed_at, last_change;
    END IF;

    SELECT opening_date INTO opened_at FROM accounts WHERE account_id = NEW.account_id;
    IF NEW.changed_at < opened_at THEN
        RAISE EXCEPTION 'account %: a state change at % is before the opening date %',
            NEW.account_id, NEW.changed_at, opened_at;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_ash_1_closed_is_final
    BEFORE INSERT ON account_state_history
    FOR EACH ROW EXECUTE FUNCTION fn_ash_closed_is_final();

-- T4. An account can only be closed when nothing is left in it: balance 0, no open
-- orders and no assets (shares would otherwise be stranded in a final account).
CREATE FUNCTION fn_ash_close_needs_zero_balance() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    balance     DECIMAL(18,2);
    open_orders INTEGER;
    held_asset  INTEGER;
BEGIN
    IF NEW.account_state_id <> lookup_account_state('CLOSED') THEN
        RETURN NEW;
    END IF;

    balance := get_balance(NEW.account_id);
    IF balance <> 0 THEN
        RAISE EXCEPTION 'cannot close account %: balance is % (must be 0)', NEW.account_id, balance;
    END IF;

    SELECT count(*) INTO open_orders
    FROM transactions t
    JOIN transaction_states ts USING (transaction_state_id)
    WHERE t.account_id = NEW.account_id
      AND ts.name IN ('PENDING', 'PARTIALLY_FILLED');
    IF open_orders > 0 THEN
        RAISE EXCEPTION 'cannot close account %: it has % open order(s)', NEW.account_id, open_orders;
    END IF;

    SELECT t.asset_id INTO held_asset
    FROM transactions t
    WHERE t.account_id = NEW.account_id AND t.asset_id IS NOT NULL
    GROUP BY t.asset_id
    HAVING get_holdings(NEW.account_id, t.asset_id) <> 0
    LIMIT 1;
    IF held_asset IS NOT NULL THEN
        RAISE EXCEPTION 'cannot close account %: it still holds asset %', NEW.account_id, held_asset;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_ash_2_close_needs_zero_balance
    BEFORE INSERT ON account_state_history
    FOR EACH ROW EXECUTE FUNCTION fn_ash_close_needs_zero_balance();

-- History and fills are records of what happened: they are never changed or deleted.
CREATE FUNCTION fn_append_only() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION '% is append-only: rows cannot be updated or deleted', TG_TABLE_NAME;
END;
$$;

CREATE TRIGGER trg_ash_append_only
    BEFORE UPDATE OR DELETE ON account_state_history
    FOR EACH ROW EXECUTE FUNCTION fn_append_only();

-- =====================================================================
-- transactions
-- =====================================================================

-- T5. Trading rules, checked when a transaction is written.
--   * the owner's ID verification is VERIFIED and the account is ACTIVE (every type)
--   * orders start PENDING; deposits and withdrawals settle at once as FILLED (ADR 0017)
--   * BUY:      available balance >= number_of_assets * limit_price
--   * WITHDRAW: available balance >= amount
--   * SELL:     available holdings >= number_of_assets (not for the market maker, ADR 0016)
-- "Available" = minus what the account's open orders have reserved.
CREATE FUNCTION fn_transactions_trading_rules() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    acc         RECORD;
    new_state   VARCHAR(30) := (SELECT name FROM transaction_states WHERE transaction_state_id = NEW.transaction_state_id);
    needed      DECIMAL(36,10);
    available   DECIMAL(36,10);
BEGIN
    SELECT a.account_id, a.opening_date, u.user_id, u.is_market_maker,
           vs.name AS verification, get_current_account_state(a.account_id) AS account_state
    INTO acc
    FROM accounts a
    JOIN users u USING (user_id)
    JOIN verification_states vs ON vs.verification_state_id = u.id_verification_state_id
    WHERE a.account_id = NEW.account_id;

    IF acc.verification <> 'VERIFIED' THEN
        RAISE EXCEPTION 'user % cannot transact: ID verification is % (must be VERIFIED)',
            acc.user_id, acc.verification;
    END IF;

    IF acc.account_state IS DISTINCT FROM 'ACTIVE' THEN
        RAISE EXCEPTION 'account % cannot transact: it is % (must be ACTIVE)',
            NEW.account_id, coalesce(acc.account_state, 'without state');
    END IF;

    IF NEW.created_at < acc.opening_date THEN
        RAISE EXCEPTION 'account %: a transaction at % is before the opening date %',
            NEW.account_id, NEW.created_at, acc.opening_date;
    END IF;

    IF NEW.transaction_type IN ('BUY', 'SELL') AND new_state <> 'PENDING' THEN
        RAISE EXCEPTION 'a new % order must be PENDING, not % (the database sets later states)',
            NEW.transaction_type, new_state;
    END IF;
    IF NEW.transaction_type IN ('DEPOSIT', 'WITHDRAW') AND new_state <> 'FILLED' THEN
        RAISE EXCEPTION 'a new % must be FILLED, not % (transfers settle at once)',
            NEW.transaction_type, new_state;
    END IF;

    CASE NEW.transaction_type
    WHEN 'BUY' THEN
        needed    := NEW.number_of_assets * NEW.limit_price;
        available := get_available_balance(NEW.account_id);
        IF available < needed THEN
            RAISE EXCEPTION 'insufficient available balance on account %: the order needs %, available %',
                NEW.account_id, round(needed, 2), round(available, 2);
        END IF;
    WHEN 'WITHDRAW' THEN
        available := get_available_balance(NEW.account_id);
        IF available < NEW.amount THEN
            RAISE EXCEPTION 'insufficient available balance on account %: withdrawing %, available %',
                NEW.account_id, NEW.amount, round(available, 2);
        END IF;
    WHEN 'SELL' THEN
        IF NOT acc.is_market_maker THEN
            available := get_available_holdings(NEW.account_id, NEW.asset_id);
            IF available < NEW.number_of_assets THEN
                RAISE EXCEPTION 'insufficient holdings of asset % on account %: selling %, available %',
                    NEW.asset_id, NEW.account_id, NEW.number_of_assets, round(available, 6);
            END IF;
        END IF;
    ELSE
        NULL;   -- DEPOSIT: nothing more to check
    END CASE;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_transactions_trading_rules
    BEFORE INSERT ON transactions
    FOR EACH ROW EXECUTE FUNCTION fn_transactions_trading_rules();

-- Transactions are a ledger: once written they are never deleted, and only
-- transaction_state_id may change, along the allowed paths:
--   PENDING          -> PARTIALLY_FILLED, FILLED, CANCELLED, REJECTED
--   PARTIALLY_FILLED -> FILLED, CANCELLED
--   FILLED, CANCELLED, REJECTED are final; transfers never change.
-- FILLED / PARTIALLY_FILLED must agree with the fills, so only T7 can set them in practice.
CREATE FUNCTION fn_transactions_immutable() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    old_state VARCHAR(30);
    new_state VARCHAR(30);
    remaining DECIMAL(18,6);
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'transaction % cannot be deleted', OLD.transaction_id;
    END IF;

    IF (NEW.transaction_id, NEW.account_id, NEW.asset_id, NEW.transaction_type,
        NEW.number_of_assets, NEW.limit_price, NEW.amount, NEW.created_at)
       IS DISTINCT FROM
       (OLD.transaction_id, OLD.account_id, OLD.asset_id, OLD.transaction_type,
        OLD.number_of_assets, OLD.limit_price, OLD.amount, OLD.created_at)
    THEN
        RAISE EXCEPTION 'transaction % cannot be changed (only transaction_state_id can)',
            OLD.transaction_id;
    END IF;

    IF NEW.transaction_state_id = OLD.transaction_state_id THEN
        RETURN NEW;
    END IF;

    SELECT name INTO old_state FROM transaction_states WHERE transaction_state_id = OLD.transaction_state_id;
    SELECT name INTO new_state FROM transaction_states WHERE transaction_state_id = NEW.transaction_state_id;

    IF OLD.transaction_type IN ('DEPOSIT', 'WITHDRAW')
       OR NOT ((old_state = 'PENDING'          AND new_state IN ('PARTIALLY_FILLED', 'FILLED', 'CANCELLED', 'REJECTED'))
            OR (old_state = 'PARTIALLY_FILLED' AND new_state IN ('FILLED', 'CANCELLED')))
    THEN
        RAISE EXCEPTION 'transaction % cannot move from % to %', OLD.transaction_id, old_state, new_state;
    END IF;

    remaining := get_remaining_quantity(OLD.transaction_id);
    IF (new_state = 'FILLED' AND remaining <> 0)
       OR (new_state = 'PARTIALLY_FILLED' AND (remaining = 0 OR remaining = OLD.number_of_assets))
    THEN
        RAISE EXCEPTION 'transaction % cannot be % with % of % still unfilled',
            OLD.transaction_id, new_state, remaining, OLD.number_of_assets;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_transactions_immutable
    BEFORE UPDATE OR DELETE ON transactions
    FOR EACH ROW EXECUTE FUNCTION fn_transactions_immutable();

-- =====================================================================
-- transaction_matches
-- =====================================================================

-- T6. A fill must be possible:
--   * the buy side is a BUY and the sell side a SELL, for the same asset
--   * the two orders belong to different users (no self-trading, ADR 0014)
--   * both orders are PENDING or PARTIALLY_FILLED, and both accounts are ACTIVE
--   * quantity <= what is left of each order
--   * sell limit <= price <= buy limit
--   * the fill is not earlier than either order
CREATE FUNCTION fn_matches_validate() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    buy_order  RECORD;
    sell_order RECORD;
    side       RECORD;
    remaining  DECIMAL(18,6);
BEGIN
    SELECT t.transaction_id, t.transaction_type, t.asset_id, t.limit_price, a.user_id
    INTO buy_order
    FROM transactions t
    JOIN accounts a USING (account_id)
    WHERE t.transaction_id = NEW.buy_transaction_id;

    SELECT t.transaction_id, t.transaction_type, t.asset_id, t.limit_price, a.user_id
    INTO sell_order
    FROM transactions t
    JOIN accounts a USING (account_id)
    WHERE t.transaction_id = NEW.sell_transaction_id;

    IF buy_order.transaction_type IS DISTINCT FROM 'BUY' THEN
        RAISE EXCEPTION 'buy_transaction_id % is a % transaction, expected BUY',
            NEW.buy_transaction_id, coalesce(buy_order.transaction_type, 'missing');
    END IF;
    IF sell_order.transaction_type IS DISTINCT FROM 'SELL' THEN
        RAISE EXCEPTION 'sell_transaction_id % is a % transaction, expected SELL',
            NEW.sell_transaction_id, coalesce(sell_order.transaction_type, 'missing');
    END IF;

    IF buy_order.asset_id <> sell_order.asset_id THEN
        RAISE EXCEPTION 'buy (asset %) and sell (asset %) are for different assets',
            buy_order.asset_id, sell_order.asset_id;
    END IF;

    IF buy_order.user_id = sell_order.user_id THEN
        RAISE EXCEPTION 'self-trade: orders % and % both belong to user %',
            buy_order.transaction_id, sell_order.transaction_id, buy_order.user_id;
    END IF;

    FOR side IN
        SELECT t.transaction_id, t.account_id, t.created_at, ts.name AS state,
               get_current_account_state(t.account_id) AS account_state
        FROM transactions t
        JOIN transaction_states ts USING (transaction_state_id)
        WHERE t.transaction_id IN (NEW.buy_transaction_id, NEW.sell_transaction_id)
        ORDER BY t.transaction_id
    LOOP
        IF side.state NOT IN ('PENDING', 'PARTIALLY_FILLED') THEN
            RAISE EXCEPTION 'order % is %; only PENDING or PARTIALLY_FILLED orders can be matched',
                side.transaction_id, side.state;
        END IF;
        IF side.account_state IS DISTINCT FROM 'ACTIVE' THEN
            RAISE EXCEPTION 'order % cannot be matched: account % is %',
                side.transaction_id, side.account_id, side.account_state;
        END IF;
        remaining := get_remaining_quantity(side.transaction_id);
        IF NEW.quantity > remaining THEN
            RAISE EXCEPTION 'quantity % exceeds the remaining % of order %',
                NEW.quantity, remaining, side.transaction_id;
        END IF;
        IF NEW.matched_at < side.created_at THEN
            RAISE EXCEPTION 'a fill at % cannot be earlier than order % (placed %)',
                NEW.matched_at, side.transaction_id, side.created_at;
        END IF;
    END LOOP;

    IF NEW.price > buy_order.limit_price THEN
        RAISE EXCEPTION 'price % is above the buy limit % of order %',
            NEW.price, buy_order.limit_price, buy_order.transaction_id;
    END IF;
    IF NEW.price < sell_order.limit_price THEN
        RAISE EXCEPTION 'price % is below the sell limit % of order %',
            NEW.price, sell_order.limit_price, sell_order.transaction_id;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_matches_1_validate
    BEFORE INSERT ON transaction_matches
    FOR EACH ROW EXECUTE FUNCTION fn_matches_validate();

-- T7. After a fill, both orders get the state their fills imply: FILLED when nothing is
-- left, otherwise PARTIALLY_FILLED. The database owns order states (ADR 0010).
CREATE FUNCTION fn_matches_update_order_state() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE transactions
    SET transaction_state_id = lookup_transaction_state(
            CASE WHEN get_remaining_quantity(transaction_id) = 0 THEN 'FILLED' ELSE 'PARTIALLY_FILLED' END)
    WHERE transaction_id IN (NEW.buy_transaction_id, NEW.sell_transaction_id);
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_matches_update_order_state
    AFTER INSERT ON transaction_matches
    FOR EACH ROW EXECUTE FUNCTION fn_matches_update_order_state();

CREATE TRIGGER trg_matches_append_only
    BEFORE UPDATE OR DELETE ON transaction_matches
    FOR EACH ROW EXECUTE FUNCTION fn_append_only();
