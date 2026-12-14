/* =============================================================================
   ShopSense — File 03: Business logic inside the database
   PL/pgSQL functions, triggers and a transactional stored procedure.
   ============================================================================= */

SET search_path TO shopsense;

-- =============================================================================
-- 1. Generic JSONB audit trigger
--    Records the before/after image of any audited row. TG_ARGV[0] = PK column.
-- =============================================================================
CREATE OR REPLACE FUNCTION fn_audit_row()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO audit_log (table_name, operation, row_pk, old_data, new_data)
    VALUES (TG_TABLE_NAME,
            TG_OP,
            COALESCE(to_jsonb(NEW), to_jsonb(OLD)) ->> TG_ARGV[0],
            CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END,
            CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END);
    RETURN COALESCE(NEW, OLD);
END $$;

-- Price / catalogue changes
CREATE TRIGGER trg_products_audit
AFTER UPDATE OF unit_price, cost_price, is_active ON products
FOR EACH ROW WHEN (OLD.* IS DISTINCT FROM NEW.*)
EXECUTE FUNCTION fn_audit_row('product_id');

-- Order status changes
CREATE TRIGGER trg_orders_audit
AFTER UPDATE OF status ON orders
FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION fn_audit_row('order_id');


-- =============================================================================
-- 2. Stock reservation: block overselling
--    A single conditional UPDATE both checks and decrements stock. It takes a
--    row lock, so two concurrent orders can never sell the same last unit.
-- =============================================================================
CREATE OR REPLACE FUNCTION fn_reserve_stock()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    UPDATE inventory
    SET    quantity_on_hand = quantity_on_hand - NEW.quantity
    WHERE  product_id = NEW.product_id
      AND  quantity_on_hand >= NEW.quantity;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Insufficient stock for product_id % (requested %)',
                        NEW.product_id, NEW.quantity
              USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_order_items_reserve_stock
BEFORE INSERT ON order_items
FOR EACH ROW EXECUTE FUNCTION fn_reserve_stock();


-- =============================================================================
-- 3. Keep orders.total_amount in sync with its line items
-- =============================================================================
CREATE OR REPLACE FUNCTION fn_recalc_order_total()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    v_order_id INT := COALESCE(NEW.order_id, OLD.order_id);
BEGIN
    UPDATE orders
    SET    total_amount = (SELECT COALESCE(SUM(line_total), 0)
                           FROM order_items WHERE order_id = v_order_id)
    WHERE  order_id = v_order_id;
    RETURN NULL;   -- AFTER trigger: return value ignored
END $$;

CREATE TRIGGER trg_order_items_total
AFTER INSERT OR UPDATE OR DELETE ON order_items
FOR EACH ROW EXECUTE FUNCTION fn_recalc_order_total();


-- =============================================================================
-- 4. Order status state machine
--    pending -> shipped | cancelled
--    shipped -> delivered
--    delivered -> returned
--    Cancelling a pending order puts its stock back.
-- =============================================================================
CREATE OR REPLACE FUNCTION fn_validate_status_change()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status = NEW.status THEN
        RETURN NEW;
    END IF;

    IF NOT (   (OLD.status = 'pending'   AND NEW.status IN ('shipped', 'cancelled'))
            OR (OLD.status = 'shipped'   AND NEW.status = 'delivered')
            OR (OLD.status = 'delivered' AND NEW.status = 'returned')) THEN
        RAISE EXCEPTION 'Invalid status change for order %: % -> %',
                        OLD.order_id, OLD.status, NEW.status;
    END IF;

    IF NEW.status = 'cancelled' THEN
        UPDATE inventory i
        SET    quantity_on_hand = i.quantity_on_hand + oi.quantity
        FROM   order_items oi
        WHERE  oi.order_id = NEW.order_id
          AND  i.product_id = oi.product_id;

        UPDATE payments
        SET    status = CASE WHEN method = 'COD' THEN 'failed' ELSE 'refunded' END::payment_status
        WHERE  order_id = NEW.order_id;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_orders_status_rules
BEFORE UPDATE OF status ON orders
FOR EACH ROW EXECUTE FUNCTION fn_validate_status_change();


-- =============================================================================
-- 5. Touch inventory.updated_at on every change
-- =============================================================================
CREATE OR REPLACE FUNCTION fn_touch_updated_at()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END $$;

CREATE TRIGGER trg_inventory_touch
BEFORE UPDATE ON inventory
FOR EACH ROW EXECUTE FUNCTION fn_touch_updated_at();


-- =============================================================================
-- 6. sp_place_order — places an order atomically
--    Inserts order + items + payment in one transaction. If any step fails
--    (unknown customer, inactive product, not enough stock) everything is
--    rolled back and nothing is half-written.
--
--    CALL sp_place_order(42, '[{"product_id": 5, "quantity": 2},
--                              {"product_id": 17, "quantity": 1, "discount_pct": 10}]', 'UPI');
-- =============================================================================
CREATE OR REPLACE PROCEDURE sp_place_order(
    p_customer_id INT,
    p_items       JSONB,
    p_method      payment_method,
    INOUT p_order_id INT DEFAULT NULL
)
LANGUAGE plpgsql AS $$
DECLARE
    v_city   VARCHAR(60);
    v_rows   INT;
BEGIN
    SELECT city INTO v_city FROM customers WHERE customer_id = p_customer_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Customer % does not exist', p_customer_id;
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Order must contain at least one item';
    END IF;

    INSERT INTO orders (customer_id, order_date, status, shipping_city)
    VALUES (p_customer_id, now(), 'pending', v_city)
    RETURNING order_id INTO p_order_id;

    -- price is always taken from the catalogue, never trusted from the client
    INSERT INTO order_items (order_id, product_id, quantity, unit_price, discount_pct)
    SELECT p_order_id, i.product_id, i.quantity, p.unit_price, COALESCE(i.discount_pct, 0)
    FROM   jsonb_to_recordset(p_items) AS i(product_id INT, quantity INT, discount_pct NUMERIC)
    JOIN   products p ON p.product_id = i.product_id AND p.is_active;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> jsonb_array_length(p_items) THEN
        RAISE EXCEPTION 'Order contains unknown, inactive or duplicate products';
    END IF;

    INSERT INTO payments (order_id, method, amount, status, paid_at)
    SELECT order_id, p_method, total_amount,
           CASE WHEN p_method = 'COD' THEN 'pending' ELSE 'completed' END::payment_status,
           CASE WHEN p_method = 'COD' THEN NULL ELSE now() END
    FROM   orders WHERE order_id = p_order_id;
END $$;


-- =============================================================================
-- 7. Reusable analytic functions
-- =============================================================================

-- Customer lifetime value snapshot
CREATE OR REPLACE FUNCTION fn_customer_ltv(p_customer_id INT)
RETURNS TABLE (customer_id INT, total_orders BIGINT, lifetime_value NUMERIC,
               avg_order_value NUMERIC, first_order DATE, last_order DATE,
               tenure_days INT)
LANGUAGE sql STABLE AS $$
    SELECT o.customer_id,
           COUNT(*),
           SUM(o.total_amount),
           ROUND(AVG(o.total_amount), 2),
           MIN(o.order_date)::date,
           MAX(o.order_date)::date,
           (MAX(o.order_date)::date - MIN(o.order_date)::date)
    FROM   orders o
    WHERE  o.customer_id = p_customer_id
      AND  o.status NOT IN ('cancelled', 'returned')
    GROUP  BY o.customer_id;
$$;

-- Category sales report for any date range
CREATE OR REPLACE FUNCTION fn_category_sales(p_from DATE, p_to DATE)
RETURNS TABLE (category TEXT, orders BIGINT, units BIGINT,
               revenue NUMERIC, gross_profit NUMERIC, margin_pct NUMERIC)
LANGUAGE sql STABLE AS $$
    SELECT parent.name,
           COUNT(DISTINCT o.order_id),
           SUM(oi.quantity),
           SUM(oi.line_total),
           SUM(oi.line_total - oi.quantity * p.cost_price),
           ROUND(100 * SUM(oi.line_total - oi.quantity * p.cost_price) / NULLIF(SUM(oi.line_total), 0), 1)
    FROM   orders o
    JOIN   order_items oi ON oi.order_id = o.order_id
    JOIN   products p     ON p.product_id = oi.product_id
    JOIN   categories sub ON sub.category_id = p.category_id
    JOIN   categories parent ON parent.category_id = COALESCE(sub.parent_category_id, sub.category_id)
    WHERE  o.order_date >= p_from AND o.order_date < p_to + 1
      AND  o.status NOT IN ('cancelled', 'returned')
    GROUP  BY parent.name
    ORDER  BY 4 DESC;
$$;
