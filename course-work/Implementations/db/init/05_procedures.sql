-- Trading 212 coursework database — stored procedures (PostgreSQL 17)
--
-- The only way the application role writes accounts, account_state_history,
-- transactions and transaction_matches (ADR 0012). Each procedure is SECURITY DEFINER
-- with a fixed search_path, so it runs with its owner's rights and cannot be tricked by
-- objects in another schema. The triggers still check every row.
--
-- Concurrency (ADR 0011): procedures that spend money or shares first lock the account
-- row with SELECT ... FOR UPDATE. A second call for the same account waits, and its
-- balance check then sees the first call's order.
--
-- p_at: optional time of the event, default clock_timestamp(). The seeder uses it to
-- replay 15 months of history; the application leaves it out.
-- INOUT p_..._id: the id of the new row, returned to the caller.

-- Raises a clear error if the account does not exist; locks its row otherwise.
CREATE FUNCTION lock_account(p_account_id INTEGER) RETURNS VOID
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM 1 FROM accounts WHERE account_id = p_account_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'account % does not exist', p_account_id;
    END IF;
END;
$$;

-- =====================================================================
-- Users
-- =====================================================================

-- Registers a user (ADR 0020). The only way the application creates users.
--   1. Blank email / phone (only spaces) count as missing.
--   2. At least one of them is required, otherwise nothing is written:
--      'a user needs an email or a phone number (or both)'.
--   3. An email or phone that is already registered gets a clear error instead of the
--      raw UNIQUE violation.
--   4. The row is inserted; the triggers lower-case the email and turn the phone into
--      E.164, and the table CHECKs (email format, phone format, ck_users_contact) run as
--      a last line of defence. New users start PENDING for both verifications;
--      compliance verifies them later (ADR 0019).
-- The whole procedure runs inside the caller's transaction: if any step fails, no user
-- is created.
CREATE PROCEDURE register_user(
    p_first_name         VARCHAR,
    p_surname            VARCHAR,
    p_email              VARCHAR,
    p_phone              VARCHAR,
    p_password_hash      VARCHAR,
    p_id_document_number VARCHAR     DEFAULT NULL,
    p_street             VARCHAR     DEFAULT NULL,
    p_city               VARCHAR     DEFAULT NULL,
    p_postcode           VARCHAR     DEFAULT NULL,
    p_at                 TIMESTAMPTZ DEFAULT NULL,
    INOUT p_user_id      INTEGER     DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_email VARCHAR := NULLIF(btrim(p_email), '');
    v_phone VARCHAR := NULLIF(btrim(p_phone), '');
    v_constraint TEXT;
BEGIN
    IF v_email IS NULL AND v_phone IS NULL THEN
        RAISE EXCEPTION 'a user needs an email or a phone number (or both)'
            USING ERRCODE = 'check_violation';
    END IF;

    INSERT INTO users (first_name, surname, email, phone, password_hash, id_document_number,
                       street, city, postcode, registered_at)
    VALUES (p_first_name, p_surname, v_email, v_phone, p_password_hash, p_id_document_number,
            p_street, p_city, p_postcode, coalesce(p_at, clock_timestamp()))
    RETURNING user_id INTO p_user_id;
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint = 'users_email_key' THEN
            RAISE EXCEPTION 'email % is already registered', lower(v_email) USING ERRCODE = 'unique_violation';
        ELSIF v_constraint = 'users_phone_key' THEN
            RAISE EXCEPTION 'phone number % is already registered', v_phone USING ERRCODE = 'unique_violation';
        END IF;
        RAISE;
END;
$$;

-- =====================================================================
-- Accounts
-- =====================================================================

-- Opens an account and writes its first ACTIVE history row in the same transaction, so
-- every account has at least one history row. The user row is locked so two calls for
-- the same user cannot both pass T1 (one open account per type).
CREATE PROCEDURE create_account(
    p_user_id      INTEGER,
    p_account_type VARCHAR,
    p_currency     CHAR(3),
    p_at           TIMESTAMPTZ DEFAULT NULL,
    INOUT p_account_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_at TIMESTAMPTZ := coalesce(p_at, clock_timestamp());
BEGIN
    PERFORM 1 FROM users WHERE user_id = p_user_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'user % does not exist', p_user_id;
    END IF;

    INSERT INTO accounts (user_id, account_type_id, currency, opening_date)
    VALUES (p_user_id, lookup_account_type(p_account_type), upper(p_currency), v_at)
    RETURNING account_id INTO p_account_id;

    INSERT INTO account_state_history (account_id, account_state_id, changed_at, reason)
    VALUES (p_account_id, lookup_account_state('ACTIVE'), v_at, 'Account opened');
END;
$$;

-- Writes a history row; T3 / T4 decide whether the change is allowed.
CREATE PROCEDURE change_account_state(
    p_account_id INTEGER,
    p_state      VARCHAR,
    p_reason     VARCHAR,
    p_at         TIMESTAMPTZ DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM lock_account(p_account_id);
    INSERT INTO account_state_history (account_id, account_state_id, changed_at, reason)
    VALUES (p_account_id, lookup_account_state(p_state), coalesce(p_at, clock_timestamp()), p_reason);
END;
$$;

-- Final. T4 requires balance 0, no open orders and no assets left.
CREATE PROCEDURE close_account(p_account_id INTEGER, p_reason VARCHAR, p_at TIMESTAMPTZ DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    CALL change_account_state(p_account_id, 'CLOSED', p_reason, p_at);
END;
$$;

CREATE PROCEDURE freeze_account(p_account_id INTEGER, p_reason VARCHAR, p_at TIMESTAMPTZ DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_state VARCHAR(30) := get_current_account_state(p_account_id);
BEGIN
    IF v_state IS DISTINCT FROM 'ACTIVE' THEN
        RAISE EXCEPTION 'only an ACTIVE account can be frozen; account % is %',
            p_account_id, coalesce(v_state, 'missing');
    END IF;
    CALL change_account_state(p_account_id, 'FROZEN', p_reason, p_at);
END;
$$;

CREATE PROCEDURE unfreeze_account(p_account_id INTEGER, p_reason VARCHAR DEFAULT 'Unfrozen',
                                  p_at TIMESTAMPTZ DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_state VARCHAR(30) := get_current_account_state(p_account_id);
BEGIN
    IF v_state IS DISTINCT FROM 'FROZEN' THEN
        RAISE EXCEPTION 'only a FROZEN account can be unfrozen; account % is %',
            p_account_id, coalesce(v_state, 'missing');
    END IF;
    CALL change_account_state(p_account_id, 'ACTIVE', p_reason, p_at);
END;
$$;

-- =====================================================================
-- Transactions
-- =====================================================================

-- BUY or SELL with a limit price. Starts PENDING; T5 checks verification, account state,
-- available balance (BUY) or available holdings (SELL).
CREATE PROCEDURE place_order(
    p_account_id  INTEGER,
    p_asset_id    INTEGER,
    p_side        VARCHAR,
    p_quantity    DECIMAL,
    p_limit_price DECIMAL,
    p_at          TIMESTAMPTZ DEFAULT NULL,
    INOUT p_transaction_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF upper(p_side) NOT IN ('BUY', 'SELL') THEN
        RAISE EXCEPTION 'place_order handles BUY and SELL, not %', p_side;
    END IF;

    PERFORM lock_account(p_account_id);

    INSERT INTO transactions (account_id, asset_id, transaction_type, transaction_state_id,
                              number_of_assets, limit_price, created_at)
    VALUES (p_account_id, p_asset_id, upper(p_side), lookup_transaction_state('PENDING'),
            p_quantity, p_limit_price, coalesce(p_at, clock_timestamp()))
    RETURNING transaction_id INTO p_transaction_id;
END;
$$;

CREATE PROCEDURE deposit(
    p_account_id INTEGER,
    p_amount     DECIMAL,
    p_at         TIMESTAMPTZ DEFAULT NULL,
    INOUT p_transaction_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM lock_account(p_account_id);

    INSERT INTO transactions (account_id, transaction_type, transaction_state_id, amount, created_at)
    VALUES (p_account_id, 'DEPOSIT', lookup_transaction_state('FILLED'), p_amount,
            coalesce(p_at, clock_timestamp()))
    RETURNING transaction_id INTO p_transaction_id;
END;
$$;

CREATE PROCEDURE withdraw(
    p_account_id INTEGER,
    p_amount     DECIMAL,
    p_at         TIMESTAMPTZ DEFAULT NULL,
    INOUT p_transaction_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM lock_account(p_account_id);

    INSERT INTO transactions (account_id, transaction_type, transaction_state_id, amount, created_at)
    VALUES (p_account_id, 'WITHDRAW', lookup_transaction_state('FILLED'), p_amount,
            coalesce(p_at, clock_timestamp()))
    RETURNING transaction_id INTO p_transaction_id;
END;
$$;

-- Ends an open order. CANCELLED: the user withdrew it (allowed after partial fills).
-- REJECTED: the platform refused it before any fill.
CREATE PROCEDURE end_order(p_transaction_id INTEGER, p_state VARCHAR)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_type  VARCHAR(10);
    v_state VARCHAR(30);
BEGIN
    SELECT t.transaction_type, ts.name INTO v_type, v_state
    FROM transactions t
    JOIN transaction_states ts USING (transaction_state_id)
    WHERE t.transaction_id = p_transaction_id
    FOR UPDATE OF t;

    IF v_type IS NULL THEN
        RAISE EXCEPTION 'order % does not exist', p_transaction_id;
    END IF;
    IF v_type NOT IN ('BUY', 'SELL') THEN
        RAISE EXCEPTION 'transaction % is a %, not an order', p_transaction_id, v_type;
    END IF;
    IF upper(p_state) = 'CANCELLED' AND v_state NOT IN ('PENDING', 'PARTIALLY_FILLED') THEN
        RAISE EXCEPTION 'order % is %; only open orders can be cancelled', p_transaction_id, v_state;
    END IF;
    IF upper(p_state) = 'REJECTED' AND v_state <> 'PENDING' THEN
        RAISE EXCEPTION 'order % is %; only a PENDING order without fills can be rejected',
            p_transaction_id, v_state;
    END IF;

    UPDATE transactions
    SET transaction_state_id = lookup_transaction_state(p_state)
    WHERE transaction_id = p_transaction_id;
END;
$$;

CREATE PROCEDURE cancel_order(p_transaction_id INTEGER)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    CALL end_order(p_transaction_id, 'CANCELLED');
END;
$$;

CREATE PROCEDURE reject_order(p_transaction_id INTEGER)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    CALL end_order(p_transaction_id, 'REJECTED');
END;
$$;

-- Records one fill, as the matching service would. Both orders are locked (lower id
-- first, so two fills never wait on each other in a circle); T6 validates the fill and
-- T7 moves both orders to PARTIALLY_FILLED or FILLED.
CREATE PROCEDURE record_match(
    p_buy_id   INTEGER,
    p_sell_id  INTEGER,
    p_quantity DECIMAL,
    p_price    DECIMAL,
    p_at       TIMESTAMPTZ DEFAULT NULL,
    INOUT p_match_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM 1 FROM transactions
    WHERE transaction_id IN (p_buy_id, p_sell_id)
    ORDER BY transaction_id
    FOR UPDATE;

    INSERT INTO transaction_matches (buy_transaction_id, sell_transaction_id, quantity, price, matched_at)
    VALUES (p_buy_id, p_sell_id, p_quantity, p_price, coalesce(p_at, clock_timestamp()))
    RETURNING match_id INTO p_match_id;
END;
$$;

-- =====================================================================
-- Candles
-- =====================================================================

-- Builds OHLC + volume candles from fills for one asset (NULL = every asset) and one
-- interval. Every bucket that starts in [bucket of p_from, p_to) is built from all of
-- its fills, so a candle is never cut in half. Buckets without fills get no candle.
-- Existing candles are overwritten (upsert), so running it again is safe.
-- p_candles returns how many candles were written.
CREATE PROCEDURE build_candles(
    p_asset_id    INTEGER,
    p_interval_id INTEGER,
    p_from        TIMESTAMPTZ,
    p_to          TIMESTAMPTZ,
    INOUT p_candles INTEGER DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_unit  VARCHAR(20);
    v_count INTEGER;
    v_start TIMESTAMPTZ;
BEGIN
    SELECT tu.name, ci.unit_count INTO v_unit, v_count
    FROM candle_intervals ci
    JOIN time_units tu USING (time_unit_id)
    WHERE ci.interval_id = p_interval_id;

    IF v_unit IS NULL THEN
        RAISE EXCEPTION 'candle interval % does not exist', p_interval_id;
    END IF;
    IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to THEN
        RAISE EXCEPTION 'build_candles needs p_from < p_to (got % and %)', p_from, p_to;
    END IF;

    v_start := candle_bucket_start(p_from, v_unit, v_count);

    INSERT INTO candles (asset_id, interval_id, start_time,
                         open_price, high_price, low_price, close_price, volume)
    SELECT f.asset_id, p_interval_id, f.bucket,
           (array_agg(f.price ORDER BY f.matched_at, f.match_id))[1],
           max(f.price),
           min(f.price),
           (array_agg(f.price ORDER BY f.matched_at DESC, f.match_id DESC))[1],
           sum(f.quantity)
    FROM (SELECT b.asset_id, m.match_id, m.matched_at, m.price, m.quantity,
                 candle_bucket_start(m.matched_at, v_unit, v_count) AS bucket
          FROM transaction_matches m
          JOIN transactions b ON b.transaction_id = m.buy_transaction_id
          WHERE m.matched_at >= v_start
            AND (p_asset_id IS NULL OR b.asset_id = p_asset_id)) AS f
    WHERE f.bucket < p_to
    GROUP BY f.asset_id, f.bucket
    ON CONFLICT (asset_id, interval_id, start_time) DO UPDATE
    SET open_price  = EXCLUDED.open_price,
        high_price  = EXCLUDED.high_price,
        low_price   = EXCLUDED.low_price,
        close_price = EXCLUDED.close_price,
        volume      = EXCLUDED.volume;

    GET DIAGNOSTICS p_candles = ROW_COUNT;
END;
$$;
