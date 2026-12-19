-- =============================================================================
-- 03_business_analysis.sql
-- Core Business Analysis: 13 Portfolio-Grade SQL Queries (MySQL 8 / SQLite)
-- Uses clean_orders, clean_products, and clean_order_reviews from 02_data_cleaning.sql
-- Note: Revenue is measured on valid revenue orders (excludes 'canceled',
-- 'unavailable', and orphan orders without items) as SUM(price + freight_value).
-- =============================================================================

USE olist_ecommerce;

-- =============================================================================
-- SECTION A: SALES & REVENUE
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Query 1: Overall KPI Summary
-- Business Question: What are Olist's total revenue (product + freight),
-- total valid orders, unique customers, and average order value (AOV)?
-- -----------------------------------------------------------------------------
WITH order_totals AS (
    SELECT o.order_id,
           c.customer_unique_id,
           SUM(oi.price) AS product_revenue,
           SUM(oi.freight_value) AS freight_revenue,
           SUM(oi.price + oi.freight_value) AS order_revenue
    FROM clean_orders o
    JOIN customers c ON o.customer_id = c.customer_id
    JOIN order_items oi ON o.order_id = oi.order_id
    WHERE o.is_valid_revenue_order = 1
    GROUP BY o.order_id, c.customer_unique_id
)
SELECT COUNT(*) AS total_orders,
       COUNT(DISTINCT customer_unique_id) AS unique_customers,
       ROUND(SUM(product_revenue), 2) AS total_product_revenue,
       ROUND(SUM(freight_revenue), 2) AS total_freight_revenue,
       ROUND(SUM(order_revenue), 2) AS total_revenue,
       ROUND(AVG(order_revenue), 2) AS average_order_value
FROM order_totals;

-- -----------------------------------------------------------------------------
-- Query 2: Monthly Revenue Trend & Month-over-Month Growth %
-- Business Question: How does monthly revenue trend over time, and what is
-- the month-over-month (MoM) growth percentage?
-- -----------------------------------------------------------------------------
WITH monthly_sales AS (
    SELECT DATE_FORMAT(o.order_purchase_timestamp, '%Y-%m') AS order_month,
           COUNT(DISTINCT o.order_id) AS total_orders,
           ROUND(SUM(oi.price + oi.freight_value), 2) AS monthly_revenue
    FROM clean_orders o
    JOIN order_items oi ON o.order_id = oi.order_id
    WHERE o.is_valid_revenue_order = 1
    GROUP BY DATE_FORMAT(o.order_purchase_timestamp, '%Y-%m')
)
SELECT order_month,
       total_orders,
       monthly_revenue,
       LAG(monthly_revenue) OVER (ORDER BY order_month) AS prev_month_revenue,
       ROUND(
           (monthly_revenue - LAG(monthly_revenue) OVER (ORDER BY order_month))
           * 100.0 / NULLIF(LAG(monthly_revenue) OVER (ORDER BY order_month), 0),
           2
       ) AS mom_growth_pct
FROM monthly_sales
ORDER BY order_month;

-- -----------------------------------------------------------------------------
-- Query 3: Top 10 Product Categories by Revenue and by Order Count
-- Business Question: Which 10 product categories generate the highest revenue
-- and which 10 have the highest order volume?
-- -----------------------------------------------------------------------------
WITH category_metrics AS (
    SELECT p.category_english,
           COUNT(DISTINCT o.order_id) AS order_count,
           COUNT(*) AS items_sold,
           ROUND(SUM(oi.price + oi.freight_value), 2) AS total_revenue,
           ROUND(SUM(oi.price + oi.freight_value) / COUNT(DISTINCT o.order_id), 2) AS revenue_per_order
    FROM clean_orders o
    JOIN order_items oi ON o.order_id = oi.order_id
    JOIN clean_products p ON oi.product_id = p.product_id
    WHERE o.is_valid_revenue_order = 1
    GROUP BY p.category_english
),
ranked_categories AS (
    SELECT category_english,
           order_count,
           items_sold,
           total_revenue,
           revenue_per_order,
           RANK() OVER (ORDER BY total_revenue DESC) AS revenue_rank,
           RANK() OVER (ORDER BY order_count DESC) AS order_count_rank
    FROM category_metrics
)
SELECT category_english,
       revenue_rank,
       order_count_rank,
       total_revenue,
       order_count,
       items_sold,
       revenue_per_order
FROM ranked_categories
WHERE revenue_rank <= 10 OR order_count_rank <= 10
ORDER BY revenue_rank, order_count_rank;

-- -----------------------------------------------------------------------------
-- Query 4: Revenue by State & High-Volume / Low-AOV States
-- Business Question: How does revenue vary across Brazilian states, and which
-- states exhibit high order volume but below-average order value (AOV)?
-- -----------------------------------------------------------------------------
WITH state_metrics AS (
    SELECT c.customer_state,
           COUNT(DISTINCT o.order_id) AS total_orders,
           COUNT(DISTINCT c.customer_unique_id) AS unique_customers,
           ROUND(SUM(oi.price + oi.freight_value), 2) AS total_revenue,
           ROUND(SUM(oi.price + oi.freight_value) / COUNT(DISTINCT o.order_id), 2) AS aov
    FROM clean_orders o
    JOIN customers c ON o.customer_id = c.customer_id
    JOIN order_items oi ON o.order_id = oi.order_id
    WHERE o.is_valid_revenue_order = 1
    GROUP BY c.customer_state
),
state_benchmarks AS (
    SELECT customer_state,
           total_orders,
           unique_customers,
           total_revenue,
           aov,
           ROUND(total_revenue * 100.0 / SUM(total_revenue) OVER (), 2) AS revenue_share_pct,
           ROUND(AVG(total_orders) OVER (), 1) AS avg_state_orders,
           ROUND(AVG(aov) OVER (), 2) AS avg_state_aov
    FROM state_metrics
)
SELECT customer_state,
       total_orders,
       unique_customers,
       total_revenue,
       revenue_share_pct,
       aov,
       avg_state_orders,
       avg_state_aov,
       CASE
           WHEN total_orders >= avg_state_orders AND aov < avg_state_aov THEN 'High Volume / Low AOV'
           WHEN total_orders >= avg_state_orders AND aov >= avg_state_aov THEN 'High Volume / High AOV'
           WHEN total_orders < avg_state_orders AND aov < avg_state_aov THEN 'Low Volume / Low AOV'
           ELSE 'Low Volume / High AOV'
       END AS state_segment
FROM state_benchmarks
ORDER BY total_revenue DESC;

-- =============================================================================
-- SECTION B: CUSTOMERS
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Query 5: Repeat vs One-Time Customer Share
-- Business Question: What percentage of unique customers place repeat orders
-- versus purchasing only once?
-- -----------------------------------------------------------------------------
WITH customer_order_counts AS (
    SELECT c.customer_unique_id,
           COUNT(DISTINCT o.order_id) AS order_count,
           SUM(oi.price + oi.freight_value) AS lifetime_spend
    FROM clean_orders o
    JOIN customers c ON o.customer_id = c.customer_id
    JOIN order_items oi ON o.order_id = oi.order_id
    WHERE o.is_valid_revenue_order = 1
    GROUP BY c.customer_unique_id
),
customer_segments AS (
    SELECT CASE
               WHEN order_count = 1 THEN 'One-Time Customer'
               ELSE 'Repeat Customer (2+ Orders)'
           END AS customer_type,
           COUNT(*) AS customer_count,
           SUM(order_count) AS total_orders,
           ROUND(SUM(lifetime_spend), 2) AS total_revenue,
           ROUND(AVG(lifetime_spend), 2) AS avg_ltv
    FROM customer_order_counts
    GROUP BY CASE
                 WHEN order_count = 1 THEN 'One-Time Customer'
                 ELSE 'Repeat Customer (2+ Orders)'
             END
)
SELECT customer_type,
       customer_count,
       ROUND(customer_count * 100.0 / SUM(customer_count) OVER (), 2) AS customer_share_pct,
       total_orders,
       ROUND(total_orders * 100.0 / SUM(total_orders) OVER (), 2) AS order_share_pct,
       total_revenue,
       ROUND(total_revenue * 100.0 / SUM(total_revenue) OVER (), 2) AS revenue_share_pct,
       avg_ltv
FROM customer_segments
ORDER BY customer_count DESC;

-- -----------------------------------------------------------------------------
-- Query 6: Monthly Cohort Retention Analysis
-- Business Question: How well do monthly acquisition cohorts retain customers
-- in subsequent months (months 0 through 12)?
-- -----------------------------------------------------------------------------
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
           order_month,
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
JOIN cohort_sizes cs ON ca.cohort_month = cs.cohort_month
ORDER BY ca.cohort_month, ca.month_number;

-- -----------------------------------------------------------------------------
-- Query 7: RFM Customer Segmentation Using NTILE
-- Business Question: How do customers distribute across RFM segments
-- (Champions, Loyal, Potential/Recent, At Risk, Hibernating) using NTILE(4)?
-- -----------------------------------------------------------------------------
WITH reference_date AS (
    SELECT MAX(order_purchase_timestamp) AS max_purchase_ts
    FROM clean_orders
    WHERE is_valid_revenue_order = 1
),
customer_rfm_raw AS (
    SELECT c.customer_unique_id,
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
           recency_days,
           frequency,
           monetary,
           NTILE(4) OVER (ORDER BY recency_days DESC) AS r_score,
           NTILE(4) OVER (ORDER BY frequency ASC, monetary ASC) AS f_score,
           NTILE(4) OVER (ORDER BY monetary ASC) AS m_score
    FROM customer_rfm_raw
),
rfm_segmented AS (
    SELECT customer_unique_id,
           recency_days,
           frequency,
           monetary,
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
    FROM rfm_scores
)
SELECT rfm_segment,
       COUNT(*) AS customer_count,
       ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS customer_share_pct,
       ROUND(AVG(recency_days), 1) AS avg_recency_days,
       ROUND(AVG(frequency), 2) AS avg_frequency,
       ROUND(AVG(monetary), 2) AS avg_monetary,
       ROUND(SUM(monetary), 2) AS total_segment_revenue
FROM rfm_segmented
GROUP BY rfm_segment
ORDER BY total_segment_revenue DESC;

-- =============================================================================
-- SECTION C: DELIVERY & SATISFACTION
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Query 8: Actual vs Estimated Delivery Time by State
-- Business Question: How do actual delivery times compare against estimated
-- delivery windows across Brazilian states?
-- -----------------------------------------------------------------------------
SELECT c.customer_state,
       COUNT(*) AS delivered_orders,
       ROUND(AVG(TIMESTAMPDIFF(HOUR, o.order_purchase_timestamp, o.order_delivered_customer_date) / 24.0), 2) AS avg_actual_days,
       ROUND(AVG(TIMESTAMPDIFF(HOUR, o.order_purchase_timestamp, o.order_estimated_delivery_date) / 24.0), 2) AS avg_estimated_days,
       ROUND(AVG(TIMESTAMPDIFF(HOUR, o.order_delivered_customer_date, o.order_estimated_delivery_date) / 24.0), 2) AS avg_days_ahead_of_estimate,
       ROUND(
           SUM(CASE WHEN o.order_delivered_customer_date > o.order_estimated_delivery_date THEN 1 ELSE 0 END)
           * 100.0 / COUNT(*),
           2
       ) AS late_delivery_pct
FROM clean_orders o
JOIN customers c ON o.customer_id = c.customer_id
WHERE o.is_valid_delivery_order = 1
GROUP BY c.customer_state
ORDER BY avg_actual_days DESC;

-- -----------------------------------------------------------------------------
-- Query 9: Late Delivery % and Its Effect on Review Score
-- Business Question: What percentage of delivered orders arrive late, and how
-- sharply does lateness degrade customer review scores?
-- -----------------------------------------------------------------------------
WITH delivery_reviews AS (
    SELECT o.order_id,
           r.avg_review_score,
           TIMESTAMPDIFF(HOUR, o.order_estimated_delivery_date, o.order_delivered_customer_date) / 24.0 AS days_late,
           CASE
               WHEN o.order_delivered_customer_date <= o.order_estimated_delivery_date THEN 'On Time / Early'
               WHEN TIMESTAMPDIFF(HOUR, o.order_estimated_delivery_date, o.order_delivered_customer_date) / 24.0 <= 3 THEN '1-3 Days Late'
               WHEN TIMESTAMPDIFF(HOUR, o.order_estimated_delivery_date, o.order_delivered_customer_date) / 24.0 <= 7 THEN '4-7 Days Late'
               ELSE '8+ Days Late'
           END AS delivery_timeliness_bucket,
           CASE
               WHEN o.order_delivered_customer_date > o.order_estimated_delivery_date THEN 'Late'
               ELSE 'On Time'
           END AS is_late
    FROM clean_orders o
    JOIN clean_order_reviews r ON o.order_id = r.order_id
    WHERE o.is_valid_delivery_order = 1
)
SELECT delivery_timeliness_bucket,
       is_late,
       COUNT(*) AS order_count,
       ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS order_share_pct,
       ROUND(AVG(avg_review_score), 2) AS avg_review_score,
       ROUND(
           SUM(CASE WHEN avg_review_score <= 1.5 THEN 1 ELSE 0 END) * 100.0 / COUNT(*),
           2
       ) AS one_star_pct
FROM delivery_reviews
GROUP BY delivery_timeliness_bucket, is_late
ORDER BY avg_review_score DESC;

-- -----------------------------------------------------------------------------
-- Query 10: Categories with the Lowest Average Review Score
-- Business Question: Which product categories (with at least 50 orders) have
-- the lowest average customer review scores?
-- -----------------------------------------------------------------------------
WITH category_reviews AS (
    SELECT p.category_english,
           COUNT(DISTINCT o.order_id) AS reviewed_orders,
           ROUND(AVG(r.avg_review_score), 2) AS avg_review_score,
           ROUND(
               SUM(CASE WHEN r.avg_review_score <= 2.0 THEN 1 ELSE 0 END) * 100.0 / COUNT(*),
               2
           ) AS low_rating_pct,
           ROUND(SUM(oi.price + oi.freight_value), 2) AS category_revenue
    FROM clean_orders o
    JOIN order_items oi ON o.order_id = oi.order_id
    JOIN clean_products p ON oi.product_id = p.product_id
    JOIN clean_order_reviews r ON o.order_id = r.order_id
    WHERE o.is_valid_revenue_order = 1
    GROUP BY p.category_english
    HAVING COUNT(DISTINCT o.order_id) >= 50
)
SELECT RANK() OVER (ORDER BY avg_review_score ASC) AS lowest_score_rank,
       category_english,
       reviewed_orders,
       avg_review_score,
       low_rating_pct,
       category_revenue
FROM category_reviews
ORDER BY avg_review_score ASC
LIMIT 15;

-- =============================================================================
-- SECTION D: SELLERS & PAYMENTS
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Query 11: Top 10 Sellers by Revenue with Average Rating
-- Business Question: Who are the top 10 sellers by revenue, and what is their
-- order volume and average customer rating?
-- -----------------------------------------------------------------------------
WITH seller_perf AS (
    SELECT s.seller_id,
           s.seller_city,
           s.seller_state,
           COUNT(DISTINCT o.order_id) AS total_orders,
           COUNT(*) AS items_sold,
           ROUND(SUM(oi.price + oi.freight_value), 2) AS total_revenue,
           ROUND(AVG(r.avg_review_score), 2) AS avg_review_score
    FROM clean_orders o
    JOIN order_items oi ON o.order_id = oi.order_id
    JOIN sellers s ON oi.seller_id = s.seller_id
    LEFT JOIN clean_order_reviews r ON o.order_id = r.order_id
    WHERE o.is_valid_revenue_order = 1
    GROUP BY s.seller_id, s.seller_city, s.seller_state
)
SELECT RANK() OVER (ORDER BY total_revenue DESC) AS seller_rank,
       seller_id,
       seller_city,
       seller_state,
       total_orders,
       items_sold,
       total_revenue,
       avg_review_score
FROM seller_perf
ORDER BY total_revenue DESC
LIMIT 10;

-- -----------------------------------------------------------------------------
-- Query 12: Payment Method Distribution and Installment Patterns
-- Business Question: How do customers pay across payment types, and what are
-- the installment patterns (1x vs multi-installment financing)?
-- -----------------------------------------------------------------------------
WITH valid_payments AS (
    SELECT op.payment_type,
           op.payment_installments,
           op.payment_value
    FROM order_payments op
    JOIN clean_orders o ON op.order_id = o.order_id
    WHERE o.is_valid_revenue_order = 1
      AND op.payment_type <> 'not_defined'
)
SELECT payment_type,
       COUNT(*) AS payment_count,
       ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS tx_share_pct,
       ROUND(SUM(payment_value), 2) AS total_payment_value,
       ROUND(SUM(payment_value) * 100.0 / SUM(SUM(payment_value)) OVER (), 2) AS value_share_pct,
       ROUND(AVG(payment_value), 2) AS avg_payment_value,
       ROUND(AVG(payment_installments), 2) AS avg_installments,
       MAX(payment_installments) AS max_installments,
       SUM(CASE WHEN payment_installments <= 1 THEN 1 ELSE 0 END) AS single_installment_tx,
       SUM(CASE WHEN payment_installments BETWEEN 2 AND 6 THEN 1 ELSE 0 END) AS mid_installment_2_to_6_tx,
       SUM(CASE WHEN payment_installments >= 7 THEN 1 ELSE 0 END) AS high_installment_7_plus_tx
FROM valid_payments
GROUP BY payment_type
ORDER BY total_payment_value DESC;

-- -----------------------------------------------------------------------------
-- Query 13: Yearly Running Total of Revenue (YTD & Cumulative)
-- Business Question: How does cumulative Year-to-Date (YTD) revenue build each
-- month within each calendar year?
-- -----------------------------------------------------------------------------
WITH monthly_rev AS (
    SELECT YEAR(o.order_purchase_timestamp) AS order_year,
           DATE_FORMAT(o.order_purchase_timestamp, '%Y-%m') AS order_month,
           COUNT(DISTINCT o.order_id) AS monthly_orders,
           ROUND(SUM(oi.price + oi.freight_value), 2) AS monthly_revenue
    FROM clean_orders o
    JOIN order_items oi ON o.order_id = oi.order_id
    WHERE o.is_valid_revenue_order = 1
    GROUP BY YEAR(o.order_purchase_timestamp),
             DATE_FORMAT(o.order_purchase_timestamp, '%Y-%m')
)
SELECT order_year,
       order_month,
       monthly_orders,
       monthly_revenue,
       ROUND(SUM(monthly_revenue) OVER (
           PARTITION BY order_year
           ORDER BY order_month
       ), 2) AS ytd_running_total,
       ROUND(SUM(monthly_revenue) OVER (
           ORDER BY order_month
       ), 2) AS cumulative_all_time_revenue
FROM monthly_rev
ORDER BY order_month;
