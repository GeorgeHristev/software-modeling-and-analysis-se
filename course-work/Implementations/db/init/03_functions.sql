-- Trading 212 coursework database — functions (PostgreSQL 17)
--
-- Values that are derived, never stored (ADR 0003, 0004): account state, balance,
-- holdings and the amounts reserved by open orders. Triggers and procedures use them,
-- and so can reports.
--
-- All are STABLE: inside one statement they see one snapshot. A trigger that calls them
-- therefore sees every row committed before its statement started, which is what makes
-- the row lock in the procedures enough to stop double spending (ADR 0011).
--
-- Money: a fill moves round(quantity * price, 2) of cash, so balances always have two
-- decimals and can be withdrawn to exactly 0.

-- Newest account_state_history row's state name ('ACTIVE', 'FROZEN', 'CLOSED'),
-- or NULL if the account has no history yet.
CREATE FUNCTION get_current_account_state(p_account_id INTEGER) RETURNS VARCHAR
LANGUAGE sql STABLE AS $$
    SELECT s.name
    FROM account_state_history h
    JOIN account_states s USING (account_state_id)
    WHERE h.account_id = p_account_id
    ORDER BY h.changed_at DESC
    LIMIT 1;
$$;

-- Completed deposits - completed withdrawals + cash from sell fills - cash for buy fills.
CREATE FUNCTION get_balance(p_account_id INTEGER) RETURNS DECIMAL(18,2)
LANGUAGE sql STABLE AS $$
    SELECT (SELECT coalesce(sum(CASE t.transaction_type WHEN 'DEPOSIT' THEN t.amount ELSE -t.amount END), 0)
            FROM transactions t
            JOIN transaction_states ts USING (transaction_state_id)
            WHERE t.account_id = p_account_id
              AND t.transaction_type IN ('DEPOSIT', 'WITHDRAW')
              AND ts.name = 'FILLED')
         + (SELECT coalesce(sum(round(m.quantity * m.price, 2)), 0)
            FROM transactions t
            JOIN transaction_matches m ON m.sell_transaction_id = t.transaction_id
            WHERE t.account_id = p_account_id)
         - (SELECT coalesce(sum(round(m.quantity * m.price, 2)), 0)
            FROM transactions t
            JOIN transaction_matches m ON m.buy_transaction_id = t.transaction_id
            WHERE t.account_id = p_account_id);
$$;

-- Quantity of an order that is not filled yet (number_of_assets - sum of its fills).
-- NULL for deposits and withdrawals.
CREATE FUNCTION get_remaining_quantity(p_transaction_id INTEGER) RETURNS DECIMAL(18,6)
LANGUAGE sql STABLE AS $$
    SELECT t.number_of_assets
         - coalesce((SELECT sum(m.quantity)
                     FROM transaction_matches m
                     WHERE p_transaction_id IN (m.buy_transaction_id, m.sell_transaction_id)), 0)
    FROM transactions t
    WHERE t.transaction_id = p_transaction_id;
$$;

-- Money held back by the account's open BUY orders: remaining quantity x limit price.
CREATE FUNCTION get_reserved_balance(p_account_id INTEGER) RETURNS DECIMAL(18,2)
LANGUAGE sql STABLE AS $$
    SELECT coalesce(sum(round(get_remaining_quantity(t.transaction_id) * t.limit_price, 2)), 0)
    FROM transactions t
    JOIN transaction_states ts USING (transaction_state_id)
    WHERE t.account_id = p_account_id
      AND t.transaction_type = 'BUY'
      AND ts.name IN ('PENDING', 'PARTIALLY_FILLED');
$$;

-- Money the account can still spend or withdraw.
CREATE FUNCTION get_available_balance(p_account_id INTEGER) RETURNS DECIMAL(18,2)
LANGUAGE sql STABLE AS $$
    SELECT get_balance(p_account_id) - get_reserved_balance(p_account_id);
$$;

-- Shares (fractional) of one asset the account owns: bought - sold, from fills.
CREATE FUNCTION get_holdings(p_account_id INTEGER, p_asset_id INTEGER) RETURNS DECIMAL(18,6)
LANGUAGE sql STABLE AS $$
    SELECT coalesce(sum(CASE WHEN m.buy_transaction_id = t.transaction_id
                             THEN m.quantity ELSE -m.quantity END), 0)
    FROM transactions t
    JOIN transaction_matches m ON t.transaction_id IN (m.buy_transaction_id, m.sell_transaction_id)
    WHERE t.account_id = p_account_id
      AND t.asset_id = p_asset_id;
$$;

-- Shares the account can still sell: holdings - remaining quantity of open SELL orders.
CREATE FUNCTION get_available_holdings(p_account_id INTEGER, p_asset_id INTEGER) RETURNS DECIMAL(18,6)
LANGUAGE sql STABLE AS $$
    SELECT get_holdings(p_account_id, p_asset_id)
         - coalesce((SELECT sum(get_remaining_quantity(t.transaction_id))
                     FROM transactions t
                     JOIN transaction_states ts USING (transaction_state_id)
                     WHERE t.account_id = p_account_id
                       AND t.asset_id = p_asset_id
                       AND t.transaction_type = 'SELL'
                       AND ts.name IN ('PENDING', 'PARTIALLY_FILLED')), 0);
$$;

-- Start of the candle that contains p_ts, for an interval of p_count x p_unit (UTC).
-- MINUTE / HOUR / DAY / WEEK use fixed-length buckets counted from Monday 2000-01-03
-- (so weeks start on Monday). MONTH uses calendar months: 3 x MONTH gives quarters
-- starting in January, April, July and October.
CREATE FUNCTION candle_bucket_start(p_ts TIMESTAMPTZ, p_unit VARCHAR, p_count INTEGER)
RETURNS TIMESTAMPTZ
LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE upper(p_unit)
        WHEN 'MINUTE' THEN date_bin(make_interval(mins  => p_count), p_ts, timestamptz '2000-01-03 00:00+00')
        WHEN 'HOUR'   THEN date_bin(make_interval(hours => p_count), p_ts, timestamptz '2000-01-03 00:00+00')
        WHEN 'DAY'    THEN date_bin(make_interval(days  => p_count), p_ts, timestamptz '2000-01-03 00:00+00')
        WHEN 'WEEK'   THEN date_bin(make_interval(weeks => p_count), p_ts, timestamptz '2000-01-03 00:00+00')
        WHEN 'MONTH'  THEN
            (date_trunc('month', p_ts AT TIME ZONE 'UTC')
             - make_interval(months => ((extract(year  FROM p_ts AT TIME ZONE 'UTC')::int * 12
                                       + extract(month FROM p_ts AT TIME ZONE 'UTC')::int - 1) % p_count)))
            AT TIME ZONE 'UTC'
    END;
$$;
