-- Lookup values. Ids are left to the identity column, so they follow the order below.

INSERT INTO verification_states (name) VALUES
    ('pending'), ('verified'), ('rejected');

INSERT INTO account_types (name) VALUES
    ('invest'), ('cfd'), ('crypto');

INSERT INTO account_states (name) VALUES
    ('pending'), ('active'), ('suspended'), ('closed');

INSERT INTO transaction_types (name) VALUES
    ('deposit'), ('withdrawal'), ('buy'), ('sell');

INSERT INTO transaction_states (name) VALUES
    ('pending'), ('partially_filled'), ('filled'), ('cancelled'), ('rejected');

INSERT INTO investment_asset_types (name) VALUES
    ('stock'), ('etf'), ('crypto'), ('forex'), ('commodity');

INSERT INTO time_units (name) VALUES
    ('minute'), ('hour'), ('day'), ('week'), ('month');
