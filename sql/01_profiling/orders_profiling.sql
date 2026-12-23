-- orders: category-like columns
SELECT DISTINCT status, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.orders`
GROUP BY status
ORDER BY num_rows DESC;

SELECT DISTINCT gender, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.orders`
GROUP BY gender
ORDER BY num_rows DESC;
