-- Trading 212 coursework database — sample data (PostgreSQL 17)
--
-- A deterministic simulation of 15 months of activity (2025-09-01 .. 2026-11-30), rich
-- enough for the data warehouse and the Power BI report. See docs/SEEDING.md.
--
--   * setseed() makes every random() call repeatable: the same data on every run.
--   * Accounts, history, transactions and fills are written only through the
--     procedures in 05_procedures.sql, so every row has passed the triggers.
--     Users, assets and change requests are plain INSERTs (the app may write those).
--   * Lookup ids are never typed: the lookup_* helpers find them by name.
--   * Events are replayed in time order with a simulated clock (seed.clock), because
--     the triggers judge "current state" and "available balance" from what is
--     already in the tables.
--   * The market maker ("Liquidity Desk", ADR 0016) is the counterparty when no
--     customer order is waiting on the other side.
--
-- Prices follow a random walk per asset. Currency conversion is out of scope: a price
-- is the same number for a EUR, GBP or USD account.

SET TimeZone = 'UTC';
SET client_min_messages = warning;
-- (PERFORM inside DO keeps psql quiet; both settings last for the whole session)
DO $$ BEGIN PERFORM setseed(0.212); END $$;

-- =====================================================================
-- Simulation helpers (temporary: they disappear when the session ends)
-- =====================================================================

-- Simulated clock: every call moves it forward by 5 .. 175 seconds.
DO $$ BEGIN PERFORM set_config('seed.clock', '2025-08-25 08:00+00', false); END $$;

CREATE FUNCTION pg_temp.tick() RETURNS TIMESTAMPTZ
LANGUAGE plpgsql AS $$
DECLARE
    v TIMESTAMPTZ := current_setting('seed.clock')::timestamptz + make_interval(secs => 5 + random() * 170);
BEGIN
    PERFORM set_config('seed.clock', v::text, false);
    RETURN v;
END;
$$;

CREATE FUNCTION pg_temp.pick(arr TEXT[]) RETURNS TEXT
LANGUAGE sql AS $$ SELECT arr[1 + floor(random() * array_length(arr, 1))::int] $$;

-- Standard normal random number (Box-Muller).
CREATE FUNCTION pg_temp.gauss() RETURNS FLOAT8
LANGUAGE sql AS $$ SELECT sqrt(-2 * ln(1 - random())) * cos(2 * pi() * random()) $$;

-- =====================================================================
-- Investment assets (36) and their daily prices
-- =====================================================================

CREATE TEMP TABLE seed_assets (
    ord          INTEGER PRIMARY KEY,
    name         VARCHAR(100),
    asset_type   VARCHAR(30),
    account_type VARCHAR(30),     -- which account type trades it
    start_price  FLOAT8,
    daily_vol    FLOAT8,
    weight       FLOAT8,          -- popularity
    qty_decimals INTEGER,         -- how finely customers split quantities
    asset_id     INTEGER
);

INSERT INTO seed_assets (ord, name, asset_type, account_type, start_price, daily_vol, weight, qty_decimals) VALUES
    ( 1, 'Apple Inc',                       'STOCK',     'INVEST',   225.0, 0.016, 10, 4),
    ( 2, 'Microsoft Corp',                  'STOCK',     'INVEST',   415.0, 0.014,  7, 4),
    ( 3, 'NVIDIA Corp',                     'STOCK',     'INVEST',   118.0, 0.030, 10, 4),
    ( 4, 'Tesla Inc',                       'STOCK',     'INVEST',   230.0, 0.035,  9, 4),
    ( 5, 'Amazon.com Inc',                  'STOCK',     'INVEST',   178.0, 0.019,  6, 4),
    ( 6, 'Alphabet Inc Class A',            'STOCK',     'INVEST',   160.0, 0.018,  5, 4),
    ( 7, 'Meta Platforms Inc',              'STOCK',     'INVEST',   520.0, 0.022,  5, 4),
    ( 8, 'Netflix Inc',                     'STOCK',     'INVEST',   690.0, 0.021,  3, 4),
    ( 9, 'Advanced Micro Devices Inc',      'STOCK',     'INVEST',   150.0, 0.029,  4, 4),
    (10, 'Coca-Cola Co',                    'STOCK',     'INVEST',    70.0, 0.009,  3, 4),
    (11, 'Visa Inc Class A',                'STOCK',     'INVEST',   275.0, 0.011,  2, 4),
    (12, 'ASML Holding NV',                 'STOCK',     'INVEST',   800.0, 0.024,  3, 4),
    (13, 'SAP SE',                          'STOCK',     'INVEST',   205.0, 0.015,  3, 4),
    (14, 'Siemens AG',                      'STOCK',     'INVEST',   175.0, 0.014,  2, 4),
    (15, 'BMW AG',                          'STOCK',     'INVEST',    80.0, 0.016,  2, 4),
    (16, 'Shell plc',                       'STOCK',     'INVEST',    29.0, 0.013,  2, 4),
    (17, 'Vanguard S&P 500 UCITS ETF',      'ETF',       'INVEST',   105.0, 0.009, 10, 4),
    (18, 'iShares Core MSCI World ETF',     'ETF',       'INVEST',   100.0, 0.008,  8, 4),
    (19, 'Vanguard FTSE All-World ETF',     'ETF',       'INVEST',   125.0, 0.008,  6, 4),
    (20, 'Invesco EQQQ NASDAQ-100 ETF',     'ETF',       'INVEST',   450.0, 0.012,  5, 4),
    (21, 'iShares Core Euro Govt Bond ETF', 'ETF',       'INVEST',   120.0, 0.003,  2, 4),
    (22, 'Bitcoin',                         'CRYPTO',    'CRYPTO', 57000.0, 0.030, 10, 6),
    (23, 'Ethereum',                        'CRYPTO',    'CRYPTO',  2500.0, 0.038,  7, 6),
    (24, 'Solana',                          'CRYPTO',    'CRYPTO',   135.0, 0.050,  4, 6),
    (25, 'Cardano',                         'CRYPTO',    'CRYPTO',     0.35, 0.050,  2, 6),
    (26, 'XRP',                             'CRYPTO',    'CRYPTO',     0.55, 0.048,  3, 6),
    (27, 'Dogecoin',                        'CRYPTO',    'CRYPTO',     0.10, 0.060,  2, 6),
    (28, 'EUR/USD',                         'FOREX',     'CFD',        1.10, 0.004,  8, 2),
    (29, 'GBP/USD',                         'FOREX',     'CFD',        1.31, 0.005,  5, 2),
    (30, 'USD/JPY',                         'FOREX',     'CFD',      145.0, 0.006,  4, 2),
    (31, 'Gold',                            'COMMODITY', 'CFD',     2500.0, 0.010,  8, 2),
    (32, 'Silver',                          'COMMODITY', 'CFD',       29.0, 0.017,  3, 2),
    (33, 'Brent Crude Oil',                 'COMMODITY', 'CFD',       75.0, 0.019,  4, 2),
    (34, 'US 500',                          'INDEX',     'CFD',     5600.0, 0.009,  7, 2),
    (35, 'Germany 40',                      'INDEX',     'CFD',    18800.0, 0.010,  4, 2),
    (36, 'UK 100',                          'INDEX',     'CFD',     8300.0, 0.008,  3, 2);

INSERT INTO investment_assets (name, asset_type_id)
SELECT name, lookup_asset_type(asset_type) FROM seed_assets ORDER BY ord;

UPDATE seed_assets s SET asset_id = a.asset_id FROM investment_assets a WHERE a.name = s.name;

-- Daily reference price: a geometric random walk with a small upward drift.
CREATE TEMP TABLE seed_prices (
    asset_id INTEGER,
    day      DATE,
    price    DECIMAL(18,4),
    PRIMARY KEY (asset_id, day)
);

DO $$
DECLARE
    a RECORD;
    d DATE;
    p FLOAT8;
BEGIN
    FOR a IN SELECT * FROM seed_assets ORDER BY ord LOOP
        p := a.start_price;
        FOR d IN SELECT g::date FROM generate_series(date '2025-08-25', date '2026-11-30', interval '1 day') g ORDER BY g LOOP
            p := p * exp(a.daily_vol * pg_temp.gauss() + 0.0003);
            INSERT INTO seed_prices VALUES (a.asset_id, d, greatest(round(p::numeric, 4), 0.0001));
        END LOOP;
    END LOOP;
END;
$$;

-- =====================================================================
-- Users (1 market maker + 90 customers)
-- =====================================================================

-- The platform's liquidity provider. It is the counterparty when no customer order is
-- waiting, so its sells are not backed by holdings here (ADR 0016).
INSERT INTO users (first_name, surname, email, phone, password_hash, id_document_number,
                   street, city, postcode, id_verification_state_id, phone_verification_state_id,
                   registered_at, is_market_maker)
VALUES ('Liquidity', 'Desk', 'liquidity.desk@example.com', '+44 20 7946 0000',
        'demo-hash-' || md5('liquidity.desk@example.com'), 'CORP-0001',
        '1 Liquidity Lane', 'London', 'EC1A 1BB',
        lookup_verification_state('VERIFIED'), lookup_verification_state('VERIFIED'),
        '2025-08-25 08:00+00', true);

CREATE TEMP TABLE seed_users (
    user_id       INTEGER PRIMARY KEY,
    currency      CHAR(3),
    wealth        FLOAT8,       -- scales deposits and order sizes
    registered_at TIMESTAMPTZ,
    verification  VARCHAR(30)
);

DO $$
DECLARE
    bg_m        TEXT[] := ARRAY['Георги','Иван','Димитър','Петър','Николай','Христо','Стефан','Александър','Мартин','Тодор','Васил','Калоян'];
    bg_m_lat    TEXT[] := ARRAY['georgi','ivan','dimitar','petar','nikolay','hristo','stefan','aleksandar','martin','todor','vasil','kaloyan'];
    bg_f        TEXT[] := ARRAY['Мария','Елена','Иванка','Десислава','Гергана','Николета','Виктория','Радостина','Цветелина','Йоана','Михаела','Теодора'];
    bg_f_lat    TEXT[] := ARRAY['maria','elena','ivanka','desislava','gergana','nikoleta','viktoria','radostina','tsvetelina','yoana','mihaela','teodora'];
    bg_sur      TEXT[] := ARRAY['Иванов','Петров','Георгиев','Димитров','Николов','Стоянов','Христов','Тодоров','Колев','Маринов','Попов','Ангелов'];
    bg_sur_lat  TEXT[] := ARRAY['ivanov','petrov','georgiev','dimitrov','nikolov','stoyanov','hristov','todorov','kolev','marinov','popov','angelov'];
    bg_city     TEXT[] := ARRAY['София','София','София','Пловдив','Пловдив','Варна','Бургас','Русе','Стара Загора','Плевен'];
    bg_post     TEXT[] := ARRAY['1000','1407','1784','4000','4004','9000','8000','7000','6000','5800'];
    bg_street   TEXT[] := ARRAY['ул. Витоша','бул. България','ул. Шипка','ул. Раковски','бул. Мария Луиза','ул. Граф Игнатиев','ул. Капитан Райчо','бул. Цар Борис III'];
    uk_first    TEXT[] := ARRAY['James','Oliver','Harry','Jack','George','Thomas','Emily','Olivia','Amelia','Sophie','Charlotte','Grace'];
    uk_sur      TEXT[] := ARRAY['Smith','Jones','Taylor','Brown','Williams','Wilson','Evans','Thomas','Johnson','Roberts','Walker','Wright'];
    uk_city     TEXT[] := ARRAY['London','London','London','Manchester','Birmingham','Leeds','Bristol','Edinburgh'];
    uk_post     TEXT[] := ARRAY['SW1A 2AA','E1 6AN','N1 9GU','M1 1AE','B1 1AA','LS1 1UR','BS1 4DJ','EH1 1YZ'];
    uk_street   TEXT[] := ARRAY['High Street','Station Road','Church Lane','Victoria Road','King Street','Park Avenue'];
    -- pairs per country: Germany, Italy, Spain, Czechia
    eu_first    TEXT[] := ARRAY['Lukas','Anna','Marco','Giulia','Pablo','Lucía','Jan','Eva'];
    eu_sur      TEXT[] := ARRAY['Müller','Schmidt','Rossi','Bianchi','García','Fernández','Novák','Dvořák'];
    eu_city     TEXT[] := ARRAY['Berlin','Munich','Milan','Rome','Madrid','Valencia','Prague','Brno'];
    eu_post     TEXT[] := ARRAY['10115','80331','20121','00184','28001','46001','11000','60200'];
    eu_street   TEXT[] := ARRAY['Hauptstraße','Via Roma','Calle Mayor','Národní'];
    eu_phone    TEXT[] := ARRAY['0049 151 ','0039 347 ','0034 612 ','00420 777 '];
    us_first    TEXT[] := ARRAY['Michael','Jessica','David','Ashley','Daniel','Sarah'];
    us_sur      TEXT[] := ARRAY['Miller','Davis','Garcia','Martinez','Anderson','Clark'];
    us_city     TEXT[] := ARRAY['New York','Chicago','Boston','Austin'];
    us_post     TEXT[] := ARRAY['10001','60601','02108','73301'];

    i INTEGER; k INTEGER; r FLOAT8; uid INTEGER;
    country TEXT; first_name TEXT; surname TEXT; email TEXT; phone TEXT; doc TEXT;
    street TEXT; city TEXT; postcode TEXT; currency TEXT; reg TIMESTAMPTZ;
    id_state TEXT; phone_state TEXT;
BEGIN
    FOR i IN 1..90 LOOP
        r := random();
        country := CASE WHEN r < 0.55 THEN 'BG' WHEN r < 0.83 THEN 'UK' WHEN r < 0.95 THEN 'EU' ELSE 'US' END;

        IF country = 'BG' THEN
            k := 1 + floor(random() * 12)::int;
            IF random() < 0.5 THEN
                first_name := bg_m[k];
                k := 1 + floor(random() * 12)::int;
                surname := bg_sur[k];
                email := bg_m_lat[(SELECT array_position(bg_m, first_name))] || '.' || bg_sur_lat[k];
            ELSE
                first_name := bg_f[k];
                k := 1 + floor(random() * 12)::int;
                surname := bg_sur[k] || 'а';
                email := bg_f_lat[(SELECT array_position(bg_f, first_name))] || '.' || bg_sur_lat[k] || 'a';
            END IF;
            k := 1 + floor(random() * array_length(bg_city, 1))::int;
            city := bg_city[k]; postcode := bg_post[k];
            street := pg_temp.pick(bg_street) || ' ' || (1 + floor(random() * 120))::int;
            -- typed the way people type them; the trigger stores +359...
            phone := '0' || pg_temp.pick(ARRAY['87','88','89','98']) || (1 + floor(random() * 9))::int
                     || ' ' || lpad(((i * 7919) % 1000)::text, 3, '0') || ' ' || lpad(((i * 104729) % 1000)::text, 3, '0');
            doc := lpad((640000000 + i * 1237)::text, 9, '0');
            currency := 'EUR';
        ELSIF country = 'UK' THEN
            first_name := pg_temp.pick(uk_first); surname := pg_temp.pick(uk_sur);
            email := lower(first_name || '.' || surname);
            k := 1 + floor(random() * array_length(uk_city, 1))::int;
            city := uk_city[k]; postcode := uk_post[k];
            street := (1 + floor(random() * 250))::int || ' ' || pg_temp.pick(uk_street);
            phone := '+44 7700 9' || lpad(i::text, 5, '0');
            doc := 'GB' || lpad((1000000 + i * 4111)::text, 7, '0');
            currency := 'GBP';
        ELSIF country = 'EU' THEN
            k := 1 + floor(random() * 4)::int;   -- country
            first_name := eu_first[2 * k - 1 + floor(random() * 2)::int];
            surname    := eu_sur  [2 * k - 1 + floor(random() * 2)::int];
            email := lower(translate(first_name || '.' || surname, 'üíáčřěšžůýó', 'uiacreszuyo'));
            city     := eu_city[2 * k - 1 + (i % 2)];
            postcode := eu_post[2 * k - 1 + (i % 2)];
            street := eu_street[k] || ' ' || (1 + floor(random() * 80))::int;
            phone := eu_phone[k] || lpad((i * 7331 % 10000000)::text, 7, '0');
            doc := 'EU' || lpad((5000000 + i * 3001)::text, 8, '0');
            currency := 'EUR';
        ELSE
            first_name := pg_temp.pick(us_first); surname := pg_temp.pick(us_sur);
            email := lower(first_name || '.' || surname);
            k := 1 + floor(random() * 4)::int;
            city := us_city[k]; postcode := us_post[k];
            street := (100 + floor(random() * 900))::int || ' Main Street';
            phone := '+1 (212) 555-' || lpad(i::text, 4, '0');
            doc := 'US' || lpad((7000000 + i * 919)::text, 8, '0');
            currency := 'USD';
        END IF;

        -- a few emails typed in mixed case: the trigger lower-cases them
        email := email || i || '@example.com';
        IF i % 9 = 0 THEN email := initcap(email); END IF;
        IF random() < 0.05 THEN phone := NULL; END IF;
        -- a few users signed up with a phone number only (at least one contact is required)
        IF i % 15 = 0 AND phone IS NOT NULL THEN email := NULL; END IF;

        -- 12 early users in September 2025, then sign-ups grow over time
        reg := CASE WHEN i <= 12
                    THEN timestamptz '2025-09-01 00:00+00' + random() * interval '29 days'
                    ELSE timestamptz '2025-09-01 00:00+00' + (random() ^ 0.8) * interval '450 days'
               END;
        reg := date_trunc('day', reg) + interval '8 hours' + random() * interval '13 hours';

        r := random();
        id_state := CASE
            WHEN reg > timestamptz '2026-11-10' AND r < 0.6 THEN 'PENDING'
            WHEN r < 0.84 THEN 'VERIFIED'
            WHEN r < 0.92 THEN 'PENDING'
            ELSE 'REJECTED' END;
        phone_state := CASE
            WHEN phone IS NULL THEN 'PENDING'
            WHEN id_state = 'VERIFIED' OR random() < 0.5 THEN 'VERIFIED'
            ELSE 'PENDING' END;

        -- registration goes through the procedure (email or phone required, ADR 0020);
        -- the verification outcome is set afterwards, as compliance would do
        uid := NULL;
        CALL register_user(first_name, surname, email, phone,
                           'demo-hash-' || md5(lower(coalesce(email, phone))), doc,
                           street, city, postcode, reg, uid);
        UPDATE users
        SET id_verification_state_id    = lookup_verification_state(id_state),
            phone_verification_state_id = lookup_verification_state(phone_state)
        WHERE user_id = uid;

        INSERT INTO seed_users VALUES (uid, currency, exp(0.8 * pg_temp.gauss()), reg, id_state);
    END LOOP;
END;
$$;

-- =====================================================================
-- Account plan: which accounts open when
-- =====================================================================

CREATE TEMP TABLE seed_plan (
    plan_id      INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id      INTEGER,
    account_type VARCHAR(30),
    currency     CHAR(3),
    open_on      DATE,
    close_on     DATE,           -- planned closure (rejected ID)
    close_reason VARCHAR(255),
    done         BOOLEAN DEFAULT false
);

DO $$
DECLARE
    u     RECORD;
    first_type VARCHAR(30);
    t     VARCHAR(30);
    d     DATE;
BEGIN
    FOR u IN SELECT * FROM seed_users ORDER BY user_id LOOP
        d := u.registered_at::date + 1 + floor(random() * 3)::int;
        IF d > date '2026-11-30' THEN
            CONTINUE;
        END IF;

        IF u.verification = 'VERIFIED' THEN
            first_type := CASE WHEN random() < 0.75 THEN 'INVEST' WHEN random() < 0.8 THEN 'CRYPTO' ELSE 'CFD' END;
            INSERT INTO seed_plan (user_id, account_type, currency, open_on) VALUES (u.user_id, first_type, u.currency, d);
            FOREACH t IN ARRAY ARRAY['INVEST', 'CRYPTO', 'CFD'] LOOP
                IF t <> first_type AND random() < (CASE t WHEN 'INVEST' THEN 0.5 WHEN 'CRYPTO' THEN 0.4 ELSE 0.25 END) THEN
                    INSERT INTO seed_plan (user_id, account_type, currency, open_on)
                    VALUES (u.user_id, t, u.currency, d + 5 + floor(random() * 150)::int);
                END IF;
            END LOOP;
        ELSIF u.verification = 'PENDING' AND random() < 0.4 THEN
            -- opened, but cannot deposit or trade until verified
            INSERT INTO seed_plan (user_id, account_type, currency, open_on) VALUES (u.user_id, 'INVEST', u.currency, d);
        ELSIF u.verification = 'REJECTED' AND random() < 0.7 THEN
            INSERT INTO seed_plan (user_id, account_type, currency, open_on, close_on, close_reason)
            VALUES (u.user_id, 'INVEST', u.currency, d, d + 3 + floor(random() * 8)::int, 'ID verification rejected');
        END IF;
    END LOOP;

    DELETE FROM seed_plan WHERE open_on > date '2026-11-30' OR close_on > date '2026-11-30';
END;
$$;

-- =====================================================================
-- Simulation state
-- =====================================================================

CREATE TEMP TABLE seed_accounts (
    account_id     INTEGER PRIMARY KEY,
    user_id        INTEGER,
    account_type   VARCHAR(30),
    trader         BOOLEAN,       -- verified customer who deposits and trades
    state          VARCHAR(30),   -- mirror of get_current_account_state(), kept for speed
    activity       FLOAT8,        -- chance of placing an order on a given day
    monthly        DECIMAL(18,2), -- regular deposit
    payday         INTEGER,
    unfreeze_on    DATE,
    close_on       DATE,
    close_reason   VARCHAR(255)
);

-- Market-maker account per account type
CREATE TEMP TABLE seed_mm (account_type VARCHAR(30) PRIMARY KEY, account_id INTEGER);

-- Fill the remaining quantity (x p_fraction) of a customer order against the market
-- maker, in p_chunks fills at prices stepping away from p_ref but within the limit.
CREATE PROCEDURE pg_temp.fill_from_mm(p_order INTEGER, p_ref DECIMAL, p_chunks INTEGER, p_fraction FLOAT8)
LANGUAGE plpgsql AS $$
DECLARE
    o        RECORD;
    mm_acc   INTEGER;
    mm_order INTEGER;
    total    DECIMAL(18,6);
    left_qty DECIMAL(18,6);
    q        DECIMAL(18,6);
    prices   DECIMAL(18,4)[] := '{}';
    v_at     TIMESTAMPTZ;
    v_match  INTEGER;
    i        INTEGER;
BEGIN
    SELECT t.transaction_id, t.transaction_type, t.asset_id, t.limit_price, sa.account_type
    INTO o
    FROM transactions t JOIN seed_assets sa USING (asset_id)
    WHERE t.transaction_id = p_order;

    total := round(get_remaining_quantity(p_order) * p_fraction::numeric, 6);
    IF total <= 0 THEN
        RETURN;
    END IF;

    SELECT account_id INTO mm_acc FROM seed_mm WHERE account_type = o.account_type;

    FOR i IN 1..p_chunks LOOP
        prices := prices || CASE o.transaction_type
            WHEN 'BUY' THEN least(o.limit_price, round(p_ref * (1 + (i - 1) * 0.0004), 4))
            ELSE greatest(o.limit_price, round(p_ref * (1 - (i - 1) * 0.0004), 4)) END;
    END LOOP;

    v_at := pg_temp.tick();
    CALL place_order(mm_acc, o.asset_id, CASE o.transaction_type WHEN 'BUY' THEN 'SELL' ELSE 'BUY' END,
                     total, prices[1], v_at, mm_order);

    left_qty := total;
    FOR i IN 1..p_chunks LOOP
        q := CASE WHEN i = p_chunks THEN left_qty
                  ELSE round(left_qty * (0.3 + 0.4 * random())::numeric, 6) END;
        IF q <= 0 OR q >= left_qty THEN
            q := left_qty;
        END IF;
        IF o.transaction_type = 'BUY' THEN
            CALL record_match(p_order, mm_order, q, prices[i], v_at + i * interval '1 second', v_match);
        ELSE
            CALL record_match(mm_order, p_order, q, prices[i], v_at + i * interval '1 second', v_match);
        END IF;
        left_qty := left_qty - q;
        EXIT WHEN left_qty = 0;
    END LOOP;
END;
$$;

-- Match an incoming customer order against waiting customer orders on the other side
-- (best price first, at most 3 counterparties). The waiting order's limit is the price.
CREATE PROCEDURE pg_temp.match_customers(p_order INTEGER)
LANGUAGE plpgsql AS $$
DECLARE
    o   RECORD;
    w   RECORD;
    q   DECIMAL(18,6);
    v_match INTEGER;
BEGIN
    SELECT t.transaction_id, t.transaction_type, t.asset_id, t.limit_price, a.user_id
    INTO o
    FROM transactions t JOIN accounts a USING (account_id)
    WHERE t.transaction_id = p_order;

    FOR w IN
        SELECT t.transaction_id, t.limit_price
        FROM transactions t
        JOIN transaction_states ts USING (transaction_state_id)
        JOIN accounts a USING (account_id)
        JOIN users u USING (user_id)
        JOIN seed_accounts sa ON sa.account_id = t.account_id
        WHERE t.asset_id = o.asset_id
          AND t.transaction_type = CASE o.transaction_type WHEN 'BUY' THEN 'SELL' ELSE 'BUY' END
          AND ts.name IN ('PENDING', 'PARTIALLY_FILLED')
          AND NOT u.is_market_maker
          AND u.user_id <> o.user_id
          AND sa.state = 'ACTIVE'
          AND CASE o.transaction_type WHEN 'BUY' THEN t.limit_price <= o.limit_price
                                      ELSE t.limit_price >= o.limit_price END
        ORDER BY CASE o.transaction_type WHEN 'BUY' THEN t.limit_price ELSE -t.limit_price END,
                 t.created_at, t.transaction_id
        LIMIT 3
    LOOP
        q := least(get_remaining_quantity(p_order), get_remaining_quantity(w.transaction_id));
        EXIT WHEN q <= 0;
        IF o.transaction_type = 'BUY' THEN
            CALL record_match(p_order, w.transaction_id, q, w.limit_price, pg_temp.tick(), v_match);
        ELSE
            CALL record_match(w.transaction_id, p_order, q, w.limit_price, pg_temp.tick(), v_match);
        END IF;
    END LOOP;
END;
$$;

-- Empty an account (cancel orders, sell everything to the market maker, withdraw the
-- cash) and close it.
CREATE PROCEDURE pg_temp.close_out(p_account_id INTEGER, p_day DATE, p_reason VARCHAR)
LANGUAGE plpgsql AS $$
DECLARE
    r       RECORD;
    v_order INTEGER;
    v_bal   DECIMAL(18,2);
BEGIN
    FOR r IN
        SELECT t.transaction_id FROM transactions t JOIN transaction_states ts USING (transaction_state_id)
        WHERE t.account_id = p_account_id AND ts.name IN ('PENDING', 'PARTIALLY_FILLED')
        ORDER BY t.transaction_id
    LOOP
        CALL cancel_order(r.transaction_id);
    END LOOP;

    FOR r IN
        SELECT DISTINCT t.asset_id, get_holdings(p_account_id, t.asset_id) AS qty, p.price
        FROM transactions t
        JOIN seed_prices p ON p.asset_id = t.asset_id AND p.day = p_day
        WHERE t.account_id = p_account_id AND t.asset_id IS NOT NULL
        ORDER BY t.asset_id
    LOOP
        CONTINUE WHEN r.qty <= 0;
        CALL place_order(p_account_id, r.asset_id, 'SELL', r.qty, round(r.price * 0.99, 4), pg_temp.tick(), v_order);
        CALL pg_temp.fill_from_mm(v_order, r.price, 1, 1.0);
    END LOOP;

    v_bal := get_balance(p_account_id);
    IF v_bal > 0 THEN
        CALL withdraw(p_account_id, v_bal, pg_temp.tick(), v_order);
    END IF;

    CALL close_account(p_account_id, p_reason, pg_temp.tick());
    UPDATE seed_accounts SET state = 'CLOSED' WHERE account_id = p_account_id;
END;
$$;

-- =====================================================================
-- Market-maker accounts, funded before the simulation starts
-- =====================================================================

DO $$
DECLARE
    mm_user INTEGER := (SELECT user_id FROM users WHERE is_market_maker);
    t       VARCHAR(30);
    acc     INTEGER;
    tx      INTEGER;
BEGIN
    FOREACH t IN ARRAY ARRAY['INVEST', 'CRYPTO', 'CFD'] LOOP
        CALL create_account(mm_user, t, 'EUR', pg_temp.tick(), acc);
        CALL deposit(acc, 500000000, pg_temp.tick(), tx);
        INSERT INTO seed_mm VALUES (t, acc);
    END LOOP;
END;
$$;

-- =====================================================================
-- The simulation: one day at a time
-- =====================================================================

DO $$
DECLARE
    d          DATE;
    weekday    BOOLEAN;
    p          RECORD;
    a          RECORD;
    o          RECORD;
    acc        INTEGER;
    v_order    INTEGER;
    v_tx       INTEGER;
    asset      RECORD;
    price      DECIMAL(18,4);
    lim        DECIMAL(18,4);
    qty        DECIMAL(18,6);
    budget     DECIMAL(18,2);
    avail      DECIMAL(18,6);
    style      FLOAT8;
    side       VARCHAR(4);
    freeze_reasons   TEXT[] := ARRAY['Suspicious login activity', 'AML review: unusual deposit pattern',
                                     'Chargeback dispute on card deposit', 'Identity document expired'];
    unfreeze_reasons TEXT[] := ARRAY['Review completed, no issue found', 'Customer confirmed identity',
                                     'Chargeback resolved', 'New identity document verified'];
    close_reasons    TEXT[] := ARRAY['Customer request', 'Moving to another broker',
                                     'Consolidating accounts', 'No longer investing'];
BEGIN
    FOR d IN SELECT g::date FROM generate_series(date '2025-09-01', date '2026-11-30', interval '1 day') g ORDER BY g LOOP
        weekday := extract(isodow FROM d) < 6;
        PERFORM set_config('seed.clock',
                           greatest(current_setting('seed.clock')::timestamptz,
                                    (d + time '07:00') AT TIME ZONE 'UTC')::text, false);

        -- 1. Accounts opening today, with their first deposit
        FOR p IN
            SELECT sp.*, su.verification, su.wealth
            FROM seed_plan sp JOIN seed_users su USING (user_id)
            WHERE sp.open_on = d AND NOT sp.done
            ORDER BY sp.plan_id
        LOOP
            CALL create_account(p.user_id, p.account_type, p.currency, pg_temp.tick(), acc);
            UPDATE seed_plan SET done = true WHERE plan_id = p.plan_id;
            INSERT INTO seed_accounts VALUES (
                acc, p.user_id, p.account_type, p.verification = 'VERIFIED', 'ACTIVE',
                CASE p.account_type WHEN 'CFD' THEN 0.10 + random() * 0.20
                                    WHEN 'CRYPTO' THEN 0.06 + random() * 0.18
                                    ELSE 0.04 + random() * 0.16 END,
                round((50 + random() * 400) * p.wealth)::numeric, 1 + floor(random() * 28)::int,
                NULL, p.close_on, p.close_reason);
            IF p.verification = 'VERIFIED' THEN
                CALL deposit(acc, round((200 + random() * 3000) * p.wealth)::numeric + 50, pg_temp.tick(), v_tx);
            END IF;
        END LOOP;

        -- 2. Planned closures (accounts of users whose ID was rejected) and unfreezes
        FOR a IN SELECT * FROM seed_accounts WHERE close_on = d AND state = 'ACTIVE' ORDER BY account_id LOOP
            CALL pg_temp.close_out(a.account_id, d, a.close_reason);
        END LOOP;
        FOR a IN SELECT * FROM seed_accounts WHERE unfreeze_on = d AND state = 'FROZEN' ORDER BY account_id LOOP
            CALL unfreeze_account(a.account_id,
                                  CASE a.account_type WHEN 'CFD' THEN 'Margin restored'
                                       ELSE pg_temp.pick(unfreeze_reasons) END,
                                  pg_temp.tick());
            UPDATE seed_accounts SET state = 'ACTIVE', unfreeze_on = NULL WHERE account_id = a.account_id;
        END LOOP;

        -- 3. What each active customer does today
        FOR a IN SELECT * FROM seed_accounts WHERE trader AND state = 'ACTIVE' ORDER BY account_id LOOP

            -- monthly deposit
            IF extract(day FROM d) = a.payday AND random() < 0.85 THEN
                CALL deposit(a.account_id, round(a.monthly * (0.5 + random())::numeric, 2) + 10, pg_temp.tick(), v_tx);
            END IF;

            -- occasional withdrawal
            IF random() < 0.008 THEN
                budget := trunc(get_available_balance(a.account_id) * (0.1 + random() * 0.5)::numeric, 2);
                IF budget >= 20 THEN
                    CALL withdraw(a.account_id, budget, pg_temp.tick(), v_tx);
                END IF;
            END IF;

            -- an order
            IF random() < a.activity AND (weekday OR a.account_type = 'CRYPTO') THEN
                SELECT sa.asset_id, sa.qty_decimals, sp.price INTO asset
                FROM seed_assets sa JOIN seed_prices sp ON sp.asset_id = sa.asset_id AND sp.day = d
                WHERE sa.account_type = a.account_type
                ORDER BY -ln(1 - random()) / sa.weight
                LIMIT 1;

                price := round(asset.price * (1 + (random() - 0.5) * 0.004)::numeric, 4);
                avail := get_available_holdings(a.account_id, asset.asset_id);
                side  := CASE WHEN avail > 0 AND random() < 0.45 THEN 'SELL' ELSE 'BUY' END;
                style := random();   -- < 0.70 marketable, < 0.975 waiting limit order, else rejected

                lim := round(CASE
                    WHEN style < 0.70  AND side = 'BUY'  THEN price * (1.002 + random() * 0.013)
                    WHEN style < 0.70                    THEN price * (0.998 - random() * 0.013)
                    WHEN style < 0.975 AND side = 'BUY'  THEN price * (0.96 + random() * 0.035)
                    WHEN style < 0.975                   THEN price * (1.005 + random() * 0.035)
                    WHEN side = 'BUY'                    THEN price * 0.55
                    ELSE                                      price * 1.6 END::numeric, 4);
                lim := greatest(lim, 0.0001);

                IF side = 'BUY' THEN
                    budget := get_available_balance(a.account_id) * (0.05 + random() * 0.30)::numeric;
                    qty := trunc(budget / lim, asset.qty_decimals);
                ELSE
                    qty := CASE WHEN random() < 0.35 THEN avail
                                ELSE trunc(avail * (0.3 + random() * 0.7)::numeric, asset.qty_decimals) END;
                END IF;

                IF qty > 0 AND (side = 'SELL' OR budget >= 10) THEN
                    CALL place_order(a.account_id, asset.asset_id, side, qty, lim, pg_temp.tick(), v_order);

                    IF style < 0.70 THEN
                        CALL pg_temp.match_customers(v_order);
                        -- now and then the rest is only partly filled and waits
                        CALL pg_temp.fill_from_mm(v_order, price,
                                                  CASE WHEN random() < 0.3 THEN 2 + floor(random() * 2)::int ELSE 1 END,
                                                  CASE WHEN random() < 0.07 THEN 0.3 + random() * 0.5 ELSE 1.0 END);
                    ELSIF style >= 0.975 THEN
                        CALL reject_order(v_order);   -- risk check: limit too far from the market
                    END IF;
                END IF;
            END IF;

            -- rare freeze (CFD: margin call)
            IF random() < 0.0007 THEN
                CALL freeze_account(a.account_id,
                                    CASE WHEN a.account_type = 'CFD' AND random() < 0.6 THEN 'Margin call not met'
                                         ELSE pg_temp.pick(freeze_reasons) END,
                                    pg_temp.tick());
                UPDATE seed_accounts
                SET state = 'FROZEN',
                    unfreeze_on = CASE WHEN random() < 0.65 THEN d + 2 + floor(random() * 25)::int END
                WHERE account_id = a.account_id;

            -- rare closure; most of these customers open a new account of the same type later
            ELSIF random() < 0.0005 AND d > (SELECT opening_date::date + 45 FROM accounts WHERE account_id = a.account_id) THEN
                CALL pg_temp.close_out(a.account_id, d, pg_temp.pick(close_reasons));
                IF random() < 0.6 THEN
                    INSERT INTO seed_plan (user_id, account_type, currency, open_on)
                    SELECT a.user_id, a.account_type, currency, d + 10 + floor(random() * 50)::int
                    FROM accounts WHERE account_id = a.account_id;
                END IF;
            END IF;
        END LOOP;

        -- 4. Waiting customer orders: filled by the market maker when the day's price
        --    reaches the limit; otherwise sometimes cancelled after a few days.
        FOR o IN
            SELECT t.transaction_id, t.transaction_type, t.limit_price, t.created_at, sp.price, sa.daily_vol
            FROM transactions t
            JOIN transaction_states ts USING (transaction_state_id)
            JOIN seed_accounts acc_s ON acc_s.account_id = t.account_id
            JOIN seed_assets sa ON sa.asset_id = t.asset_id
            JOIN seed_prices sp ON sp.asset_id = t.asset_id AND sp.day = d
            WHERE ts.name IN ('PENDING', 'PARTIALLY_FILLED')
              AND acc_s.state = 'ACTIVE'
              AND t.created_at < (d + time '07:00') AT TIME ZONE 'UTC'
              AND (weekday OR acc_s.account_type = 'CRYPTO')
            ORDER BY t.transaction_id
        LOOP
            IF (o.transaction_type = 'BUY'  AND o.price * (1 - o.daily_vol / 2)::numeric <= o.limit_price)
            OR (o.transaction_type = 'SELL' AND o.price * (1 + o.daily_vol / 2)::numeric >= o.limit_price) THEN
                CALL pg_temp.fill_from_mm(o.transaction_id, o.limit_price, 1,
                                          CASE WHEN random() < 0.2 THEN 0.5 ELSE 1.0 END);
            ELSIF d - o.created_at::date > 4 AND random() < 0.08 THEN
                CALL cancel_order(o.transaction_id);
            END IF;
        END LOOP;
    END LOOP;
END;
$$;

-- =====================================================================
-- Candles built from the fills
-- =====================================================================

DO $$
DECLARE
    iv RECORD;
    n  INTEGER;
BEGIN
    FOR iv IN
        SELECT ci.interval_id, tu.name AS unit, ci.unit_count
        FROM candle_intervals ci JOIN time_units tu USING (time_unit_id)
        ORDER BY ci.interval_id
    LOOP
        IF iv.unit = 'MINUTE' THEN
            -- fine-grained candles only for the last week, to keep the size sane
            CALL build_candles(NULL, iv.interval_id, '2026-11-24 00:00+00', '2026-12-01 00:00+00', n);
        ELSE
            CALL build_candles(NULL, iv.interval_id, '2025-09-01 00:00+00', '2026-12-01 00:00+00', n);
        END IF;
    END LOOP;
END;
$$;

-- =====================================================================
-- Change requests (as if filed by the staff user and reviewed by the admin)
-- =====================================================================

INSERT INTO change_requests (target_table, row_key, operation, new_values, reason,
                             requested_by, requested_at, status, reviewed_by, reviewed_at, review_note)
SELECT 'users', jsonb_build_object('user_id', u.user_id), v.operation, v.new_values::jsonb, v.reason,
       't212_staff', v.requested_at::timestamptz, v.status,
       CASE WHEN v.status <> 'pending' THEN CURRENT_USER END,
       v.reviewed_at::timestamptz, v.review_note
FROM (VALUES
    (1, 'UPDATE', '{"city": "Manchester"}', 'Customer moved', '2026-03-01 10:00', 'approved', '2026-03-01 11:00', 'Address proof checked'),
    (2, 'DELETE', NULL,                     'Customer asked to delete profile', '2026-05-02 09:00', 'rejected', '2026-05-02 15:00', 'Accounts are never deleted; close them instead'),
    (3, 'UPDATE', '{"phone": "+44 7700 900789"}', 'New phone number', '2026-11-25 14:00', 'pending', NULL, NULL)
) AS v(n, operation, new_values, reason, requested_at, status, reviewed_at, review_note)
JOIN LATERAL (SELECT user_id FROM users WHERE NOT is_market_maker ORDER BY user_id OFFSET v.n LIMIT 1) u ON true
ORDER BY v.n;

RESET client_min_messages;
