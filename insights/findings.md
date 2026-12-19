# Key Findings & Business Recommendations — Olist E-Commerce Analysis

> **Scope & Definitions:** All revenue and customer KPIs below are computed from [sql/03_business_analysis.sql](../sql/03_business_analysis.sql) across **98,199 valid revenue orders** (`order_status NOT IN ('canceled', 'unavailable')` with at least one line item) placed by **94,983 unique customers** between September 2016 and September 2018. Revenue is measured as `SUM(price + freight_value)` (`R$ 15,735,527.03` total: `R$ 13,494,400.74` product GMV + `R$ 2,241,126.29` freight).

---

## Data Quality Audit Summary

Before analysis, [sql/02_data_cleaning.sql](../sql/02_data_cleaning.sql) audited all 9 raw tables (1,550,927 total raw rows) and resolved six structural issues non-destructively:

1. **Geolocation Duplicates (261,831 exact duplicates):** `olist_geolocation_dataset.csv` contained 1,000,163 rows with 261,831 exact duplicate rows and multiple coordinates per zip code. Collapsed into `clean_geolocation` (19,015 unique zip-code centroids).
2. **Multi-Review Fan-Out (551 extra review rows):** `order_reviews` had 99,224 rows across 98,673 distinct orders (`98,410` unique `review_id`s). Aggregated 1-to-1 by `order_id` in `clean_order_reviews` to prevent revenue double-counting on joins.
3. **Orphan Orders Without Items (775 orders):** 603 `unavailable`, 164 `canceled`, 5 `created`, 2 `invoiced`, and 1 `shipped` order had zero rows in `order_items`. Flagged via `has_items` and `is_valid_revenue_order` in `clean_orders`.
4. **Timestamp Anomalies:** 23 orders showed `delivered_customer_date < delivered_carrier_date`, 1,359 showed `delivered_carrier_date < order_approved_at`, and 8 `delivered` orders had `NULL` delivery timestamps. Flagged via `is_valid_delivery_order` (96,470 valid delivered orders) and `has_inverted_intermediate_ts`.
5. **Untranslated & Missing Product Categories:** 610 products had `NULL` categories (labeled `'uncategorized'`), and 2 categories (`pc_gamer`: 3 products; `portateis_cozinha_e_preparadores_de_alimentos`: 10 products) were missing from the translation table and backfilled.
6. **Payment Anomalies & Schema Typos:** 3 `not_defined` payment rows (all `payment_value <= 0`) were excluded from payment distribution views; 6 `voucher` rows had `<= 0` value. Raw `products` column typos (`product_name_lenght`, `product_description_lenght`) were normalized at load time.

---

## 6 Key Analytical Insights

### 1. Strong Top-Line Growth Driven by Black Friday & 2018 Expansion
- Olist generated **R\$ 15,735,527.03** across **98,199 orders** with an overall **AOV of R\$ 160.24** (of which freight accounts for **R\$ 2,241,126.29**, or **14.24%** of total order value).
- Monthly revenue surged through 2017, peaking during **November 2017 (Black Friday)** at **R\$ 1,172,191.68** across **7,421 orders**—a **+53.28% MoM jump** over October 2017 (`R$ 764,756.03`).
- Full-year 2017 closed at **R\$ 7,090,569.24**, whereas **2018 YTD (Jan–Sep 1)** already reached **R\$ 8,593,303.96** (**+21.19%** above all of 2017 despite four fewer months in the dataset).

### 2. Severe Retention Bottleneck: 96.96% One-Time Buyers
- **96.96%** of unique customers (`92,096` of `94,983`) placed only **one order**, while just **3.04%** (`2,887` customers) made repeat purchases.
- Yet repeat customers generated **6.21%** of total orders (`6,103`) and **5.66%** of revenue (`R$ 890,215.21`), achieving an average LTV of **R\$ 308.35** vs. **R\$ 161.19** for one-time buyers (**1.91× higher**).
- Monthly cohort retention confirms this is systemic across all periods: **Month-1 retention never exceeded 0.71%** in any 2017–2018 cohort (ranging between **0.22% and 0.71%**), and RFM segmentation shows **23,238 high-spend customers** (`At Risk High-Value` + `Cannot Lose`, totaling **R\$ 6,244,741.17** or **39.69%** of historical revenue) have gone dormant for **282.5 to 458.2 days** on average.

### 3. Late Deliveries Trigger a Review Score Cliff (4.29 -> 1.73)
- Across **96,470** valid delivered orders, Olist delivered in **12.56 days** on average—well ahead of the conservative **23.74-day** estimated window—with an overall late delivery rate of **8.11%** (`7,826` late orders) and an overall average review score of **4.16**.
- Among the **95,824** reviewed delivered orders, lateness destroys customer satisfaction non-linearly:
  - **On Time / Early (92.01% of orders):** **4.29** avg score | **6.56%** 1-star reviews
  - **1–3 Days Late (2.75%):** **3.77** avg score | **13.69%** 1-star reviews
  - **4–7 Days Late (1.85%):** **2.32** avg score | **53.02%** 1-star reviews
  - **8+ Days Late (3.39%):** **1.73** avg score | **68.67%** 1-star reviews
- Orders arriving **8+ days late** are over **10× more likely** to receive a 1-star review than on-time orders.

### 4. Southeast Concentration vs. Northeast Logistics & AOV Divide
- **São Paulo (SP)** alone accounts for **37.36%** of total revenue (**R\$ 5,878,132.06**, `41,125` orders) and enjoys the fastest fulfillment (**8.76 days** actual delivery, **5.89%** late).
- However, all top 5 volume states (**SP, RJ, MG, RS, PR**, representing **73.15%** of revenue) fall into the **High Volume / Low AOV** quadrant (`R$ 142.93`–`R$ 166.63` vs. the 27-state unweighted average AOV of `R$ 198.36`).
- Meanwhile, **Rio de Janeiro (RJ)**—Olist's #2 market (`12,697` orders, `13.45%` revenue share)—suffers a **13.47%** late delivery rate (`15.31` avg days), more than double SP's rate. Remote Northern/Northeastern states face even sharper friction: **AL** (`23.93%` late), **MA** (`19.67%` late), **PI** (`15.97%` late), and **RR** (`29.39` avg actual delivery days).

### 5. Category Revenue Leaders vs. Volume & Satisfaction Friction
- **Health & Beauty** leads all categories in revenue at **R\$ 1,437,665.78** (`8,800` orders), while **Bed Bath Table** leads in order volume (`9,399` orders, **R\$ 1,240,386.13**) and **Watches & Gifts** commands the highest ticket size among top categories (**R\$ 231.67/order**, `R$ 1,298,292.47` total).
- Among categories with >= 50 reviewed orders, **Office Furniture** ranks worst in customer satisfaction (**3.49** avg score, **26.13%** 1–2 star reviews across `1,262` orders), followed by **Fashion Male Clothing** (**3.66**) and **Fixed Telephony** (**3.71**). Even high-volume **Bed Bath Table** (`9,295` reviewed orders, `R$ 1.23M`) averages just **3.90** (`18.66%` low ratings), signaling quality/expectation gaps in core home goods.

### 6. Credit Card Installments Power 78.47% of Payment Value; Top Seller Quality Varies
- **Credit cards** account for **74.00%** of payment transactions (`75,901`) and **78.47%** of payment value (**R\$ 12,349,453.71**), averaging **3.51 installments** (`66.87%` of card transactions use 2+ installments, including `12,049` purchases at 7+ installments). **Boleto** is second at **19.05%** of transactions (**R\$ 2,826,476.09**).
- Marketplace supply is heavily concentrated in SP (9 of the top 10 revenue sellers). While top seller `4869f7a5dfa277a7dca6462dcf3b52b2` (`R$ 249,393.44`) maintains a **4.13** rating, #2 seller `7c67e1448b00f6e969d365cea6b010ab` (`R$ 239,536.44`, `1,364` items) averages only **3.34**, showing that high GMV volume does not guarantee seller quality.

---

## 3 Business Recommendations

1. **Launch Proactive "4-Day Delay" SLA Interventions & Re-route RJ/Northeast Fulfillment:**
   - *Evidence:* Review scores collapse from `3.77` (1–3 days late) to `2.32` (4–7 days late) and `1.73` (8+ days late), while RJ (`13.47%` late) and AL/MA/PI (`15.97%`–`23.93%` late) drive disproportionate delays.
   - *Action:* Trigger automated customer notifications + freight-fee vouchers as soon as carrier tracking projects >3 days past the SLA, and incentivize sellers in `office_furniture` and `bed_bath_table` to pre-position inventory in RJ/Northeast regional hubs.

2. **Deploy Targeted Win-Back & Second-Order Retention Campaigns to High-Value Dormant RFM Segments:**
   - *Evidence:* Only `3.04%` of customers repeat, yet repeat buyers spend `1.91×` more (`R$ 308.35` vs. `R$ 161.19`), and `23,238` `At Risk High-Value` / `Cannot Lose` customers represent **R\$ 6.24M** in past spend.
   - *Action:* Introduce a 30-day post-delivery cross-sell voucher (e.g., pairing `health_beauty` or `bed_bath_table` refills with `0%`-interest 3–6x credit card installment promos) aimed at lifting Month-1 cohort retention from `<0.75%` to `3%+`.

3. **Enforce Seller Rating & Quality Gates on High-GMV / Low-Rating Categories & Merchants:**
   - *Evidence:* #2 seller `7c67e1448b00f6e969d365cea6b010ab` (`R$ 239.5k`) holds a `3.34` rating, and `office_furniture` (`3.49` avg) + `bed_bath_table` (`3.90` avg) suffer high 1–2 star rates.
   - *Action:* Flag sellers falling below a `3.75` rolling 90-day rating for mandatory shipping-limit audits and improved packaging/dimension accuracy before granting featured placement or Black Friday promotions.
