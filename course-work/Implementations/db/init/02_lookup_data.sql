-- Lookup values. Integer ids come from the identity column, but nothing depends on
-- them: triggers, functions, procedures and seeders find rows by their unique name
-- (see the lookup_* helpers in 01_schema.sql). transaction_types uses a text code as
-- its key instead (ADR 0005).

INSERT INTO verification_states (name) VALUES
    ('PENDING'), ('VERIFIED'), ('REJECTED');

-- INVEST = stocks and ETFs (Trading 212 "Invest"), CFD = contracts for difference on
-- forex, commodities and indices, CRYPTO = crypto currencies.
INSERT INTO account_types (name) VALUES
    ('INVEST'), ('CFD'), ('CRYPTO');

INSERT INTO account_states (name) VALUES
    ('ACTIVE'), ('FROZEN'), ('CLOSED');

INSERT INTO transaction_types (transaction_type, name) VALUES
    ('BUY',      'Buy'),
    ('SELL',     'Sell'),
    ('DEPOSIT',  'Deposit'),
    ('WITHDRAW', 'Withdrawal');

-- Orders: PENDING -> PARTIALLY_FILLED -> FILLED, or CANCELLED / REJECTED.
-- Deposits and withdrawals settle at once and are stored as FILLED (ADR 0017).
INSERT INTO transaction_states (name) VALUES
    ('PENDING'), ('PARTIALLY_FILLED'), ('FILLED'), ('CANCELLED'), ('REJECTED');

INSERT INTO investment_asset_types (name) VALUES
    ('STOCK'), ('ETF'), ('CRYPTO'), ('FOREX'), ('COMMODITY'), ('INDEX');

INSERT INTO time_units (name) VALUES
    ('MINUTE'), ('HOUR'), ('DAY'), ('WEEK'), ('MONTH');

-- Candle intervals are reference data too: only these can have candles (ADR 0009).
INSERT INTO candle_intervals (unit_count, time_unit_id)
SELECT v.unit_count, lookup_time_unit(v.unit)
FROM (VALUES
    (1, 'MINUTE'),
    (5, 'MINUTE'),
    (1, 'HOUR'),
    (1, 'DAY'),
    (1, 'WEEK'),
    (1, 'MONTH'),
    (3, 'MONTH')     -- quarters
) AS v(unit_count, unit);
