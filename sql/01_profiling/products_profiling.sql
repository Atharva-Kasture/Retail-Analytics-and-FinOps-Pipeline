-- products: category-like columns
SELECT DISTINCT category, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.products`
GROUP BY category
ORDER BY num_rows DESC;

SELECT DISTINCT brand, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.products`
GROUP BY brand
ORDER BY num_rows DESC;

SELECT DISTINCT department, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.products`
GROUP BY department
ORDER BY num_rows DESC;
