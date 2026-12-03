-- Test fixture: small, hand-built objects the tests can reason about, created through
-- the procedures (so they pass every trigger). Ids are stored by name in tests.fx and
-- read with tests.id('name'), because psql variables are not expanded inside the
-- $$-quoted SQL that the test helpers run.

CREATE TABLE tests.fx (name TEXT PRIMARY KEY, id INTEGER NOT NULL);
GRANT SELECT, INSERT ON tests.fx TO PUBLIC;

CREATE FUNCTION tests.id(p_name TEXT) RETURNS INTEGER
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v INTEGER;
BEGIN
    SELECT id INTO v FROM tests.fx WHERE name = p_name;
    IF v IS NULL THEN
        RAISE EXCEPTION 'test fixture "%" does not exist', p_name;
    END IF;
    RETURN v;
END;
$$;

-- A user with one account (and a deposit if p_deposit > 0). Stores <name>_user and
-- <name>_acc. Returns the account id.
CREATE FUNCTION tests.new_trader(p_name TEXT, p_deposit DECIMAL DEFAULT 0,
                                 p_verification TEXT DEFAULT 'VERIFIED',
                                 p_type TEXT DEFAULT 'INVEST') RETURNS INTEGER
LANGUAGE plpgsql AS $$
DECLARE
    v_user INTEGER;
    v_acc  INTEGER;
    v_tx   INTEGER;
BEGIN
    INSERT INTO users (first_name, surname, email, password_hash, id_verification_state_id)
    VALUES (initcap(p_name), 'Test', p_name || '@tests.example.com', 'x',
            lookup_verification_state(p_verification))
    RETURNING user_id INTO v_user;

    CALL create_account(v_user, p_type, 'EUR', NULL, v_acc);
    IF p_deposit > 0 THEN
        CALL deposit(v_acc, p_deposit, NULL, v_tx);
    END IF;

    INSERT INTO tests.fx VALUES (p_name || '_user', v_user), (p_name || '_acc', v_acc);
    RETURN v_acc;
END;
$$;

-- An order through place_order; returns its id.
CREATE FUNCTION tests.order(p_account INTEGER, p_asset INTEGER, p_side TEXT,
                            p_qty DECIMAL, p_limit DECIMAL, p_at TIMESTAMPTZ DEFAULT NULL)
RETURNS INTEGER
LANGUAGE plpgsql AS $$
DECLARE
    v INTEGER;
BEGIN
    CALL place_order(p_account, p_asset, p_side, p_qty, p_limit, p_at, v);
    RETURN v;
END;
$$;

-- A fill through record_match; returns its id.
CREATE FUNCTION tests.fill(p_buy INTEGER, p_sell INTEGER, p_qty DECIMAL, p_price DECIMAL,
                           p_at TIMESTAMPTZ DEFAULT NULL)
RETURNS INTEGER
LANGUAGE plpgsql AS $$
DECLARE
    v INTEGER;
BEGIN
    CALL record_match(p_buy, p_sell, p_qty, p_price, p_at, v);
    RETURN v;
END;
$$;

-- Gives an account p_qty shares bought from the market maker at p_price.
CREATE FUNCTION tests.give_shares(p_account INTEGER, p_asset INTEGER, p_qty DECIMAL, p_price DECIMAL)
RETURNS VOID
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM tests.fill(tests.order(p_account, p_asset, 'BUY', p_qty, p_price),
                       tests.order(tests.id('mm_acc'), p_asset, 'SELL', p_qty, p_price),
                       p_qty, p_price);
END;
$$;

-- Name of a transaction's state.
CREATE FUNCTION tests.state(p_transaction_id INTEGER) RETURNS TEXT
LANGUAGE sql STABLE AS $$
    SELECT ts.name FROM transactions t JOIN transaction_states ts USING (transaction_state_id)
    WHERE t.transaction_id = p_transaction_id
$$;

GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA tests TO PUBLIC;

DO $$
DECLARE
    v INTEGER;
BEGIN
    INSERT INTO investment_assets (name, asset_type_id) VALUES ('Test Asset A', lookup_asset_type('STOCK'))
    RETURNING asset_id INTO v;
    INSERT INTO tests.fx VALUES ('asset_a', v);
    INSERT INTO investment_assets (name, asset_type_id) VALUES ('Test Asset B', lookup_asset_type('STOCK'))
    RETURNING asset_id INTO v;
    INSERT INTO tests.fx VALUES ('asset_b', v);

    -- the seeded market maker's INVEST account (it may sell without holdings)
    SELECT a.account_id INTO v
    FROM accounts a JOIN users u USING (user_id)
    WHERE u.is_market_maker AND a.account_type_id = lookup_account_type('INVEST')
      AND get_current_account_state(a.account_id) = 'ACTIVE';
    INSERT INTO tests.fx VALUES ('mm_acc', v);
END;
$$;
