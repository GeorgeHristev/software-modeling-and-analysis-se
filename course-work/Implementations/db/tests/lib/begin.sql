-- Trading 212 coursework database — test prelude
--
-- scripts/test-db.sh sends every test file as: lib/begin.sql + lib/fixture.sql + <file> + lib/end.sql
-- Everything runs in one transaction that is rolled back by lib/end.sql, so the
-- database (and its sample data) is unchanged.

\set ON_ERROR_STOP 1
SET client_min_messages = warning;
SET TimeZone = 'UTC';
BEGIN;

-- =====================================================================
-- Test helpers (in a throw-away schema, removed by the final ROLLBACK)
-- =====================================================================

CREATE SCHEMA tests;
GRANT USAGE ON SCHEMA tests TO PUBLIC;

CREATE TABLE tests.results (
    run_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    area   TEXT NOT NULL,
    test   TEXT NOT NULL,
    passed BOOLEAN NOT NULL,
    detail TEXT
);
GRANT SELECT, INSERT ON tests.results TO PUBLIC;

-- The statement must fail with an error message LIKE p_pattern.
CREATE FUNCTION tests.expect_error(p_area TEXT, p_test TEXT, p_sql TEXT, p_pattern TEXT)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO tests.results (area, test, passed, detail)
        VALUES (p_area, p_test, SQLERRM LIKE p_pattern, SQLERRM);
        RETURN;
    END;
    INSERT INTO tests.results (area, test, passed, detail)
    VALUES (p_area, p_test, false, 'no error was raised');
END;
$$;

-- The statement must succeed.
CREATE FUNCTION tests.expect_ok(p_area TEXT, p_test TEXT, p_sql TEXT)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO tests.results (area, test, passed, detail) VALUES (p_area, p_test, false, SQLERRM);
        RETURN;
    END;
    INSERT INTO tests.results (area, test, passed) VALUES (p_area, p_test, true);
END;
$$;

-- The query must return true.
CREATE FUNCTION tests.expect_true(p_area TEXT, p_test TEXT, p_sql TEXT)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    result BOOLEAN;
BEGIN
    BEGIN
        EXECUTE p_sql INTO result;
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO tests.results (area, test, passed, detail) VALUES (p_area, p_test, false, SQLERRM);
        RETURN;
    END;
    INSERT INTO tests.results (area, test, passed, detail)
    VALUES (p_area, p_test, coalesce(result, false), 'returned ' || coalesce(result::text, 'NULL'));
END;
$$;

-- The query lists rows that break a rule; it must return none.
CREATE FUNCTION tests.expect_none(p_area TEXT, p_test TEXT, p_sql TEXT)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    violations BIGINT;
BEGIN
    EXECUTE format('SELECT count(*) FROM (%s) AS v', p_sql) INTO violations;
    INSERT INTO tests.results (area, test, passed, detail)
    VALUES (p_area, p_test, violations = 0, violations || ' violating row(s)');
END;
$$;

\o /dev/null
