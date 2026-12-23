-- users: category-like columns
SELECT DISTINCT traffic_source, COUNT(*) AS num_rows
FROM `bigquery-public-data.thelook_ecommerce.users`
GROUP BY traffic_source
ORDER BY num_rows DESC;

SELECT DISTINCT gender, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.users`
GROUP BY gender
ORDER BY num_rows DESC;

SELECT DISTINCT country, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.users` 
GROUP BY country
ORDER BY num_rows DESC;
