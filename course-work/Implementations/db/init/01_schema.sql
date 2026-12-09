-- Trading 212 coursework database — schema (PostgreSQL 17)
-- Source: diagrams/CourseWork-Logical-Model-Diagram.drawio (Page-2), with the changes recorded in
-- docs/adr/. Tables, constraints, indexes and the lookup helper functions live here.
-- Derived-value functions: 03_functions.sql. Triggers: 04_triggers.sql.
-- Procedures: 05_procedures.sql. Roles and permissions: 06_access_control.sql.
--
-- Conventions
--   * Every FK is ON DELETE RESTRICT: nothing is deleted, accounts are closed (ADR 0008).
--   * Data tables use GENERATED ALWAYS AS IDENTITY; rows are created by the procedures.
--   * Timestamps default to clock_timestamp(), not now() (ADR 0007).
--   * No SQL keywords as column names (unit_count, open_price, ...).

-- =====================================================================
-- Lookup tables
-- =====================================================================

CREATE TABLE verification_states (
    verification_state_id INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name                  VARCHAR(30) NOT NULL UNIQUE
);

CREATE TABLE account_types (
    account_type_id INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name            VARCHAR(30) NOT NULL UNIQUE
);

CREATE TABLE account_states (
    account_state_id INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name             VARCHAR(30) NOT NULL UNIQUE
);

-- The PK is a readable code, so CHECK constraints can test the type directly (ADR 0005).
CREATE TABLE transaction_types (
    transaction_type VARCHAR(10) PRIMARY KEY CHECK (transaction_type ~ '^[A-Z_]+$'),
    name             VARCHAR(30) NOT NULL UNIQUE
);

CREATE TABLE transaction_states (
    transaction_state_id INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name                 VARCHAR(30) NOT NULL UNIQUE
);

CREATE TABLE investment_asset_types (
    asset_type_id INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          VARCHAR(30) NOT NULL UNIQUE
);

CREATE TABLE time_units (
    time_unit_id INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name         VARCHAR(20) NOT NULL UNIQUE
);

-- =====================================================================
-- Lookup helpers: find an id by its unique name, never by a hard-coded number.
-- An unknown name raises an error instead of silently returning NULL.
-- =====================================================================

CREATE FUNCTION lookup_verification_state(p_name VARCHAR) RETURNS INTEGER
LANGUAGE plpgsql STABLE AS $$
DECLARE
    found_id INTEGER;
BEGIN
    SELECT verification_state_id INTO found_id FROM verification_states WHERE name = upper(p_name);
    IF found_id IS NULL THEN
        RAISE EXCEPTION 'unknown verification state "%"', p_name;
    END IF;
    RETURN found_id;
END;
$$;

CREATE FUNCTION lookup_account_type(p_name VARCHAR) RETURNS INTEGER
LANGUAGE plpgsql STABLE AS $$
DECLARE
    found_id INTEGER;
BEGIN
    SELECT account_type_id INTO found_id FROM account_types WHERE name = upper(p_name);
    IF found_id IS NULL THEN
        RAISE EXCEPTION 'unknown account type "%"', p_name;
    END IF;
    RETURN found_id;
END;
$$;

CREATE FUNCTION lookup_account_state(p_name VARCHAR) RETURNS INTEGER
LANGUAGE plpgsql STABLE AS $$
DECLARE
    found_id INTEGER;
BEGIN
    SELECT account_state_id INTO found_id FROM account_states WHERE name = upper(p_name);
    IF found_id IS NULL THEN
        RAISE EXCEPTION 'unknown account state "%"', p_name;
    END IF;
    RETURN found_id;
END;
$$;

CREATE FUNCTION lookup_transaction_state(p_name VARCHAR) RETURNS INTEGER
LANGUAGE plpgsql STABLE AS $$
DECLARE
    found_id INTEGER;
BEGIN
    SELECT transaction_state_id INTO found_id FROM transaction_states WHERE name = upper(p_name);
    IF found_id IS NULL THEN
        RAISE EXCEPTION 'unknown transaction state "%"', p_name;
    END IF;
    RETURN found_id;
END;
$$;

CREATE FUNCTION lookup_asset_type(p_name VARCHAR) RETURNS INTEGER
LANGUAGE plpgsql STABLE AS $$
DECLARE
    found_id INTEGER;
BEGIN
    SELECT asset_type_id INTO found_id FROM investment_asset_types WHERE name = upper(p_name);
    IF found_id IS NULL THEN
        RAISE EXCEPTION 'unknown asset type "%"', p_name;
    END IF;
    RETURN found_id;
END;
$$;

CREATE FUNCTION lookup_time_unit(p_name VARCHAR) RETURNS INTEGER
LANGUAGE plpgsql STABLE AS $$
DECLARE
    found_id INTEGER;
BEGIN
    SELECT time_unit_id INTO found_id FROM time_units WHERE name = upper(p_name);
    IF found_id IS NULL THEN
        RAISE EXCEPTION 'unknown time unit "%"', p_name;
    END IF;
    RETURN found_id;
END;
$$;

-- =====================================================================
-- Users and accounts
-- =====================================================================

CREATE TABLE users (
    user_id                     INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    first_name                  VARCHAR(50)  NOT NULL,
    surname                     VARCHAR(50)  NOT NULL,
    email                       VARCHAR(255) UNIQUE            -- lower-cased by trigger
                                CHECK (email LIKE '_%@_%'),
    phone                       VARCHAR(20)  UNIQUE            -- E.164, normalised by trigger
                                CHECK (phone ~ '^\+[1-9][0-9]{7,14}$'),
    password_hash               VARCHAR(255) NOT NULL,
    id_document_number          VARCHAR(50),
    street                      VARCHAR(100),
    city                        VARCHAR(50),
    postcode                    VARCHAR(20),
    id_verification_state_id    INTEGER NOT NULL DEFAULT lookup_verification_state('PENDING')
                                REFERENCES verification_states ON DELETE RESTRICT,
    phone_verification_state_id INTEGER NOT NULL DEFAULT lookup_verification_state('PENDING')
                                REFERENCES verification_states ON DELETE RESTRICT,
    registered_at               TIMESTAMPTZ  NOT NULL DEFAULT clock_timestamp(),
    -- The platform's own liquidity provider (ADR 0016). Its sells are covered on the
    -- external exchange, so they are not backed by holdings in this database.
    is_market_maker             BOOLEAN      NOT NULL DEFAULT false,
    -- A user signs up with an email, a phone number, or both (at least one).
    CONSTRAINT ck_users_contact CHECK (email IS NOT NULL OR phone IS NOT NULL)
);

-- No balance column: the balance is computed by get_balance() (ADR 0004).
-- No state column: the state is the newest account_state_history row (ADR 0003).
CREATE TABLE accounts (
    account_id      INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id         INTEGER     NOT NULL REFERENCES users ON DELETE RESTRICT,  -- locked by trigger
    account_type_id INTEGER     NOT NULL REFERENCES account_types ON DELETE RESTRICT,
    currency        CHAR(3)     NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    opening_date    TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

-- Current state of an account = its newest row here. Rows are append-only.
CREATE TABLE account_state_history (
    account_id       INTEGER      NOT NULL REFERENCES accounts ON DELETE RESTRICT,
    account_state_id INTEGER      NOT NULL REFERENCES account_states ON DELETE RESTRICT,
    changed_at       TIMESTAMPTZ  NOT NULL DEFAULT clock_timestamp(),
    reason           VARCHAR(255),
    PRIMARY KEY (account_id, account_state_id, changed_at)
);

-- =====================================================================
-- Assets, transactions and fills
-- =====================================================================

CREATE TABLE investment_assets (
    asset_id      INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          VARCHAR(100) NOT NULL UNIQUE,
    asset_type_id INTEGER      NOT NULL REFERENCES investment_asset_types ON DELETE RESTRICT
);

-- A transaction is an intention: an order (BUY / SELL) or a transfer (DEPOSIT / WITHDRAW).
-- Orders: asset, number_of_assets and limit_price; no amount. Transfers: amount only.
-- The fill price lives on transaction_matches (ADR 0001, 0002).
CREATE TABLE transactions (
    transaction_id       INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    account_id           INTEGER       NOT NULL REFERENCES accounts ON DELETE RESTRICT,
    asset_id             INTEGER       REFERENCES investment_assets ON DELETE RESTRICT,
    transaction_type     VARCHAR(10)   NOT NULL REFERENCES transaction_types ON DELETE RESTRICT,
    transaction_state_id INTEGER       NOT NULL REFERENCES transaction_states ON DELETE RESTRICT,
    number_of_assets     DECIMAL(18,6) CHECK (number_of_assets > 0),
    limit_price          DECIMAL(18,4) CHECK (limit_price > 0),
    amount               DECIMAL(18,2) CHECK (amount > 0),
    created_at           TIMESTAMPTZ   NOT NULL DEFAULT clock_timestamp(),
    -- Orders have an asset; transfers do not.
    CONSTRAINT ck_transactions_asset_by_type
        CHECK ((transaction_type IN ('BUY', 'SELL')) = (asset_id IS NOT NULL)),
    -- Which value columns each type uses. Market orders (no limit) are a future
    -- extension (ADR 0015), so every order needs a limit price.
    CONSTRAINT ck_transactions_columns_by_type
        CHECK (CASE WHEN transaction_type IN ('BUY', 'SELL')
                    THEN number_of_assets IS NOT NULL AND limit_price IS NOT NULL AND amount IS NULL
                    ELSE amount IS NOT NULL AND number_of_assets IS NULL AND limit_price IS NULL
               END)
);

-- Each fill links one BUY and one SELL order at its own quantity and price.
CREATE TABLE transaction_matches (
    match_id            INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    buy_transaction_id  INTEGER       NOT NULL REFERENCES transactions ON DELETE RESTRICT,
    sell_transaction_id INTEGER       NOT NULL REFERENCES transactions ON DELETE RESTRICT,
    quantity            DECIMAL(18,6) NOT NULL CHECK (quantity > 0),
    price               DECIMAL(18,4) NOT NULL CHECK (price > 0),
    matched_at          TIMESTAMPTZ   NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT ck_matches_two_sides CHECK (buy_transaction_id <> sell_transaction_id)
);

-- =====================================================================
-- Candles (price history)
-- =====================================================================

CREATE TABLE candle_intervals (
    interval_id  INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    unit_count   INTEGER NOT NULL CHECK (unit_count > 0),
    time_unit_id INTEGER NOT NULL REFERENCES time_units ON DELETE RESTRICT,
    UNIQUE (time_unit_id, unit_count)
);

-- Weak entity: identified by asset + interval + start_time (ADR 0009).
CREATE TABLE candles (
    asset_id    INTEGER       NOT NULL REFERENCES investment_assets ON DELETE RESTRICT,
    interval_id INTEGER       NOT NULL REFERENCES candle_intervals ON DELETE RESTRICT,
    start_time  TIMESTAMPTZ   NOT NULL,
    open_price  DECIMAL(18,4) NOT NULL CHECK (open_price > 0),
    high_price  DECIMAL(18,4) NOT NULL,
    low_price   DECIMAL(18,4) NOT NULL,
    close_price DECIMAL(18,4) NOT NULL CHECK (close_price > 0),
    volume      DECIMAL(18,6) NOT NULL CHECK (volume >= 0),
    PRIMARY KEY (asset_id, interval_id, start_time),
    CONSTRAINT ck_candles_ohlc
        CHECK (low_price <= LEAST(open_price, close_price)
           AND GREATEST(open_price, close_price) <= high_price)
);

-- =====================================================================
-- Indexes (PostgreSQL does not index foreign keys automatically)
-- =====================================================================

CREATE INDEX ix_users_id_verification_state    ON users (id_verification_state_id);
CREATE INDEX ix_users_phone_verification_state ON users (phone_verification_state_id);
CREATE INDEX ix_accounts_user                  ON accounts (user_id);
CREATE INDEX ix_accounts_account_type          ON accounts (account_type_id);
CREATE INDEX ix_ash_account_changed            ON account_state_history (account_id, changed_at DESC);  -- current state
CREATE INDEX ix_ash_account_state              ON account_state_history (account_state_id);
CREATE INDEX ix_ash_reason                     ON account_state_history (reason);  -- analytics
CREATE INDEX ix_investment_assets_type         ON investment_assets (asset_type_id);
CREATE INDEX ix_transactions_account           ON transactions (account_id);
CREATE INDEX ix_transactions_asset             ON transactions (asset_id);
CREATE INDEX ix_transactions_type              ON transactions (transaction_type);
CREATE INDEX ix_transactions_state             ON transactions (transaction_state_id);
CREATE INDEX ix_matches_buy                    ON transaction_matches (buy_transaction_id);
CREATE INDEX ix_matches_sell                   ON transaction_matches (sell_transaction_id);
CREATE INDEX ix_matches_matched_at             ON transaction_matches (matched_at);  -- build_candles
CREATE INDEX ix_candles_interval               ON candles (interval_id);
