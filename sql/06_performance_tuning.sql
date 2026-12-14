/* =============================================================================
   ShopSense — File 06: Query performance tuning
   Each section runs EXPLAIN ANALYZE before and after adding an index chosen
   for that specific access pattern. Compare plan type and execution time.
   (Re-runnable: indexes are dropped first.)
   ============================================================================= */

SET search_path TO shopsense;
DROP INDEX IF EXISTS idx_orders_customer_date, idx_orders_open_partial,
                     idx_customers_email_lower, idx_order_items_product_covering;
-- restore the baseline FK indexes from 01_schema.sql (in case this file was run before)
CREATE INDEX IF NOT EXISTS idx_orders_customer     ON orders (customer_id);
CREATE INDEX IF NOT EXISTS idx_order_items_product ON order_items (product_id);
ANALYZE;

-- =============================================================================
-- Case 1: "My Orders" page — latest 10 orders for a customer
-- Problem : index on customer_id finds the rows, but they must then be sorted.
-- Fix     : composite index (customer_id, order_date DESC) returns rows already
--           in the right order, so the scan stops after 10 rows.
-- =============================================================================
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT order_id, order_date, status, total_amount
FROM orders WHERE customer_id = 633
ORDER BY order_date DESC LIMIT 10;

CREATE INDEX idx_orders_customer_date ON orders (customer_id, order_date DESC);

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT order_id, order_date, status, total_amount
FROM orders WHERE customer_id = 633
ORDER BY order_date DESC LIMIT 10;

-- The composite index also covers lookups on customer_id alone,
-- so the single-column index is now redundant.
DROP INDEX IF EXISTS idx_orders_customer;


-- =============================================================================
-- Case 2: Operations dashboard — open orders older than 2 days
-- Problem : only ~2% of orders are open, yet the planner scans the whole table.
-- Fix     : PARTIAL index containing only open orders: tiny and always hot.
-- =============================================================================
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT order_id, customer_id, order_date, status
FROM orders
WHERE status IN ('pending', 'shipped')
  AND order_date < TIMESTAMP '2025-12-29';

CREATE INDEX idx_orders_open_partial ON orders (order_date)
WHERE status IN ('pending', 'shipped');

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT order_id, customer_id, order_date, status
FROM orders
WHERE status IN ('pending', 'shipped')
  AND order_date < TIMESTAMP '2025-12-29';

SELECT pg_size_pretty(pg_relation_size('idx_orders_open_partial')) AS partial_index_size,
       pg_size_pretty(pg_relation_size('idx_orders_order_date'))   AS full_index_size;


-- =============================================================================
-- Case 3: Case-insensitive login lookup
-- Problem : WHERE lower(email) = ... cannot use the UNIQUE index on email.
-- Fix     : EXPRESSION index on lower(email).
-- =============================================================================
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT customer_id, first_name FROM customers
WHERE lower(email) = lower('Kabir.Pillai666@Outlook.com');

CREATE INDEX idx_customers_email_lower ON customers (lower(email));

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT customer_id, first_name FROM customers
WHERE lower(email) = lower('Kabir.Pillai666@Outlook.com');


-- =============================================================================
-- Case 4: Product sales lookup
-- Problem : bitmap heap scan has to visit table pages for quantity/line_total.
-- Fix     : COVERING index with INCLUDE so the query is answered from the index
--           alone (Index Only Scan, Heap Fetches: 0 after VACUUM).
-- =============================================================================
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT SUM(quantity) AS units, SUM(line_total) AS revenue
FROM order_items WHERE product_id = 42;

CREATE INDEX idx_order_items_product_covering
    ON order_items (product_id) INCLUDE (quantity, line_total);
DROP INDEX IF EXISTS idx_order_items_product;      -- superseded
VACUUM ANALYZE order_items;                        -- sets the visibility map

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT SUM(quantity) AS units, SUM(line_total) AS revenue
FROM order_items WHERE product_id = 42;


-- =============================================================================
-- Case 5: Dashboard query — live view vs materialized view
-- =============================================================================
EXPLAIN (ANALYZE, COSTS OFF)
SELECT date_trunc('month', order_date) AS month, category, SUM(revenue)
FROM vw_sales_lines
WHERE order_date >= DATE '2025-01-01'
GROUP BY 1, 2;

EXPLAIN (ANALYZE, COSTS OFF)
SELECT month, category, revenue
FROM mv_monthly_category_sales
WHERE month >= DATE '2025-01-01';
