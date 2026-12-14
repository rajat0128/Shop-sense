/* =============================================================================
   ShopSense — File 07: Data-quality test suite
   Every check returns the number of violating rows. All should be 0.
   The final query prints PASS / FAIL per check, like a unit-test report.
   ============================================================================= */

SET search_path TO shopsense;

WITH checks (check_name, violations) AS (
    SELECT 'orders.total_amount equals sum of line items',
           COUNT(*) FROM (
               SELECT o.order_id
               FROM orders o LEFT JOIN order_items oi ON oi.order_id = o.order_id
               GROUP BY o.order_id, o.total_amount
               HAVING o.total_amount <> COALESCE(SUM(oi.line_total), 0)) x
    UNION ALL
    SELECT 'every order has at least one item',
           COUNT(*) FROM orders o
           WHERE NOT EXISTS (SELECT 1 FROM order_items oi WHERE oi.order_id = o.order_id)
    UNION ALL
    SELECT 'every order has exactly one payment',
           COUNT(*) FROM orders o
           WHERE (SELECT COUNT(*) FROM payments p WHERE p.order_id = o.order_id) <> 1
    UNION ALL
    SELECT 'payment amount matches order total',
           COUNT(*) FROM payments p JOIN orders o USING (order_id)
           WHERE p.amount <> o.total_amount
    UNION ALL
    SELECT 'no order placed before customer signup',
           COUNT(*) FROM orders o JOIN customers c USING (customer_id)
           WHERE o.order_date::date < c.signup_date
    UNION ALL
    SELECT 'shipped/delivered/returned orders have a shipment',
           COUNT(*) FROM orders o
           WHERE o.status IN ('shipped', 'delivered', 'returned')
             AND NOT EXISTS (SELECT 1 FROM shipments s WHERE s.order_id = o.order_id)
    UNION ALL
    SELECT 'pending/cancelled orders have no shipment',
           COUNT(*) FROM orders o JOIN shipments s USING (order_id)
           WHERE o.status IN ('pending', 'cancelled')
    UNION ALL
    SELECT 'delivered orders have a delivery date',
           COUNT(*) FROM orders o JOIN shipments s USING (order_id)
           WHERE o.status IN ('delivered', 'returned') AND s.delivered_at IS NULL
    UNION ALL
    SELECT 'shipment not before order',
           COUNT(*) FROM orders o JOIN shipments s USING (order_id)
           WHERE s.shipped_at < o.order_date
    UNION ALL
    SELECT 'reviews only from customers who received the product',
           COUNT(*) FROM reviews r
           WHERE NOT EXISTS (SELECT 1 FROM orders o JOIN order_items oi USING (order_id)
                             WHERE o.customer_id = r.customer_id
                               AND oi.product_id = r.product_id
                               AND o.status = 'delivered')
    UNION ALL
    SELECT 'completed prepaid payments for cancelled orders (should be refunded)',
           COUNT(*) FROM payments p JOIN orders o USING (order_id)
           WHERE o.status = 'cancelled' AND p.status = 'completed'
    UNION ALL
    SELECT 'customer emails unique (case-insensitive)',
           COUNT(*) FROM (SELECT lower(email) FROM customers GROUP BY 1 HAVING COUNT(*) > 1) x
    UNION ALL
    SELECT 'products sold below cost price at list price',
           COUNT(*) FROM products WHERE unit_price < cost_price
)
SELECT check_name,
       violations,
       CASE WHEN violations = 0 THEN 'PASS' ELSE 'FAIL' END AS result
FROM checks;
