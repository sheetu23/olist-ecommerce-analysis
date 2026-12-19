-- =============================================================================
-- 02_data_cleaning.sql
-- Data Quality Audit & Non-Destructive Cleaning Layer (MySQL 8 / SQLite)
-- =============================================================================
-- Strategy:
--   Raw tables remain untouched for auditability. This script:
--   1. Audits nulls, duplicates, invalid/inverted timestamps, orphan orders,
--      untranslated product categories, and payment anomalies.
--   2. Backfills the 2 missing category translations safely.
--   3. Creates standardized clean tables/views:
--        - clean_geolocation (deduplicated zip-code centroids)
--        - clean_products    (English category names + 'uncategorized' fallback)
--        - clean_orders      (validity flags for revenue and delivery timestamps)
--        - clean_order_reviews (1 row per order_id to prevent join fan-out)
-- =============================================================================

USE olist_ecommerce;

-- -----------------------------------------------------------------------------
-- AUDIT 1: Null value check across core tables
-- -----------------------------------------------------------------------------
-- Question: Which key columns contain NULL values and how many rows are affected?
SELECT 'orders' AS table_name,
       COUNT(*) AS total_rows,
       SUM(CASE WHEN order_approved_at IS NULL THEN 1 ELSE 0 END) AS null_approved_at,
       SUM(CASE WHEN order_delivered_carrier_date IS NULL THEN 1 ELSE 0 END) AS null_carrier_date,
       SUM(CASE WHEN order_delivered_customer_date IS NULL THEN 1 ELSE 0 END) AS null_delivered_date
FROM orders;

SELECT 'products' AS table_name,
       COUNT(*) AS total_rows,
       SUM(CASE WHEN product_category_name IS NULL THEN 1 ELSE 0 END) AS null_category,
       SUM(CASE WHEN product_weight_g IS NULL THEN 1 ELSE 0 END) AS null_weight
FROM products;

SELECT 'order_reviews' AS table_name,
       COUNT(*) AS total_rows,
       SUM(CASE WHEN review_comment_title IS NULL THEN 1 ELSE 0 END) AS null_comment_title,
       SUM(CASE WHEN review_comment_message IS NULL THEN 1 ELSE 0 END) AS null_comment_message
FROM order_reviews;

-- -----------------------------------------------------------------------------
-- AUDIT 2: Duplicate checks (geolocation & order_reviews & customers)
-- -----------------------------------------------------------------------------
-- Question: Are there exact duplicate rows or non-unique natural keys?
SELECT 'geolocation_exact_duplicates' AS check_name,
       (SELECT COUNT(*) FROM geolocation) AS raw_rows,
       (SELECT COUNT(*) FROM (
           SELECT DISTINCT geolocation_zip_code_prefix, geolocation_lat, geolocation_lng,
                           geolocation_city, geolocation_state
           FROM geolocation
       ) d) AS distinct_rows,
       (SELECT COUNT(*) FROM geolocation) - (SELECT COUNT(*) FROM (
           SELECT DISTINCT geolocation_zip_code_prefix, geolocation_lat, geolocation_lng,
                           geolocation_city, geolocation_state
           FROM geolocation
       ) d2) AS exact_duplicate_rows;

SELECT 'order_reviews_cardinality' AS check_name,
       COUNT(*) AS total_review_rows,
       COUNT(DISTINCT review_id) AS unique_review_ids,
       COUNT(DISTINCT order_id) AS unique_order_ids
FROM order_reviews;

SELECT 'customers_unique_vs_order_ids' AS check_name,
       COUNT(*) AS total_customer_ids,
       COUNT(DISTINCT customer_unique_id) AS unique_people
FROM customers;

-- -----------------------------------------------------------------------------
-- AUDIT 3: Invalid or inverted timestamps & delivered orders missing delivery date
-- -----------------------------------------------------------------------------
-- Question: Are there orders with logically impossible timestamp sequences?
SELECT 'order_timestamp_anomalies' AS check_name,
       SUM(CASE WHEN order_delivered_customer_date < order_purchase_timestamp THEN 1 ELSE 0 END) AS delivered_before_purchase,
       SUM(CASE WHEN order_delivered_customer_date < order_delivered_carrier_date THEN 1 ELSE 0 END) AS delivered_before_carrier,
       SUM(CASE WHEN order_delivered_carrier_date < order_approved_at THEN 1 ELSE 0 END) AS carrier_before_approved,
       SUM(CASE WHEN order_approved_at < order_purchase_timestamp THEN 1 ELSE 0 END) AS approved_before_purchase,
       SUM(CASE WHEN order_status = 'delivered' AND order_delivered_customer_date IS NULL THEN 1 ELSE 0 END) AS delivered_status_null_date
FROM orders;

-- -----------------------------------------------------------------------------
-- AUDIT 4: Orders without line items (orphan orders by status)
-- -----------------------------------------------------------------------------
-- Question: How many orders have zero rows in order_items, and what are their statuses?
SELECT o.order_status,
       COUNT(*) AS orders_without_items
FROM orders o
LEFT JOIN (SELECT DISTINCT order_id FROM order_items) oi
       ON o.order_id = oi.order_id
WHERE oi.order_id IS NULL
GROUP BY o.order_status
ORDER BY orders_without_items DESC;

-- -----------------------------------------------------------------------------
-- AUDIT 5: Untranslated product categories & payment anomalies
-- -----------------------------------------------------------------------------
-- Question: Which product categories lack English translations?
SELECT p.product_category_name,
       COUNT(*) AS product_count
FROM products p
LEFT JOIN product_category_translation t
       ON p.product_category_name = t.product_category_name
WHERE p.product_category_name IS NOT NULL
  AND t.product_category_name IS NULL
GROUP BY p.product_category_name;

-- Question: Are there undefined payment types or zero/negative payment values?
SELECT payment_type,
       COUNT(*) AS payment_rows,
       SUM(CASE WHEN payment_value <= 0 THEN 1 ELSE 0 END) AS zero_or_negative_payments
FROM order_payments
GROUP BY payment_type
ORDER BY payment_rows DESC;

-- =============================================================================
-- CLEANING TRANSFORMATIONS
-- =============================================================================

-- 1. Backfill the 2 categories present in products but missing from translation CSV
INSERT INTO product_category_translation (product_category_name, product_category_name_english)
SELECT 'pc_gamer', 'pc_gamer'
WHERE NOT EXISTS (
    SELECT 1 FROM product_category_translation WHERE product_category_name = 'pc_gamer'
);

INSERT INTO product_category_translation (product_category_name, product_category_name_english)
SELECT 'portateis_cozinha_e_preparadores_de_alimentos', 'kitchen_portable_appliances'
WHERE NOT EXISTS (
    SELECT 1 FROM product_category_translation
    WHERE product_category_name = 'portateis_cozinha_e_preparadores_de_alimentos'
);

-- 2. Materialize deduplicated geolocation centroids (1 row per zip code prefix)
--    Eliminates 261,831 exact duplicates + multi-coordinate noise.
DROP TABLE IF EXISTS clean_geolocation;
CREATE TABLE clean_geolocation AS
SELECT geolocation_zip_code_prefix AS zip_code_prefix,
       ROUND(AVG(geolocation_lat), 6) AS avg_lat,
       ROUND(AVG(geolocation_lng), 6) AS avg_lng,
       MIN(geolocation_city) AS city,
       MIN(geolocation_state) AS state
FROM geolocation
GROUP BY geolocation_zip_code_prefix;

-- 3. Materialize 1-to-1 order review summary (1 row per order_id)
--    Prevents join fan-out when combining order_reviews with order_items/payments.
DROP TABLE IF EXISTS clean_order_reviews;
CREATE TABLE clean_order_reviews AS
SELECT order_id,
       ROUND(AVG(review_score), 2) AS avg_review_score,
       MAX(review_score) AS latest_review_score,
       COUNT(*) AS review_count,
       MAX(review_creation_date) AS latest_review_date
FROM order_reviews
GROUP BY order_id;

-- 4. Clean products view: translates categories to English and fills NULLs as 'uncategorized'
DROP VIEW IF EXISTS clean_products;
CREATE VIEW clean_products AS
SELECT p.product_id,
       COALESCE(p.product_category_name, 'uncategorized') AS product_category_name_pt,
       COALESCE(t.product_category_name_english, p.product_category_name, 'uncategorized') AS category_english,
       p.product_name_length,
       p.product_description_length,
       p.product_photos_qty,
       p.product_weight_g,
       p.product_length_cm,
       p.product_height_cm,
       p.product_width_cm
FROM products p
LEFT JOIN product_category_translation t
       ON p.product_category_name = t.product_category_name;

-- 5. Clean orders view: adds item presence & data-quality flags without dropping rows
DROP VIEW IF EXISTS clean_orders;
CREATE VIEW clean_orders AS
WITH item_orders AS (
    SELECT DISTINCT order_id FROM order_items
)
SELECT o.order_id,
       o.customer_id,
       o.order_status,
       o.order_purchase_timestamp,
       o.order_approved_at,
       o.order_delivered_carrier_date,
       o.order_delivered_customer_date,
       o.order_estimated_delivery_date,
       CASE WHEN io.order_id IS NOT NULL THEN 1 ELSE 0 END AS has_items,
       CASE
           WHEN o.order_status NOT IN ('canceled', 'unavailable')
            AND io.order_id IS NOT NULL
           THEN 1 ELSE 0
       END AS is_valid_revenue_order,
       CASE
           WHEN o.order_status = 'delivered'
            AND o.order_delivered_customer_date IS NOT NULL
            AND o.order_delivered_customer_date >= o.order_purchase_timestamp
           THEN 1 ELSE 0
       END AS is_valid_delivery_order,
       CASE
           WHEN (o.order_delivered_customer_date IS NOT NULL
                 AND o.order_delivered_carrier_date IS NOT NULL
                 AND o.order_delivered_customer_date < o.order_delivered_carrier_date)
             OR (o.order_delivered_carrier_date IS NOT NULL
                 AND o.order_approved_at IS NOT NULL
                 AND o.order_delivered_carrier_date < o.order_approved_at)
           THEN 1 ELSE 0
       END AS has_inverted_intermediate_ts
FROM orders o
LEFT JOIN item_orders io ON o.order_id = io.order_id;

-- Verification summary of clean tables/views
SELECT 'clean_geolocation' AS object_name, COUNT(*) AS row_count FROM clean_geolocation
UNION ALL
SELECT 'clean_order_reviews', COUNT(*) FROM clean_order_reviews
UNION ALL
SELECT 'clean_products', COUNT(*) FROM clean_products
UNION ALL
SELECT 'clean_orders', COUNT(*) FROM clean_orders;
