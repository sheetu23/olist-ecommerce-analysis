-- =============================================================================
-- 04_views_for_powerbi.sql
-- Power BI Import Views (MySQL 8 / SQLite)
-- Designed as an analytics-ready Star / Fact-Dimension layer to prevent
-- many-to-many join fan-out inside Power BI Desktop.
-- =============================================================================

USE olist_ecommerce;

-- -----------------------------------------------------------------------------
-- View 1: vw_fact_orders (Order-grain Fact Table: 1 row per order_id)
-- Safe for Total Revenue, AOV, Late Delivery %, Avg Review Score, YTD/MoM DAX
-- -----------------------------------------------------------------------------
DROP VIEW IF EXISTS vw_fact_orders;
CREATE VIEW vw_fact_orders AS
WITH order_item_agg AS (
    SELECT order_id,
           COUNT(*) AS item_count,
           ROUND(SUM(price), 2) AS product_revenue,
           ROUND(SUM(freight_value), 2) AS freight_revenue,
           ROUND(SUM(price + freight_value), 2) AS total_revenue
    FROM order_items
    GROUP BY order_id
)
SELECT o.order_id,
       o.customer_id,
       c.customer_unique_id,
       c.customer_city,
       c.customer_state,
       o.order_status,
       o.is_valid_revenue_order,
       o.is_valid_delivery_order,
       o.order_purchase_timestamp,
       DATE(o.order_purchase_timestamp) AS order_date,
       YEAR(o.order_purchase_timestamp) AS order_year,
       DATE_FORMAT(o.order_purchase_timestamp, '%Y-%m') AS order_month,
       COALESCE(oia.item_count, 0) AS item_count,
       COALESCE(oia.product_revenue, 0.00) AS product_revenue,
       COALESCE(oia.freight_revenue, 0.00) AS freight_revenue,
       COALESCE(oia.total_revenue, 0.00) AS total_revenue,
       r.avg_review_score,
       CASE
           WHEN o.is_valid_delivery_order = 1
           THEN ROUND(TIMESTAMPDIFF(HOUR, o.order_purchase_timestamp, o.order_delivered_customer_date) / 24.0, 2)
           ELSE NULL
       END AS actual_delivery_days,
       CASE
           WHEN o.is_valid_delivery_order = 1
           THEN ROUND(TIMESTAMPDIFF(HOUR, o.order_purchase_timestamp, o.order_estimated_delivery_date) / 24.0, 2)
           ELSE NULL
       END AS estimated_delivery_days,
       CASE
           WHEN o.is_valid_delivery_order = 1
           THEN ROUND(TIMESTAMPDIFF(HOUR, o.order_estimated_delivery_date, o.order_delivered_customer_date) / 24.0, 2)
           ELSE NULL
       END AS days_late,
       CASE
           WHEN o.is_valid_delivery_order = 1
            AND o.order_delivered_customer_date > o.order_estimated_delivery_date THEN 1
           WHEN o.is_valid_delivery_order = 1 THEN 0
           ELSE NULL
       END AS is_late_delivery,
       CASE
           WHEN o.is_valid_delivery_order = 0 THEN 'Not Delivered'
           WHEN o.order_delivered_customer_date <= o.order_estimated_delivery_date THEN 'On Time / Early'
           WHEN TIMESTAMPDIFF(HOUR, o.order_estimated_delivery_date, o.order_delivered_customer_date) / 24.0 <= 3 THEN '1-3 Days Late'
           WHEN TIMESTAMPDIFF(HOUR, o.order_estimated_delivery_date, o.order_delivered_customer_date) / 24.0 <= 7 THEN '4-7 Days Late'
           ELSE '8+ Days Late'
       END AS delivery_timeliness_bucket
FROM clean_orders o
JOIN customers c ON o.customer_id = c.customer_id
LEFT JOIN order_item_agg oia ON o.order_id = oia.order_id
LEFT JOIN clean_order_reviews r ON o.order_id = r.order_id;

-- -----------------------------------------------------------------------------
-- View 2: vw_fact_order_items (Line-Item Fact Table: Category & Seller slicing)
-- -----------------------------------------------------------------------------
DROP VIEW IF EXISTS vw_fact_order_items;
CREATE VIEW vw_fact_order_items AS
SELECT oi.order_id,
       oi.order_item_id,
       oi.product_id,
       p.category_english,
       oi.seller_id,
       s.seller_city,
       s.seller_state,
       c.customer_unique_id,
       c.customer_state,
       o.order_purchase_timestamp,
       DATE(o.order_purchase_timestamp) AS order_date,
       YEAR(o.order_purchase_timestamp) AS order_year,
       DATE_FORMAT(o.order_purchase_timestamp, '%Y-%m') AS order_month,
       o.is_valid_revenue_order,
       oi.price,
       oi.freight_value,
       ROUND(oi.price + oi.freight_value, 2) AS item_total_revenue,
       r.avg_review_score
FROM order_items oi
JOIN clean_orders o ON oi.order_id = o.order_id
JOIN customers c ON o.customer_id = c.customer_id
JOIN clean_products p ON oi.product_id = p.product_id
JOIN sellers s ON oi.seller_id = s.seller_id
LEFT JOIN clean_order_reviews r ON o.order_id = r.order_id;

-- -----------------------------------------------------------------------------
-- View 3: vw_fact_payments (Payment & Installment Fact Table)
-- -----------------------------------------------------------------------------
DROP VIEW IF EXISTS vw_fact_payments;
CREATE VIEW vw_fact_payments AS
SELECT op.order_id,
       op.payment_sequential,
       op.payment_type,
       op.payment_installments,
       CASE
           WHEN op.payment_installments <= 1 THEN '1x (Single)'
           WHEN op.payment_installments BETWEEN 2 AND 3 THEN '2-3x'
           WHEN op.payment_installments BETWEEN 4 AND 6 THEN '4-6x'
           WHEN op.payment_installments BETWEEN 7 AND 12 THEN '7-12x'
           ELSE '13+x'
       END AS installment_tier,
       op.payment_value,
       DATE(o.order_purchase_timestamp) AS order_date,
       YEAR(o.order_purchase_timestamp) AS order_year,
       DATE_FORMAT(o.order_purchase_timestamp, '%Y-%m') AS order_month,
       c.customer_state,
       o.is_valid_revenue_order
FROM order_payments op
JOIN clean_orders o ON op.order_id = o.order_id
JOIN customers c ON o.customer_id = c.customer_id
WHERE op.payment_type <> 'not_defined';

-- -----------------------------------------------------------------------------
-- View 4: vw_dim_customers_rfm (Customer Dimension with Cohort & RFM Segment)
-- -----------------------------------------------------------------------------
DROP VIEW IF EXISTS vw_dim_customers_rfm;
CREATE VIEW vw_dim_customers_rfm AS
WITH reference_date AS (
    SELECT MAX(order_purchase_timestamp) AS max_purchase_ts
    FROM clean_orders
    WHERE is_valid_revenue_order = 1
),
cust_agg AS (
    SELECT c.customer_unique_id,
           MIN(c.customer_state) AS customer_state,
           MIN(c.customer_city) AS customer_city,
           DATE(MIN(o.order_purchase_timestamp)) AS first_order_date,
           DATE_FORMAT(MIN(o.order_purchase_timestamp), '%Y-%m') AS cohort_month,
           DATE(MAX(o.order_purchase_timestamp)) AS last_order_date,
           ROUND(TIMESTAMPDIFF(HOUR, MAX(o.order_purchase_timestamp), rd.max_purchase_ts) / 24.0, 1) AS recency_days,
           COUNT(DISTINCT o.order_id) AS frequency,
           ROUND(SUM(oi.price + oi.freight_value), 2) AS monetary
    FROM clean_orders o
    JOIN customers c ON o.customer_id = c.customer_id
    JOIN order_items oi ON o.order_id = oi.order_id
    CROSS JOIN reference_date rd
    WHERE o.is_valid_revenue_order = 1
    GROUP BY c.customer_unique_id, rd.max_purchase_ts
),
rfm_scores AS (
    SELECT customer_unique_id,
           customer_state,
           customer_city,
           first_order_date,
           cohort_month,
           last_order_date,
           recency_days,
           frequency,
           monetary,
           CASE WHEN frequency > 1 THEN 'Repeat Customer' ELSE 'One-Time Customer' END AS customer_type,
           NTILE(4) OVER (ORDER BY recency_days DESC) AS r_score,
           NTILE(4) OVER (ORDER BY frequency ASC, monetary ASC) AS f_score,
           NTILE(4) OVER (ORDER BY monetary ASC) AS m_score
    FROM cust_agg
)
SELECT customer_unique_id,
       customer_state,
       customer_city,
       first_order_date,
       cohort_month,
       last_order_date,
       recency_days,
       frequency,
       monetary,
       customer_type,
       r_score,
       f_score,
       m_score,
       CASE
           WHEN r_score >= 3 AND f_score >= 3 AND m_score >= 3 THEN 'Champions'
           WHEN r_score >= 3 AND (f_score >= 2 OR m_score >= 3) THEN 'Loyal / High-Value Recent'
           WHEN r_score >= 3 THEN 'Recent Low-Spend'
           WHEN r_score = 2 AND m_score >= 3 THEN 'At Risk High-Value'
           WHEN r_score = 1 AND m_score >= 3 THEN 'Cannot Lose (Dormant High-Spend)'
           ELSE 'Hibernating / Low-Engagement'
       END AS rfm_segment
FROM rfm_scores;

-- -----------------------------------------------------------------------------
-- View 5: vw_cohort_retention (Pre-aggregated Monthly Cohort Retention Matrix)
-- -----------------------------------------------------------------------------
DROP VIEW IF EXISTS vw_cohort_retention;
CREATE VIEW vw_cohort_retention AS
WITH customer_monthly_orders AS (
    SELECT DISTINCT
           c.customer_unique_id,
           DATE_FORMAT(o.order_purchase_timestamp, '%Y-%m') AS order_month,
           (YEAR(o.order_purchase_timestamp) * 12 + MONTH(o.order_purchase_timestamp)) AS order_month_idx
    FROM clean_orders o
    JOIN customers c ON o.customer_id = c.customer_id
    WHERE o.is_valid_revenue_order = 1
),
customer_cohorts AS (
    SELECT customer_unique_id,
           order_month_idx,
           MIN(order_month) OVER (PARTITION BY customer_unique_id) AS cohort_month,
           MIN(order_month_idx) OVER (PARTITION BY customer_unique_id) AS cohort_month_idx
    FROM customer_monthly_orders
),
cohort_activity AS (
    SELECT cohort_month,
           (order_month_idx - cohort_month_idx) AS month_number,
           COUNT(DISTINCT customer_unique_id) AS active_customers
    FROM customer_cohorts
    WHERE (order_month_idx - cohort_month_idx) BETWEEN 0 AND 12
    GROUP BY cohort_month, (order_month_idx - cohort_month_idx)
),
cohort_sizes AS (
    SELECT cohort_month,
           active_customers AS cohort_size
    FROM cohort_activity
    WHERE month_number = 0
)
SELECT ca.cohort_month,
       cs.cohort_size,
       ca.month_number,
       ca.active_customers,
       ROUND(ca.active_customers * 100.0 / cs.cohort_size, 2) AS retention_pct
FROM cohort_activity ca
JOIN cohort_sizes cs ON ca.cohort_month = cs.cohort_month;

-- Verification row counts across all 5 Power BI views
SELECT 'vw_fact_orders' AS view_name, COUNT(*) AS row_count FROM vw_fact_orders
UNION ALL
SELECT 'vw_fact_order_items', COUNT(*) FROM vw_fact_order_items
UNION ALL
SELECT 'vw_fact_payments', COUNT(*) FROM vw_fact_payments
UNION ALL
SELECT 'vw_dim_customers_rfm', COUNT(*) FROM vw_dim_customers_rfm
UNION ALL
SELECT 'vw_cohort_retention', COUNT(*) FROM vw_cohort_retention;
