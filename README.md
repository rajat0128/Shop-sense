# ShopSense — E-Commerce Sales & Customer Analytics Database

An end-to-end **PostgreSQL** project for a fictional Indian e-commerce company. It covers database design, synthetic data generation, business logic in triggers and stored procedures, a reporting layer, 17 business-analytics queries, index tuning measured with `EXPLAIN ANALYZE`, and an automated test suite.

**Dataset:** 5,000 customers · 325 products · 58,662 orders · 122,000+ order lines · 55,000 shipments · 26,000 reviews · Jan 2024 – Dec 2025.
The data is generated entirely in SQL and is **reproducible**: every build produces the same data, down to the row.

---

## Tech & concepts

| Area | What's used |
|---|---|
| Design | 3NF schema, 10 tables, self-referencing hierarchy, ENUM types, CHECK/UNIQUE/FK constraints, STORED generated column |
| Advanced SQL | CTEs, recursive CTEs, window functions (`LAG`, `DENSE_RANK`, `NTILE`, running totals, moving averages), `FILTER`, `ROLLUP`, `GROUPING SETS`, `PERCENTILE_CONT`, `CORR`, `DISTINCT ON`, `LATERAL` |
| Programmability | PL/pgSQL triggers, a transactional stored procedure, SQL functions, JSONB audit trail |
| Performance | Composite, partial, expression and covering (`INCLUDE`) indexes; materialized view with `REFRESH CONCURRENTLY`; before/after `EXPLAIN ANALYZE` |
| Quality | 13 data-integrity checks and 7 trigger/procedure tests (all PASS) |

---

## Entity-relationship diagram

```mermaid
erDiagram
    CUSTOMERS ||--o{ ORDERS : places
    CUSTOMERS ||--o{ REVIEWS : writes
    ORDERS ||--|{ ORDER_ITEMS : contains
    ORDERS ||--|| PAYMENTS : "paid by"
    ORDERS ||--o| SHIPMENTS : "shipped via"
    PRODUCTS ||--o{ ORDER_ITEMS : "sold as"
    PRODUCTS ||--|| INVENTORY : "stocked in"
    PRODUCTS ||--o{ REVIEWS : receives
    CATEGORIES ||--o{ PRODUCTS : groups
    CATEGORIES ||--o{ CATEGORIES : "parent of"

    CUSTOMERS {
        int customer_id PK
        string email UK
        string city
        smallint city_tier
        date signup_date
    }
    ORDERS {
        int order_id PK
        int customer_id FK
        timestamp order_date
        enum status
        numeric total_amount
    }
    ORDER_ITEMS {
        int order_id PK,FK
        int product_id PK,FK
        int quantity
        numeric unit_price
        numeric discount_pct
        numeric line_total "generated"
    }
    PRODUCTS {
        int product_id PK
        string sku UK
        int category_id FK
        numeric unit_price
        numeric cost_price
    }
    CATEGORIES {
        int category_id PK
        int parent_category_id FK
    }
    PAYMENTS {
        int payment_id PK
        int order_id FK,UK
        enum method
        enum status
    }
    SHIPMENTS {
        int shipment_id PK
        int order_id FK,UK
        string carrier
        timestamp delivered_at
    }
    INVENTORY {
        int product_id PK,FK
        int quantity_on_hand
    }
    REVIEWS {
        int review_id PK
        smallint rating
    }
```

An `audit_log` table (JSONB before/after images) is filled by triggers.

---

## Project structure

```
shopsense-sql/
├── run_all.sh                     # builds everything and saves results to output/
├── sql/
│   ├── 01_schema.sql              # tables, types, constraints, base indexes
│   ├── 02_seed_data.sql           # reproducible synthetic data (pure SQL)
│   ├── 03_functions_triggers.sql  # triggers, stored procedure, functions
│   ├── 04_views.sql               # reporting views + materialized view
│   ├── 05_analytics_queries.sql   # 17 business questions answered
│   ├── 06_performance_tuning.sql  # index experiments with EXPLAIN ANALYZE
│   ├── 07_data_quality_checks.sql # 13 integrity tests
│   └── 08_trigger_tests.sql       # 7 tests of business rules (rolled back)
└── output/                        # results from a full run
```

## How to run

Requires PostgreSQL 14 or later.

```bash
./run_all.sh                 # creates database "shopsense_db" and runs all scripts (~10 s)
```

Or run the files in order (01 → 08) from psql, pgAdmin or DBeaver. Everything lives in the `shopsense` schema:

```sql
SET search_path TO shopsense;
CALL sp_place_order(42, '[{"product_id": 5, "quantity": 2}]', 'UPI', NULL);
SELECT * FROM fn_category_sales('2025-10-01', '2025-11-30');
SELECT * FROM vw_low_stock;
```

---

## Business logic inside the database

| Object | What it does |
|---|---|
| `sp_place_order` | Places an order atomically: order, items and payment in one transaction. Prices come from the catalogue, never from the client. Any failure rolls back the whole order. |
| `trg_order_items_reserve_stock` | Prevents overselling. A single conditional `UPDATE` checks and decrements stock while holding a row lock, so concurrent orders can't sell the same last unit. |
| `trg_order_items_total` | Keeps the denormalised `orders.total_amount` in sync with its line items. |
| `trg_orders_status_rules` | Enforces the order life cycle (`pending → shipped → delivered → returned`, or `pending → cancelled`). A cancellation restores stock and refunds the payment. |
| `trg_*_audit` | Writes a JSONB before/after record of every price change and order-status change. |
| `fn_customer_ltv`, `fn_category_sales` | Reusable parameterised reports. |

---

## Analytics: 17 business questions

| # | Question | Key technique |
|---|---|---|
| 1 | Monthly revenue with MoM and YoY growth | `LAG()` |
| 2 | YTD running total and 3-month moving average | window frames |
| 3 | Top 3 products per category | `DENSE_RANK()` |
| 4 | What share of products makes 80% of revenue (Pareto)? | cumulative window sum |
| 5 | RFM customer segmentation | `NTILE()` |
| 6 | Monthly cohort retention | cohort pivot with `FILTER` |
| 7 | Repeat-purchase rate and gap between orders | `LAG()`, `PERCENTILE_CONT` |
| 8 | Market-basket analysis (support, confidence, lift) | self-join |
| 9 | High-value customers at risk of churning | derived thresholds |
| 10 | Carrier delivery SLA by city tier | `GROUPING SETS`, P90 |
| 11 | Payment mix and cancellation rate | conditional aggregation |
| 12 | Festive season vs rest of year | bucketing |
| 13 | Profit margins with subtotals | `ROLLUP`, `GROUPING()` |
| 14 | Does slow delivery hurt ratings? | `DISTINCT ON`, `CORR()` |
| 15 | Revenue through the category tree | `WITH RECURSIVE` |
| 16 | Fastest-growing products year over year | pivot with `FILTER` |
| 17 | Top customer in each state | `DISTINCT ON` |

### Key findings (from `output/05_analytics_queries.txt`)

- **Growth:** revenue grew **138% YoY**, from ₹16.4 Cr in 2024 to ₹39.1 Cr in 2025 (₹55.5 Cr in total, 26.7% gross margin).
- **Concentration:** **21% of products drive 80% of revenue**. The "Champions" RFM segment (27% of buying customers) brings in **58.7% of revenue**.
- **Festive season:** daily revenue during Oct–Nov is **1.7× the rest of the year**, but the average discount rises from 5% to 16.7%.
- **Payments:** COD orders are cancelled **4.6× more often** than UPI orders (14.4% vs 3.1%). COD is 38.7% of orders in Tier-3 cities but only 12% in Tier-1.
- **Logistics:** 27.9% of deliveries miss the 7-day SLA. India Post misses it 79.7% of the time and Blue Dart only 3.2%.
- **Customer experience:** deliveries that take more than 6 days get **5× more 1–2 star reviews** (≈30% vs ≈5.8%; correlation −0.36).
- **Cross-sell:** Mobiles ↔ Audio (lift 2.9) and Fitness ↔ Outdoor (lift 2.8) are the strongest bundle opportunities.

---

## Performance tuning results

Measured with `EXPLAIN (ANALYZE, BUFFERS)` on the full dataset:

| Use case | Index type | Before | After | Speed-up |
|---|---|---|---|---|
| Customer's latest 10 orders | Composite `(customer_id, order_date DESC)`: removes the sort | 0.19 ms | 0.05 ms | ~4× |
| Open orders dashboard | Partial index (`WHERE status IN ('pending','shipped')`), **40 kB vs 2.5 MB** | 4.07 ms (seq scan) | 0.12 ms | ~35× |
| Case-insensitive email login | Expression index on `lower(email)` | 1.66 ms (seq scan) | 0.03 ms | ~55× |
| Product sales lookup | Covering index with `INCLUDE`: Index Only Scan | 0.67 ms | 0.20 ms | ~3× |
| Monthly category dashboard | Materialized view vs live view | 171 ms | 0.04 ms | ~4,000× |

Timings vary by machine. The plan changes (Seq Scan → Index Scan, Sort removed, Index Only Scan) are what matter.

---

## Resume bullet points

**ShopSense — E-Commerce Analytics Database (PostgreSQL)** · *GitHub link*

- Designed a normalised (3NF) PostgreSQL database of 10 tables for an e-commerce platform, with ENUMs, CHECK/FK constraints and generated columns; populated it with 250K+ reproducible synthetic records using pure SQL.
- Wrote 17 analytical queries using CTEs, recursive CTEs and window functions for RFM segmentation, cohort retention, market-basket analysis (lift), churn detection and Pareto analysis. Found that 21% of products drive 80% of revenue and that COD orders are cancelled 4.6× more often than UPI orders.
- Built business rules into PL/pgSQL triggers and a transactional stored procedure (stock reservation without overselling, order state machine, JSONB audit trail), covered by 20 automated tests.
- Cut query times by up to 55× using composite, partial, expression and covering indexes, and dashboard latency by ~4,000× with a concurrently-refreshable materialized view, each verified with `EXPLAIN ANALYZE`.

*Short version (one line):* Built a PostgreSQL e-commerce analytics database (250K+ rows) with triggers, stored procedures and 17 window-function/CTE analyses (RFM, cohorts, basket analysis); improved query speed up to 55× through index tuning.

---

## Interview talking points

- **Why is `total_amount` stored if it can be calculated?** It's a deliberate denormalisation for fast reporting. A trigger keeps it correct, and data-quality check #1 verifies it.
- **How do you prevent two people buying the last item?** `UPDATE … WHERE quantity_on_hand >= n` is atomic and row-locking, so there is no read-then-write race.
- **Why a partial index?** Only about 2% of orders are open. Indexing only those rows makes the index 60× smaller and keeps it in memory.
- **When would you *not* use a materialized view?** When the data must be real-time. It is only as fresh as its last `REFRESH`.
- **Next steps:** table partitioning by month on `orders`, row-level security for multi-tenant access, `pg_cron` to schedule the MV refresh, a Power BI or Metabase dashboard on top of the views.
