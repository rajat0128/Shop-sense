/* =============================================================================
   ShopSense — File 05: Business analytics queries
   Each query answers a real business question. Techniques used are listed so
   you can point to them in interviews.
   "Revenue" = line totals on orders that were not cancelled or returned.
   ============================================================================= */

SET search_path TO shopsense;


/* -----------------------------------------------------------------------------
   Q1. How is revenue trending month over month and year over year?
   Techniques: CTE, DATE_TRUNC, LAG() window function, named WINDOW clause
----------------------------------------------------------------------------- */
WITH monthly AS (
    SELECT date_trunc('month', order_date)::date AS month,
           SUM(revenue)                          AS revenue,
           COUNT(DISTINCT order_id)              AS orders
    FROM vw_sales_lines
    GROUP BY 1
)
SELECT month,
       ROUND(revenue / 1e5, 2)                                                AS revenue_lakh,
       orders,
       ROUND(revenue / orders, 0)                                             AS avg_order_value,
       ROUND(100 * (revenue / LAG(revenue)     OVER w - 1), 1)                AS mom_growth_pct,
       ROUND(100 * (revenue / LAG(revenue, 12) OVER w - 1), 1)                AS yoy_growth_pct
FROM monthly
WINDOW w AS (ORDER BY month)
ORDER BY month;


/* -----------------------------------------------------------------------------
   Q2. Year-to-date running revenue and a 3-month moving average
   Techniques: window frames (ROWS BETWEEN), PARTITION BY
----------------------------------------------------------------------------- */
WITH monthly AS (
    SELECT date_trunc('month', order_date)::date AS month, SUM(revenue) AS revenue
    FROM vw_sales_lines GROUP BY 1
)
SELECT month,
       ROUND(revenue / 1e5, 2) AS revenue_lakh,
       ROUND(SUM(revenue) OVER (PARTITION BY EXTRACT(YEAR FROM month) ORDER BY month) / 1e5, 2)
                               AS ytd_revenue_lakh,
       ROUND(AVG(revenue) OVER (ORDER BY month ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) / 1e5, 2)
                               AS moving_avg_3m_lakh
FROM monthly
ORDER BY month;


/* -----------------------------------------------------------------------------
   Q3. Top 3 products in every category, and their share of category revenue
   Techniques: DENSE_RANK() with PARTITION BY, ratio-to-total with SUM() OVER
----------------------------------------------------------------------------- */
WITH product_rev AS (
    SELECT category, product_name, SUM(revenue) AS revenue, SUM(quantity) AS units
    FROM vw_sales_lines
    GROUP BY category, product_name
), ranked AS (
    SELECT *,
           DENSE_RANK() OVER (PARTITION BY category ORDER BY revenue DESC)  AS rnk,
           100 * revenue / SUM(revenue) OVER (PARTITION BY category)        AS share_pct
    FROM product_rev
)
SELECT category, rnk, product_name, units,
       ROUND(revenue / 1e5, 2) AS revenue_lakh,
       ROUND(share_pct, 1)     AS share_of_category_pct
FROM ranked
WHERE rnk <= 3
ORDER BY category, rnk;


/* -----------------------------------------------------------------------------
   Q4. Pareto check: what % of products generate 80% of revenue?
   Techniques: cumulative SUM() window, conditional aggregation with FILTER
----------------------------------------------------------------------------- */
WITH product_rev AS (
    SELECT product_id, SUM(revenue) AS revenue FROM vw_sales_lines GROUP BY product_id
), cumulative AS (
    SELECT product_id, revenue,
           SUM(revenue) OVER (ORDER BY revenue DESC ROWS UNBOUNDED PRECEDING)
             / SUM(revenue) OVER () AS cum_share
    FROM product_rev
)
SELECT COUNT(*)                                          AS total_products,
       COUNT(*) FILTER (WHERE cum_share <= 0.80)         AS products_for_80pct_revenue,
       ROUND(100.0 * COUNT(*) FILTER (WHERE cum_share <= 0.80) / COUNT(*), 1)
                                                         AS pct_of_catalogue
FROM cumulative;


/* -----------------------------------------------------------------------------
   Q5. RFM customer segmentation (Recency, Frequency, Monetary)
   Techniques: NTILE() scoring, multi-step CTE pipeline, CASE-based segmentation
----------------------------------------------------------------------------- */
WITH as_of AS (
    SELECT MAX(order_date)::date + 1 AS ref_date FROM orders
), base AS (
    SELECT o.customer_id,
           (SELECT ref_date FROM as_of) - MAX(o.order_date)::date AS recency_days,
           COUNT(*)                                               AS frequency,
           SUM(o.total_amount)                                    AS monetary
    FROM orders o
    WHERE o.status NOT IN ('cancelled', 'returned')
    GROUP BY o.customer_id
), scored AS (
    SELECT *,
           NTILE(5) OVER (ORDER BY recency_days DESC) AS r_score,   -- recent  -> 5
           NTILE(5) OVER (ORDER BY frequency)         AS f_score,   -- frequent -> 5
           NTILE(5) OVER (ORDER BY monetary)          AS m_score    -- big spender -> 5
    FROM base
), segmented AS (
    SELECT *,
           CASE
               WHEN r_score >= 4 AND f_score >= 4                 THEN 'Champions'
               WHEN r_score >= 3 AND f_score >= 3                 THEN 'Loyal Customers'
               WHEN r_score >= 4 AND f_score <= 2                 THEN 'New / Promising'
               WHEN r_score <= 2 AND f_score >= 3                 THEN 'At Risk'
               WHEN r_score <= 2 AND f_score <= 2                 THEN 'Hibernating'
               ELSE 'Needs Attention'
           END AS segment
    FROM scored
)
SELECT segment,
       COUNT(*)                                                       AS customers,
       ROUND(AVG(recency_days))                                       AS avg_recency_days,
       ROUND(AVG(frequency), 1)                                       AS avg_orders,
       ROUND(SUM(monetary) / 1e5, 1)                                  AS revenue_lakh,
       ROUND(100 * SUM(monetary) / SUM(SUM(monetary)) OVER (), 1)     AS revenue_share_pct
FROM segmented
GROUP BY segment
ORDER BY revenue_lakh DESC;


/* -----------------------------------------------------------------------------
   Q6. Monthly cohort retention (2024 cohorts): what % of customers come back
       1, 2, 3, 6 and 12 months after their first purchase?
   Techniques: cohort analysis, AGE()-based month diff, pivot via FILTER
----------------------------------------------------------------------------- */
WITH first_purchase AS (
    SELECT customer_id, date_trunc('month', MIN(order_date))::date AS cohort_month
    FROM orders
    WHERE status NOT IN ('cancelled', 'returned')
    GROUP BY customer_id
), activity AS (
    SELECT DISTINCT o.customer_id, f.cohort_month,
           (EXTRACT(YEAR  FROM age(date_trunc('month', o.order_date), f.cohort_month)) * 12 +
            EXTRACT(MONTH FROM age(date_trunc('month', o.order_date), f.cohort_month)))::int AS month_no
    FROM orders o
    JOIN first_purchase f USING (customer_id)
    WHERE o.status NOT IN ('cancelled', 'returned')
)
SELECT cohort_month,
       COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 0) AS cohort_size,
       ROUND(100.0 * COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 1)
             / COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 0), 1) AS m1_pct,
       ROUND(100.0 * COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 2)
             / COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 0), 1) AS m2_pct,
       ROUND(100.0 * COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 3)
             / COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 0), 1) AS m3_pct,
       ROUND(100.0 * COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 6)
             / COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 0), 1) AS m6_pct,
       ROUND(100.0 * COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 12)
             / COUNT(DISTINCT customer_id) FILTER (WHERE month_no = 0), 1) AS m12_pct
FROM activity
WHERE cohort_month < DATE '2025-01-01'
GROUP BY cohort_month
ORDER BY cohort_month;


/* -----------------------------------------------------------------------------
   Q7. Repeat-purchase behaviour: repeat rate and typical gap between orders
   Techniques: LAG() over customer timeline, PERCENTILE_CONT (median)
----------------------------------------------------------------------------- */
WITH timeline AS (
    SELECT customer_id, order_date,
           order_date - LAG(order_date) OVER (PARTITION BY customer_id ORDER BY order_date) AS gap
    FROM orders
    WHERE status NOT IN ('cancelled', 'returned')
), per_customer AS (
    SELECT customer_id, COUNT(*) AS orders FROM timeline GROUP BY customer_id
)
SELECT (SELECT COUNT(*) FROM per_customer)                                    AS buying_customers,
       (SELECT ROUND(100.0 * COUNT(*) FILTER (WHERE orders > 1) / COUNT(*), 1)
          FROM per_customer)                                                  AS repeat_rate_pct,
       ROUND(AVG(EXTRACT(EPOCH FROM gap) / 86400), 1)                         AS avg_days_between_orders,
       ROUND((PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM gap) / 86400))::numeric, 1)
                                                                              AS median_days_between_orders
FROM timeline
WHERE gap IS NOT NULL;


/* -----------------------------------------------------------------------------
   Q8. Market-basket analysis: which sub-categories are bought together?
       support = % of baskets with both, confidence = P(B | A), lift > 1 = affinity
   Techniques: self-join on order_id with a < b to avoid duplicate pairs
----------------------------------------------------------------------------- */
WITH basket AS (
    SELECT DISTINCT order_id, subcategory FROM vw_sales_lines
), total AS (
    SELECT COUNT(DISTINCT order_id)::numeric AS n FROM basket
), item_freq AS (
    SELECT subcategory, COUNT(*) AS cnt FROM basket GROUP BY subcategory
), pairs AS (
    SELECT a.subcategory AS item_a, b.subcategory AS item_b, COUNT(*) AS together
    FROM basket a
    JOIN basket b ON a.order_id = b.order_id AND a.subcategory < b.subcategory
    GROUP BY 1, 2
)
SELECT p.item_a, p.item_b, p.together,
       ROUND(100 * p.together / t.n, 2)                          AS support_pct,
       ROUND(100.0 * p.together / fa.cnt, 1)                     AS confidence_a_to_b_pct,
       ROUND(p.together * t.n / (fa.cnt * fb.cnt), 2)            AS lift
FROM pairs p
CROSS JOIN total t
JOIN item_freq fa ON fa.subcategory = p.item_a
JOIN item_freq fb ON fb.subcategory = p.item_b
WHERE p.together >= 100
ORDER BY lift DESC
LIMIT 10;


/* -----------------------------------------------------------------------------
   Q9. Churn-risk list: regular customers (3+ orders) who have now been silent
       for more than twice their usual gap AND over 60 days
   Techniques: window functions inside aggregation, HAVING, derived thresholds
----------------------------------------------------------------------------- */
WITH timeline AS (
    SELECT customer_id, order_date, total_amount,
           order_date - LAG(order_date) OVER (PARTITION BY customer_id ORDER BY order_date) AS gap
    FROM orders
    WHERE status NOT IN ('cancelled', 'returned')
), stats AS (
    SELECT customer_id,
           COUNT(*)                                         AS orders,
           SUM(total_amount)                                AS lifetime_value,
           MAX(order_date)                                  AS last_order,
           AVG(EXTRACT(EPOCH FROM gap) / 86400)             AS avg_gap_days
    FROM timeline
    GROUP BY customer_id
    HAVING COUNT(*) >= 3
)
SELECT s.customer_id,
       c.first_name || ' ' || c.last_name                                         AS customer,
       c.city, s.orders,
       ROUND(s.lifetime_value)                                                    AS lifetime_value,
       ROUND(s.avg_gap_days)                                                      AS usual_gap_days,
       EXTRACT(DAY FROM (SELECT MAX(order_date) FROM orders) - s.last_order)::int AS days_silent
FROM stats s
JOIN customers c USING (customer_id)
WHERE (SELECT MAX(order_date) FROM orders) - s.last_order
        > GREATEST(INTERVAL '60 days', 2 * s.avg_gap_days * INTERVAL '1 day')
ORDER BY s.lifetime_value DESC
LIMIT 15;


/* -----------------------------------------------------------------------------
   Q10. Delivery performance by carrier and city tier (SLA = 7 days from order)
   Techniques: PERCENTILE_CONT for median/P90, GROUPING SETS for subtotals
----------------------------------------------------------------------------- */
WITH d AS (
    SELECT s.carrier, c.city_tier,
           EXTRACT(EPOCH FROM s.delivered_at - o.order_date) / 86400 AS days
    FROM shipments s
    JOIN orders o    ON o.order_id = s.order_id
    JOIN customers c ON c.customer_id = o.customer_id
    WHERE s.delivered_at IS NOT NULL
)
SELECT COALESCE(carrier, 'ALL CARRIERS')                     AS carrier,
       COALESCE('Tier ' || city_tier, 'All tiers')           AS city_tier,
       COUNT(*)                                              AS deliveries,
       ROUND(AVG(days)::numeric, 1)                          AS avg_days,
       ROUND((PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY days))::numeric, 1) AS median_days,
       ROUND((PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY days))::numeric, 1) AS p90_days,
       ROUND(100.0 * COUNT(*) FILTER (WHERE days > 7) / COUNT(*), 1)          AS sla_breach_pct
FROM d
GROUP BY GROUPING SETS ((carrier, city_tier), (carrier), ())
ORDER BY carrier NULLS LAST, city_tier NULLS FIRST;


/* -----------------------------------------------------------------------------
   Q11. Payment mix and cancellation rate by payment method and city tier
   Techniques: pivoting with FILTER, percentage-of-total window
----------------------------------------------------------------------------- */
SELECT p.method,
       COUNT(*)                                                           AS orders,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)                 AS share_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE c.city_tier = 1) / SUM(COUNT(*) FILTER (WHERE c.city_tier = 1)) OVER (), 1) AS tier1_share_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE c.city_tier = 3) / SUM(COUNT(*) FILTER (WHERE c.city_tier = 3)) OVER (), 1) AS tier3_share_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE o.status = 'cancelled') / COUNT(*), 1)                                      AS cancellation_rate_pct
FROM payments p
JOIN orders o    ON o.order_id = p.order_id
JOIN customers c ON c.customer_id = o.customer_id
GROUP BY p.method
ORDER BY orders DESC;


/* -----------------------------------------------------------------------------
   Q12. Festive season (Oct–Nov) vs the rest of the year
   Techniques: CASE bucketing, multiple aggregates over a join
----------------------------------------------------------------------------- */
WITH lines AS (
    SELECT order_id, order_date, revenue, discount_pct,
           CASE WHEN EXTRACT(MONTH FROM order_date) IN (10, 11) THEN 'Festive (Oct-Nov)'
                ELSE 'Rest of year' END AS season
    FROM vw_sales_lines
), daily AS (
    SELECT season, order_date::date AS d, SUM(revenue) AS revenue, COUNT(DISTINCT order_id) AS orders
    FROM lines GROUP BY 1, 2
)
SELECT d.season,
       ROUND(AVG(d.revenue) / 1e5, 2)                         AS avg_daily_revenue_lakh,
       ROUND(AVG(d.orders))                                   AS avg_daily_orders,
       (SELECT ROUND(AVG(discount_pct), 1) FROM lines l WHERE l.season = d.season) AS avg_discount_pct
FROM daily d
GROUP BY d.season;


/* -----------------------------------------------------------------------------
   Q13. Profitability by category and sub-category with subtotals
   Techniques: ROLLUP, GROUPING() to label subtotal rows
----------------------------------------------------------------------------- */
SELECT CASE WHEN GROUPING(category) = 1 THEN 'GRAND TOTAL' ELSE category END     AS category,
       CASE WHEN GROUPING(subcategory) = 1 AND GROUPING(category) = 0 THEN '-- subtotal --'
            ELSE subcategory END                                                AS subcategory,
       ROUND(SUM(revenue) / 1e5, 1)                                             AS revenue_lakh,
       ROUND(SUM(profit)  / 1e5, 1)                                             AS profit_lakh,
       ROUND(100 * SUM(profit) / SUM(revenue), 1)                               AS margin_pct
FROM vw_sales_lines
GROUP BY ROLLUP (category, subcategory)
ORDER BY GROUPING(category), category, GROUPING(subcategory), revenue_lakh DESC;


/* -----------------------------------------------------------------------------
   Q14. Does slow delivery hurt product ratings?
   Techniques: DISTINCT ON to match each review to its delivery, CORR()
----------------------------------------------------------------------------- */
WITH rated AS (
    SELECT DISTINCT ON (r.review_id)
           r.rating,
           EXTRACT(EPOCH FROM s.delivered_at - o.order_date) / 86400 AS delivery_days
    FROM reviews r
    JOIN orders o       ON o.customer_id = r.customer_id AND o.status = 'delivered'
    JOIN order_items oi ON oi.order_id = o.order_id AND oi.product_id = r.product_id
    JOIN shipments s    ON s.order_id = o.order_id AND s.delivered_at::date <= r.review_date
    ORDER BY r.review_id, s.delivered_at DESC          -- most recent delivery before the review
)
SELECT CASE WHEN delivery_days <= 3 THEN '1) 0-3 days'
            WHEN delivery_days <= 6 THEN '2) 3-6 days'
            WHEN delivery_days <= 9 THEN '3) 6-9 days'
            ELSE                         '4) 9+ days' END                 AS delivery_time,
       COUNT(*)                                                         AS reviews,
       ROUND(AVG(rating), 2)                                            AS avg_rating,
       ROUND(100.0 * COUNT(*) FILTER (WHERE rating <= 2) / COUNT(*), 1) AS pct_1_or_2_star,
       (SELECT ROUND(CORR(rating, delivery_days)::numeric, 3) FROM rated) AS correlation_overall
FROM rated
GROUP BY 1
ORDER BY 1;


/* -----------------------------------------------------------------------------
   Q15. Revenue rolled up through the category tree (any depth)
   Techniques: RECURSIVE CTE over a self-referencing hierarchy, path building
----------------------------------------------------------------------------- */
WITH RECURSIVE tree AS (
    SELECT category_id, name, parent_category_id, 0 AS depth,
           name::text AS path, category_id AS root_id
    FROM categories
    WHERE parent_category_id IS NULL
    UNION ALL
    SELECT c.category_id, c.name, c.parent_category_id, t.depth + 1,
           t.path || ' > ' || c.name, t.root_id
    FROM categories c
    JOIN tree t ON c.parent_category_id = t.category_id
), direct_sales AS (
    SELECT p.category_id, SUM(oi.line_total) AS revenue
    FROM order_items oi
    JOIN orders o   ON o.order_id = oi.order_id AND o.status NOT IN ('cancelled', 'returned')
    JOIN products p ON p.product_id = oi.product_id
    GROUP BY p.category_id
), closure AS (                     -- every (ancestor, descendant) pair, incl. self
    SELECT category_id AS ancestor_id, category_id AS descendant_id FROM categories
    UNION ALL
    SELECT cl.ancestor_id, c.category_id
    FROM closure cl
    JOIN categories c ON c.parent_category_id = cl.descendant_id
)
SELECT repeat('    ', t.depth) || t.name                    AS category_tree,
       t.path,
       ROUND(COALESCE(SUM(ds.revenue), 0) / 1e5, 1)         AS revenue_incl_children_lakh
FROM tree t
JOIN closure cl          ON cl.ancestor_id = t.category_id
LEFT JOIN direct_sales ds ON ds.category_id = cl.descendant_id
GROUP BY t.category_id, t.name, t.path, t.depth, t.root_id
ORDER BY t.root_id, t.depth, revenue_incl_children_lakh DESC;


/* -----------------------------------------------------------------------------
   Q16. Fastest-growing products: 2025 vs 2024 (min. ₹1 lakh revenue in 2024)
   Techniques: year-over-year pivot with FILTER, NULLIF to avoid divide-by-zero
----------------------------------------------------------------------------- */
SELECT product_name, subcategory,
       ROUND(SUM(revenue) FILTER (WHERE order_date <  DATE '2025-01-01') / 1e5, 2) AS rev_2024_lakh,
       ROUND(SUM(revenue) FILTER (WHERE order_date >= DATE '2025-01-01') / 1e5, 2) AS rev_2025_lakh,
       ROUND(100 * (SUM(revenue) FILTER (WHERE order_date >= DATE '2025-01-01')
                  / NULLIF(SUM(revenue) FILTER (WHERE order_date < DATE '2025-01-01'), 0) - 1), 0)
                                                                                    AS growth_pct
FROM vw_sales_lines
GROUP BY product_id, product_name, subcategory
HAVING SUM(revenue) FILTER (WHERE order_date < DATE '2025-01-01') >= 1e5
ORDER BY growth_pct DESC
LIMIT 10;


/* -----------------------------------------------------------------------------
   Q17. Highest-value customer in every state
   Techniques: DISTINCT ON (PostgreSQL) — same result as ROW_NUMBER() = 1
----------------------------------------------------------------------------- */
SELECT DISTINCT ON (c.state)
       c.state,
       c.first_name || ' ' || c.last_name AS top_customer,
       c.city,
       v.valid_orders,
       v.lifetime_value
FROM vw_customer_360 v
JOIN customers c USING (customer_id)
ORDER BY c.state, v.lifetime_value DESC;
