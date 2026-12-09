-- Trading 212 coursework database — access control and change approval (PostgreSQL 17)
--
--   admin   (app_admin)   can change anything and approves change requests.
--   service (app_service) the back end (the application role). Reads everything and
--                         writes users, assets and candles directly, but accounts,
--                         account history, transactions and fills only through the
--                         SECURITY DEFINER procedures in 05_procedures.sql (ADR 0012).
--   staff   (app_staff)   read only; every INSERT / UPDATE / DELETE goes through
--                         change_requests and runs only after an admin approves it.
--   compliance (app_compliance) reads everything, sets users' ID / phone verification
--                         state, freezes and unfreezes accounts (ADR 0019).

-- =====================================================================
-- Roles
-- =====================================================================

-- Roles belong to the whole server, not to this database, so they are only created
-- when missing. Passwords come from .env (passed into the container by docker-compose).
\getenv service_password T212_SERVICE_PASSWORD
\getenv staff_password   T212_STAFF_PASSWORD
\getenv compliance_password T212_COMPLIANCE_PASSWORD

SELECT format('CREATE ROLE %I NOLOGIN', name)
FROM unnest(ARRAY['app_admin', 'app_service', 'app_staff', 'app_compliance']) AS name
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = name)
\gexec

SELECT format('CREATE ROLE t212_service LOGIN PASSWORD %L IN ROLE app_service', :'service_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 't212_service')
\gexec

SELECT format('CREATE ROLE t212_staff LOGIN PASSWORD %L IN ROLE app_staff', :'staff_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 't212_staff')
\gexec

SELECT format('CREATE ROLE t212_compliance LOGIN PASSWORD %L IN ROLE app_compliance', :'compliance_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 't212_compliance')
\gexec

-- The user that runs these scripts (POSTGRES_USER) is the admin.
GRANT app_admin TO CURRENT_USER;

-- =====================================================================
-- Change requests
-- =====================================================================

-- row_key picks the row (e.g. {"account_id": 5}); new_values holds the columns to
-- write (e.g. {"currency": "GBP"}). INSERT has no key, DELETE has no values.
CREATE TABLE change_requests (
    request_id   INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    target_table VARCHAR(63) NOT NULL,
    row_key      JSONB,
    operation    VARCHAR(6)  NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE')),
    new_values   JSONB,
    reason       VARCHAR(255),
    requested_by VARCHAR(63) NOT NULL,
    requested_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    status       VARCHAR(8)  NOT NULL DEFAULT 'pending'
                 CHECK (status IN ('pending', 'approved', 'rejected')),
    reviewed_by  VARCHAR(63),
    reviewed_at  TIMESTAMPTZ,
    review_note  VARCHAR(255),
    CHECK ((operation = 'INSERT' AND row_key IS NULL     AND new_values IS NOT NULL)
        OR (operation = 'UPDATE' AND row_key IS NOT NULL AND new_values IS NOT NULL)
        OR (operation = 'DELETE' AND row_key IS NOT NULL AND new_values IS NULL)),
    CHECK ((status = 'pending') = (reviewed_by IS NULL AND reviewed_at IS NULL))
);

CREATE INDEX ix_change_requests_status ON change_requests (status);

-- Anyone allowed to call it can file a request. SECURITY DEFINER lets staff write to
-- change_requests through this procedure only, so they cannot fake status or reviewer.
-- session_user is the real login (current_user would be the procedure owner here).
CREATE PROCEDURE request_change(
    p_table      VARCHAR,
    p_row_key    JSONB,
    p_operation  VARCHAR,
    p_new_values JSONB   DEFAULT NULL,
    p_reason     VARCHAR DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    new_id INTEGER;
BEGIN
    IF p_table = 'change_requests'
       OR NOT EXISTS (SELECT 1 FROM pg_tables
                      WHERE schemaname = 'public' AND tablename = p_table) THEN
        RAISE EXCEPTION 'unknown table %', p_table;
    END IF;

    IF p_row_key IS NOT NULL
       AND (jsonb_typeof(p_row_key) <> 'object' OR p_row_key = '{}') THEN
        RAISE EXCEPTION 'row key must be a non-empty JSON object, e.g. {"account_id": 5}';
    END IF;

    IF p_new_values IS NOT NULL
       AND (jsonb_typeof(p_new_values) <> 'object' OR p_new_values = '{}') THEN
        RAISE EXCEPTION 'new values must be a non-empty JSON object, e.g. {"currency": "GBP"}';
    END IF;

    INSERT INTO change_requests (target_table, row_key, operation, new_values, reason, requested_by)
    VALUES (p_table, p_row_key, upper(p_operation), p_new_values, p_reason, session_user)
    RETURNING request_id INTO new_id;

    RAISE NOTICE 'change request % is waiting for admin approval', new_id;
END;
$$;

-- Runs the requested change with the admin's own rights, so every constraint and
-- trigger still applies (e.g. transactions stay immutable). If the change fails, the
-- whole call rolls back and the request stays pending.
CREATE PROCEDURE approve_change(p_request_id INTEGER, p_note VARCHAR DEFAULT NULL)
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
    req       change_requests%ROWTYPE;
    cols      TEXT;
    set_list  TEXT;
    key_match TEXT;
    affected  INTEGER;
BEGIN
    IF NOT pg_has_role(session_user, 'app_admin', 'MEMBER') THEN
        RAISE EXCEPTION 'only an admin can approve change requests';
    END IF;

    SELECT * INTO req FROM change_requests WHERE request_id = p_request_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'change request % does not exist', p_request_id;
    END IF;
    IF req.status <> 'pending' THEN
        RAISE EXCEPTION 'change request % is already %', p_request_id, req.status;
    END IF;

    -- Column names are quoted with %I; values are never pasted into the SQL. They are
    -- passed as JSON and turned into typed columns by jsonb_populate_record.
    SELECT string_agg(format('%I', k), ', '),
           string_agg(format('%1$I = v.%1$I', k), ', ')
    INTO cols, set_list
    FROM jsonb_object_keys(req.new_values) AS k;

    SELECT string_agg(format('t.%1$I = k.%1$I', k), ' AND ')
    INTO key_match
    FROM jsonb_object_keys(req.row_key) AS k;

    CASE req.operation
    WHEN 'INSERT' THEN
        EXECUTE format('INSERT INTO %1$I (%2$s) SELECT %2$s FROM jsonb_populate_record(NULL::%1$I, $1) v',
                       req.target_table, cols)
            USING req.new_values;
    WHEN 'UPDATE' THEN
        EXECUTE format('UPDATE %1$I t SET %2$s
                        FROM jsonb_populate_record(NULL::%1$I, $1) v,
                             jsonb_populate_record(NULL::%1$I, $2) k
                        WHERE %3$s',
                       req.target_table, set_list, key_match)
            USING req.new_values, req.row_key;
    WHEN 'DELETE' THEN
        EXECUTE format('DELETE FROM %1$I t USING jsonb_populate_record(NULL::%1$I, $1) k WHERE %2$s',
                       req.target_table, key_match)
            USING req.row_key;
    END CASE;

    GET DIAGNOSTICS affected = ROW_COUNT;
    IF req.operation <> 'INSERT' AND affected <> 1 THEN
        RAISE EXCEPTION 'change request % matches % rows, expected exactly 1',
            p_request_id, affected;
    END IF;

    UPDATE change_requests
    SET status = 'approved', reviewed_by = session_user, reviewed_at = now(), review_note = p_note
    WHERE request_id = p_request_id;

    RAISE NOTICE 'change request % approved and applied', p_request_id;
END;
$$;

CREATE PROCEDURE reject_change(p_request_id INTEGER, p_note VARCHAR DEFAULT NULL)
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
    IF NOT pg_has_role(session_user, 'app_admin', 'MEMBER') THEN
        RAISE EXCEPTION 'only an admin can reject change requests';
    END IF;

    UPDATE change_requests
    SET status = 'rejected', reviewed_by = session_user, reviewed_at = now(), review_note = p_note
    WHERE request_id = p_request_id AND status = 'pending';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'change request % does not exist or is not pending', p_request_id;
    END IF;

    RAISE NOTICE 'change request % rejected', p_request_id;
END;
$$;

-- =====================================================================
-- Privileges
-- =====================================================================

-- Only these roles may use schema public. A new database grants USAGE to PUBLIC (every
-- role); scripts/reset-db.sh recreates the schema without it. Revoking makes both builds equal,
-- and other roles (the reporting login, 08_dw_schema.sql) see nothing here.
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO app_admin, app_service, app_staff, app_compliance;

GRANT ALL ON ALL TABLES    IN SCHEMA public TO app_admin;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO app_admin;

GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app_service;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO app_service;
REVOKE INSERT, UPDATE, DELETE ON change_requests FROM app_service;

GRANT SELECT ON ALL TABLES IN SCHEMA public TO app_staff, app_compliance;

-- Tables created later (e.g. by future scripts) get the same rights.
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO app_admin;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_service;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO app_staff, app_compliance;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO app_admin;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT ON SEQUENCES TO app_service;

-- Procedures are executable by everyone by default; restrict them.
REVOKE EXECUTE ON PROCEDURE request_change(VARCHAR, JSONB, VARCHAR, JSONB, VARCHAR),
                            approve_change(INTEGER, VARCHAR),
                            reject_change(INTEGER, VARCHAR)
    FROM PUBLIC;
GRANT EXECUTE ON PROCEDURE request_change(VARCHAR, JSONB, VARCHAR, JSONB, VARCHAR)
    TO app_admin, app_service, app_staff, app_compliance;
GRANT EXECUTE ON PROCEDURE approve_change(INTEGER, VARCHAR),
                           reject_change(INTEGER, VARCHAR)
    TO app_admin;

-- =====================================================================
-- Lock-down: the application writes money and state only through procedures
-- =====================================================================

-- Direct writes would skip the row locks in the procedures (ADR 0011) and could, for
-- example, insert an account without its first history row. Triggers apply anyway.
REVOKE INSERT, UPDATE, DELETE, TRUNCATE
    ON accounts, account_state_history, transactions, transaction_matches
    FROM app_service;

-- The application registers users only through register_user (which requires an email
-- or a phone, ADR 0020) and edits them, but cannot make anyone the market maker,
-- change the id / registration time, or delete a user (deactivate, never delete).
REVOKE INSERT, UPDATE, DELETE ON users FROM app_service;
GRANT UPDATE (first_name, surname, email, phone, password_hash, id_document_number,
              street, city, postcode, id_verification_state_id, phone_verification_state_id)
    ON users TO app_service;

-- Functions are executable by everyone by default; procedures and the internal helper
-- are not.
REVOKE EXECUTE ON FUNCTION lock_account(INTEGER) FROM PUBLIC;
REVOKE EXECUTE ON PROCEDURE
    register_user(VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, TIMESTAMPTZ, INTEGER),
    create_account(INTEGER, VARCHAR, CHAR, TIMESTAMPTZ, INTEGER),
    change_account_state(INTEGER, VARCHAR, VARCHAR, TIMESTAMPTZ),
    close_account(INTEGER, VARCHAR, TIMESTAMPTZ),
    freeze_account(INTEGER, VARCHAR, TIMESTAMPTZ),
    unfreeze_account(INTEGER, VARCHAR, TIMESTAMPTZ),
    place_order(INTEGER, INTEGER, VARCHAR, DECIMAL, DECIMAL, TIMESTAMPTZ, INTEGER),
    deposit(INTEGER, DECIMAL, TIMESTAMPTZ, INTEGER),
    withdraw(INTEGER, DECIMAL, TIMESTAMPTZ, INTEGER),
    end_order(INTEGER, VARCHAR),
    cancel_order(INTEGER),
    reject_order(INTEGER),
    record_match(INTEGER, INTEGER, DECIMAL, DECIMAL, TIMESTAMPTZ, INTEGER),
    build_candles(INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, INTEGER)
    FROM PUBLIC;

-- change_account_state and end_order are internal: only close/freeze/unfreeze and
-- cancel/reject are granted, so their extra checks cannot be skipped.
GRANT EXECUTE ON PROCEDURE
    register_user(VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, TIMESTAMPTZ, INTEGER),
    create_account(INTEGER, VARCHAR, CHAR, TIMESTAMPTZ, INTEGER),
    close_account(INTEGER, VARCHAR, TIMESTAMPTZ),
    freeze_account(INTEGER, VARCHAR, TIMESTAMPTZ),
    unfreeze_account(INTEGER, VARCHAR, TIMESTAMPTZ),
    place_order(INTEGER, INTEGER, VARCHAR, DECIMAL, DECIMAL, TIMESTAMPTZ, INTEGER),
    deposit(INTEGER, DECIMAL, TIMESTAMPTZ, INTEGER),
    withdraw(INTEGER, DECIMAL, TIMESTAMPTZ, INTEGER),
    cancel_order(INTEGER),
    reject_order(INTEGER),
    record_match(INTEGER, INTEGER, DECIMAL, DECIMAL, TIMESTAMPTZ, INTEGER),
    build_candles(INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, INTEGER)
    TO app_admin, app_service;

-- =====================================================================
-- Compliance officers (ADR 0019)
-- =====================================================================

-- Check identity documents and phone numbers: only the two verification columns.
GRANT UPDATE (id_verification_state_id, phone_verification_state_id) ON users TO app_compliance;

-- Freeze and unfreeze accounts with a reason. Closing, trading and money stay with the
-- application; anything else goes through request_change like staff.
GRANT EXECUTE ON PROCEDURE
    freeze_account(INTEGER, VARCHAR, TIMESTAMPTZ),
    unfreeze_account(INTEGER, VARCHAR, TIMESTAMPTZ)
    TO app_compliance;
