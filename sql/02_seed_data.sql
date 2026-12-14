/* =============================================================================
   ShopSense — File 02: Synthetic data generation (pure SQL, no external files)
   -----------------------------------------------------------------------------
   Generates ~5,000 customers, 325 products, ~50,000 orders and ~95,000 order
   lines covering Jan 2024 – Dec 2025, with realistic patterns built in:
     * Pareto-style demand (a few customers / products drive most sales)
     * Business growth over time + a festive-season (Oct–Nov) spike
     * Higher COD share and slower delivery in Tier-2/3 cities
     * COD orders cancelled far more often than prepaid orders
     * Late deliveries pull product ratings down
   setseed() makes the output reproducible: same data on every run.
   Run this BEFORE 03_functions_triggers.sql (bulk load bypasses the triggers).
   ============================================================================= */

SET search_path TO shopsense;
SELECT setseed(0.42);

-- ---------------------------------------------------------------------------
-- Reference data
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE ref_cities AS
SELECT * FROM (VALUES
    ('Mumbai','Maharashtra',1,14), ('Delhi','Delhi',1,14), ('Bengaluru','Karnataka',1,13),
    ('Hyderabad','Telangana',1,9), ('Chennai','Tamil Nadu',1,8), ('Kolkata','West Bengal',1,7),
    ('Pune','Maharashtra',1,7), ('Ahmedabad','Gujarat',1,5), ('Jaipur','Rajasthan',2,4),
    ('Lucknow','Uttar Pradesh',2,4), ('Indore','Madhya Pradesh',2,3), ('Chandigarh','Chandigarh',2,3),
    ('Kochi','Kerala',2,3), ('Coimbatore','Tamil Nadu',2,2), ('Nagpur','Maharashtra',2,2),
    ('Bhubaneswar','Odisha',2,2), ('Guwahati','Assam',3,2), ('Dehradun','Uttarakhand',3,1),
    ('Ranchi','Jharkhand',3,1), ('Mysuru','Karnataka',3,1), ('Udaipur','Rajasthan',3,1)
) AS v(city, state, tier, weight);

-- cumulative weights so a random number can be mapped to a city
CREATE TEMP TABLE ref_city_ranges AS
SELECT city, state, tier,
       SUM(weight) OVER (ORDER BY city) - weight AS lo,
       SUM(weight) OVER (ORDER BY city)          AS hi,
       SUM(weight) OVER ()                       AS total
FROM ref_cities;

-- ---------------------------------------------------------------------------
-- Categories (2-level hierarchy)
-- ---------------------------------------------------------------------------
INSERT INTO categories (category_id, name, parent_category_id) VALUES
 (1,'Electronics',NULL), (2,'Fashion',NULL), (3,'Home & Kitchen',NULL),
 (4,'Beauty & Personal Care',NULL), (5,'Sports & Fitness',NULL), (6,'Books',NULL),
 (7,'Mobiles',1), (8,'Laptops',1), (9,'Audio',1),
 (10,'Men''s Clothing',2), (11,'Women''s Clothing',2), (12,'Footwear',2),
 (13,'Kitchen Appliances',3), (14,'Furniture',3), (15,'Home Decor',3),
 (16,'Skincare',4), (17,'Haircare',4),
 (18,'Fitness Equipment',5), (19,'Outdoor & Cycling',5),
 (20,'Fiction',6), (21,'Non-Fiction',6);

-- ---------------------------------------------------------------------------
-- Customers
-- ---------------------------------------------------------------------------
WITH names AS (
    SELECT ARRAY['Aarav','Vivaan','Aditya','Arjun','Sai','Reyansh','Krishna','Ishaan','Rohan','Kabir',
                 'Ananya','Diya','Saanvi','Aadhya','Pari','Myra','Kavya','Ira','Priya','Sneha',
                 'Rahul','Amit','Neha','Pooja','Karan','Meera','Nikhil','Tanvi','Varun','Riya',
                 'Harsh','Simran','Yash','Aditi','Manish','Shreya','Siddharth','Nandini','Gaurav','Isha'] AS fn,
           ARRAY['Sharma','Verma','Patel','Reddy','Iyer','Nair','Gupta','Singh','Kumar','Das',
                 'Mehta','Joshi','Rao','Chopra','Bose','Menon','Kulkarni','Agarwal','Pillai','Banerjee',
                 'Shah','Malhotra','Saxena','Mishra','Desai'] AS ln,
           ARRAY['gmail.com','yahoo.in','outlook.com','rediffmail.com','hotmail.com'] AS dom
), raw AS MATERIALIZED (
    SELECT g, random() AS r_fn, random() AS r_ln, random() AS r_city,
           random() AS r_dom, random() AS r_signup, random() AS r_phone
    FROM generate_series(1, 5000) AS g
)
INSERT INTO customers (customer_id, first_name, last_name, email, phone, city, state, city_tier, signup_date)
SELECT r.g,
       n.fn[1 + floor(r.r_fn * array_length(n.fn,1))::int],
       n.ln[1 + floor(r.r_ln * array_length(n.ln,1))::int],
       lower(n.fn[1 + floor(r.r_fn * array_length(n.fn,1))::int] || '.' ||
             n.ln[1 + floor(r.r_ln * array_length(n.ln,1))::int] || r.g || '@' ||
             n.dom[1 + floor(r.r_dom * array_length(n.dom,1))::int]),
       '+91' || (6 + floor(r.r_phone * 4))::int || lpad((floor(r.r_phone * 1e9))::bigint::text, 9, '0'),
       c.city, c.state, c.tier,
       DATE '2023-01-01' + floor(power(r.r_signup, 1.4) * 1050)::int
FROM raw r
CROSS JOIN names n
JOIN ref_city_ranges c ON r.r_city * c.total >= c.lo AND r.r_city * c.total < c.hi;

-- ---------------------------------------------------------------------------
-- Products
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE ref_subcats AS
SELECT * FROM (VALUES
 (7 , ARRAY['Smartphone','5G Phone','Feature Phone'],                        6000, 60000, 20, 0.70),
 (8 , ARRAY['Laptop','Ultrabook','Chromebook'],                              25000,120000, 12, 0.72),
 (9 , ARRAY['Wireless Earbuds','Headphones','Bluetooth Speaker','Soundbar'],  800, 15000, 25, 0.55),
 (10, ARRAY['Cotton Shirt','Slim Jeans','Polo T-Shirt','Kurta','Chinos'],     400,  3000, 30, 0.42),
 (11, ARRAY['Kurti','Saree','Maxi Dress','Palazzo Set','Denim Jacket'],       500,  5000, 35, 0.40),
 (12, ARRAY['Running Shoes','Sneakers','Sandals','Formal Shoes'],             600,  6000, 25, 0.48),
 (13, ARRAY['Mixer Grinder','Air Fryer','Induction Cooktop','Electric Kettle','Pressure Cooker'], 900, 9000, 25, 0.66),
 (14, ARRAY['Study Table','Office Chair','Bookshelf','Shoe Rack'],           2000, 20000, 15, 0.58),
 (15, ARRAY['Wall Clock','Table Lamp','Cushion Cover Set','Photo Frame'],     250,  2500, 25, 0.45),
 (16, ARRAY['Face Wash','Sunscreen SPF 50','Moisturiser','Vitamin C Serum'],  150,  1200, 25, 0.38),
 (17, ARRAY['Shampoo','Hair Oil','Conditioner','Hair Dryer'],                 150,  2500, 18, 0.42),
 (18, ARRAY['Yoga Mat','Dumbbell Set','Resistance Bands','Skipping Rope'],    200,  5000, 20, 0.52),
 (19, ARRAY['Bicycle','Trekking Backpack','Sports Bottle','Camping Tent'],    300, 15000, 15, 0.60),
 (20, ARRAY['Novel','Thriller','Short Story Collection'],                     150,   700, 15, 0.68),
 (21, ARRAY['Self-Help Book','Biography','Business Book','Exam Prep Guide'],  200,   900, 20, 0.66)
) AS v(category_id, nouns, min_price, max_price, n_products, cost_ratio);

WITH brands AS (
    SELECT ARRAY['Zenora','Voltix','Kavya','Aarna','Trendz','UrbanNest','PureGlow',
                 'FitPro','Nimbus','Rangoli','Orbit','Tatva'] AS b
), raw AS MATERIALIZED (
    SELECT s.*, k, random() AS r_noun, random() AS r_brand, random() AS r_price, random() AS r_cost
    FROM ref_subcats s
    CROSS JOIN LATERAL generate_series(1, s.n_products) AS k
), numbered AS (
    SELECT row_number() OVER (ORDER BY category_id, k) AS pid, raw.* FROM raw
)
INSERT INTO products (product_id, sku, name, category_id, unit_price, cost_price, created_at)
SELECT p.pid,
       'SKU-' || lpad(p.pid::text, 5, '0'),
       b.b[1 + floor(p.r_brand * array_length(b.b,1))::int] || ' ' ||
       p.nouns[1 + floor(p.r_noun * array_length(p.nouns,1))::int] || ' ' ||
       chr(65 + (p.pid % 26)::int) || (100 + p.k * 7),
       p.category_id,
       price,
       ROUND(price * (p.cost_ratio + p.r_cost * 0.08)::numeric, 2),
       TIMESTAMP '2023-05-01'
FROM numbered p
CROSS JOIN brands b
CROSS JOIN LATERAL (SELECT (floor((p.min_price + power(p.r_price, 2) * (p.max_price - p.min_price)) / 10) * 10 - 1)::numeric AS price) pr;

-- Hidden product attributes used only for generation:
--   popularity rank (cheaper items sell more often) and a "quality" score that drives ratings.
CREATE TEMP TABLE tmp_product_attr AS
SELECT product_id, unit_price,
       row_number() OVER (ORDER BY random() * ln(unit_price)) AS pop_rank,
       2.9 + random() * 1.9 AS quality
FROM products;
CREATE INDEX ON tmp_product_attr (pop_rank);

INSERT INTO inventory (product_id, quantity_on_hand, reorder_level)
SELECT product_id,
       CASE WHEN random() < 0.08 THEN floor(random() * 15)::int     -- a few items running low
            ELSE 40 + floor(random() * 460)::int END,
       CASE WHEN unit_price > 20000 THEN 10 ELSE 25 END
FROM products;

-- ---------------------------------------------------------------------------
-- Orders (generated into a staging table first, then loaded)
-- ---------------------------------------------------------------------------
-- Hidden purchase propensity per customer (skewed: a minority of customers
-- place most orders, many place only one or two). Stored as cumulative ranges.
CREATE TEMP TABLE tmp_cust_weight AS
SELECT customer_id, SUM(w) OVER (ORDER BY customer_id) AS hi
FROM (SELECT customer_id, 0.02 + power(random(), 3) AS w FROM customers) s;
CREATE INDEX ON tmp_cust_weight (hi);

CREATE TEMP TABLE tmp_orders AS
WITH cand AS MATERIALIZED (
    SELECT TIMESTAMP '2024-01-01' + random() * INTERVAL '731 days' AS ts,
           random() AS r_keep, random() AS r_cust, random() AS r_shift
    FROM generate_series(1, 95000)
), kept AS MATERIALIZED (
    -- acceptance sampling: growth trend + festive spike + weekend lift
    SELECT * FROM cand
    WHERE r_keep < (0.42 + 0.22 * EXTRACT(EPOCH FROM ts - TIMESTAMP '2024-01-01') / (731 * 86400))
                   * CASE WHEN EXTRACT(MONTH FROM ts) IN (10, 11) THEN 1.65
                          WHEN EXTRACT(MONTH FROM ts) = 12       THEN 1.15 ELSE 1 END
                   * CASE WHEN EXTRACT(ISODOW FROM ts) IN (6, 7) THEN 1.15 ELSE 1 END
), assigned AS MATERIALIZED (
    SELECT k.*, c.customer_id, c.city, c.city_tier, c.signup_date,
           random() AS r_pay, random() AS r_cod, random() AS r_cancel, random() AS r_return,
           random() AS r_carrier, random() AS r_ship, random() AS r_transit, random() AS r_items
    FROM kept k
    -- weighted customer choice: each customer has a hidden purchase propensity
    CROSS JOIN LATERAL (
        SELECT w.customer_id FROM tmp_cust_weight w
        WHERE w.hi > k.r_cust * (SELECT MAX(hi) FROM tmp_cust_weight)
        ORDER BY w.hi LIMIT 1
    ) pick
    JOIN customers c ON c.customer_id = pick.customer_id
), dated AS MATERIALIZED (
    SELECT a.*,
           CASE WHEN a.ts < a.signup_date
                THEN a.signup_date + a.r_shift * (TIMESTAMP '2025-12-31 23:00' - a.signup_date)
                ELSE a.ts END AS order_ts
    FROM assigned a
), enriched AS MATERIALIZED (
    SELECT d.*,
           CASE WHEN d.r_cod > CASE d.city_tier WHEN 1 THEN 0.12 WHEN 2 THEN 0.25 ELSE 0.40 END
                THEN CASE WHEN d.r_pay < 0.55 THEN 'UPI' WHEN d.r_pay < 0.73 THEN 'Credit Card'
                          WHEN d.r_pay < 0.87 THEN 'Debit Card' WHEN d.r_pay < 0.94 THEN 'Net Banking'
                          ELSE 'Wallet' END
                ELSE 'COD' END::payment_method AS method,
           CASE WHEN d.r_carrier < 0.40 THEN 'Delhivery' WHEN d.r_carrier < 0.65 THEN 'Blue Dart'
                WHEN d.r_carrier < 0.90 THEN 'Ecom Express' ELSE 'India Post' END AS carrier,
           INTERVAL '1 hour' * (6 + d.r_ship * 60) AS ship_delay
    FROM dated d
), timed AS MATERIALIZED (
    SELECT e.*,
           e.order_ts + e.ship_delay AS shipped_ts,
           e.order_ts + e.ship_delay + INTERVAL '1 day' * (
               CASE e.carrier WHEN 'Blue Dart'    THEN 1.0 + e.r_transit * 2.5
                              WHEN 'Delhivery'    THEN 1.8 + e.r_transit * 3.5
                              WHEN 'Ecom Express' THEN 2.2 + e.r_transit * 4.5
                              ELSE                     3.5 + e.r_transit * 6.5 END
             + CASE e.city_tier WHEN 1 THEN 0 WHEN 2 THEN 1.0 ELSE 2.2 END
             + CASE WHEN EXTRACT(MONTH FROM e.order_ts) IN (10, 11) THEN 1.3 ELSE 0 END
           ) AS delivered_ts
    FROM enriched e
)
SELECT row_number() OVER (ORDER BY order_ts) AS order_id,
       t.*,
       CASE WHEN t.r_cancel < CASE WHEN t.method = 'COD' THEN 0.14 ELSE 0.03 END THEN 'cancelled'
            WHEN t.shipped_ts   > TIMESTAMP '2025-12-31 23:59' THEN 'pending'
            WHEN t.delivered_ts > TIMESTAMP '2025-12-31 23:59' THEN 'shipped'
            WHEN t.r_return < 0.045                            THEN 'returned'
            ELSE 'delivered' END::order_status AS status,
       1 + floor(power(t.r_items, 2.2) * 4)::int AS n_items
FROM timed t;

INSERT INTO orders (order_id, customer_id, order_date, status, shipping_city)
SELECT order_id, customer_id, date_trunc('second', order_ts), status, city
FROM tmp_orders;

-- ---------------------------------------------------------------------------
-- Order items (popular products picked more often; bigger discounts in festive season)
-- ---------------------------------------------------------------------------
INSERT INTO order_items (order_id, product_id, quantity, unit_price, discount_pct)
SELECT o.order_id, pa.product_id,
       x.qty,
       pa.unit_price,
       x.discount
FROM tmp_orders o
CROSS JOIN LATERAL generate_series(1, o.n_items) AS k
CROSS JOIN LATERAL (
    SELECT floor(325 * power(random(), 1.8))::int + 1 + 0 * o.order_id + 0 * k AS pop_rank,
           1 + (random() < 0.18)::int + (random() < 0.05)::int + 0 * k AS qty,
           CASE WHEN EXTRACT(MONTH FROM o.order_ts) IN (10, 11)
                THEN (ARRAY[0, 10, 15, 20, 25, 30])[1 + floor(random() * 6)::int + 0 * k]
                ELSE (ARRAY[0, 0, 0, 5, 10, 15])[1 + floor(random() * 6)::int + 0 * k] END AS discount
) AS x
JOIN tmp_product_attr pa ON pa.pop_rank = x.pop_rank
ON CONFLICT (order_id, product_id) DO NOTHING;

-- Cross-sell affinities (so market-basket analysis has real signal):
--   phone/laptop buyers often add audio, clothing buyers add footwear,
--   skincare buyers add haircare, fitness buyers add outdoor gear.
INSERT INTO order_items (order_id, product_id, quantity, unit_price, discount_pct)
SELECT b.order_id, pa.product_id, 1, pa.unit_price, b.discount_pct
FROM (
    SELECT DISTINCT ON (oi.order_id, rule.to_cat)
           oi.order_id, rule.to_cat, oi.discount_pct,
           random() AS r_take, random() AS r_pick
    FROM order_items oi
    JOIN products p ON p.product_id = oi.product_id
    JOIN (VALUES (7, 9, 0.40), (8, 9, 0.35), (10, 12, 0.25), (11, 12, 0.30),
                 (16, 17, 0.30), (18, 19, 0.25), (21, 20, 0.20)) AS rule(from_cat, to_cat, prob)
         ON rule.from_cat = p.category_id
    ORDER BY oi.order_id, rule.to_cat
) b
CROSS JOIN LATERAL (
    SELECT t.product_id, t.unit_price
    FROM tmp_product_attr t
    JOIN products p2 ON p2.product_id = t.product_id AND p2.category_id = b.to_cat
    ORDER BY t.pop_rank
    OFFSET floor(power(b.r_pick, 2) * 8 + 0 * b.order_id) LIMIT 1
) pa
WHERE b.r_take < (SELECT prob FROM (VALUES (9, 0.38), (12, 0.28), (17, 0.30), (19, 0.25), (20, 0.20)) v(c, prob) WHERE c = b.to_cat)
ON CONFLICT (order_id, product_id) DO NOTHING;

UPDATE orders o
SET total_amount = s.total
FROM (SELECT order_id, SUM(line_total) AS total FROM order_items GROUP BY order_id) s
WHERE s.order_id = o.order_id;

-- ---------------------------------------------------------------------------
-- Shipments & payments
-- ---------------------------------------------------------------------------
INSERT INTO shipments (order_id, carrier, shipped_at, delivered_at)
SELECT order_id, carrier,
       date_trunc('second', shipped_ts),
       CASE WHEN status IN ('delivered', 'returned') THEN date_trunc('second', delivered_ts) END
FROM tmp_orders
WHERE status IN ('shipped', 'delivered', 'returned');

INSERT INTO payments (order_id, method, amount, status, paid_at)
SELECT t.order_id, t.method, o.total_amount,
       CASE WHEN t.status = 'returned'                         THEN 'refunded'
            WHEN t.status = 'cancelled' AND t.method = 'COD'   THEN 'failed'
            WHEN t.status = 'cancelled'                        THEN 'refunded'
            WHEN t.method = 'COD' AND t.status <> 'delivered'  THEN 'pending'
            ELSE 'completed' END::payment_status,
       CASE WHEN t.method = 'COD' AND t.status IN ('delivered', 'returned')
                 THEN date_trunc('second', t.delivered_ts)
            WHEN t.method = 'COD' THEN NULL
            ELSE date_trunc('second', t.order_ts + INTERVAL '2 minutes') END
FROM tmp_orders t
JOIN orders o USING (order_id);

-- ---------------------------------------------------------------------------
-- Reviews (~25% of delivered items; late deliveries lower the rating)
-- ---------------------------------------------------------------------------
INSERT INTO reviews (product_id, customer_id, rating, review_date)
SELECT product_id, customer_id, rating, review_date
FROM (
    SELECT oi.product_id, o.customer_id,
           GREATEST(1, LEAST(5, round(
               pa.quality + (random() - 0.5) * 2.2
               - CASE WHEN t.delivered_ts - t.order_ts > INTERVAL '6 days' THEN 0.9 ELSE 0 END
           )))::smallint AS rating,
           LEAST(DATE '2025-12-31', (t.delivered_ts + INTERVAL '1 day' * (1 + floor(random() * 14)))::date) AS review_date,
           random() AS r
    FROM order_items oi
    JOIN orders o           ON o.order_id = oi.order_id AND o.status = 'delivered'
    JOIN tmp_orders t       ON t.order_id = o.order_id
    JOIN tmp_product_attr pa ON pa.product_id = oi.product_id
) s
WHERE r < 0.25
ON CONFLICT (product_id, customer_id) DO NOTHING;

-- ---------------------------------------------------------------------------
-- Housekeeping: move identity sequences past the explicitly inserted ids
-- ---------------------------------------------------------------------------
SELECT setval(pg_get_serial_sequence('shopsense.customers',  'customer_id'), (SELECT MAX(customer_id) FROM customers));
SELECT setval(pg_get_serial_sequence('shopsense.categories', 'category_id'), (SELECT MAX(category_id) FROM categories));
SELECT setval(pg_get_serial_sequence('shopsense.products',   'product_id'),  (SELECT MAX(product_id)  FROM products));
SELECT setval(pg_get_serial_sequence('shopsense.orders',     'order_id'),    (SELECT MAX(order_id)    FROM orders));

DROP TABLE ref_cities, ref_city_ranges, ref_subcats, tmp_product_attr, tmp_cust_weight, tmp_orders;
ANALYZE;

-- Row counts
SELECT 'customers' AS table_name, COUNT(*) AS row_count FROM customers
UNION ALL SELECT 'products',    COUNT(*) FROM products
UNION ALL SELECT 'orders',      COUNT(*) FROM orders
UNION ALL SELECT 'order_items', COUNT(*) FROM order_items
UNION ALL SELECT 'payments',    COUNT(*) FROM payments
UNION ALL SELECT 'shipments',   COUNT(*) FROM shipments
UNION ALL SELECT 'reviews',     COUNT(*) FROM reviews;
