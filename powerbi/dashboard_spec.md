# Power BI Dashboard Specification — Olist E-Commerce Sales Analysis

This specification defines a 3-page executive Power BI report built on top of the 5 SQL views created in [sql/04_views_for_powerbi.sql](../sql/04_views_for_powerbi.sql).

---

## 1. Data Model & Connection Setup

### Option A: Connect Directly to MySQL 8 (Recommended for Production)
1. Open **Power BI Desktop** -> **Get Data** -> **MySQL database**.
2. Enter Server (`localhost:3306`) and Database (`olist_ecommerce`).
3. Import the 5 views:
   - `vw_fact_orders`
   - `vw_fact_order_items`
   - `vw_fact_payments`
   - `vw_dim_customers_rfm`
   - `vw_cohort_retention`

### Option B: Connect via SQLite Fallback (ODBC or Exported CSVs)
- **Via ODBC:** Install the [SQLite ODBC Driver](http://www.ch-werner.de/sqliteodbc/), create a System DSN pointing to `data/olist.db`, and use **Get Data -> ODBC**.
- **Via CSV (zero-driver option):** Export the 5 views to CSV with Python (`SELECT * FROM vw_...`) and load via **Get Data -> Text/CSV**.

### Create a Dedicated Date Table (`DimDate`)
In **Modeling -> New Table**, create a contiguous calendar table so Power BI time-intelligence functions (`TOTALYTD`, `DATEADD`) work reliably:

```dax
DimDate =
ADDCOLUMNS (
    CALENDAR ( DATE ( 2016, 9, 1 ), DATE ( 2018, 10, 31 ) ),
    "Year", YEAR ( [Date] ),
    "Month Number", MONTH ( [Date] ),
    "Month Name", FORMAT ( [Date], "MMM" ),
    "Year-Month", FORMAT ( [Date], "YYYY-MM" ),
    "Year-Month Sort", YEAR ( [Date] ) * 100 + MONTH ( [Date] ),
    "Quarter", "Q" & QUARTER ( [Date] )
)
```
- Right-click `DimDate` -> **Mark as date table** -> select `[Date]`.
- Select `[Year-Month]` -> **Sort by column** -> `[Year-Month Sort]`.

### Model Relationships (Model View)
Configure **single-direction** (`Dim -> Fact`) relationships so filters never create ambiguous paths:
1. `DimDate[Date]` (1) -> (*) `vw_fact_orders[order_date]` (Active)
2. `DimDate[Date]` (1) -> (*) `vw_fact_order_items[order_date]` (Active)
3. `DimDate[Date]` (1) -> (*) `vw_fact_payments[order_date]` (Active)
4. `vw_dim_customers_rfm[customer_unique_id]` (1) -> (*) `vw_fact_orders[customer_unique_id]` (Active)
5. `vw_fact_orders[order_id]` (1) -> (*) `vw_fact_order_items[order_id]` (Inactive — keep inactive or rely on `DimDate` and `vw_fact_orders` separately to avoid ambiguous paths)
6. Keep `vw_cohort_retention` standalone (aggregated matrix table).

---

## 2. Color Palette & Typography

| Role | Name | Hex Code | Usage |
| :--- | :--- | :--- | :--- |
| Primary Brand | Deep Navy | `#1B365D` | Headers, primary bars, active tab accents |
| Secondary Accent | Olist Teal / Blue | `#008080` / `#2A7DE1` | Revenue lines, secondary series, positive metrics |
| Highlight / Positive | Emerald Green | `#2E8B57` | Positive MoM %, On-Time delivery |
| Warning | Amber Gold | `#E69F00` | Moderate lateness (1–3 days), mid-tier alerts |
| Alert / Negative | Coral Red | `#D94E41` | Late deliveries (4+ days), negative MoM %, 1-star % |
| Background | Off-White Canvas | `#F7F9FC` | Page canvas background |
| Card Surface | Pure White | `#FFFFFF` | Visual backgrounds with subtle `#E2E8F0` 1px border |
| Text Primary | Charcoal Slate | `#1E293B` | Titles, KPI values |
| Text Muted | Cool Gray | `#64748B` | Axis labels, subtitles, footnotes |

- **Font:** `Segoe UI` (Titles: 13–14pt Bold; KPI Values: 26–28pt Bold; Labels: 10pt Regular).

---

## 3. Core DAX Measures (`_Measures` Table)

Create an empty table (`Enter Data` -> name it `_Measures`) and add these measures:

```dax
-- 1. Total Revenue (valid revenue orders only)
Total Revenue =
CALCULATE (
    SUM ( vw_fact_orders[total_revenue] ),
    vw_fact_orders[is_valid_revenue_order] = 1
)

-- 2. Total Orders
Total Orders =
CALCULATE (
    DISTINCTCOUNT ( vw_fact_orders[order_id] ),
    vw_fact_orders[is_valid_revenue_order] = 1
)

-- 3. Unique Customers
Unique Customers =
CALCULATE (
    DISTINCTCOUNT ( vw_fact_orders[customer_unique_id] ),
    vw_fact_orders[is_valid_revenue_order] = 1
)

-- 4. Average Order Value (AOV)
AOV =
DIVIDE ( [Total Revenue], [Total Orders], 0 )

-- 5. Month-over-Month (MoM) Revenue Growth %
MoM Growth % =
VAR CurrentMonthRev = [Total Revenue]
VAR PrevMonthRev =
    CALCULATE (
        [Total Revenue],
        DATEADD ( DimDate[Date], -1, MONTH )
    )
RETURN
IF (
    NOT ISBLANK ( PrevMonthRev ) && PrevMonthRev > 0,
    DIVIDE ( CurrentMonthRev - PrevMonthRev, PrevMonthRev ),
    BLANK ()
)

-- 6. Year-to-Date (YTD) Revenue
YTD Revenue =
TOTALYTD ( [Total Revenue], DimDate[Date] )

-- 7. Late Delivery % (among valid delivered orders)
Late Delivery % =
VAR DeliveredOrders =
    CALCULATE (
        COUNTROWS ( vw_fact_orders ),
        vw_fact_orders[is_valid_delivery_order] = 1
    )
VAR LateOrders =
    CALCULATE (
        COUNTROWS ( vw_fact_orders ),
        vw_fact_orders[is_valid_delivery_order] = 1,
        vw_fact_orders[is_late_delivery] = 1
    )
RETURN
DIVIDE ( LateOrders, DeliveredOrders, 0 )

-- 8. Average Review Score
Avg Review Score =
AVERAGE ( vw_fact_orders[avg_review_score] )

-- 9. Average Actual Delivery Days
Avg Delivery Days =
AVERAGE ( vw_fact_orders[actual_delivery_days] )

-- 10. Repeat Customer %
Repeat Customer % =
VAR TotalCust = COUNTROWS ( vw_dim_customers_rfm )
VAR RepeatCust =
    CALCULATE (
        COUNTROWS ( vw_dim_customers_rfm ),
        vw_dim_customers_rfm[customer_type] = "Repeat Customer"
    )
RETURN
DIVIDE ( RepeatCust, TotalCust, 0 )
```

*(Number formatting: `Total Revenue`, `YTD Revenue`, `AOV` -> `R$ #,##0.00`; `MoM Growth %`, `Late Delivery %`, `Repeat Customer %` -> `0.0%`; `Avg Review Score` -> `0.00`.)*

---

## 4. Global Slicers (Top Header Bar on Every Page)

Place a consistent horizontal slicer bar across the top of all 3 pages (and enable **Sync Slicers** for Year and State):
1. **Year** (`DimDate[Year]`) — Tile / Dropdown (`2016`, `2017`, `2018`)
2. **State** (`vw_fact_orders[customer_state]`) — Searchable Dropdown
3. **Product Category** (`vw_fact_order_items[category_english]`) — Searchable Dropdown *(Page 1 & 3)*
4. **Payment Type** (`vw_fact_payments[payment_type]`) — Dropdown *(Page 1)*

---

## 5. Page-by-Page Layout & Visuals

### Page 1: Sales Overview
*Goal: Track revenue trajectory, category winners, geographic volume vs. ticket size, and payment mix.*

- **Top KPI Card Row (5 Cards):**
  1. `Total Revenue` (R\$ 15.74M)
  2. `Total Orders` (98,199)
  3. `AOV` (R\$ 160.24)
  4. `MoM Growth %` (formatted with green/red conditional color)
  5. `YTD Revenue` (2018 YTD: R\$ 8.59M)
- **Visual 1 (Line and Clustered Column Chart — Top Left, 60% width):**
  - **Title:** Monthly Revenue & MoM Growth %
  - **X-Axis:** `DimDate[Year-Month]`
  - **Column Y-Axis:** `[Total Revenue]`
  - **Line Y-Axis:** `[MoM Growth %]`
  - **Tooltip:** `[Total Orders]`, `[AOV]`
- **Visual 2 (Horizontal Bar Chart — Top Right, 40% width):**
  - **Title:** Top 10 Product Categories by Revenue
  - **Y-Axis:** `vw_fact_order_items[category_english]` (Top N = 10 by Item Revenue)
  - **X-Axis:** `SUM(vw_fact_order_items[item_total_revenue])`
  - **Tooltip:** `DISTINCTCOUNT(order_id)`, `Avg Review Score`
- **Visual 3 (Scatter Chart — Bottom Left, 50% width):**
  - **Title:** State Performance: Order Volume vs. AOV (High Volume / Low AOV Quadrant)
  - **Values:** `vw_fact_orders[customer_state]`
  - **X-Axis:** `[Total Orders]`
  - **Y-Axis:** `[AOV]`
  - **Size:** `[Total Revenue]`
  - **Analytics Lines:** Constant/Average lines on X (`3,637`) and Y (`R$ 198.36`) to highlight the **SP, RJ, MG, RS, PR** high-volume/low-AOV cluster.
- **Visual 4 (Donut Chart + Stacked Bar — Bottom Right, 50% width):**
  - **Title:** Payment Method Share & Credit Card Installment Tiers
  - **Donut Legend:** `vw_fact_payments[payment_type]` | **Values:** `SUM(payment_value)`
  - **Bar Y-Axis:** `vw_fact_payments[installment_tier]` | **X-Axis:** `COUNT(order_id)`

---

### Page 2: Customer Insights
*Goal: Diagnose Olist's retention bottleneck, quantify repeat customer value, and surface RFM win-back segments.*

- **Top KPI Card Row (4 Cards):**
  1. `Unique Customers` (94,983)
  2. `Repeat Customer %` (3.04%)
  3. **Avg One-Time LTV** (`CALCULATE(AVERAGE(monetary), customer_type="One-Time Customer")` -> R\$ 161.19)
  4. **Avg Repeat LTV** (`CALCULATE(AVERAGE(monetary), customer_type="Repeat Customer")` -> R\$ 308.35)
- **Visual 1 (Donut / 100% Stacked Bar — Top Left, 35% width):**
  - **Title:** One-Time vs. Repeat Customer Share (Customers vs. Revenue)
  - **Legend:** `vw_dim_customers_rfm[customer_type]`
  - **Values:** `COUNT(customer_unique_id)` and `SUM(monetary)`
- **Visual 2 (Treemap / Clustered Bar Chart — Top Right, 65% width):**
  - **Title:** RFM Segments: Customer Count vs. Total Segment Revenue
  - **Category:** `vw_dim_customers_rfm[rfm_segment]`
  - **Values:** `SUM(monetary)`, `COUNT(customer_unique_id)`
  - **Color Coding:** Navy (`Champions`), Amber (`At Risk High-Value`), Coral (`Cannot Lose`), Slate (`Hibernating`).
- **Visual 3 (Matrix Visual with Conditional Heatmap — Bottom Full Width):**
  - **Title:** Monthly Cohort Retention Matrix (Months 0–12)
  - **Rows:** `vw_cohort_retention[cohort_month]`
  - **Columns:** `vw_cohort_retention[month_number]` (Filter `month_number >= 1` for a sharper retention color scale, or show `0–12` with Cohort Size in values)
  - **Values:** `AVERAGE(vw_cohort_retention[retention_pct])`
  - **Conditional Formatting:** Background color scale (White `#FFFFFF` -> Light Teal `#B2DFDB` -> Deep Teal `#008080`).

---

### Page 3: Delivery & Satisfaction
*Goal: Connect logistics delays directly to review score drops and isolate underperforming states, categories, and sellers.*

- **Top KPI Card Row (4 Cards):**
  1. `Avg Delivery Days`
  2. `Late Delivery %` (7.99% of reviewed / ~8% overall)
  3. `Avg Review Score`
  4. **1-Star Review % (Late Orders)**
- **Visual 1 (Combo Column + Line Chart — Top Left, 50% width):**
  - **Title:** Impact of Delivery Lateness on Customer Review Score
  - **X-Axis:** `vw_fact_orders[delivery_timeliness_bucket]` (custom sort: On Time/Early -> 1-3 Days Late -> 4-7 Days Late -> 8+ Days Late)
  - **Column Y-Axis:** `Avg Review Score` (drops 4.29 -> 1.73!)
  - **Line Y-Axis:** `1-Star Review %` (spikes 6.56% -> 68.67%!)
- **Visual 2 (Filled Map / Horizontal Bar Chart — Top Right, 50% width):**
  - **Title:** Actual vs. Estimated Delivery Days & Late % by State
  - **Axis:** `vw_fact_orders[customer_state]`
  - **Values:** `Avg Delivery Days`, `AVERAGE(estimated_delivery_days)`
  - **Tooltip:** `Late Delivery %`, `Total Orders`
- **Visual 3 (Table with Data Bars — Bottom Left, 50% width):**
  - **Title:** Lowest-Rated Product Categories (Min 50 Orders)
  - **Columns:** `category_english`, `Orders`, `Avg Review Score` (conditional red-amber-green icons), `Revenue`
- **Visual 4 (Table — Bottom Right, 50% width):**
  - **Title:** Top 10 Sellers by Revenue & Rating Health
  - **Columns:** `seller_id`, `seller_city`, `seller_state`, `Orders`, `Revenue`, `Avg Review Score` (highlight scores `< 3.80` in Coral Red `#D94E41`!).

---

## 6. Build Notes (Power BI Desktop)

1. **Load Views:** Connected `olist_sales_dashboard.pbix` to the 5 SQL views exported from `04_views_for_powerbi.sql` (direct MySQL 8 or SQLite fallback).
2. **Create `DimDate`:** Added the DAX `DimDate` table, marked it as a Date Table, and set `Year-Month` sort order.
3. **Wire Relationships:** Configured 1-to-many single-direction filters in Model View (`DimDate` -> Fact views; `vw_dim_customers_rfm` -> `vw_fact_orders`).
4. **Add Measures:** Created `_Measures` with all 10 DAX measures and applied currency/percentage formatting.
5. **Apply Theme & Build Pages:** Applied the `#1B365D` / `#2A7DE1` / `#D94E41` / `#F7F9FC` theme across Pages 1–3 (`Sales Overview`, `Customer Insights`, `Delivery & Satisfaction`).
