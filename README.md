# Olist Brazilian E-Commerce Sales Analysis

An end-to-end Data Analyst portfolio project analyzing **99,441 marketplace orders** (**R\$ 15.74M** in gross order value) from the **Olist Brazilian E-Commerce Public Dataset** using **SQL (MySQL 8 / SQLite)**, **Python (Pandas)**, and **Power BI**.

---

## Problem Statement

Olist connects thousands of small Brazilian merchants to major online retail channels. While gross merchandise value grew rapidly between 2017 and 2018, marketplace leadership needs clear visibility into:
1. **Revenue & Category Drivers:** Where growth is concentrated across months, states, categories, and payment installments.
2. **Customer Retention:** Why repeat purchase rates remain low and which dormant customer segments represent the highest win-back value.
3. **Delivery & Satisfaction:** How shipping delays across Brazilian states affect customer review scores and which categories/sellers pose quality risks.

---

## Dataset

Source: [Brazilian E-Commerce Public Dataset by Olist (Kaggle)](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce)

9 relational CSV tables (**1,550,927 total raw rows** across 2016–2018):
- `olist_orders_dataset.csv` (`99,441` rows)
- `olist_order_items_dataset.csv` (`112,650` rows)
- `olist_customers_dataset.csv` (`99,441` rows | `96,096` unique customers)
- `olist_products_dataset.csv` (`32,951` rows)
- `olist_sellers_dataset.csv` (`3,095` rows)
- `olist_order_payments_dataset.csv` (`103,886` rows)
- `olist_order_reviews_dataset.csv` (`99,224` rows)
- `olist_geolocation_dataset.csv` (`1,000,163` rows)
- `product_category_name_translation.csv` (`71` rows)

---

## Tech Stack & Database Fallback

- **SQL:** **MySQL 8** (primary schema, cleaning, 13 business analysis queries, and 5 Power BI views)
  - *Automatic SQLite Fallback:* If MySQL 8 is unavailable or credentials are not configured, [scripts/load_data.py](scripts/load_data.py) and [scripts/run_sql.py](scripts/run_sql.py) automatically fall back to **SQLite 3** (`data/olist.db`) and adapt MySQL date/DDL syntax transparently. *(Verified end-to-end against SQLite 3.42.0; MySQL 8 is supported via environment variables.)*
- **Python:** `pandas`, `pymysql`, `sqlite3` for schema-safe batch loading, column normalization, and query output verification.
- **BI & Visualization:** **Power BI Desktop** — full 3-page dashboard specification, star-schema views, DAX measures, and build guide in [powerbi/dashboard_spec.md](powerbi/dashboard_spec.md).

---

## Project Structure

```text
olist-ecommerce-analysis/
├── data/
│   └── raw/                     # 9 Kaggle CSVs (gitignored)
├── sql/
│   ├── 01_schema.sql            # Relational schema with PKs, FKs, and indexes
│   ├── 02_data_cleaning.sql     # Data quality audit + clean_* views/tables
│   ├── 03_business_analysis.sql # 13 commented SQL queries (CTEs, Window Functions)
│   └── 04_views_for_powerbi.sql # 5 Star-schema views for Power BI import
├── scripts/
│   ├── load_data.py             # CSV loader with MySQL 8 -> SQLite fallback & row checks
│   └── run_sql.py               # SQL runner & CSV output exporter
├── powerbi/
│   └── dashboard_spec.md        # 3-page dashboard layout, DAX measures & build guide
├── insights/
│   ├── findings.md              # 6 data-backed insights & 3 recommendations
│   └── query_outputs/           # Saved CSV outputs from all SQL queries
├── screenshots/                 # Power BI dashboard screenshots (Page 1–3)
├── .gitignore
└── README.md
```

---

## Analytical Approach & Data Cleaning

1. **Relational Modeling ([sql/01_schema.sql](sql/01_schema.sql)):** Defined primary keys, foreign keys, 5-digit zero-padded zip codes, and composite keys (`(review_id, order_id)` for multi-order checkout reviews).
2. **Non-Destructive Data Cleaning ([sql/02_data_cleaning.sql](sql/02_data_cleaning.sql)):**
   - Collapsed **261,831 exact geolocation duplicates** (and 1M+ coordinates) into **19,015** zip-code centroids (`clean_geolocation`).
   - Rolled up **99,224 reviews** to **98,673** 1-to-1 order rows (`clean_order_reviews`) to avoid revenue fan-out on joins.
   - Flagged **775 orphan orders** without items, **23** orders delivered before carrier handoff, **1,359** carrier handoffs before approval, and **8** delivered orders missing delivery timestamps (`clean_orders`).
   - Backfilled 2 untranslated categories (`pc_gamer`, `portateis_cozinha_e_preparadores_de_alimentos`) and mapped `610` `NULL` product categories to `'uncategorized'` (`clean_products`).
3. **Business SQL Analysis ([sql/03_business_analysis.sql](sql/03_business_analysis.sql)):** Built 13 queries using CTEs, `LAG`, `RANK`, `NTILE`, and `SUM() OVER` covering Sales, Geography, Repeat Rate, Cohort Retention, RFM, Delivery SLAs, Categories, Sellers, and Payments.
4. **BI Layer ([sql/04_views_for_powerbi.sql](sql/04_views_for_powerbi.sql)):** Exposed 5 grain-safe views (`vw_fact_orders`, `vw_fact_order_items`, `vw_fact_payments`, `vw_dim_customers_rfm`, `vw_cohort_retention`).

---

## Key Insights (Verified Query Results)

- **Scale & Growth:** **98,199 valid orders** from **94,983 unique customers** generated **R\$ 15,735,527.03** (**R\$ 160.24 AOV**). Revenue surged **+53.28% MoM** during November 2017 Black Friday (`R$ 1,172,191.68`), and 2018 YTD (`R$ 8,593,303.96`) already surpassed full-year 2017 (`R$ 7,090,569.24`) by **+21.19%**.
- **Retention Gap:** **96.96%** of customers (`92,096`) purchased only once; the **3.04%** repeat segment (`2,887`) averaged **R\$ 308.35 LTV** vs. **R\$ 161.19** for one-time buyers (**1.91×**). Monthly Month-1 cohort retention stayed between **0.22% and 0.71%**.
- **Dormant Revenue Pool:** RFM segmentation flagged **23,238** `At Risk High-Value` and `Cannot Lose` customers representing **R\$ 6,244,741.17** (**39.69%** of total revenue) with average recency of **282.5–458.2 days**.
- **Delivery Cliff:** Overall late delivery rate is **8.11%** (`12.56` avg actual vs. `23.74` estimated days), but review scores plunge from **4.29** (on-time, `6.56%` 1-star) to **2.32** (`4–7` days late, `53.02%` 1-star) and **1.73** (`8+` days late, **68.67%** 1-star).
- **Geography & Categories:** **SP** drives **37.36%** of revenue (`R$ 5.88M`) at the lowest state AOV (**R\$ 142.93**) and fastest delivery (`8.76` days, `5.89%` late), while **RJ** (`13.45%` revenue) suffers **13.47%** late deliveries and **AL** reaches **23.93%**. **Health & Beauty** leads revenue (**R\$ 1.44M**), while **Office Furniture** posts the lowest satisfaction (**3.49** avg score).
- **Payments:** Credit cards power **78.47%** of payment value (**R\$ 12.35M**), averaging **3.51 installments** (`66.87%` paid in 2+ installments).

Full details and recommendations: [insights/findings.md](insights/findings.md).

---

## Dashboard Screenshots

Interactive Power BI workbook: [powerbi/olist_sales_dashboard.pbix](powerbi/olist_sales_dashboard.pbix) (built from [powerbi/dashboard_spec.md](powerbi/dashboard_spec.md)).

### Page 1: Sales Overview
*KPIs, Monthly Revenue & MoM Growth %, Top 10 Categories, State Orders vs. AOV, Payment Mix*
![Sales Overview](screenshots/01_sales_overview.png)

### Page 2: Customer Insights
*Unique Customers, Repeat vs. One-Time LTV, RFM Segments, Monthly Cohort Retention*
![Customer Insights](screenshots/02_customer_insights.png)

### Page 3: Delivery & Satisfaction
*Delivery Lateness vs. Review Score, State Delivery SLA, Category & Seller Ratings*
![Delivery and Satisfaction](screenshots/03_delivery_satisfaction.png)

---

## How to Run

1. **Install Python dependencies:**
   ```bash
   pip install pandas pymysql
   ```
2. **Download the Kaggle dataset:** Place all 9 CSVs into `data/raw/`.
3. **Load data into MySQL 8 (or automatic SQLite fallback):**
   ```bash
   # Optional for MySQL 8: set MYSQL_HOST, MYSQL_USER, MYSQL_PASSWORD, MYSQL_DATABASE
   python scripts/load_data.py
   ```
4. **Run cleaning, analysis queries, and Power BI views:**
   ```bash
   python scripts/run_sql.py sql/02_data_cleaning.sql --save-prefix cleaning_audit
   python scripts/run_sql.py sql/03_business_analysis.sql --save-prefix q
   python scripts/run_sql.py sql/04_views_for_powerbi.sql --save-prefix pbi_views_check
   ```
