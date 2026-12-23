-- order_items: category-like columns
SELECT DISTINCT status, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.order_items`
GROUP BY status
ORDER BY num_rows DESC;
