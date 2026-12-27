# Data Dictionary: `bigquery-public-data.thelook_ecommerce`

Google's public BigQuery dataset for a **synthetic** online clothing retailer: 7 tables covering customers, products, inventory, orders and website activity. This document records what each table holds, how the tables connect, and the data-quality issues to handle before building the star schema and Power BI dashboard (revenue, margin, returns, retention).

**Sources used:** the full column list from `INFORMATION_SCHEMA.COLUMNS`, value counts for every category-like column, and 3–5 sample rows per table, all collected in December 2026. The dataset is regenerated over time, so counts will drift.

**Conventions:**
- **(inferred)** = a reasonable conclusion from column names or patterns, not directly shown in the inputs. Verify before relying on it.
- ⚠️ **GAP** = information the inputs don't contain.
- Every primary-key and foreign-key claim comes with a SQL check. Run these before trusting the dictionary.

---

## Key findings at a glance

1. **`order_items` is the central sales table:** one row per item sold (180,609 rows). Its row count exactly matches the 180,609 `purchase` events in `events`.
2. **Cancelled items still carry a `sale_price`.** Revenue must filter by status.
3. **All money columns are FLOAT64 with floating-point noise** (e.g. 6.25 stored fine, but 5.95 stored as 5.9499998092651367). Round or cast to NUMERIC before summing.
4. **A $0.02 sale price exists** (product 14235). Near-zero prices could distort average price and margin.
5. **Product cost is roughly 40–45% of retail price** in the samples, so gross margin per item is about 55–60% before discounts and returns **(inferred from 3 products)**.
6. **Inventory cost per unit matches across units of the same product** in the samples, suggesting `inventory_items.cost` = `products.cost` **(inferred; verify)**.
7. **Most inventory never sells:** 487,094 units received vs 180,609 sold. Unsold units have a null `sold_at`, confirmed in sample.
8. **Inconsistent text values:** "Spain" vs "España", "Brasil"; 24 blank brands in `products` (414 in `inventory_items`); brand spelling variants; character-encoding errors.
9. **Two different traffic-source vocabularies:** `users` (Search, Display...) vs `events` (Adwords, YouTube...).
10. **Product attributes are duplicated** into `inventory_items`, and status and timestamps are duplicated between `orders` and `order_items`. Use one source of truth for each.

---

## Table overview

| Table | Rows | What one row is | Role in the star schema |
| --- | --- | --- | --- |
| `order_items` | 180,609 | One item sold | **Main fact table** |
| `orders` | 124,690 | One checkout | Order-level attributes (degenerate dimension) |
| `users` | 100,000 | One customer | Customer dimension |
| `products` | 29,120 | One product | Product dimension |
| `inventory_items` | 487,094 | One physical stock unit | Inventory fact (turnover, stock on hand) |
| `distribution_centers` | 10 | One warehouse | Warehouse dimension |
| `events` | 2,419,377 | One website action | Clickstream fact (funnel, conversion) |

Timestamps in the samples range from **2019 to 2026**.

---

## 1. `orders`

**Purpose:** one customer checkout, with its overall status and fulfilment dates.
**Grain:** one row per order.
**Primary key:** `order_id`
**Foreign keys:** `user_id` → `users.id`

| Column | Data type | Meaning | Example or allowed values | Notes |
| --- | --- | --- | --- | --- |
| `order_id` | INT64 | Unique order ID | 70, 75, 113 | PK |
| `user_id` | INT64 | Customer who placed the order | 55, 58, 90 | FK → `users.id` |
| `status` | STRING | Order status | Shipped (37,432), Complete (31,337), Processing (24,874), Cancelled (18,511), Returned (12,536) | Order level; may differ from its items' statuses **(inferred)** |
| `gender` | STRING | Customer's gender | M (62,373), F (62,317) | Copy of `users.gender` **(inferred)**; use `users` instead |
| `created_at` | TIMESTAMP | When the order was placed | 2026-01-01 23:01:34 UTC | |
| `returned_at` | TIMESTAMP | When the order was returned | (null in sample) | Expected filled only when status = Returned **(inferred)** |
| `shipped_at` | TIMESTAMP | When the order shipped | (null in sample) | Null for Cancelled orders (confirmed) |
| `delivered_at` | TIMESTAMP | When the order was delivered | (null in sample) | Null for Cancelled orders (confirmed) |
| `num_of_item` | INT64 | Number of items in the order | 1, 2 | Should equal the order's row count in `order_items` **(inferred)** |

⚠️ **GAP:** all five sample rows are Cancelled orders, so how timestamps behave for Shipped, Complete and Returned orders isn't shown.

```sql
-- PK check: both numbers should match
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT order_id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.orders`;

-- FK check: should return 0
SELECT COUNT(*) AS orphan_rows
FROM `bigquery-public-data.thelook_ecommerce.orders` o
LEFT JOIN `bigquery-public-data.thelook_ecommerce.users` u ON o.user_id = u.id
WHERE u.id IS NULL;

-- num_of_item matches the actual item count? Should return 0
SELECT COUNT(*) AS mismatched_orders
FROM `bigquery-public-data.thelook_ecommerce.orders` o
JOIN (
  SELECT order_id, COUNT(*) AS item_rows
  FROM `bigquery-public-data.thelook_ecommerce.order_items`
  GROUP BY order_id
) oi ON o.order_id = oi.order_id
WHERE o.num_of_item != oi.item_rows;

-- Which timestamps are filled for each status?
SELECT status,
       COUNT(*) AS orders,
       COUNTIF(shipped_at IS NOT NULL) AS has_shipped,
       COUNTIF(delivered_at IS NOT NULL) AS has_delivered,
       COUNTIF(returned_at IS NOT NULL) AS has_returned
FROM `bigquery-public-data.thelook_ecommerce.orders`
GROUP BY status;
```

---

## 2. `order_items`

**Purpose:** each individual item sold within an order, with its price and fulfilment dates.
**Grain:** one row per item sold, i.e. one physical inventory unit **(inferred from `inventory_item_id`)**.
**Primary key:** `id`
**Foreign keys:** `order_id` → `orders.order_id`; `user_id` → `users.id`; `product_id` → `products.id`; `inventory_item_id` → `inventory_items.id`

| Column | Data type | Meaning | Example or allowed values | Notes |
| --- | --- | --- | --- | --- |
| `id` | INT64 | Unique order-line ID | 34687, 116804, 48856 | PK |
| `order_id` | INT64 | Order this item belongs to | 24009, 80612 | FK → `orders.order_id` |
| `user_id` | INT64 | Customer who bought it | 19278, 64662 | Copy of `orders.user_id` **(inferred)** |
| `product_id` | INT64 | Product sold | 14235 | FK → `products.id` |
| `inventory_item_id` | INT64 | Physical unit sold | 93841, 314936 | FK → `inventory_items.id`; unique per row **(inferred)** |
| `status` | STRING | Item status | Shipped (54,089), Complete (45,382), Processing (35,989), Cancelled (26,886), Returned (18,263) | Use this for item-level revenue and returns |
| `created_at` | TIMESTAMP | When the item was ordered | 2022-09-27 05:56:24 UTC | |
| `shipped_at` | TIMESTAMP | When it shipped | 2026-06-01 20:42:27 UTC | Null for Cancelled and Processing (confirmed in sample) |
| `delivered_at` | TIMESTAMP | When it was delivered | 2026-06-03 20:50:27 UTC | Filled for the Complete row only; 2 days after shipping |
| `returned_at` | TIMESTAMP | When it was returned | (null in sample) | Expected filled only when status = Returned **(inferred)** |
| `sale_price` | FLOAT64 | Price the customer paid | 0.0199999995529651 | **Float noise** (= $0.02). **Cancelled items still have a price** (confirmed). Currency not stated; USD **(inferred)**. No cost column: get cost from `products` or `inventory_items` |

Notes:
- Row count (180,609) exactly matches `purchase` events, so there's likely one purchase event per item sold **(inferred)**.
- All three samples are product 14235 at $0.02, which is implausibly cheap for clothing.

⚠️ **GAP:** no Returned item in the samples, so how `returned_at` is filled isn't shown. Also not shown: whether `sale_price` equals `products.retail_price` (i.e. whether discounts exist).

```sql
-- PK check
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.order_items`;

-- Each inventory unit sold only once? Both numbers should match
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT inventory_item_id) AS distinct_units
FROM `bigquery-public-data.thelook_ecommerce.order_items`;

-- FK checks: each should return 0
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
LEFT JOIN `bigquery-public-data.thelook_ecommerce.orders` o ON oi.order_id = o.order_id
WHERE o.order_id IS NULL;

SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
LEFT JOIN `bigquery-public-data.thelook_ecommerce.products` p ON oi.product_id = p.id
WHERE p.id IS NULL;

SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
LEFT JOIN `bigquery-public-data.thelook_ecommerce.inventory_items` ii ON oi.inventory_item_id = ii.id
WHERE ii.id IS NULL;

-- user_id always matches the order's user? Should return 0
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
JOIN `bigquery-public-data.thelook_ecommerce.orders` o ON oi.order_id = o.order_id
WHERE oi.user_id != o.user_id;

-- Price range and near-zero prices
SELECT MIN(sale_price) AS min_price, MAX(sale_price) AS max_price,
       COUNTIF(sale_price < 1) AS items_under_1_dollar
FROM `bigquery-public-data.thelook_ecommerce.order_items`;

-- Discounts? Count items sold below list price
SELECT COUNTIF(ROUND(oi.sale_price, 2) < ROUND(p.retail_price, 2)) AS discounted_items,
       COUNT(*) AS total_items
FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
JOIN `bigquery-public-data.thelook_ecommerce.products` p ON oi.product_id = p.id;
```

---

## 3. `users`

**Purpose:** registered customers, with demographics, location and how they first found the store.
**Grain:** one row per customer.
**Primary key:** `id`
**Foreign keys:** none

| Column | Data type | Meaning | Example or allowed values | Notes |
| --- | --- | --- | --- | --- |
| `id` | INT64 | Unique customer ID | 31484, 76323, 10813 | PK |
| `first_name` | STRING | First name | Robin, Wesley | Synthetic personal data |
| `last_name` | STRING | Last name | Moore, Griffin | Synthetic personal data |
| `email` | STRING | Email address | robinmoore@example.org | Synthetic (example.org / example.com) |
| `age` | INT64 | Age in years | 30, 59, 61 | Fixed value; doesn't change over time **(inferred)** |
| `gender` | STRING | Gender | M (50,018), F (49,982) | Source of truth for gender |
| `state` | STRING | State or province | Acre (Brazil) | Includes non-US provinces |
| `street_address` | STRING | Street address | 186 Ramos Lodge Suite 807 | Synthetic personal data |
| `postal_code` | STRING | Postal code | 69980-000 | Correctly text (international formats) |
| `city` | STRING | City | (null in all samples) | **Missing in every sample row** |
| `country` | STRING | Country | China (33,944), United States (22,462), Brasil (14,504), South Korea (5,344), France (4,775), United Kingdom (4,620), Germany (4,107), Spain (4,055), Japan (2,471), Australia (2,239), Belgium (1,233), Poland (228), Colombia (13), Austria (3), España (2) | **"Spain" and "España" are duplicates**; "Brasil" is the Portuguese spelling |
| `latitude` | FLOAT64 | Location latitude | -8.065346116 | Three different sample users share identical coordinates, so this is city or postal level, not the exact address **(inferred)** |
| `longitude` | FLOAT64 | Location longitude | -72.87094866 | Same as above |
| `traffic_source` | STRING | How the customer signed up **(inferred)** | Search (70,107), Organic (14,974), Facebook (5,985), Email (4,940), Display (3,994) | **Different values from `events.traffic_source`** |
| `created_at` | TIMESTAMP | Account creation time **(inferred)** | 2025-01-31 05:07:00 UTC | Not the first order date |
| `user_geom` | GEOGRAPHY | Location as a point | POINT(-72.87094866 -8.065346116) | Same as lat/long (longitude listed first) |

```sql
-- PK check
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.users`;

-- How often is city missing?
SELECT COUNTIF(city IS NULL) AS missing_city, COUNT(*) AS total_users
FROM `bigquery-public-data.thelook_ecommerce.users`;
```

---

## 4. `products`

**Purpose:** the product catalogue: what is sold, its cost, list price and stocking warehouse.
**Grain:** one row per product.
**Primary key:** `id`
**Foreign keys:** `distribution_center_id` → `distribution_centers.id`

| Column | Data type | Meaning | Example or allowed values | Notes |
| --- | --- | --- | --- | --- |
| `id` | INT64 | Unique product ID | 13842, 13928, 14115 | PK |
| `cost` | FLOAT64 | Retailer's cost per unit **(inferred)** | 2.5187499908497561 | Float noise; about 40–45% of `retail_price` in samples. Source for COGS |
| `category` | STRING | Product category | 26 values: Intimates (2,363), Jeans (1,999), Tops & Tees (1,868), Fashion Hoodies & Sweatshirts (1,866), Swim (1,798) ... Accessories (1,559) ... Clothing Sets (37) | Overlapping pairs: Socks / Socks & Hosiery, Pants / Pants & Capris, Suits / Suits & Sport Coats |
| `name` | STRING | Product name | Low Profile Dyed Cotton Twill Cap - Navy W39S55D | Includes colour and a style code; variants of one item are separate products |
| `brand` | STRING | Brand | 2,757 distinct values; e.g. MG, Allegra K (1,034), Calvin Klein (497) | **24 blank**; spelling and encoding problems (see risks) |
| `retail_price` | FLOAT64 | List price **(inferred)** | 6.25, 5.9499998092651367 | Float noise |
| `department` | STRING | Department | Women (15,989), Men (13,131) | |
| `sku` | STRING | Stock-keeping unit code | EBD58B8A3F1D72F4206201DA62FB1204 | 32-character hex code, likely a generated hash **(inferred)**; should be unique |
| `distribution_center_id` | INT64 | Warehouse that stocks it | 1 (Memphis TN) | FK → `distribution_centers.id` |

```sql
-- PK check (also checks sku uniqueness)
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids, COUNT(DISTINCT sku) AS distinct_skus
FROM `bigquery-public-data.thelook_ecommerce.products`;

-- FK check: should return 0
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.products` p
LEFT JOIN `bigquery-public-data.thelook_ecommerce.distribution_centers` dc ON p.distribution_center_id = dc.id
WHERE dc.id IS NULL;

-- Cost vs price: is cost ever above retail price?
SELECT COUNTIF(cost > retail_price) AS cost_above_price,
       ROUND(AVG(cost / retail_price), 3) AS avg_cost_ratio
FROM `bigquery-public-data.thelook_ecommerce.products`;
```

---

## 5. `inventory_items`

**Purpose:** every physical unit of stock received into a warehouse, and when it sold (if it did).
**Grain:** one row per physical inventory unit.
**Primary key:** `id`
**Foreign keys:** `product_id` → `products.id`; `product_distribution_center_id` → `distribution_centers.id`

| Column | Data type | Meaning | Example or allowed values | Notes |
| --- | --- | --- | --- | --- |
| `id` | INT64 | Unique inventory-unit ID | 36682, 36683, 162709 | PK |
| `product_id` | INT64 | Product this unit is | 13844 | FK → `products.id`; many units per product (confirmed) |
| `created_at` | TIMESTAMP | When the unit entered stock **(inferred)** | 2025-08-22 03:32:00 UTC | |
| `sold_at` | TIMESTAMP | When the unit sold | 2026-10-23 05:20:53 UTC | **Null = unsold** (confirmed: unit 36683, in stock since Aug 2025). Sold samples sold 16 and 31 days after arrival |
| `cost` | FLOAT64 | Cost of this unit | 2.7680398976188529 | Identical across the three units of product 13844, so likely equals `products.cost` **(inferred)** |
| `product_category` | STRING | Copy of `products.category` | Accessories | Denormalized |
| `product_name` | STRING | Copy of `products.name` | (ONE) 1 Satin Headband | Denormalized |
| `product_brand` | STRING | Copy of `products.brand` | Funny Girl Designs | Denormalized; **414 blank** |
| `product_retail_price` | FLOAT64 | Copy of `products.retail_price` | 6.9899997711181641 | Denormalized; float noise |
| `product_department` | STRING | Copy of `products.department` | Women; Men (243,595), Women (243,499) | Denormalized |
| `product_sku` | STRING | Copy of `products.sku` | 2A3E953A5E3D81E67945BCE5519F84C8 | Denormalized |
| `product_distribution_center_id` | INT64 | Copy of `products.distribution_center_id` | 7 (Philadelphia PA) | Denormalized; FK → `distribution_centers.id` |

Notes:
- `sold_at` − `created_at` = days in stock. That feeds inventory turnover and stock-aging analysis.
- Stock on hand at any date = units with `created_at` ≤ that date and (`sold_at` is null or after it). This is the semi-additive measure for the design brief **(inferred method)**.

```sql
-- PK check
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.inventory_items`;

-- FK check: should return 0
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.inventory_items` ii
LEFT JOIN `bigquery-public-data.thelook_ecommerce.products` p ON ii.product_id = p.id
WHERE p.id IS NULL;

-- Do the copied columns match products? Should return 0
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.inventory_items` ii
JOIN `bigquery-public-data.thelook_ecommerce.products` p ON ii.product_id = p.id
WHERE ii.cost != p.cost
   OR ii.product_category != p.category
   OR ii.product_distribution_center_id != p.distribution_center_id;

-- Sold vs unsold units
SELECT COUNTIF(sold_at IS NULL) AS unsold, COUNTIF(sold_at IS NOT NULL) AS sold
FROM `bigquery-public-data.thelook_ecommerce.inventory_items`;

-- Does every sold unit appear in order_items? (compare with sold count above)
SELECT COUNT(DISTINCT inventory_item_id) AS units_in_order_items
FROM `bigquery-public-data.thelook_ecommerce.order_items`;
```

---

## 6. `distribution_centers`

**Purpose:** the retailer's warehouses.
**Grain:** one row per warehouse.
**Primary key:** `id`
**Foreign keys:** none

| Column | Data type | Meaning | Example or allowed values | Notes |
| --- | --- | --- | --- | --- |
| `id` | INT64 | Warehouse ID | 1–10 | PK |
| `name` | STRING | City and state | 1 Memphis TN, 2 Chicago IL, 3 Houston TX, 4 Los Angeles CA, 5 New Orleans LA, 6 Port Authority of New York/New Jersey NY/NJ, 7 Philadelphia PA, 8 Mobile AL, 9 Charleston SC, 10 Savannah GA | All in the US |
| `latitude` | FLOAT64 | Latitude | 35.1174 (Memphis) | |
| `longitude` | FLOAT64 | Longitude | -89.9711 (Memphis) | |
| `distribution_center_geom` | GEOGRAPHY | Location as a point | POINT(-89.9711 35.1174) | Same as lat/long |

```sql
-- PK check
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.distribution_centers`;
```

---

## 7. `events`

**Purpose:** website clickstream: every page view, cart action, purchase and cancellation.
**Grain:** one row per website event.
**Primary key:** `id`
**Foreign keys:** `user_id` → `users.id` (optional: null for anonymous visitors)

| Column | Data type | Meaning | Example or allowed values | Notes |
| --- | --- | --- | --- | --- |
| `id` | INT64 | Unique event ID | 1658349, 1787760 | PK |
| `user_id` | INT64 | Logged-in customer, if any | (null in all samples) | **Anonymous visitors have no user** (confirmed in sample) |
| `sequence_number` | INT64 | Step number within the session **(inferred)** | 3 | |
| `session_id` | STRING | Browsing session ID | 00b272b0-9ec0-4ba9-a77e-2f4488129292 | UUID; group by this for funnels |
| `created_at` | TIMESTAMP | When the event happened | 2019-07-22 06:03:00 UTC | Goes back to 2019 |
| `ip_address` | STRING | Visitor IP | 146.141.169.156 | Synthetic personal data |
| `city` | STRING | Visitor city | Sapporo, São Paulo | Accented characters present |
| `state` | STRING | Visitor state or province | Hokkaido, São Paulo | |
| `postal_code` | STRING | Visitor postal code | 005-0041, 02220-000 | International formats |
| `browser` | STRING | Browser | Chrome (1,210,608), Safari (485,374), Firefox (481,450), Other (122,099), IE (119,846) | |
| `traffic_source` | STRING | Channel for this visit **(inferred)** | Email (1,088,149), Adwords (726,928), Facebook (242,273), YouTube (241,173), Organic (120,854) | **Different values from `users.traffic_source`** |
| `uri` | STRING | Page path | /cancel | Matches `event_type` in samples |
| `event_type` | STRING | Action taken | product (842,193), department (592,399), cart (592,030), purchase (180,609), cancel (124,763), home (87,383) | Funnel: home → department → product → cart → purchase |

⚠️ **GAP:** all three samples are anonymous `cancel` events, so logged-in sessions and other event types aren't shown.

```sql
-- PK check
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.events`;

-- Anonymous events, and orphan user IDs (second number should be 0)
SELECT
  COUNTIF(e.user_id IS NULL) AS anonymous_events,
  COUNTIF(e.user_id IS NOT NULL AND u.id IS NULL) AS orphan_events
FROM `bigquery-public-data.thelook_ecommerce.events` e
LEFT JOIN `bigquery-public-data.thelook_ecommerce.users` u ON e.user_id = u.id;
```

---

## 8. Relationships

| From (many side) | To (one side) | Cardinality | Notes |
| --- | --- | --- | --- |
| `orders.user_id` | `users.id` | many-to-one | One customer, many orders |
| `order_items.order_id` | `orders.order_id` | many-to-one | One order, 1+ items |
| `order_items.user_id` | `users.id` | many-to-one | Shortcut; same customer as the order |
| `order_items.product_id` | `products.id` | many-to-one | Same product in many orders (e.g. 14235) |
| `order_items.inventory_item_id` | `inventory_items.id` | one-to-one **(inferred)** | Each unit sold once; verify |
| `inventory_items.product_id` | `products.id` | many-to-one | Confirmed: 3 units of product 13844 |
| `products.distribution_center_id` | `distribution_centers.id` | many-to-one | |
| `inventory_items.product_distribution_center_id` | `distribution_centers.id` | many-to-one | Duplicate path; use `products` |
| `events.user_id` | `users.id` | many-to-one (optional) | Anonymous events have no user |

**Proposed star schema:** `order_items` as the central fact (grain: one item sold); dimensions `users`, `products`, `distribution_centers` and a generated date table; `orders` folded into the fact as order-level attributes. `inventory_items` (stock) and `events` (funnel) stay as separate facts.

---

## 9. Denormalized or duplicated columns

| Duplicated column(s) | Found in | Source of truth | Why it matters |
| --- | --- | --- | --- |
| `product_category`, `product_name`, `product_brand`, `product_retail_price`, `product_department`, `product_sku`, `product_distribution_center_id` | `inventory_items` | `products` | Join to `products` for attributes; check the copies match |
| `cost` | `inventory_items` and `products` | `products.cost` (matches in sample; verify for all rows) | Decides how COGS is calculated |
| `gender` | `orders` and `users` | `users.gender` | Use the customer dimension |
| `user_id` | `order_items` and `orders` | `orders.user_id` | Verify they always agree |
| `status`, `created_at`, `shipped_at`, `delivered_at`, `returned_at` | `orders` and `order_items` | `order_items` for item-level; `orders` for order-level | Mixing levels double-counts or misstates returns |
| `latitude` + `longitude` vs `user_geom` / `distribution_center_geom` | `users`, `distribution_centers` | Either | Use lat/long in Power BI |

---

## 10. Data-quality risks

**Inconsistent text values**
- `users.country`: "Spain" (4,055) and "España" (2) are one country; "Brasil" is the Portuguese spelling. Standardize before grouping.
- Traffic sources: `users` uses Search / Organic / Facebook / Email / Display; `events` uses Email / Adwords / Facebook / YouTube / Organic. Don't compare them without a mapping.
- Brands: 24 blank in `products` and 414 in `inventory_items`. Case and punctuation variants ("HUGO BOSS" / "Hugo Boss", "Sons Of Anarchy" / "Sons of Anarchy", "Joe's Jeans" / "Joes Jeans", "Corset Story" / "Corset-story", "STATE O MAINE" / "State O Maine", "Blue Star Inc" / "Blue Star Inc.", "LA Idol" / "L.A. Idol" / "LA IDOL"). Encoding errors ("Croft & BarrowÂ®", "Bianca NygÃ¥rd", "89th &#x0026; Madison").
- Categories: near-duplicates (Socks / Socks & Hosiery, Pants / Pants & Capris, Suits / Suits & Sport Coats).

**Money columns**
- `sale_price`, `cost`, `retail_price` and `product_retail_price` are all FLOAT64 with floating-point noise. Round to 2 decimals or cast to NUMERIC before summing.
- Near-zero prices exist ($0.02 for product 14235). Count them and decide whether to exclude them.
- Currency is never stated; USD assumed **(inferred)**.

**Expected nulls (handle, don't "fix")**
- `orders` / `order_items`: `shipped_at`, `delivered_at` and `returned_at` depend on status. Confirmed: null for Cancelled and Processing; delivered only for Complete.
- `inventory_items.sold_at`: null = unsold (confirmed).
- `events.user_id`: null = anonymous visitor (confirmed).
- `users.city`: null in every sample row. Measure before using.

**Double-counting traps**
- Joining `orders` to `order_items` and then summing order-level columns (e.g. `num_of_item`) multiplies them. Aggregate at one grain only.
- Status exists at two levels. Count returns from `order_items.status = 'Returned'`.
- Cancelled items still have a `sale_price` (confirmed). Define which statuses count as revenue before building measures.
- Joining `events` to orders fans out to many rows. Keep clickstream separate.

**Geography**
- User coordinates look city or postal level (three users share one point) **(inferred)**.
- All 10 warehouses are in the US, but about 78% of customers are outside it (China alone is 34%).

**Time**
- Timestamps span 2019–2026. The data is synthetic and regenerated, so check `MAX(created_at)` vs `CURRENT_TIMESTAMP()` for future-dated rows before time-intelligence work **(inferred risk)**.

---

## 11. Information gaps

| Gap | Why it matters | How to close it |
| --- | --- | --- |
| No sample of Shipped, Complete or Returned **orders** | Can't confirm how order timestamps behave by status | Run the timestamp-by-status query in section 1 |
| No sample of a Returned **item** | Can't confirm `returned_at` behaviour | `SELECT * ... order_items WHERE status = 'Returned' LIMIT 3` |
| No logged-in or non-cancel **event** samples | Can't confirm `user_id` fill rate or the full funnel | Run the anonymous-events query in section 7 |
| Currency not documented | Revenue labels in the dashboard | Assume USD and state the assumption |
| Whether discounts exist (`sale_price` vs `retail_price`) | Affects margin and pricing analysis | Run the discount query in section 2 |
| Whether `inventory_items.cost` always equals `products.cost` | Decides the COGS source | Run the copy-check query in section 5 |
| Meaning of `users.created_at` and `traffic_source` (signup vs first visit) | Affects cohort and acquisition definitions | Compare `users.created_at` with first order and first event dates |
| How often `users.city` is null | Usable for geography or not | Run the city query in section 3 |
