/* =============================================================================
   ShopSense — File 08: Tests for triggers and the stored procedure
   Everything runs inside a transaction that is ROLLED BACK at the end,
   so the dataset is left untouched. Failures are caught and reported.
   ============================================================================= */

SET search_path TO shopsense;
BEGIN;

DO $$
DECLARE
    v_order_id   INT;
    v_stock_pre  INT;
    v_stock_post INT;
    v_total      NUMERIC;
    v_expected   NUMERIC;
    v_audits     INT;
    v_dummy      INT;   -- receives the INOUT order id in failure tests
BEGIN
    -- give product 10 a known stock level
    UPDATE inventory SET quantity_on_hand = 5 WHERE product_id = 10;

    ---------------------------------------------------------------------------
    -- Test 1: happy path — order placed, stock reduced, total computed
    ---------------------------------------------------------------------------
    SELECT quantity_on_hand INTO v_stock_pre FROM inventory WHERE product_id = 10;

    CALL sp_place_order(25, '[{"product_id": 10, "quantity": 2},
                              {"product_id": 50, "quantity": 1, "discount_pct": 10}]', 'UPI', v_order_id);

    SELECT quantity_on_hand INTO v_stock_post FROM inventory WHERE product_id = 10;
    SELECT total_amount INTO v_total FROM orders WHERE order_id = v_order_id;
    SELECT ROUND(2 * (SELECT unit_price FROM products WHERE product_id = 10)
               + 0.9 * (SELECT unit_price FROM products WHERE product_id = 50), 2) INTO v_expected;

    ASSERT v_stock_post = v_stock_pre - 2, 'stock was not reduced';
    ASSERT v_total = v_expected, format('order total %s, expected %s', v_total, v_expected);
    ASSERT (SELECT amount FROM payments WHERE order_id = v_order_id) = v_expected, 'payment amount wrong';
    RAISE NOTICE 'PASS  1. order % placed; stock % -> %; total = %', v_order_id, v_stock_pre, v_stock_post, v_total;

    ---------------------------------------------------------------------------
    -- Test 2: overselling is blocked and the whole order rolls back
    ---------------------------------------------------------------------------
    BEGIN
        CALL sp_place_order(25, '[{"product_id": 50, "quantity": 1},
                                  {"product_id": 10, "quantity": 9}]', 'UPI', v_dummy);
        RAISE EXCEPTION 'FAIL  2. oversell was allowed';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'PASS  2. oversell blocked: %', SQLERRM;
    END;

    ---------------------------------------------------------------------------
    -- Test 3: illegal status change is rejected (pending -> delivered)
    ---------------------------------------------------------------------------
    BEGIN
        UPDATE orders SET status = 'delivered' WHERE order_id = v_order_id;
        RAISE EXCEPTION 'FAIL  3. illegal status change allowed';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
        RAISE NOTICE 'PASS  3. %', SQLERRM;
    END;

    ---------------------------------------------------------------------------
    -- Test 4: cancelling restores stock, refunds payment, writes audit row
    ---------------------------------------------------------------------------
    UPDATE orders SET status = 'cancelled' WHERE order_id = v_order_id;

    ASSERT (SELECT quantity_on_hand FROM inventory WHERE product_id = 10) = v_stock_pre, 'stock not restored';
    ASSERT (SELECT status FROM payments WHERE order_id = v_order_id) = 'refunded', 'payment not refunded';
    SELECT COUNT(*) INTO v_audits FROM audit_log
    WHERE table_name = 'orders' AND row_pk = v_order_id::text
      AND old_data ->> 'status' = 'pending' AND new_data ->> 'status' = 'cancelled';
    ASSERT v_audits = 1, 'audit row missing';
    RAISE NOTICE 'PASS  4. cancel restored stock, refunded payment, audit logged';

    ---------------------------------------------------------------------------
    -- Test 5: price change is audited with before/after values
    ---------------------------------------------------------------------------
    UPDATE products SET unit_price = unit_price * 1.10 WHERE product_id = 10;
    ASSERT EXISTS (SELECT 1 FROM audit_log
                   WHERE table_name = 'products' AND row_pk = '10'
                     AND (new_data ->> 'unit_price')::numeric > (old_data ->> 'unit_price')::numeric),
           'price change not audited';
    RAISE NOTICE 'PASS  5. price change captured in audit_log';

    ---------------------------------------------------------------------------
    -- Test 6: constraints reject bad data
    ---------------------------------------------------------------------------
    BEGIN
        INSERT INTO reviews (product_id, customer_id, rating, review_date) VALUES (10, 25, 7, CURRENT_DATE);
        RAISE EXCEPTION 'FAIL  6. rating 7 accepted';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'PASS  6. CHECK constraint rejected rating = 7';
    END;

    ---------------------------------------------------------------------------
    -- Test 7: unknown customer is rejected
    ---------------------------------------------------------------------------
    BEGIN
        CALL sp_place_order(999999, '[{"product_id": 10, "quantity": 1}]', 'COD', v_dummy);
        RAISE EXCEPTION 'FAIL  7. unknown customer accepted';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
        RAISE NOTICE 'PASS  7. %', SQLERRM;
    END;

    RAISE NOTICE 'All trigger / procedure tests passed.';
END $$;

ROLLBACK;
