-- Report: one line per test, then the totals. Fails (non-zero psql exit) if any test
-- failed. The ROLLBACK removes everything the tests wrote, including the tests schema.

\o
\pset footer off
SELECT area, test,
       CASE WHEN passed THEN 'PASS' ELSE 'FAIL' END AS result,
       CASE WHEN NOT passed THEN detail END AS detail
FROM tests.results ORDER BY run_at;

SELECT count(*) FILTER (WHERE passed) AS passed, count(*) FILTER (WHERE NOT passed) AS failed
FROM tests.results;

DO $$
DECLARE
    failed BIGINT := (SELECT count(*) FROM tests.results WHERE NOT passed);
BEGIN
    IF failed > 0 THEN
        RAISE EXCEPTION '% test(s) failed', failed;
    END IF;
END;
$$;

ROLLBACK;
