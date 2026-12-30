# DATA DICTIONARY: THE LOOK ECOMMERCE

Google's public BigQuery dataset for a **synthetic** online clothing retailer: 7 tables covering customers, products, inventory, orders and website activity. This document records what each table holds, how the tables connect, and the data-quality issues to handle before building the star schema and Power BI dashboard (revenue, margin, returns, retention).

### Sources:
- **Column List:** `bigquery-public-data.thelook_ecommerce.INFORMATION_SCHEMA.COLUMNS`
- **Value count and sample rows:** Profiling queries in SQL folder.
- Collected December 2026, thelook is generated overtime, so count will drift.

### Key findings at glance
1. **`order_items` is the central sales table:** One row per items sold(180-,609 rows). Its row count exactly matches the 180,609 `purchase` events in `events`.

**Verification Query:** 
```sql
SELECT COUNT(*) AS rows_, COUNT(DISTINCT id) AS ids, COUNT(DISTINCT inventory_item_id) AS units
FROM `bigquery-public-data.thelook_ecommerce.order_items`; 
```

**Result (Dec 27th, 2026):** All 3 columns return 181494 rows.

**Conclusion:** Confirmed. Every row has a unique `id` and a unique inventory unit, so the grain is one physical item sold. The count differs from the 180,609 in the draft because theLook is regenerated over time: the draft used profiling counts from Dec 22nd 2026 and the verification query was ran on Dec 27th 2026.

2. **Cancelled items still carry a `sale_price`.** Revenue must filter by status.

**Verification Query:**
```sql
SELECT status, COUNT(*) AS items,
       COUNTIF(sale_price IS NULL OR sale_price = 0) AS no_price,
       ROUND(SUM(sale_price), 2) AS total_price
FROM `bigquery-public-data.thelook_ecommerce.order_items`
GROUP BY status;
```

**Result (Dec 28, 2026):**

| Status     | Items       | No price | Total sale_price   |
| ---------- | ----------- | -------- | ------------------ |
| Shipped    | 54,491      | 0        | $3,276,032.22      |
| Complete   | 45,631      | 0        | $2,704,829.95      |
| Processing | 36,590      | 0        | $2,202,140.64      |
| Cancelled  | 27,309      | 0        | $1,611,106.74      |
| Returned   | 18,081      | 0        | $1,098,398.96      |
| **Total**  | **182,102** | **0**    | **$10,892,508.51** |

**Conclusion:** Confirmed, and it applies to Returned items too. Every item has a price, whatever its status. Summing all `sale_price` would report **$10.89M**, but **$2.71M (24.9%)** of that comes from Cancelled ($1.61M) and Returned ($1.10M) items that never became real revenue. Revenue measures must exclude these statuses.

3.  **All money columns are FLOAT64 with floating-point noise** (e.g. 6.25 stored fine, but 5.95 stored as 5.9499998092651367). Round or cast to NUMERIC before summing.

**Verification Query:**
```sql
SELECT COUNTIF(sale_price != ROUND(sale_price, 2)) AS noisy_prices, COUNT(*) AS total
FROM `bigquery-public-data.thelook_ecommerce.order_items`;
```

**Result (Dec 28, 2026):** 97,837 of 182,102 prices (**53.7%**) are not clean 2-decimal values.

**Conclusion:** Confirmed. More than half of all sale prices carry floating-point noise (e.g. 5.95 stored as 5.9499998092651367). Each error is tiny, but it causes two real problems:
- **Totals drift** by fractions of a cent, so SQL and Power BI totals may not match exactly.
- **Exact comparisons fail**: `WHERE sale_price = 5.95` can miss rows that should match.

**Fix:** in the staging views, convert money columns once, e.g. `ROUND(CAST(sale_price AS NUMERIC), 2) AS sale_price`, so every downstream query and the dashboard use clean values.

4. **A $0.02 sale price exists** (product 14235). Near-zero prices could distort average price and margin.

**Verification Query:**
```sql
SELECT MIN(sale_price) AS min_price, COUNTIF(sale_price < 1) AS under_1_dollar
FROM `bigquery-public-data.thelook_ecommerce.order_items`;
```

**Result (Dec 28, 2026):** 20 items sold under $1,  out of 182,102 (0.01%)

**Conclusion:** Confirmed, but the impact is minor. 20 items are far too few to move revenue totals or average price noticeably. The draft said they "could distort average price and margin"; in practice the effect is negligible. They're still worth flagging because they'd look odd in any "cheapest products" or minimum-price analysis.

5. **Product cost is roughly 40–45% of retail price** in the samples, so gross margin per item is about 55–60% before discounts and returns.

**Verification Query:**
```sql
SELECT ROUND(AVG(cost / retail_price), 3) AS avg_ratio,
       ROUND(MIN(cost / retail_price), 3) AS min_ratio,
       ROUND(MAX(cost / retail_price), 3) AS max_ratio
FROM `bigquery-public-data.thelook_ecommerce.products`; 
```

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
   OR ii.product_distribution_center_id != p.distribution_center_id;
```

**Result (Dec 28, 2026):** 0 mismatches.

**Conclusion:** Confirmed. Every inventory unit's cost matches its product's cost exactly, so cost is set per product, not per unit. `products.cost` is the single source for COGS.

7. **Most inventory never sells:** 487,094 units received vs 180,609 sold. Unsold units have a null `sold_at`, confirmed in sample.

**Verification Query:**
```sql
SELECT COUNTIF(sold_at IS NULL) AS unsold, COUNTIF(sold_at IS NOT NULL) AS sold
FROM `bigquery-public-data.thelook_ecommerce.inventory_items`;
```

**Result (Dec 28, 2026):** 309,825 unsold, 182,102 sold.

**Conclusion:** Confirmed. 63% of units received have never sold.

8. **Inconsistent text values:** "Spain" vs "España", "Brasil"; 24 blank brands in `products` (414 in `inventory_items`); brand spelling variants; character-encoding errors.

**Verification Query:**
```sql
SELECT COUNTIF(brand IS NULL) AS null_brand, COUNTIF(TRIM(brand) = '') AS empty_brand
FROM `bigquery-public-data.thelook_ecommerce.products`;
```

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
   OR ii.product_distribution_center_id != p.distribution_center_id;
```

**Verification Query(order vs item status):**
```sql
SELECT COUNT(*) AS items_with_different_status
FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
JOIN `bigquery-public-data.thelook_ecommerce.orders` o ON oi.order_id = o.order_id
WHERE oi.status != o.status;
```

**Result (Dec 28, 2026):** 0 mismatches in both.


**Conclusion:** Confirmed.
**Product copies in inventory_items:** consistent. products is the source of truth; inventory_items only needs product_id to join to it.
**orders vs order_items:** item status always matches its order's status. Status is a pure copy, so it never needs reconciling. This disproves the draft's guess that order and item statuses could differ.

## Table overview

| Table                  | Rows      | What one row is         | Role in the star schema                       |
| ---------------------- | --------- | ----------------------- | --------------------------------------------- |
| `order_items`          | 180,609   | One item sold           | **Main fact table**                           |
| `orders`               | 124,690   | One checkout            | Order-level attributes (degenerate dimension) |
| `users`                | 100,000   | One customer            | Customer dimension                            |
| `products`             | 29,120    | One product             | Product dimension                             |
| `inventory_items`      | 487,094   | One physical stock unit | Inventory fact (turnover, stock on hand)      |
| `distribution_centers` | 10        | One warehouse           | Warehouse dimension                           |
| `events`               | 2,419,377 | One website action      | Clickstream fact (funnel, conversion)         |

Timestamps in the samples range from **2019 to 2026**.

---
## 1. `orders`

**Purpose:** one customer checkout, with its overall status and fulfilment dates.
**Grain:** one row per order.
**Primary key:** `order_id`
**Foreign keys:** `user_id` → `users.id`

| Column         | Data type | Meaning                       | Example or allowed values (As of Dec 22, 2026)                                                  | Notes                                                                                                                                                           |
| -------------- | --------- | ----------------------------- | ----------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `order_id`     | INT64     | Unique order ID               | 70, 75, 113                                                                                     | PK                                                                                                                                                              |
| `user_id`      | INT64     | Customer who placed the order | 55, 58, 90                                                                                      | FK → `users.id`                                                                                                                                                 |
| `status`       | STRING    | Order status                  | Shipped (37,432), Complete (31,337), Processing (24,874), Cancelled (18,511), Returned (12,536) | Lifecycle: Processing → Shipped → Complete → Returned;<br />Cancelled happens before shipping.<br /><br />Order level; always matches item status**(verified)** |
| `gender`       | STRING    | Customer's gender             | M (62,373), F (62,317)                                                                          | Copy of `users.gender` **(verified)**; use `users` instead                                                                                                      |
| `created_at`   | TIMESTAMP | When the order was placed     | 2025-09-23 04:05:06 UTC                                                                         |                                                                                                                                                                 |
| `returned_at`  | TIMESTAMP | When the order was returned   | 2025-09-27 03:29:06 UTC                                                                         | Filled only for Returned orders (verified)                                                                                                                      |
| `shipped_at`   | TIMESTAMP | When the order shipped        | 2025-09-23 13:43:06 UTC                                                                         | Filled only for Shipped, Complete and Returned orders.(verified)                                                                                                |
| `delivered_at` | TIMESTAMP | When the order was delivered  | 2025-09-25 15:26:06 UTC                                                                         | Filled only for Complete and Returned orders (verified)                                                                                                         |
| `num_of_item`  | INT64     | Number of items in the order  | 1, 2                                                                                            | Equals order's row count in `order_items` **(verified)**                                                                                                        |

### Verification Checks

#### Primary Key Check
```sql
-- PK check: both numbers should match
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT order_id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.orders`; 
```

**Result(Dec 28,2026):** both numbers match hence `order_id` is verified as the primary key.

#### Foreign Key Check
```sql
-- FK check: should return 0
SELECT COUNT(*) AS orphan_rows
FROM `bigquery-public-data.thelook_ecommerce.orders` o
LEFT JOIN `bigquery-public-data.thelook_ecommerce.users` u 
ON o.user_id = u.id
WHERE u.id IS NULL;
```

**Result:(Dec 28,2026)** `Orphan_rows` returns 0 hence every `orders.user_id` exists in users, therefore `user_id` is verified as the foreign key. 


#### Checking the claim: "`num_of_item` matches the actual item count"
```sql
-- num_of_item matches the actual item count? Should return 0
SELECT COUNT(*) AS mismatched_orders
FROM `bigquery-public-data.thelook_ecommerce.orders` o
JOIN (
  SELECT order_id, COUNT(*) AS item_rows
  FROM `bigquery-public-data.thelook_ecommerce.order_items`
  GROUP BY order_id
) oi ON o.order_id = oi.order_id
WHERE o.num_of_item != oi.item_rows;
```

**Result:(Dec 28,2026)** `mismatched_orders` returns 0 therefore the claim " `number_of_item` matches the actual item count" has been verified.


#### Timestamp and lifecycle verification.

```sql
-- Which timestamps are filled for each status?
SELECT status,
       COUNT(*) AS orders,
       COUNTIF(shipped_at IS NOT NULL) AS has_shipped,
       COUNTIF(delivered_at IS NOT NULL) AS has_delivered,
       COUNTIF(returned_at IS NOT NULL) AS has_returned
FROM `bigquery-public-data.thelook_ecommerce.orders`
GROUP BY status;
```

| `status`   | `shipped_at` | `delivered_at` | `returned_at` |
| ---------- | ------------ | -------------- | ------------- |
| Processing | ✗            | ✗              | ✗             |
| Shipped    | ✓            | ✗              | ✗             |
| Complete   | ✓            | ✓              | ✗             |
| Returned   | ✓            | ✓              | ✓             |
| Cancelled  | ✗            | ✗              | ✗             |

**Result (Dec 28,2026):** Each timestamp is filled exactly when the order reaches that stage, with no exceptions.The timestamp examples now come from one order and read in the right order (created → shipped → delivered → returned).

**Lifecycle:** Processing → Shipped → Complete → (Returned), and Cancelled happens before shipping. (verified)


#### Checking if gender column is match for `users.gender`

```sql
SELECT COUNT(*) AS gender_mismatches
FROM `bigquery-public-data.thelook_ecommerce.orders` o
JOIN `bigquery-public-data.thelook_ecommerce.users` u ON o.user_id = u.id
WHERE o.gender != u.gender;
```

**Result(Dec 28,2026):** gender_mismatches results as 0 hence gender column is a match for `users.gender`.

#### Filling values for "example or allowed values" column in the table

```sql
SELECT created_at, shipped_at, delivered_at, returned_at
FROM `bigquery-public-data.thelook_ecommerce.orders`
WHERE status = 'Returned'
LIMIT 1;
```

**Result(Dec 28,2026):** The "example or allowed values" is populated by the results of this query.

---
## 2. `order_items`

**Purpose:** each individual item sold within an order, with its price and fulfilment dates.
**Grain:** one row per item sold, i.e. one physical inventory unit **(verified)**.
**Primary key:** `id`
**Foreign keys:** `order_id` → `orders.order_id`; `user_id` → `users.id`; `product_id` → `products.id`; `inventory_item_id` → `inventory_items.id`

| Column              | Data type | Meaning                    | Example or allowed values (As of Dec 22, 2026)                                                  | Notes                                                                                                                                                                                                                                           |
| ------------------- | --------- | -------------------------- | ----------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `id`                | INT64     | Unique order-line ID       | 34687, 116804, 48856                                                                            | PK                                                                                                                                                                                                                                              |
| `order_id`          | INT64     | Order this item belongs to | 24009, 80612                                                                                    | FK → `orders.order_id`                                                                                                                                                                                                                          |
| `user_id`           | INT64     | Customer who bought it     | 19278, 64662                                                                                    | Copy of `orders.user_id` **(verified)**                                                                                                                                                                                                         |
| `product_id`        | INT64     | Product sold               | 14235                                                                                           | FK → `products.id`                                                                                                                                                                                                                              |
| `inventory_item_id` | INT64     | Physical unit sold         | 93841, 314936                                                                                   | FK → `inventory_items.id`; unique per row **(verified)**                                                                                                                                                                                        |
| `status`            | STRING    | Item status                | Shipped (54,089), Complete (45,382), Processing (35,989), Cancelled (26,886), Returned (18,263) | Use this for item-level revenue and returns                                                                                                                                                                                                     |
| `created_at`        | TIMESTAMP | When the item was ordered  | 2025-12-11 00:00:08 UTC                                                                         |                                                                                                                                                                                                                                                 |
| `shipped_at`        | TIMESTAMP | When it shipped            | 2025-12-12 05:47:02 UTC                                                                         | Filled only for Shipped, Complete and Returned items **(verified)**                                                                                                                                                                             |
| `delivered_at`      | TIMESTAMP | When it was delivered      | 2025-12-16 00:29:02 UTC                                                                         | Filled only for Complete and Returned items **(verified)**                                                                                                                                                                                      |
| `returned_at`       | TIMESTAMP | When it was returned       | 2025-12-18 16:04:02 UTC                                                                         | Filled only for Returned items **(verified)**                                                                                                                                                                                                   |
| `sale_price`        | FLOAT64   | Price the customer paid    | 0.0199999995529651                                                                              | **Float noise** (= $0.02). **Cancelled items still have a price** (confirmed). No discounts: always equals `retail_price` **(verified)**. Currency not stated; USD **(assumed)**. No cost column: get cost from `products` or `inventory_items` |

### Verification Checks

#### Purchase events match `order_items` rows.
```sql
-- Does the number of purchase events equal the number of items sold?
SELECT
  (SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.order_items`) AS order_items_rows,
  (SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.events`
   WHERE event_type = 'purchase') AS purchase_events;
```

**Result (Dec 28, 2026):** `order_items_rows` equals `purchase_events` therefore it is verified that there is one purchase event per item sold.
#### Primary Key Check 
```sql
-- PK check
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.order_items`;
```
**Result (Dec 28, 2026):** `total_rows` matches `distinct_ids` hence `id` is verified as the primary key.

#### Check to see if each inventory unit is only sold once
```sql
-- Each inventory unit sold only once? Both numbers should match
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT inventory_item_id) AS distinct_units
FROM `bigquery-public-data.thelook_ecommerce.order_items`;
```
**Result (Dec 28, 2026):** `total_rows` matches `distinct_units` hence each unit is only sold once.

#### Foreign Key Checks

**Verifying `order_id` as the foreign key of `orders`**
```sql
-- FK checks: each should return 0
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
LEFT JOIN `bigquery-public-data.thelook_ecommerce.orders` o ON oi.order_id = o.order_id
WHERE o.order_id IS NULL;
```
**Result (Dec 28, 2026):** The result is 0, hence `order_items.order_id` exists in `orders`, therefore `order_id` is verified as the foreign key to `orders`.


**Verifying `product_id` as the foreign key of `products`**
```sql
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
LEFT JOIN `bigquery-public-data.thelook_ecommerce.products` p ON oi.product_id = p.id
WHERE p.id IS NULL;
```

**Result (Dec 28, 2026):** The result is 0, hence `order_items.product_id` exists in `products`, therefore `product_id` is verified as the foreign key to `products`.


**Verifying `inventory_item_id` as the foreign key of `inventory_items`**
```sql
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
LEFT JOIN `bigquery-public-data.thelook_ecommerce.inventory_items` ii ON oi.inventory_item_id = ii.id
WHERE ii.id IS NULL;
```
**Result (Dec 28, 2026):** The result is 0, hence `order_items.inventory_item_id` exists in `inventory_items`, therefore `inventory_item_id` is verified as the foreign key to `inventory_items`.

#### Verifying whether `order_items.user_id` matches its order's users.
```sql
-- user_id always matches the order's user? Should return 0
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
JOIN `bigquery-public-data.thelook_ecommerce.orders` o ON oi.order_id = o.order_id
WHERE oi.user_id != o.user_id;
```
**Result (Dec 28, 2026):** The result is 0, hence `order_items.user_id` matches its orders users, therefore `user_id` is verified as the copy of  `orders.user_id`.

#### Identifying price range of items and items under $1.
```sql
-- Price range and near-zero prices
SELECT MIN(sale_price) AS min_price, MAX(sale_price) AS max_price,
       COUNTIF(sale_price < 1) AS items_under_1_dollar
FROM `bigquery-public-data.thelook_ecommerce.order_items`;
```
**Result (Dec 28, 2026):** The `min_price` came out as `0.0199999995529651` and the `max_price` came out as `999.00` hence the price range is: $0.02 to $999.00.
Number of items under $1: 20

#### Verification for existence of discounted items
```sql
-- Discounts? Count items sold below list price
SELECT COUNTIF(ROUND(oi.sale_price, 2) < ROUND(p.retail_price, 2)) AS discounted_items,
       COUNT(*) AS total_items
FROM `bigquery-public-data.thelook_ecommerce.order_items` oi
JOIN `bigquery-public-data.thelook_ecommerce.products` p ON oi.product_id = p.id;
```

**Result (Dec 28, 2026):** `discounted_item` returns 0, hence no items are sold below the list price.

#### Timestamp and lifecycle verification.
```sql
-- Which timestamps are filled for each item status?
SELECT status,
       COUNT(*) AS items,
       COUNTIF(shipped_at IS NOT NULL) AS has_shipped,
       COUNTIF(delivered_at IS NOT NULL) AS has_delivered,
       COUNTIF(returned_at IS NOT NULL) AS has_returned
FROM `bigquery-public-data.thelook_ecommerce.order_items`
GROUP BY status;
```

**Result (Dec 28, 2026):** each timestamp is filled for exactly the items that reached that stage, with no exceptions. This is the same lifecycle as `orders`.

| `status`   | `has_shipped` | `has_delivered` | `has_returned` |
| ---------- | ------------- | --------------- | -------------- |
| Processing | ✗             | ✗               | ✗              |
| Shipped    | ✓             | ✗               | ✗              |
| Complete   | ✓             | ✓               | ✗              |
| Returned   | ✓             | ✓               | ✓              |
| Cancelled  | ✗             | ✗               | ✗              |

#### Filling values for "example or allowed values" column in the table

```sql
-- One returned item, so all four timestamps are filled and in order
SELECT created_at, shipped_at, delivered_at, returned_at
FROM `bigquery-public-data.thelook_ecommerce.order_items`
WHERE status = 'Returned'
LIMIT 1;
```
**Result (Dec 28, 2026):** Example or allowed values is populated with the result of this query.

---
## 3. `users`

**Purpose:** registered customers, with demographics, location and how they first found the store.
**Grain:** one row per customer.
**Primary key:** `id`
**Foreign keys:** none

| Column           | Data type | Meaning                                   | Example or allowed values                                                                                                                                                                                                                                     | Notes                                                                            |
| ---------------- | --------- | ----------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------- |
| `id`             | INT64     | Unique customer ID                        | 31484, 76323, 10813                                                                                                                                                                                                                                           | PK                                                                               |
| `first_name`     | STRING    | First name                                | Robin, Wesley                                                                                                                                                                                                                                                 | Synthetic personal data                                                          |
| `last_name`      | STRING    | Last name                                 | Moore, Griffin                                                                                                                                                                                                                                                | Synthetic personal data                                                          |
| `email`          | STRING    | Email address                             | robinmoore@example.org                                                                                                                                                                                                                                        | Synthetic (example.org / example.com)                                            |
| `age`            | INT64     | Age in years                              | 30, 59, 61                                                                                                                                                                                                                                                    | Fixed value; doesn't change over time **(inferred)**                             |
| `gender`         | STRING    | Gender                                    | M (50,018), F (49,982)                                                                                                                                                                                                                                        | Source of truth for gender                                                       |
| `state`          | STRING    | State or province                         | Acre (Brazil)                                                                                                                                                                                                                                                 | Includes non-US provinces                                                        |
| `street_address` | STRING    | Street address                            | 186 Ramos Lodge Suite 807                                                                                                                                                                                                                                     | Synthetic personal data                                                          |
| `postal_code`    | STRING    | Postal code                               | 69980-000                                                                                                                                                                                                                                                     | Correctly text (international formats)                                           |
| `city`           | STRING    | City                                      | Birmingham, Rio Branco                                                                                                                                                                                                                                        | Missing for 989 users (0.99%)                                                    |
| `country`        | STRING    | Country                                   | China (33,944), United States (22,462), Brasil (14,504), South Korea (5,344), France (4,775), United Kingdom (4,620), Germany (4,107), Spain (4,055), Japan (2,471), Australia (2,239), Belgium (1,233), Poland (228), Colombia (13), Austria (3), España (2) | **"Spain" and "España" are duplicates**; "Brasil" is the Portuguese spelling     |
| `latitude`       | FLOAT64   | Location latitude                         | -8.065346116                                                                                                                                                                                                                                                  | 16,349 distinct points for 100,000 users, so city or postal level **(verified)** |
| `longitude`      | FLOAT64   | Location longitude                        | -72.87094866                                                                                                                                                                                                                                                  | Same as above                                                                    |
| `traffic_source` | STRING    | How the customer signed up **(inferred)** | Search (70,107), Organic (14,974), Facebook (5,985), Email (4,940), Display (3,994)                                                                                                                                                                           | **Different values from `events.traffic_source`**                                |
| `created_at`     | TIMESTAMP | Account creation time **(verified)**      | 2025-01-31 05:07:00 UTC                                                                                                                                                                                                                                       | Not the first order date                                                         |
| `user_geom`      | GEOGRAPHY | Location as a point                       | POINT(-72.87094866 -8.065346116)                                                                                                                                                                                                                              | Same as lat/long (longitude listed first) **(verified)**                         |
### Primary Key Verification
```sql
-- PK check
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.users`;
```

### Checking how often city column is missing
```sql
-- How often is city missing?
SELECT COUNTIF(city IS NULL) AS missing_city, COUNT(*) AS total_users
FROM `bigquery-public-data.thelook_ecommerce.users`;
```
The query above is not sufficient to verify this claim.

Another query is written to check this claim:
```sql
-- City stored as the text 'null' (IS NULL misses these)
SELECT
  COUNTIF(LOWER(TRIM(city)) = 'null') AS text_null,
  COUNTIF(TRIM(city) = '') AS empty_city,
  COUNT(*) AS total_users
FROM `bigquery-public-data.thelook_ecommerce.users`;
```

### Query to check if coordinates are shared (Added)
```sql
-- Are coordinates shared? (distinct points vs users)
SELECT COUNT(*) AS users, COUNT(DISTINCT CONCAT(CAST(latitude AS STRING), ',', CAST(longitude AS STRING))) AS distinct_points
FROM `bigquery-public-data.thelook_ecommerce.users`;
```
### Query to check `created_at` is account creation time (Added)

```sql
-- Is created_at the signup time? Count users whose first order is BEFORE their created_at (should be 0)
SELECT COUNT(*) AS orders_before_signup
FROM `bigquery-public-data.thelook_ecommerce.users` u
JOIN (
  SELECT user_id, MIN(created_at) AS first_order
  FROM `bigquery-public-data.thelook_ecommerce.orders`
  GROUP BY user_id
) o ON u.id = o.user_id
WHERE o.first_order < u.created_at;
```

### Query to check if `user_geom` matches `latitude/longitude` (Added)

```sql
-- How far apart are geom and lat/long, at most?
SELECT
  MAX(ABS(ST_Y(user_geom) - latitude)) AS max_lat_diff,
  MAX(ABS(ST_X(user_geom) - longitude)) AS max_long_diff
FROM `bigquery-public-data.thelook_ecommerce.users`;
```
### Verification (Dec 29, 2026)

| AI claim                                             | Check                                         | Result                                                                                                                                 | Verdict                                                                                             |
| ---------------------------------------------------- | --------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| `id` is the primary key                              | Rows vs distinct IDs                          | result of `total_rows` and `distinct_ids` match                                                                                        | Confirmed                                                                                           |
| `city` is often missing                              | Count nulls                                   | result of the second query comes as 989 of 100,000 users have text `null` as their city. (0.99%)                                       | Corrected: missing for only 0.99% of users, and stored as the text 'null', so `IS NULL` finds none. |
| Coordinates are city/postal level, not exact address | Distinct points vs users                      | 16,349 distinct points for 100,000 users.                                                                                              | Confirmed                                                                                           |
| `created_at` is account creation time                | First orders before signup                    | Result for the query is 0.                                                                                                             | Confirmed                                                                                           |
| `user_geom` duplicates lat/long                      | Maximum Difference between geom and lat/long. | The difference between geom and lat/long are minute. (`max_lat_diff` =1.4210854715202004E-14, `max_long_diff`=2.842170943040401E-14  ) | Confirmed                                                                                           |
| "Spain"/"España" duplicates; "Brasil" spelling       | Profiling counts                              | Both present                                                                                                                           | Confirmed                                                                                           |
| `traffic_source` differs from `events`               | Profiling counts                              | Different value sets                                                                                                                   | Confirmed                                                                                           |
| `age` is static                                      | Can't be checked with a query                 | n/a                                                                                                                                    | Kept as inferred                                                                                    |

---

## 4. `products`

**Purpose:** the product catalogue: what is sold, its cost, list price and stocking warehouse.
**Grain:** one row per product.
**Primary key:** `id`
**Foreign keys:** `distribution_center_id` → `distribution_centers.id`

| Column                   | Data type | Meaning                                 | Example or allowed values                                                                                                                                            | Notes                                                                                                                                                      |
| ------------------------ | --------- | --------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `id`                     | INT64     | Unique product ID                       | 13842, 13928, 14115                                                                                                                                                  | PK                                                                                                                                                         |
| `cost`                   | FLOAT64   | Retailer's cost per unit **(inferred)** | 2.5187499908497561                                                                                                                                                   | Corrected:  Cost averages 48.9% of retail price → gross margin ≈ 51% per item.<br>- Cost ranges from 33% to 67% of price → margins range from ≈33% to ≈67% |
| `category`               | STRING    | Product category                        | 26 values: Intimates (2,363), Jeans (1,999), Tops & Tees (1,868), Fashion Hoodies & Sweatshirts (1,866), Swim (1,798) ... Accessories (1,559) ... Clothing Sets (37) | Overlapping pairs: Socks / Socks & Hosiery, Pants / Pants & Capris, Suits / Suits & Sport Coats                                                            |
| `name`                   | STRING    | Product name                            | Low Profile Dyed Cotton Twill Cap - Navy W39S55D                                                                                                                     | Includes colour and a style code; variants of one item are separate products                                                                               |
| `brand`                  | STRING    | Brand                                   | 2,757 distinct values; e.g. MG, Allegra K (1,034), Calvin Klein (497)                                                                                                | **24 NULL**; (verified)                                                                                                                                    |
| `retail_price`           | FLOAT64   | List price **(inferred)**               | 6.25, 5.9499998092651367                                                                                                                                             | Float noise                                                                                                                                                |
| `department`             | STRING    | Department                              | Women (15,989), Men (13,131)                                                                                                                                         |                                                                                                                                                            |
| `sku`                    | STRING    | Stock-keeping unit code                 | EBD58B8A3F1D72F4206201DA62FB1204                                                                                                                                     | Unique 32-character hex code, likely a generated hash **(verified)**                                                                                       |
| `distribution_center_id` | INT64     | Warehouse that stocks it                | 1 (Memphis TN)                                                                                                                                                       | FK → `distribution_centers.id`                                                                                                                             |
### Primary Key Verification

```sql
-- PK check (also checks sku uniqueness)
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids, COUNT(DISTINCT sku) AS distinct_skus
FROM `bigquery-public-data.thelook_ecommerce.products`;
```

### Foreign Key Verification
```sql
-- FK check: should return 0
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.products` p
LEFT JOIN `bigquery-public-data.thelook_ecommerce.distribution_centers` dc ON p.distribution_center_id = dc.id
WHERE dc.id IS NULL;
```

### Cost is 40-45% of `retail_price`
```sql
-- Cost vs price: is cost ever above retail price?
SELECT COUNTIF(cost > retail_price) AS cost_above_price,
       ROUND(AVG(cost / retail_price), 3) AS avg_cost_ratio
FROM `bigquery-public-data.thelook_ecommerce.products`;
```

### Verification Table (Dec 29, 2026)

| AI claim                                                                  | Check                           | Result                                            | Verdict                 |
| ------------------------------------------------------------------------- | ------------------------------- | ------------------------------------------------- | ----------------------- |
| `id` is the primary key                                                   | Rows vs distinct IDs            | result of `total_rows`, and `distinct_ids` match  | Confirmed               |
| `distribution_center_id` is the foreign key for `distribution_centers.id` | No orphan products.             | The result is 0                                   | Confirmed.              |
| Cost is 40–45% of retail price                                            | Cost ratio across all products  | Avg 48.9%, range 33–67% (Key FIndings #5)         | Corrected: margin ≈ 51% |
| Cost never exceeds price                                                  | `cost_above_price` query        | query results in 0                                | Confirmed               |
| `sku` is unique per product                                               | Rows vs distinct skus           | result of `total_rows`, and `distinct_skus` match | Confirmed               |
| 24 blank brands                                                           | NULL vs empty (key finding #8)  | 24 NULL, 0 empty                                  | Confirmed: true NULLs   |
| Near-zero prices exist                                                    | Items under $1 (key finding #4) | $0.02 min, 20 items; catalogue prices             | Confirmed, minor impact |
| Overlapping categories (Socks / Socks & Hosiery, etc.)                    | Profiling counts                | Pairs present                                     | Confirmed               |

---
## 5. `inventory_items`

**Purpose:** every physical unit of stock received into a warehouse, and when it sold (if it did).
**Grain:** one row per physical inventory unit.
**Primary key:** `id`
**Foreign keys:** `product_id` → `products.id`; `product_distribution_center_id` → `distribution_centers.id`

| Column                           | Data type | Meaning                                    | Example or allowed values             | Notes                                                       |
| -------------------------------- | --------- | ------------------------------------------ | ------------------------------------- | ----------------------------------------------------------- |
| `id`                             | INT64     | Unique inventory-unit ID                   | 36682, 36683, 162709                  | PK                                                          |
| `product_id`                     | INT64     | Product this unit is                       | 13844                                 | FK → `products.id`; many units per product **(verified)**   |
| `created_at`                     | TIMESTAMP | When the unit entered stock **(inferred)** | 2025-08-22 03:32:00 UTC               |                                                             |
| `sold_at`                        | TIMESTAMP | When the unit sold                         | 2026-10-23 05:20:53 UTC               | **Null = unsold** (**verified:** 63% of units unsold)       |
| `cost`                           | FLOAT64   | Cost of this unit                          | 2.7680398976188529                    | Equals `products.cost` **(verified)**                       |
| `product_category`               | STRING    | Copy of `products.category`                | Accessories                           | Denormalized **(verified)**                                 |
| `product_name`                   | STRING    | Copy of `products.name`                    | (ONE) 1 Satin Headband                | Denormalized **(verified)**                                 |
| `product_brand`                  | STRING    | Copy of `products.brand`                   | Funny Girl Designs                    | Denormalized; **414 empty strings**                         |
| `product_retail_price`           | FLOAT64   | Copy of `products.retail_price`            | 6.9899997711181641                    | Denormalized; float noise **(verified)**                    |
| `product_department`             | STRING    | Copy of `products.department`              | Women; Men (243,595), Women (243,499) | Denormalized **(verified)**                                 |
| `product_sku`                    | STRING    | Copy of `products.sku`                     | 2A3E953A5E3D81E67945BCE5519F84C8      | Denormalized **(verified)**                                 |
| `product_distribution_center_id` | INT64     | Copy of `products.distribution_center_id`  | 7 (Philadelphia PA)                   | Denormalized; FK → `distribution_centers.id` **(verified)** |

Notes:

* `sold_at` − `created_at` = days in stock. That feeds inventory turnover and stock-aging analysis.
* Stock on hand at any date = units with `created_at` ≤ that date and (`sold_at` is null or after it). This is the semi-additive measure for the design brief **(inferred method)**.

### Primary Key Verification
```sql
-- PK check
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.inventory_items`;
```

### Foreign Key Verification

#### Foreign Key Check for `product_id`
```sql
-- FK check: should return 0
SELECT COUNT(*) FROM `bigquery-public-data.thelook_ecommerce.inventory_items` ii
LEFT JOIN `bigquery-public-data.thelook_ecommerce.products` p ON ii.product_id = p.id
WHERE p.id IS NULL;
```

#### Check to verify copied columns match products
```sql
-- Remaining copied columns match products? (should be 0)
SELECT COUNT(*) AS mismatches
FROM `bigquery-public-data.thelook_ecommerce.inventory_items` ii
JOIN `bigquery-public-data.thelook_ecommerce.products` p ON ii.product_id = p.id
WHERE ii.product_name != p.name
   OR ii.product_brand != p.brand
   OR ii.product_retail_price != p.retail_price
   OR ii.product_department != p.department
   OR ii.product_sku != p.sku;
```
**Result**: 0 mismatches

#### Empty string and NULL in `product_brand` column check
```sql
-- Blank brands: NULL or empty string?
SELECT COUNTIF(product_brand IS NULL) AS null_brand,
       COUNTIF(TRIM(product_brand) = '') AS empty_brand
FROM `bigquery-public-data.thelook_ecommerce.inventory_items`;
```
**Result:** 0 NULL, 414 empty strings.
### Verification Table (Dec 29, 2026)

| AI claim                                                                           | Check                                                                            | Result                       | Verdict                                                       |
| ---------------------------------------------------------------------------------- | -------------------------------------------------------------------------------- | ---------------------------- | ------------------------------------------------------------- |
| `id` is the primary key                                                            | Rows vs distinct IDs                                                             | rows and distinct ids match  | Confirmed                                                     |
| `product_id` is an FK to `products`                                                | Orphan units (no matching product)                                               | results in 0                 | Confirmed                                                     |
| `cost` equals `products.cost`                                                      | key finding #6                                                                   | 0 mismatches                 | Confirmed                                                     |
| Category and warehouse copies match `products`                                     | key finding #6                                                                   | 0 mismatches                 | Confirmed                                                     |
| Other copied columns (name, brand, retail price, department, SKU) match `products` | Extended copy check                                                              | 0 mismatches                 | Confirmed                                                     |
| `product_distribution_center_id` is an FK to `distribution_centers`                | Matches `products.distribution_center_id` (0 mismatches), which is a verified FK | 0 mismatches                 | Confirmed                                                     |
| Null `sold_at` = unsold; most stock never sells                                    | Sold vs unsold (key finding #7)                                                  | 309,825 unsold, 182,102 sold | Confirmed: 63% unsold                                         |
| Every sold unit appears in `order_items`                                           | Sold count vs distinct units in `order_items`                                    | 182,102 = 182,102            | Confirmed                                                     |
| 414 blank brands                                                                   | NULL vs empty string                                                             | 0 NULL, 414 empty strings    | Confirmed: stored as empty strings, unlike `products` (NULL). |


---
## 6. `distribution_centers`

**Purpose:** the retailer's warehouses.
**Grain:** one row per warehouse.
**Primary key:** `id`
**Foreign keys:** none

| Column                     | Data type | Meaning             | Example or allowed values                                                                                                                                                                    | Notes            |
| -------------------------- | --------- | ------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `id`                       | INT64     | Warehouse ID        | 1–10                                                                                                                                                                                         | PK               |
| `name`                     | STRING    | City and state      | 1 Memphis TN, 2 Chicago IL, 3 Houston TX, 4 Los Angeles CA, 5 New Orleans LA, 6 Port Authority of New York/New Jersey NY/NJ, 7 Philadelphia PA, 8 Mobile AL, 9 Charleston SC, 10 Savannah GA | All in the US    |
| `latitude`                 | FLOAT64   | Latitude            | 35.1174 (Memphis)                                                                                                                                                                            |                  |
| `longitude`                | FLOAT64   | Longitude           | -89.9711 (Memphis)                                                                                                                                                                           |                  |
| `distribution_center_geom` | GEOGRAPHY | Location as a point | POINT(-89.9711 35.1174)                                                                                                                                                                      | Same as lat/long |

### Primary Key Verification
```sql
-- PK check
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.distribution_centers`;
```
### Verification Table(Dec 29, 2026)

| AI claim                                       | Check                                        | Result                                     | Verdict    |
| ---------------------------------------------- | -------------------------------------------- | ------------------------------------------ | ---------- |
| `id` is the primary key                        | Profiling: all 10 rows, IDs 1–10, no repeats | 10 rows, 10 distinct IDs                   | Confirmed  |
| All warehouses are in the US                   | Profiling: full table viewed                 | All 10 US cities                           | Confirmed  |
| `distribution_center_geom` duplicates lat/long | Profiling: full table viewed                 | POINT values match lat/long in all 10 rows |  Confirmed |

---
## 7. `events`

**Purpose:** website clickstream: every page view, cart action, purchase and cancellation.
**Grain:** one row per website event.
**Primary key:** `id`
**Foreign keys:** `user_id` → `users.id` 

| Column            | Data type | Meaning                                       | Example or allowed values                                                                                    | Notes                                                                                                          |
| ----------------- | --------- | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------- |
| `id`              | INT64     | Unique event ID                               | 1658349, 1787760                                                                                             | PK                                                                                                             |
| `user_id`         | INT64     | Logged-in customer, if any                    | 1, 13                                                                                                        | Null for anonymous visitors (46% of events) **(verified)**; every non-null ID exists in `users` **(verified)** |
| `sequence_number` | INT64     | Step number within the session **(inferred)** | 3                                                                                                            |                                                                                                                |
| `session_id`      | STRING    | Browsing session ID                           | 00b272b0-9ec0-4ba9-a77e-2f4488129292                                                                         | UUID; group by this for funnels                                                                                |
| `created_at`      | TIMESTAMP | When the event happened                       | 2019-07-22 06:03:00 UTC                                                                                      | Goes back to 2019                                                                                              |
| `ip_address`      | STRING    | Visitor IP                                    | 146.141.169.156                                                                                              | Synthetic personal data                                                                                        |
| `city`            | STRING    | Visitor city                                  | Sapporo, São Paulo                                                                                           | Accented characters present                                                                                    |
| `state`           | STRING    | Visitor state or province                     | Hokkaido, São Paulo                                                                                          |                                                                                                                |
| `postal_code`     | STRING    | Visitor postal code                           | 005-0041, 02220-000                                                                                          | International formats                                                                                          |
| `browser`         | STRING    | Browser                                       | Chrome (1,210,608), Safari (485,374), Firefox (481,450), Other (122,099), IE (119,846)                       |                                                                                                                |
| `traffic_source`  | STRING    | Channel for this visit **(inferred)**         | Email (1,088,149), Adwords (726,928), Facebook (242,273), YouTube (241,173), Organic (120,854)               | **Different values from `users.traffic_source`**                                                               |
| `uri`             | STRING    | Page path                                     | /cancel                                                                                                      | Matches `event_type` in samples **(verified)**                                                                 |
| `event_type`      | STRING    | Action taken                                  | product (842,193), department (592,399), cart (592,030), purchase (180,609), cancel (124,763), home (87,383) | Funnel: home → department → product → cart → purchase                                                          |

### Primary Key Verification
```sql
-- PK check
SELECT COUNT(*) AS total_rows, COUNT(DISTINCT id) AS distinct_ids
FROM `bigquery-public-data.thelook_ecommerce.events`;
```

### Anonymous visitors have null as `user_id`
```sql
-- Anonymous events, and orphan user IDs (second number should be 0)
SELECT
  COUNTIF(e.user_id IS NULL) AS anonymous_events,
  COUNTIF(e.user_id IS NOT NULL AND u.id IS NULL) AS orphan_events
FROM `bigquery-public-data.thelook_ecommerce.events` e
LEFT JOIN `bigquery-public-data.thelook_ecommerce.users` u ON e.user_id = u.id;
```

### `uri` Verification
```sql
-- Does uri always match event_type? (should be 0)
SELECT COUNT(*) AS uri_mismatches
FROM `bigquery-public-data.thelook_ecommerce.events`
WHERE event_type != 'home'
  AND uri NOT LIKE CONCAT('%', event_type, '%');
```
### Verification Table (Dec 29, 2026)

| AI claim                                                     | Check                                                            | Result                              | Verdict                                                 |
| ------------------------------------------------------------ | ---------------------------------------------------------------- | ----------------------------------- | ------------------------------------------------------- |
| `id` is the primary key                                      | Rows vs distinct IDs                                             | rows and distinct ids match         | Confirmed                                               |
| Anonymous visitors have a null `user_id`                     | Count null `user_id`                                             | 1,124,767 of 2,423,385 events (46%) | Confirmed                                               |
| Non-null `user_id` exists in `users`                         | Orphan user IDs                                                  | 0                                   | Confirmed                                               |
| One `purchase` event per item sold                           | Purchase events vs `order_items` rows (checked in `order_items`) | Equal (Dec 28)                      | Confirmed                                               |
| `traffic_source` differs from `users.traffic_source`         | Profiling counts                                                 | Different value sets                | Confirmed                                               |
| Funnel stages: home → department → product → cart → purchase | Profiling: `event_type` values                                   | 6 values incl. cancel               | Confirmed (values); order through a session is inferred |
| `sequence_number` = step within session                      | Not checked                                                      | n/a                                 | Kept as inferred                                        |

---
## 8. Relationships

| From (many side)                                 | To (one side)             | Cardinality               | Notes                                                                      |
| ------------------------------------------------ | ------------------------- | ------------------------- | -------------------------------------------------------------------------- |
| `orders.user_id`                                 | `users.id`                | many-to-one               | One customer, many orders                                                  |
| `order_items.order_id`                           | `orders.order_id`         | many-to-one               | One order, 1+ items                                                        |
| `order_items.user_id`                            | `users.id`                | many-to-one               | Shortcut; same customer as the order                                       |
| `order_items.product_id`                         | `products.id`             | many-to-one               | Same product in many orders (e.g. 14235)                                   |
| `order_items.inventory_item_id`                  | `inventory_items.id`      | one-to-one **(verified)** | Each unit sold once; verify                                                |
| `inventory_items.product_id`                     | `products.id`             | many-to-one               | Many units per product **(verified FK)**                                   |
| `products.distribution_center_id`                | `distribution_centers.id` | many-to-one               |                                                                            |
| `inventory_items.product_distribution_center_id` | `distribution_centers.id` | many-to-one               | Duplicate path; use `products`                                             |
| `events.user_id`                                 | `users.id`                | many-to-one (optional)    | nonymous events have no user: 46% of events **(verified)**; no orphan IDs. |

**Proposed star schema:** `order_items` as the central fact (grain: one item sold); dimensions `users`, `products`, `distribution_centers` and a generated date table; `orders` folded into the fact as order-level attributes. `inventory_items` (stock) and `events` (funnel) stay as separate facts.

---

## 9. Denormalized or duplicated columns

| Duplicated column(s)                                                                                                                               | Found in                         | Source of truth                                                                                                         | Why it matters                                            |
| -------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------- | ----------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------- |
| `product_category`, `product_name`, `product_brand`, `product_retail_price`, `product_department`, `product_sku`, `product_distribution_center_id` | `inventory_items`                | copies match **(verified: 0 mismatches)**; missing brands are NULL in `products` but empty strings in `inventory_items` | Join to `products` for attributes; check the copies match |
| `cost`                                                                                                                                             | `inventory_items` and `products` | `products.cost` matches for all rows **(verified)**                                                                     | Decides how COGS is calculated                            |
| `gender`                                                                                                                                           | `orders` and `users`             | `users.gender`**(verified: 0 mismatches)**                                                                              | Use the customer dimension                                |
| `user_id`                                                                                                                                          | `order_items` and `orders`       | `orders.user_id`                                                                                                        | Always agree **(verified)**                               |
| `status`, `created_at`, `shipped_at`, `delivered_at`, `returned_at`                                                                                | `orders` and `order_items`       | `order_items` for item-level; `orders` for order-level; `Status` always matches between the two **(verified)**          | Mixing levels double-counts or misstates returns          |
| `latitude` + `longitude` vs `user_geom` / `distribution_center_geom`                                                                               | `users`, `distribution_centers`  | Identical apart from float noise (~10⁻¹⁴) **(verified)**                                                                | Use lat/long in Power BI                                  |

---
## 10. Data-quality risks

**Inconsistent text values**

* `users.country`: "Spain" (4,055) and "España" (2) are one country; "Brasil" is the Portuguese spelling. Standardize before grouping.
* Traffic sources: `users` uses Search / Organic / Facebook / Email / Display; `events` uses Email / Adwords / Facebook / YouTube / Organic. Don't compare them without a mapping.
* Brands: 24 `NULL` in `products` and 414 empty strings (`''`) in `inventory_items`. Case and punctuation variants ("HUGO BOSS" / "Hugo Boss", "Sons Of Anarchy" / "Sons of Anarchy", "Joe's Jeans" / "Joes Jeans", "Corset Story" / "Corset-story", "STATE O MAINE" / "State O Maine", "Blue Star Inc" / "Blue Star Inc.", "LA Idol" / "L.A. Idol" / "LA IDOL"). Encoding errors (`Croft & BarrowÂ®`, `Bianca NygÃ¥rd`, `89th &#x0026; Madison`).
* Categories: near-duplicates (Socks / Socks & Hosiery, Pants / Pants & Capris, Suits / Suits & Sport Coats).

**Money columns**

* `sale_price`, `cost`, `retail_price` and `product_retail_price` are all FLOAT64 with floating-point noise. Round to 2 decimals or cast to NUMERIC before summing.
* 20 items under $1 (0.01%); these are catalogue prices, kept **(verified)**
* Currency is never stated; USD **(assumed)**.
* 53.7% of sale prices carry float noise **(verified)**
* No discounts: every item sells at list price **(verified)**

**Expected nulls (handle, don't "fix")**

* Lifecycle rule: (Processing → Shipped → Complete → Returned; Cancelled has no dates) **(verified)**
* `inventory_items.sold_at`: null = unsold (confirmed).
* `events.user_id`: null = anonymous visitor (confirmed).
* `users.city`: 989 users (0.99%) have the **text "null"**; `IS NULL` finds none **(verified)**.

**Double-counting traps**

* Joining `orders` to `order_items` and then summing order-level columns (e.g. `num_of_item`) multiplies them. Aggregate at one grain only.
* Status exists at two levels. Count returns from `order_items.status = 'Returned'`.
* Cancelled items still have a `sale_price` (confirmed). Define which statuses count as revenue before building measures.
* $2.71M (24.9%) of `sale_price` comes from Cancelled and Returned items **(verified)**
* Joining `events` to orders fans out to many rows. Keep clickstream separate.

**Geography**

* User coordinates look city or postal level (16,349 distinct points for 100,000 users **(verified)**).
* All 10 warehouses are in the US, but about 78% of customers are outside it (China alone is 34%).

**Time**

* Timestamps span 2019–2026. The data is synthetic and regenerated, so check `MAX(created_at)` vs `CURRENT_TIMESTAMP()`. No future-dated orders (latest ~3h before query time) **(verified)**.
* theLook is regenerated: counts and statuses change between runs (Returned items fell from 18,263 to 18,081).
* Data is near-real-time (latest order ~3 hours old), so counts change within hours. Work from a frozen copy

---
## 11.  Filling in the information Gap

| Gap                                              | Status                                                                                     |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------ |
| Order and item timestamps by status              | Closed: lifecycle verified (sections 1–2)                                                  |
| Currency                                         | ⚠️ Assumed USD (prices never vary by country)                                              |
| Discounts                                        | Closed: none (sale price = list price)                                                     |
| `inventory_items.cost` = `products.cost`         | Closed: 0 mismatches                                                                       |
| How often `users.city` is missing                | Closed: 0.99%, stored as text "null"                                                       |
| `users.created_at` meaning                       | Closed: no orders before signup                                                            |
| `events.user_id` fill rate                       | Closed: 46% anonymous                                                                      |
| `users.traffic_source` meaning (signup channel?) | ⏳ Open: inferred                                                                           |
| `sequence_number` meaning                        | ⏳ Open: inferred                                                                           |
| `users.age` static over time                     | ⏳ Open: can't verify with a query                                                          |
| Future-dated rows                                | Closed: latest order 3h before query time (Dec 30, 00:35 UTC); data updates near-real-time |
