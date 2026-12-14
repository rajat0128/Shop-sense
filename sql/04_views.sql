/* =============================================================================
   ShopSense — File 04: Views and materialized views (the reporting layer)
   ============================================================================= */

SET search_path TO shopsense;

-- -----------------------------------------------------------------------------
-- vw_sales_lines: one row per sold item on a valid (not cancelled/returned)
-- order, with revenue, cost and profit precomputed. Most analytics build on it.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_sales_lines AS
SELECT o.order_id,
       o.order_date,
       o.customer_id,
       c.city,
       c.state,
       c.city_tier,
       oi.product_id,
       p.name                                   AS product_name,
       sub.name                                 AS subcategory,
       COALESCE(parent.name, sub.name)          AS category,
       oi.quantity,
       oi.discount_pct,
       oi.line_total                            AS revenue,
       oi.quantity * p.cost_price               AS cost,
       oi.line_total - oi.quantity * p.cost_price AS profit
FROM orders o
JOIN customers   c      ON c.customer_id   = o.customer_id
JOIN order_items oi     ON oi.order_id     = o.order_id
JOIN products    p      ON p.product_id    = oi.product_id
JOIN categories  sub    ON sub.category_id = p.category_id
LEFT JOIN categories parent ON parent.category_id = sub.parent_category_id
WHERE o.status NOT IN ('cancelled', 'returned');

-- -----------------------------------------------------------------------------
-- vw_customer_360: single-row profile per customer
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_customer_360 AS
SELECT c.customer_id,
       c.first_name || ' ' || c.last_name                          AS customer_name,
       c.city, c.city_tier, c.signup_date,
       COUNT(o.order_id) FILTER (WHERE o.status NOT IN ('cancelled','returned')) AS valid_orders,
       COUNT(o.order_id) FILTER (WHERE o.status = 'cancelled')                   AS cancelled_orders,
       COALESCE(SUM(o.total_amount) FILTER (WHERE o.status NOT IN ('cancelled','returned')), 0) AS lifetime_value,
       MIN(o.order_date)::date                                     AS first_order_date,
       MAX(o.order_date)::date                                     AS last_order_date,
       MODE() WITHIN GROUP (ORDER BY pay.method)                   AS preferred_payment
FROM customers c
LEFT JOIN orders   o   ON o.customer_id = c.customer_id
LEFT JOIN payments pay ON pay.order_id  = o.order_id
GROUP BY c.customer_id;

-- -----------------------------------------------------------------------------
-- vw_product_performance: sales + ratings + margin per product
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_product_performance AS
WITH sales AS (
    SELECT product_id, SUM(quantity) AS units_sold, SUM(revenue) AS revenue, SUM(profit) AS profit
    FROM vw_sales_lines GROUP BY product_id
), ratings AS (
    SELECT product_id, ROUND(AVG(rating), 2) AS avg_rating, COUNT(*) AS review_count
    FROM reviews GROUP BY product_id
)
SELECT p.product_id, p.sku, p.name, sub.name AS subcategory, p.unit_price,
       COALESCE(s.units_sold, 0) AS units_sold,
       COALESCE(s.revenue, 0)    AS revenue,
       COALESCE(s.profit, 0)     AS profit,
       ROUND(100 * s.profit / NULLIF(s.revenue, 0), 1) AS margin_pct,
       r.avg_rating, COALESCE(r.review_count, 0) AS review_count,
       i.quantity_on_hand
FROM products p
JOIN categories sub   ON sub.category_id = p.category_id
LEFT JOIN sales   s   ON s.product_id = p.product_id
LEFT JOIN ratings r   ON r.product_id = p.product_id
LEFT JOIN inventory i ON i.product_id = p.product_id;

-- -----------------------------------------------------------------------------
-- vw_low_stock: items below reorder level OR with < 30 days of cover,
-- based on the last 90 days' sales velocity
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_low_stock AS
WITH velocity AS (
    SELECT product_id, SUM(quantity) / 90.0 AS avg_daily_units
    FROM vw_sales_lines
    WHERE order_date >= (SELECT MAX(order_date) FROM orders) - INTERVAL '90 days'
    GROUP BY product_id
)
SELECT p.product_id, p.sku, p.name,
       i.quantity_on_hand, i.reorder_level,
       ROUND(v.avg_daily_units, 2)                                     AS avg_daily_units,
       ROUND(i.quantity_on_hand / NULLIF(v.avg_daily_units, 0), 1)     AS days_of_cover,
       CEIL(GREATEST(0, v.avg_daily_units * 45 - i.quantity_on_hand))  AS suggested_reorder_qty
FROM inventory i
JOIN products p      ON p.product_id = i.product_id
LEFT JOIN velocity v ON v.product_id = i.product_id
WHERE p.is_active
  AND (i.quantity_on_hand <= i.reorder_level
       OR i.quantity_on_hand / NULLIF(v.avg_daily_units, 0) < 30);

-- -----------------------------------------------------------------------------
-- mv_monthly_category_sales: pre-aggregated for dashboards.
-- The unique index allows REFRESH MATERIALIZED VIEW CONCURRENTLY,
-- so dashboards keep reading while it refreshes.
-- -----------------------------------------------------------------------------
DROP MATERIALIZED VIEW IF EXISTS mv_monthly_category_sales;
CREATE MATERIALIZED VIEW mv_monthly_category_sales AS
SELECT date_trunc('month', order_date)::date AS month,
       category,
       COUNT(DISTINCT order_id)    AS orders,
       COUNT(DISTINCT customer_id) AS customers,
       SUM(quantity)               AS units,
       SUM(revenue)                AS revenue,
       SUM(profit)                 AS profit
FROM vw_sales_lines
GROUP BY 1, 2;

CREATE UNIQUE INDEX ux_mv_monthly_category_sales ON mv_monthly_category_sales (month, category);

-- To refresh later without blocking readers:
-- REFRESH MATERIALIZED VIEW CONCURRENTLY mv_monthly_category_sales;
