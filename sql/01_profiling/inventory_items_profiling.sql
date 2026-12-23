-- inventory_items: category-like columns
SELECT DISTINCT product_category, COUNT(*) AS num_rows
FROM `bigquery-public-data.thelook_ecommerce.inventory_items`
GROUP BY product_category
ORDER BY num_rows DESC;

SELECT DISTINCT product_brand, COUNT(*) AS num_rows
FROM `bigquery-public-data.thelook_ecommerce.inventory_items`
GROUP BY product_brand
ORDER BY num_rows DESC;

SELECT DISTINCT product_department, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.inventory_items`
GROUP BY product_department
ORDER BY num_rows DESC;
