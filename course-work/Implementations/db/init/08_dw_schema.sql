-- Trading 212 coursework database — data warehouse schema (PostgreSQL 17)
--
-- A star / constellation schema in its own schema `dw`, in the same database as the
-- OLTP tables (ADR 0021). Five fact tables share eight dimensions. See docs/DATA_WAREHOUSE.md.
--
--   * Surrogate keys everywhere; the OLTP ids are kept as ordinary columns.
--   * SCD type 1: dw.refresh_warehouse() (09_dw_etl.sql) truncates and reloads
--     everything, so there is no history in the dimensions (ADR 0022).
--   * Every date / time key is derived in UTC (ADR 0023).
--   * Unknown members: dim_asset key 0 = 'N/A' (deposits / withdrawals) and
--     dim_account_state key 0 = 'NONE' (previous state of an account's first row) (ADR 0024).
--   * dim_account carries the user's attributes: star, not snowflake (ADR 0025).
--
-- Only the admin writes here (through the refresh procedure). Readers: app_staff and the
-- reporting login t212_report (app_report), which sees nothing outside `dw`.

CREATE SCHEMA dw;

-- =====================================================================
-- Dimensions
-- =====================================================================

-- One row per calendar day from the first to the last date in the data, gaps included.
CREATE TABLE dw.dim_date (
    date_key     INTEGER     PRIMARY KEY,            -- yyyymmdd
    full_date    DATE        NOT NULL UNIQUE,
    day          SMALLINT    NOT NULL CHECK (day BETWEEN 1 AND 31),
    month        SMALLINT    NOT NULL CHECK (month BETWEEN 1 AND 12),
    month_name   VARCHAR(9)  NOT NULL,
    quarter      SMALLINT    NOT NULL CHECK (quarter BETWEEN 1 AND 4),
    year         SMALLINT    NOT NULL,
    week_of_year SMALLINT    NOT NULL CHECK (week_of_year BETWEEN 1 AND 53),   -- ISO week
    day_of_week  SMALLINT    NOT NULL CHECK (day_of_week BETWEEN 1 AND 7),     -- 1 = Monday
    is_weekend   BOOLEAN     NOT NULL
);

-- One row per minute of the day (1,440 rows).
CREATE TABLE dw.dim_time (
    time_key    INTEGER     PRIMARY KEY,             -- hhmm, e.g. 1435
    hour        SMALLINT    NOT NULL CHECK (hour BETWEEN 0 AND 23),
    minute      SMALLINT    NOT NULL CHECK (minute BETWEEN 0 AND 59),
    part_of_day VARCHAR(10) NOT NULL CHECK (part_of_day IN ('Night', 'Morning', 'Afternoon', 'Evening'))
);

-- Account with its owner's attributes folded in.
CREATE TABLE dw.dim_account (
    account_key       INTEGER      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    account_id        INTEGER      NOT NULL UNIQUE,
    account_type      VARCHAR(30)  NOT NULL,
    currency          CHAR(3)      NOT NULL,
    opened_date       DATE         NOT NULL,
    user_id           INTEGER      NOT NULL,
    user_city         VARCHAR(100) NOT NULL,         -- 'Unknown' when the user gave none
    user_verification VARCHAR(30)  NOT NULL,         -- ID verification state
    is_market_maker   BOOLEAN      NOT NULL
);

CREATE TABLE dw.dim_asset (
    asset_key  INTEGER      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- 0 = 'N/A'
    asset_id   INTEGER      UNIQUE,                                     -- NULL for the 'N/A' member
    asset_name VARCHAR(100) NOT NULL,
    asset_type VARCHAR(30)  NOT NULL
);

CREATE TABLE dw.dim_transaction_type (
    transaction_type_key INTEGER     GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    type_code            VARCHAR(10) NOT NULL UNIQUE,
    type_name            VARCHAR(30) NOT NULL,
    direction            VARCHAR(3)  NOT NULL CHECK (direction IN ('IN', 'OUT'))   -- cash flow
);

CREATE TABLE dw.dim_transaction_state (
    transaction_state_key INTEGER     GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    state_name            VARCHAR(30) NOT NULL UNIQUE,
    is_final              BOOLEAN     NOT NULL
);

CREATE TABLE dw.dim_account_state (
    account_state_key INTEGER     GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- 0 = 'NONE'
    state_name        VARCHAR(30) NOT NULL UNIQUE
);

CREATE TABLE dw.dim_candle_interval (
    interval_key INTEGER     GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    label        VARCHAR(30) NOT NULL UNIQUE,                 -- '5 minutes', '1 month'
    time_unit    VARCHAR(30) NOT NULL,
    unit_count   INTEGER     NOT NULL CHECK (unit_count > 0),
    UNIQUE (time_unit, unit_count)
);

-- =====================================================================
-- Facts
-- =====================================================================

-- Grain: one fill (transaction_matches row). Role-playing: buyer and seller accounts.
CREATE TABLE dw.fact_trade (
    match_id            INTEGER       PRIMARY KEY,           -- degenerate dimension
    date_key            INTEGER       NOT NULL REFERENCES dw.dim_date,
    time_key            INTEGER       NOT NULL REFERENCES dw.dim_time,
    asset_key           INTEGER       NOT NULL REFERENCES dw.dim_asset,
    buyer_account_key   INTEGER       NOT NULL REFERENCES dw.dim_account,
    seller_account_key  INTEGER       NOT NULL REFERENCES dw.dim_account,
    buy_transaction_id  INTEGER       NOT NULL,              -- degenerate
    sell_transaction_id INTEGER       NOT NULL,              -- degenerate
    quantity            DECIMAL(18,6) NOT NULL,              -- additive
    price               DECIMAL(18,4) NOT NULL,              -- non-additive
    trade_value         DECIMAL(18,2) NOT NULL,              -- additive; round(quantity x price, 2) = cash moved
    seconds_to_fill     INTEGER       NOT NULL               -- matched_at - buy order created_at
);

-- Grain: one transaction (order, deposit or withdrawal) as placed, with its current state.
CREATE TABLE dw.fact_transaction (
    transaction_id        INTEGER       PRIMARY KEY,         -- degenerate
    date_key              INTEGER       NOT NULL REFERENCES dw.dim_date,
    time_key              INTEGER       NOT NULL REFERENCES dw.dim_time,
    account_key           INTEGER       NOT NULL REFERENCES dw.dim_account,
    asset_key             INTEGER       NOT NULL REFERENCES dw.dim_asset,   -- 0 for cash
    transaction_type_key  INTEGER       NOT NULL REFERENCES dw.dim_transaction_type,
    transaction_state_key INTEGER       NOT NULL REFERENCES dw.dim_transaction_state,
    requested_quantity    DECIMAL(18,6),                     -- additive; NULL for cash
    limit_price           DECIMAL(18,4),                     -- non-additive; NULL for cash
    amount                DECIMAL(18,2),                     -- additive; NULL for orders
    filled_quantity       DECIMAL(18,6) NOT NULL,            -- additive; 0 if none
    filled_value          DECIMAL(18,2) NOT NULL,            -- additive; 0 if none
    fill_count            INTEGER       NOT NULL             -- additive; 0 if none
);

-- Grain: one state change of one account. Role-playing: previous_state_key.
CREATE TABLE dw.fact_account_state_change (
    account_key            INTEGER       NOT NULL REFERENCES dw.dim_account,
    account_state_key      INTEGER       NOT NULL REFERENCES dw.dim_account_state,
    changed_at             TIMESTAMPTZ   NOT NULL,
    previous_state_key     INTEGER       NOT NULL REFERENCES dw.dim_account_state,   -- 0 for the first row
    date_key               INTEGER       NOT NULL REFERENCES dw.dim_date,
    time_key               INTEGER       NOT NULL REFERENCES dw.dim_time,
    reason                 VARCHAR(255),                     -- degenerate (text)
    days_in_previous_state DECIMAL(10,2),                    -- NULL for the first row
    PRIMARY KEY (account_key, account_state_key, changed_at)
);

-- Grain: one asset, one interval, one start moment (periodic snapshot).
CREATE TABLE dw.fact_candle (
    asset_key    INTEGER       NOT NULL REFERENCES dw.dim_asset,
    interval_key INTEGER       NOT NULL REFERENCES dw.dim_candle_interval,
    date_key     INTEGER       NOT NULL REFERENCES dw.dim_date,
    time_key     INTEGER       NOT NULL REFERENCES dw.dim_time,
    open_price   DECIMAL(18,4) NOT NULL,                     -- non-additive
    high_price   DECIMAL(18,4) NOT NULL,                     -- non-additive
    low_price    DECIMAL(18,4) NOT NULL,                     -- non-additive
    close_price  DECIMAL(18,4) NOT NULL,                     -- non-additive
    volume       DECIMAL(18,6) NOT NULL,                     -- additive (within one interval)
    trade_count  INTEGER       NOT NULL,                     -- additive (within one interval)
    PRIMARY KEY (asset_key, interval_key, date_key, time_key)
);

-- Grain: one account per day, opening date .. closing date (or the last date in the data).
CREATE TABLE dw.fact_daily_balance (
    date_key     INTEGER       NOT NULL REFERENCES dw.dim_date,
    account_key  INTEGER       NOT NULL REFERENCES dw.dim_account,
    cash_balance DECIMAL(18,2) NOT NULL,                     -- semi-additive: never sum across days
    deposits     DECIMAL(18,2) NOT NULL,                     -- additive
    withdrawals  DECIMAL(18,2) NOT NULL,                     -- additive
    buy_value    DECIMAL(18,2) NOT NULL,                     -- additive
    sell_value   DECIMAL(18,2) NOT NULL,                     -- additive
    PRIMARY KEY (date_key, account_key)
);

-- Foreign keys are not indexed automatically. A key that starts a primary key is
-- already covered (fact_candle.asset_key, fact_daily_balance.date_key, ...).
CREATE INDEX ix_fact_trade_date          ON dw.fact_trade (date_key);
CREATE INDEX ix_fact_trade_time          ON dw.fact_trade (time_key);
CREATE INDEX ix_fact_trade_asset         ON dw.fact_trade (asset_key);
CREATE INDEX ix_fact_trade_buyer         ON dw.fact_trade (buyer_account_key);
CREATE INDEX ix_fact_trade_seller        ON dw.fact_trade (seller_account_key);
CREATE INDEX ix_fact_tx_date             ON dw.fact_transaction (date_key);
CREATE INDEX ix_fact_tx_time             ON dw.fact_transaction (time_key);
CREATE INDEX ix_fact_tx_account          ON dw.fact_transaction (account_key);
CREATE INDEX ix_fact_tx_asset            ON dw.fact_transaction (asset_key);
CREATE INDEX ix_fact_tx_type             ON dw.fact_transaction (transaction_type_key);
CREATE INDEX ix_fact_tx_state            ON dw.fact_transaction (transaction_state_key);
CREATE INDEX ix_fact_asc_state           ON dw.fact_account_state_change (account_state_key);
CREATE INDEX ix_fact_asc_previous        ON dw.fact_account_state_change (previous_state_key);
CREATE INDEX ix_fact_asc_date            ON dw.fact_account_state_change (date_key);
CREATE INDEX ix_fact_asc_time            ON dw.fact_account_state_change (time_key);
CREATE INDEX ix_fact_candle_interval     ON dw.fact_candle (interval_key);
CREATE INDEX ix_fact_candle_date         ON dw.fact_candle (date_key);
CREATE INDEX ix_fact_candle_time         ON dw.fact_candle (time_key);
CREATE INDEX ix_fact_daily_balance_acc   ON dw.fact_daily_balance (account_key);

-- =====================================================================
-- Report-friendly views
-- =====================================================================
-- Role-playing copies, so every relationship in Power BI can be active: load
-- v_buyer_account and v_seller_account instead of relating dim_account twice.

CREATE VIEW dw.v_buyer_account AS
SELECT account_key AS buyer_account_key,
       format('#%s %s %s (%s)', account_id, account_type, currency, user_city) AS buyer_account,
       account_type AS buyer_account_type, user_city AS buyer_city, is_market_maker AS buyer_is_market_maker
FROM dw.dim_account;

CREATE VIEW dw.v_seller_account AS
SELECT account_key AS seller_account_key,
       format('#%s %s %s (%s)', account_id, account_type, currency, user_city) AS seller_account,
       account_type AS seller_account_type, user_city AS seller_city, is_market_maker AS seller_is_market_maker
FROM dw.dim_account;

CREATE VIEW dw.v_previous_account_state AS
SELECT account_state_key AS previous_state_key, state_name AS previous_state_name
FROM dw.dim_account_state;

-- =====================================================================
-- Access
-- =====================================================================

-- Reporting login (Power BI): USAGE on dw only, so it sees nothing else.
\getenv report_password T212_REPORT_PASSWORD

SELECT 'CREATE ROLE app_report NOLOGIN'
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_report')
\gexec

SELECT format('CREATE ROLE t212_report LOGIN PASSWORD %L IN ROLE app_report', :'report_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 't212_report')
\gexec

GRANT USAGE  ON SCHEMA dw TO app_admin, app_staff, app_report;
GRANT ALL    ON ALL TABLES IN SCHEMA dw TO app_admin;
GRANT SELECT ON ALL TABLES IN SCHEMA dw TO app_staff, app_report;   -- tables and views
-- Tables or views added to dw later are readable too.
ALTER DEFAULT PRIVILEGES IN SCHEMA dw GRANT ALL    ON TABLES TO app_admin;
ALTER DEFAULT PRIVILEGES IN SCHEMA dw GRANT SELECT ON TABLES TO app_staff, app_report;

-- app_report has no USAGE on schema public (06_access_control.sql revokes it from PUBLIC),
-- so the OLTP tables and functions are out of reach, and clients such as Power BI list
-- only the dw tables and views.
