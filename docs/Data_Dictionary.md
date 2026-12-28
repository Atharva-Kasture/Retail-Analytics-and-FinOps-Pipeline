# DATA DICTIONARY: THE LOOK ECOMMERCE

Google's public BigQuery dataset for a **synthetic** online clothing retailer: 7 tables covering customers, products, inventory, orders and website activity. This document records what each table holds, how the tables connect, and the data-quality issues to handle before building the star schema and Power BI dashboard (revenue, margin, returns, retention).

### Sources:
- **Column List:** `bigquery-public-data-thelook_ecommerce.INFORMATION_SCHEMA.COLUMNS`
- **Value count and sample rows:** Profiling queries in SQL folder.
- Collected December 2026, thelook is generated overtime, so count will drift.

### Key findings at glance
1. **`order_items` is the central sales table:** One row per items sold(180-,609 rows). Its row count exactly matches the 180,609 `purchase` events in `events`.

**Verification Query:** 
```sql
SELECT COUNT(*) AS rows_, COUNT(DISTINCT id) AS ids, COUNT(DISTINCT inventory_item_id) AS units
FROM bigquery-public-data.thelook_ecommerce.order_items; ```

**Result (Dec 27th, 2026):** All 3 columns return 181494 rows.

**Conclusion:** Confirmed. Every row has a unique `id` and a unique inventory unit, so the grain is one physical item sold. The count differs from the 180,609 in the draft because theLook is regenerated over time: the draft used profiling counts from Dec 22nd 2026 and the verification query was ran on Dec 27th 2026.

2. **Cancelled items still carry a `sale_price`.** Revenue must filter by status.

**Verification Query:**
```sql
SELECT status, COUNT(*) AS items,
       COUNTIF(sale_price IS NULL OR sale_price = 0) AS no_price,
       ROUND(SUM(sale_price), 2) AS total_price
FROM `bigquery-public-data.thelook_ecommerce.order_items`
GROUP BY status;```

**Result (Dec 28, 2026):**

| Status | Items | No price | Total sale_price |
| --- | --- | --- | --- |
| Shipped | 54,491 | 0 | $3,276,032.22 |
| Complete | 45,631 | 0 | $2,704,829.95 |
| Processing | 36,590 | 0 | $2,202,140.64 |
| Cancelled | 27,309 | 0 | $1,611,106.74 |
| Returned | 18,081 | 0 | $1,098,398.96 |
| **Total** | **182,102** | **0** | **$10,892,508.51** |

**Conclusion:** Confirmed, and it applies to Returned items too. Every item has a price, whatever its status. Summing all `sale_price` would report **$10.89M**, but **$2.71M (24.9%)** of that comes from Cancelled ($1.61M) and Returned ($1.10M) items that never became real revenue. Revenue measures must exclude these statuses.

3.  **All money columns are FLOAT64 with floating-point noise** (e.g. 6.25 stored fine, but 5.95 stored as 5.9499998092651367). Round or cast to NUMERIC before summing.

**Verification Query:**
```sql
SELECT COUNTIF(sale_price != ROUND(sale_price, 2)) AS noisy_prices, COUNT(*) AS total
FROM `bigquery-public-data.thelook_ecommerce.order_items`;```

**Result (Dec 28, 2026):** 97,837 of 182,102 prices (**53.7%**) are not clean 2-decimal values.

**Conclusion:**Confirmed. More than half of all sale prices carry floating-point noise (e.g. 5.95 stored as 5.9499998092651367). Each error is tiny, but it causes two real problems:
- **Totals drift** by fractions of a cent, so SQL and Power BI totals may not match exactly.
- **Exact comparisons fail**: `WHERE sale_price = 5.95` can miss rows that should match.

**Fix:** in the staging views, convert money columns once, e.g. `ROUND(CAST(sale_price AS NUMERIC), 2) AS sale_price`, so every downstream query and the dashboard use clean values.

4. **A $0.02 sale price exists** (product 14235). Near-zero prices could distort average price and margin.

**Verification Query:**
```sql
SELECT MIN(sale_price) AS min_price, COUNTIF(sale_price < 1) AS under_1_dollar
FROM `bigquery-public-data.thelook_ecommerce.order_items`;```

**Result (Dec 28, 2026):** 20 items sold under $1,  out of 182,102 (0.01%)

**Conclusion:** Confirmed, but the impact is minor. 20 items are far too few to move revenue totals or average price noticeably. The draft said they "could distort average price and margin"; in practice the effect is negligible. They're still worth flagging because they'd look odd in any "cheapest products" or minimum-price analysis.

5. **Product cost is roughly 40–45% of retail price** in the samples, so gross margin per item is about 55–60% before discounts and returns.

**Verification Query:**
```sql
SELECT ROUND(AVG(cost / retail_price), 3) AS avg_ratio,
       ROUND(MIN(cost / retail_price), 3) AS min_ratio,
       ROUND(MAX(cost / retail_price), 3) AS max_ratio
FROM `bigquery-public-data.thelook_ecommerce.products`; ```

**Result (Dec 28, 2026):** average 0.489, minimum 0.331, maximum 0.67 (across all products).

**Conclusion:** Corrected. The draft estimated cost at 40–45% of price (≈55–60% margin) from only 3 sample products. Across all products:
- **Cost averages 48.9% of retail price → gross margin ≈ 51% per item.**
- Cost ranges from 33% to 67% of price → margins range from ≈33% to ≈67%.
- Cost is never above price, so **no product is sold at a loss** at list price.

6. **Inventory cost per unit matches across units of the same product** in the samples, suggesting `inventory_items.cost` = `products.cost`.

**Verification Query:** 
```sql
SELECT COUNT(*) AS mismatches
FROM `bigquery-public-data.thelook_ecommerce.inventory_items` ii
JOIN `bigquery-public-data.thelook_ecommerce.products` p ON ii.product_id = p.id
WHERE ii.cost != p.cost
   OR ii.product_category != p.category
   OR ii.product_distribution_center_id != p.distribution_center_id;```

**Result (Dec 28, 2026):** 0 mismatches.

**Conclusion:** Confirmed. Every inventory unit's cost matches its product's cost exactly, so cost is set per product, not per unit. `products.cost` is the single source for COGS.

7. **Most inventory never sells:** 487,094 units received vs 180,609 sold. Unsold units have a null `sold_at`, confirmed in sample.

**Verification Query:**
```sql
SELECT COUNTIF(sold_at IS NULL) AS unsold, COUNTIF(sold_at IS NOT NULL) AS sold
FROM `bigquery-public-data.thelook_ecommerce.inventory_items`;```

**Result (Dec 28, 2026):** 309,825 unsold, 182,102 sold.

**Conclusion:** Confirmed. 63% of units received have never sold.

8. **Inconsistent text values:** "Spain" vs "España", "Brasil"; 24 blank brands in `products` (414 in `inventory_items`); brand spelling variants; character-encoding errors.

**Verification Query:**
```sql
SELECT COUNTIF(brand IS NULL) AS null_brand, COUNTIF(TRIM(brand) = '') AS empty_brand
FROM `bigquery-public-data.thelook_ecommerce.products`;```

**Result (Dec 28, 2026):** 24 brands are NULL, 0 are empty strings.

**Conclusion:** Confirmed. The 24 "blank" brands are true NULLs, so they can be fixed in staging with COALESCE(brand, 'Unknown'). The country and brand-spelling issues were confirmed by the profiling counts.

9. **Two different traffic-source vocabularies:** `users` (Search, Display...) vs `events` (Adwords, YouTube...).

**Verification:** Confirmed, The profiling count show two different value sets.

10. **Product attributes are duplicated** into `inventory_items`, and status and timestamps are duplicated between `orders` and `order`

**Verification Query(product copies):**
```sql
SELECT COUNT(*) AS mismatches
FROM `bigquery-public-data.thelook_ecommerce.inventory_items` ii
JOIN `bigquery-public-data.thelook_ecommerce.products` p ON ii.product_id = p.id
WHERE ii.cost != p.cost
   OR ii.product_category != p.category
   OR ii.product_distribution_center_id != p.distribution_center_id;```

**Verification Query(order vs item status):**
```sql
SELECT COUNT(*) AS items_with_different_status
FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
JOIN `bigquery-public-data.thelook_ecommerce.orders` o ON oi.order_id = o.order_id
WHERE oi.status != o.status;```

**Result (Dec 28, 2026):** 0 mismatches in both.


**Conclusion:** Confirmed.
**Product copies in inventory_items:** consistent. products is the source of truth; inventory_items only needs product_id to join to it.
**orders vs order_items:** item status always matches its order's status. Status is a pure copy, so it never needs reconciling. This disproves the draft's guess that order and item statuses could differ.

## Table overview

|Table|Rows|What one row is|Role in the star schema|
|-|-|-|-|
|`order\_items`|180,609|One item sold|**Main fact table**|
|`orders`|124,690|One checkout|Order-level attributes (degenerate dimension)|
|`users`|100,000|One customer|Customer dimension|
|`products`|29,120|One product|Product dimension|
|`inventory\_items`|487,094|One physical stock unit|Inventory fact (turnover, stock on hand)|
|`distribution\_centers`|10|One warehouse|Warehouse dimension|
|`events`|2,419,377|One website action|Clickstream fact (funnel, conversion)|

Timestamps in the samples range from **2019 to 2026**.

\---

## 1\. `orders`

**Purpose:** one customer checkout, with its overall status and fulfilment dates.
**Grain:** one row per order.
**Primary key:** `order\_id`
**Foreign keys:** `user\_id` → `users.id`

|Column|Data type|Meaning|Example or allowed values|Notes|
|-|-|-|-|-|
|`order\_id`|INT64|Unique order ID|70, 75, 113|PK|
|`user\_id`|INT64|Customer who placed the order|55, 58, 90|FK → `users.id`|
|`status`|STRING|Order status|Shipped (37,432), Complete (31,337), Processing (24,874), Cancelled (18,511), Returned (12,536)|Order level; may differ from its items' statuses **(inferred)**|
|`gender`|STRING|Customer's gender|M (62,373), F (62,317)|Copy of `users.gender` **(inferred)**; use `users` instead|
|`created\_at`|TIMESTAMP|When the order was placed|2026-01-01 23:01:34 UTC||
|`returned\_at`|TIMESTAMP|When the order was returned|(null in sample)|Expected filled only when status = Returned **(inferred)**|
|`shipped\_at`|TIMESTAMP|When the order shipped|(null in sample)|Null for Cancelled orders (confirmed)|
|`delivered\_at`|TIMESTAMP|When the order was delivered|(null in sample)|Null for Cancelled orders (confirmed)|
|`num\_of\_item`|INT64|Number of items in the order|1, 2|Should equal the order's row count in `order\_items` **(inferred)**|

⚠️ **GAP:** all five sample rows are Cancelled orders, so how timestamps behave for Shipped, Complete and Returned orders isn't shown.

```sql
-- PK check: both numbers should match
SELECT COUNT(\*) AS total\_rows, COUNT(DISTINCT order\_id) AS distinct\_ids
FROM `bigquery-public-data.thelook\_ecommerce.orders`;

-- FK check: should return 0
SELECT COUNT(\*) AS orphan\_rows
FROM `bigquery-public-data.thelook\_ecommerce.orders` o
LEFT JOIN `bigquery-public-data.thelook\_ecommerce.users` u ON o.user\_id = u.id
WHERE u.id IS NULL;

-- num\_of\_item matches the actual item count? Should return 0
SELECT COUNT(\*) AS mismatched\_orders
FROM `bigquery-public-data.thelook\_ecommerce.orders` o
JOIN (
  SELECT order\_id, COUNT(\*) AS item\_rows
  FROM `bigquery-public-data.thelook\_ecommerce.order\_items`
  GROUP BY order\_id
) oi ON o.order\_id = oi.order\_id
WHERE o.num\_of\_item != oi.item\_rows;

-- Which timestamps are filled for each status?
SELECT status,
       COUNT(\*) AS orders,
       COUNTIF(shipped\_at IS NOT NULL) AS has\_shipped,
       COUNTIF(delivered\_at IS NOT NULL) AS has\_delivered,
       COUNTIF(returned\_at IS NOT NULL) AS has\_returned
FROM `bigquery-public-data.thelook\_ecommerce.orders`
GROUP BY status;
```

\---

## 2\. `order\_items`

**Purpose:** each individual item sold within an order, with its price and fulfilment dates.
**Grain:** one row per item sold, i.e. one physical inventory unit **(inferred from `inventory\_item\_id`)**.
**Primary key:** `id`
**Foreign keys:** `order\_id` → `orders.order\_id`; `user\_id` → `users.id`; `product\_id` → `products.id`; `inventory\_item\_id` → `inventory\_items.id`

|Column|Data type|Meaning|Example or allowed values|Notes|
|-|-|-|-|-|
|`id`|INT64|Unique order-line ID|34687, 116804, 48856|PK|
|`order\_id`|INT64|Order this item belongs to|24009, 80612|FK → `orders.order\_id`|
|`user\_id`|INT64|Customer who bought it|19278, 64662|Copy of `orders.user\_id` **(inferred)**|
|`product\_id`|INT64|Product sold|14235|FK → `products.id`|
|`inventory\_item\_id`|INT64|Physical unit sold|93841, 314936|FK → `inventory\_items.id`; unique per row **(inferred)**|
|`status`|STRING|Item status|Shipped (54,089), Complete (45,382), Processing (35,989), Cancelled (26,886), Returned (18,263)|Use this for item-level revenue and returns|
|`created\_at`|TIMESTAMP|When the item was ordered|2022-09-27 05:56:24 UTC||
|`shipped\_at`|TIMESTAMP|When it shipped|2026-06-01 20:42:27 UTC|Null for Cancelled and Processing (confirmed in sample)|
|`delivered\_at`|TIMESTAMP|When it was delivered|2026-06-03 20:50:27 UTC|Filled for the Complete row only; 2 days after shipping|
|`returned\_at`|TIMESTAMP|When it was returned|(null in sample)|Expected filled only when status = Returned **(inferred)**|
|`sale\_price`|FLOAT64|Price the customer paid|0.0199999995529651|**Float noise** (= $0.02). **Cancelled items still have a price** (confirmed). Currency not stated; USD **(inferred)**. No cost column: get cost from `products` or `inventory\_items`|

Notes:

* Row count (180,609) exactly matches `purchase` events, so there's likely one purchase event per item sold **(inferred)**.
* All three samples are product 14235 at $0.02, which is implausibly cheap for clothing.

⚠️ **GAP:** no Returned item in the samples, so how `returned\_at` is filled isn't shown. Also not shown: whether `sale\_price` equals `products.retail\_price` (i.e. whether discounts exist).

```sql
-- PK check
SELECT COUNT(\*) AS total\_rows, COUNT(DISTINCT id) AS distinct\_ids
FROM `bigquery-public-data.thelook\_ecommerce.order\_items`;

-- Each inventory unit sold only once? Both numbers should match
SELECT COUNT(\*) AS total\_rows, COUNT(DISTINCT inventory\_item\_id) AS distinct\_units
FROM `bigquery-public-data.thelook\_ecommerce.order\_items`;

-- FK checks: each should return 0
SELECT COUNT(\*) FROM `bigquery-public-data.thelook\_ecommerce.order\_items` oi
LEFT JOIN `bigquery-public-data.thelook\_ecommerce.orders` o ON oi.order\_id = o.order\_id
WHERE o.order\_id IS NULL;

SELECT COUNT(\*) FROM `bigquery-public-data.thelook\_ecommerce.order\_items` oi
LEFT JOIN `bigquery-public-data.thelook\_ecommerce.products` p ON oi.product\_id = p.id
WHERE p.id IS NULL;

SELECT COUNT(\*) FROM `bigquery-public-data.thelook\_ecommerce.order\_items` oi
LEFT JOIN `bigquery-public-data.thelook\_ecommerce.inventory\_items` ii ON oi.inventory\_item\_id = ii.id
WHERE ii.id IS NULL;

-- user\_id always matches the order's user? Should return 0
SELECT COUNT(\*) FROM `bigquery-public-data.thelook\_ecommerce.order\_items` oi
JOIN `bigquery-public-data.thelook\_ecommerce.orders` o ON oi.order\_id = o.order\_id
WHERE oi.user\_id != o.user\_id;

-- Price range and near-zero prices
SELECT MIN(sale\_price) AS min\_price, MAX(sale\_price) AS max\_price,
       COUNTIF(sale\_price < 1) AS items\_under\_1\_dollar
FROM `bigquery-public-data.thelook\_ecommerce.order\_items`;

-- Discounts? Count items sold below list price
SELECT COUNTIF(ROUND(oi.sale\_price, 2) < ROUND(p.retail\_price, 2)) AS discounted\_items,
       COUNT(\*) AS total\_items
FROM `bigquery-public-data.thelook\_ecommerce.order\_items` oi
JOIN `bigquery-public-data.thelook\_ecommerce.products` p ON oi.product\_id = p.id;
```

\---

## 3\. `users`

**Purpose:** registered customers, with demographics, location and how they first found the store.
**Grain:** one row per customer.
**Primary key:** `id`
**Foreign keys:** none

|Column|Data type|Meaning|Example or allowed values|Notes|
|-|-|-|-|-|
|`id`|INT64|Unique customer ID|31484, 76323, 10813|PK|
|`first\_name`|STRING|First name|Robin, Wesley|Synthetic personal data|
|`last\_name`|STRING|Last name|Moore, Griffin|Synthetic personal data|
|`email`|STRING|Email address|robinmoore@example.org|Synthetic (example.org / example.com)|
|`age`|INT64|Age in years|30, 59, 61|Fixed value; doesn't change over time **(inferred)**|
|`gender`|STRING|Gender|M (50,018), F (49,982)|Source of truth for gender|
|`state`|STRING|State or province|Acre (Brazil)|Includes non-US provinces|
|`street\_address`|STRING|Street address|186 Ramos Lodge Suite 807|Synthetic personal data|
|`postal\_code`|STRING|Postal code|69980-000|Correctly text (international formats)|
|`city`|STRING|City|(null in all samples)|**Missing in every sample row**|
|`country`|STRING|Country|China (33,944), United States (22,462), Brasil (14,504), South Korea (5,344), France (4,775), United Kingdom (4,620), Germany (4,107), Spain (4,055), Japan (2,471), Australia (2,239), Belgium (1,233), Poland (228), Colombia (13), Austria (3), España (2)|**"Spain" and "España" are duplicates**; "Brasil" is the Portuguese spelling|
|`latitude`|FLOAT64|Location latitude|-8.065346116|Three different sample users share identical coordinates, so this is city or postal level, not the exact address **(inferred)**|
|`longitude`|FLOAT64|Location longitude|-72.87094866|Same as above|
|`traffic\_source`|STRING|How the customer signed up **(inferred)**|Search (70,107), Organic (14,974), Facebook (5,985), Email (4,940), Display (3,994)|**Different values from `events.traffic\_source`**|
|`created\_at`|TIMESTAMP|Account creation time **(inferred)**|2025-01-31 05:07:00 UTC|Not the first order date|
|`user\_geom`|GEOGRAPHY|Location as a point|POINT(-72.87094866 -8.065346116)|Same as lat/long (longitude listed first)|

```sql
-- PK check
SELECT COUNT(\*) AS total\_rows, COUNT(DISTINCT id) AS distinct\_ids
FROM `bigquery-public-data.thelook\_ecommerce.users`;

-- How often is city missing?
SELECT COUNTIF(city IS NULL) AS missing\_city, COUNT(\*) AS total\_users
FROM `bigquery-public-data.thelook\_ecommerce.users`;
```

\---

## 4\. `products`

**Purpose:** the product catalogue: what is sold, its cost, list price and stocking warehouse.
**Grain:** one row per product.
**Primary key:** `id`
**Foreign keys:** `distribution\_center\_id` → `distribution\_centers.id`

|Column|Data type|Meaning|Example or allowed values|Notes|
|-|-|-|-|-|
|`id`|INT64|Unique product ID|13842, 13928, 14115|PK|
|`cost`|FLOAT64|Retailer's cost per unit **(inferred)**|2.5187499908497561|Float noise; about 40–45% of `retail\_price` in samples. Source for COGS|
|`category`|STRING|Product category|26 values: Intimates (2,363), Jeans (1,999), Tops \& Tees (1,868), Fashion Hoodies \& Sweatshirts (1,866), Swim (1,798) ... Accessories (1,559) ... Clothing Sets (37)|Overlapping pairs: Socks / Socks \& Hosiery, Pants / Pants \& Capris, Suits / Suits \& Sport Coats|
|`name`|STRING|Product name|Low Profile Dyed Cotton Twill Cap - Navy W39S55D|Includes colour and a style code; variants of one item are separate products|
|`brand`|STRING|Brand|2,757 distinct values; e.g. MG, Allegra K (1,034), Calvin Klein (497)|**24 blank**; spelling and encoding problems (see risks)|
|`retail\_price`|FLOAT64|List price **(inferred)**|6.25, 5.9499998092651367|Float noise|
|`department`|STRING|Department|Women (15,989), Men (13,131)||
|`sku`|STRING|Stock-keeping unit code|EBD58B8A3F1D72F4206201DA62FB1204|32-character hex code, likely a generated hash **(inferred)**; should be unique|
|`distribution\_center\_id`|INT64|Warehouse that stocks it|1 (Memphis TN)|FK → `distribution\_centers.id`|

```sql
-- PK check (also checks sku uniqueness)
SELECT COUNT(\*) AS total\_rows, COUNT(DISTINCT id) AS distinct\_ids, COUNT(DISTINCT sku) AS distinct\_skus
FROM `bigquery-public-data.thelook\_ecommerce.products`;

-- FK check: should return 0
SELECT COUNT(\*) FROM `bigquery-public-data.thelook\_ecommerce.products` p
LEFT JOIN `bigquery-public-data.thelook\_ecommerce.distribution\_centers` dc ON p.distribution\_center\_id = dc.id
WHERE dc.id IS NULL;

-- Cost vs price: is cost ever above retail price?
SELECT COUNTIF(cost > retail\_price) AS cost\_above\_price,
       ROUND(AVG(cost / retail\_price), 3) AS avg\_cost\_ratio
FROM `bigquery-public-data.thelook\_ecommerce.products`;
```

\---

## 5\. `inventory\_items`

**Purpose:** every physical unit of stock received into a warehouse, and when it sold (if it did).
**Grain:** one row per physical inventory unit.
**Primary key:** `id`
**Foreign keys:** `product\_id` → `products.id`; `product\_distribution\_center\_id` → `distribution\_centers.id`

|Column|Data type|Meaning|Example or allowed values|Notes|
|-|-|-|-|-|
|`id`|INT64|Unique inventory-unit ID|36682, 36683, 162709|PK|
|`product\_id`|INT64|Product this unit is|13844|FK → `products.id`; many units per product (confirmed)|
|`created\_at`|TIMESTAMP|When the unit entered stock **(inferred)**|2025-08-22 03:32:00 UTC||
|`sold\_at`|TIMESTAMP|When the unit sold|2026-10-23 05:20:53 UTC|**Null = unsold** (confirmed: unit 36683, in stock since Aug 2025). Sold samples sold 16 and 31 days after arrival|
|`cost`|FLOAT64|Cost of this unit|2.7680398976188529|Identical across the three units of product 13844, so likely equals `products.cost` **(inferred)**|
|`product\_category`|STRING|Copy of `products.category`|Accessories|Denormalized|
|`product\_name`|STRING|Copy of `products.name`|(ONE) 1 Satin Headband|Denormalized|
|`product\_brand`|STRING|Copy of `products.brand`|Funny Girl Designs|Denormalized; **414 blank**|
|`product\_retail\_price`|FLOAT64|Copy of `products.retail\_price`|6.9899997711181641|Denormalized; float noise|
|`product\_department`|STRING|Copy of `products.department`|Women; Men (243,595), Women (243,499)|Denormalized|
|`product\_sku`|STRING|Copy of `products.sku`|2A3E953A5E3D81E67945BCE5519F84C8|Denormalized|
|`product\_distribution\_center\_id`|INT64|Copy of `products.distribution\_center\_id`|7 (Philadelphia PA)|Denormalized; FK → `distribution\_centers.id`|

Notes:

* `sold\_at` − `created\_at` = days in stock. That feeds inventory turnover and stock-aging analysis.
* Stock on hand at any date = units with `created\_at` ≤ that date and (`sold\_at` is null or after it). This is the semi-additive measure for the design brief **(inferred method)**.

```sql
-- PK check
SELECT COUNT(\*) AS total\_rows, COUNT(DISTINCT id) AS distinct\_ids
FROM `bigquery-public-data.thelook\_ecommerce.inventory\_items`;

-- FK check: should return 0
SELECT COUNT(\*) FROM `bigquery-public-data.thelook\_ecommerce.inventory\_items` ii
LEFT JOIN `bigquery-public-data.thelook\_ecommerce.products` p ON ii.product\_id = p.id
WHERE p.id IS NULL;

-- Do the copied columns match products? Should return 0
SELECT COUNT(\*) FROM `bigquery-public-data.thelook\_ecommerce.inventory\_items` ii
JOIN `bigquery-public-data.thelook\_ecommerce.products` p ON ii.product\_id = p.id
WHERE ii.cost != p.cost
   OR ii.product\_category != p.category
   OR ii.product\_distribution\_center\_id != p.distribution\_center\_id;

-- Sold vs unsold units
SELECT COUNTIF(sold\_at IS NULL) AS unsold, COUNTIF(sold\_at IS NOT NULL) AS sold
FROM `bigquery-public-data.thelook\_ecommerce.inventory\_items`;

-- Does every sold unit appear in order\_items? (compare with sold count above)
SELECT COUNT(DISTINCT inventory\_item\_id) AS units\_in\_order\_items
FROM `bigquery-public-data.thelook\_ecommerce.order\_items`;
```

\---

## 6\. `distribution\_centers`

**Purpose:** the retailer's warehouses.
**Grain:** one row per warehouse.
**Primary key:** `id`
**Foreign keys:** none

|Column|Data type|Meaning|Example or allowed values|Notes|
|-|-|-|-|-|
|`id`|INT64|Warehouse ID|1–10|PK|
|`name`|STRING|City and state|1 Memphis TN, 2 Chicago IL, 3 Houston TX, 4 Los Angeles CA, 5 New Orleans LA, 6 Port Authority of New York/New Jersey NY/NJ, 7 Philadelphia PA, 8 Mobile AL, 9 Charleston SC, 10 Savannah GA|All in the US|
|`latitude`|FLOAT64|Latitude|35.1174 (Memphis)||
|`longitude`|FLOAT64|Longitude|-89.9711 (Memphis)||
|`distribution\_center\_geom`|GEOGRAPHY|Location as a point|POINT(-89.9711 35.1174)|Same as lat/long|

```sql
-- PK check
SELECT COUNT(\*) AS total\_rows, COUNT(DISTINCT id) AS distinct\_ids
FROM `bigquery-public-data.thelook\_ecommerce.distribution\_centers`;
```

\---

## 7\. `events`

**Purpose:** website clickstream: every page view, cart action, purchase and cancellation.
**Grain:** one row per website event.
**Primary key:** `id`
**Foreign keys:** `user\_id` → `users.id` (optional: null for anonymous visitors)

|Column|Data type|Meaning|Example or allowed values|Notes|
|-|-|-|-|-|
|`id`|INT64|Unique event ID|1658349, 1787760|PK|
|`user\_id`|INT64|Logged-in customer, if any|(null in all samples)|**Anonymous visitors have no user** (confirmed in sample)|
|`sequence\_number`|INT64|Step number within the session **(inferred)**|3||
|`session\_id`|STRING|Browsing session ID|00b272b0-9ec0-4ba9-a77e-2f4488129292|UUID; group by this for funnels|
|`created\_at`|TIMESTAMP|When the event happened|2019-07-22 06:03:00 UTC|Goes back to 2019|
|`ip\_address`|STRING|Visitor IP|146.141.169.156|Synthetic personal data|
|`city`|STRING|Visitor city|Sapporo, São Paulo|Accented characters present|
|`state`|STRING|Visitor state or province|Hokkaido, São Paulo||
|`postal\_code`|STRING|Visitor postal code|005-0041, 02220-000|International formats|
|`browser`|STRING|Browser|Chrome (1,210,608), Safari (485,374), Firefox (481,450), Other (122,099), IE (119,846)||
|`traffic\_source`|STRING|Channel for this visit **(inferred)**|Email (1,088,149), Adwords (726,928), Facebook (242,273), YouTube (241,173), Organic (120,854)|**Different values from `users.traffic\_source`**|
|`uri`|STRING|Page path|/cancel|Matches `event\_type` in samples|
|`event\_type`|STRING|Action taken|product (842,193), department (592,399), cart (592,030), purchase (180,609), cancel (124,763), home (87,383)|Funnel: home → department → product → cart → purchase|

⚠️ **GAP:** all three samples are anonymous `cancel` events, so logged-in sessions and other event types aren't shown.

```sql
-- PK check
SELECT COUNT(\*) AS total\_rows, COUNT(DISTINCT id) AS distinct\_ids
FROM `bigquery-public-data.thelook\_ecommerce.events`;

-- Anonymous events, and orphan user IDs (second number should be 0)
SELECT
  COUNTIF(e.user\_id IS NULL) AS anonymous\_events,
  COUNTIF(e.user\_id IS NOT NULL AND u.id IS NULL) AS orphan\_events
FROM `bigquery-public-data.thelook\_ecommerce.events` e
LEFT JOIN `bigquery-public-data.thelook\_ecommerce.users` u ON e.user\_id = u.id;
```

\---

## 8\. Relationships

|From (many side)|To (one side)|Cardinality|Notes|
|-|-|-|-|
|`orders.user\_id`|`users.id`|many-to-one|One customer, many orders|
|`order\_items.order\_id`|`orders.order\_id`|many-to-one|One order, 1+ items|
|`order\_items.user\_id`|`users.id`|many-to-one|Shortcut; same customer as the order|
|`order\_items.product\_id`|`products.id`|many-to-one|Same product in many orders (e.g. 14235)|
|`order\_items.inventory\_item\_id`|`inventory\_items.id`|one-to-one **(inferred)**|Each unit sold once; verify|
|`inventory\_items.product\_id`|`products.id`|many-to-one|Confirmed: 3 units of product 13844|
|`products.distribution\_center\_id`|`distribution\_centers.id`|many-to-one||
|`inventory\_items.product\_distribution\_center\_id`|`distribution\_centers.id`|many-to-one|Duplicate path; use `products`|
|`events.user\_id`|`users.id`|many-to-one (optional)|Anonymous events have no user|

**Proposed star schema:** `order\_items` as the central fact (grain: one item sold); dimensions `users`, `products`, `distribution\_centers` and a generated date table; `orders` folded into the fact as order-level attributes. `inventory\_items` (stock) and `events` (funnel) stay as separate facts.

\---

## 9\. Denormalized or duplicated columns

|Duplicated column(s)|Found in|Source of truth|Why it matters|
|-|-|-|-|
|`product\_category`, `product\_name`, `product\_brand`, `product\_retail\_price`, `product\_department`, `product\_sku`, `product\_distribution\_center\_id`|`inventory\_items`|`products`|Join to `products` for attributes; check the copies match|
|`cost`|`inventory\_items` and `products`|`products.cost` (matches in sample; verify for all rows)|Decides how COGS is calculated|
|`gender`|`orders` and `users`|`users.gender`|Use the customer dimension|
|`user\_id`|`order\_items` and `orders`|`orders.user\_id`|Verify they always agree|
|`status`, `created\_at`, `shipped\_at`, `delivered\_at`, `returned\_at`|`orders` and `order\_items`|`order\_items` for item-level; `orders` for order-level|Mixing levels double-counts or misstates returns|
|`latitude` + `longitude` vs `user\_geom` / `distribution\_center\_geom`|`users`, `distribution\_centers`|Either|Use lat/long in Power BI|

\---

