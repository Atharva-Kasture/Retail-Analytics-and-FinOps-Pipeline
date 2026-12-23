-- events: category-like columns
SELECT DISTINCT event_type, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.events`
GROUP BY event_type
ORDER BY num_rows DESC;

SELECT DISTINCT traffic_source, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.events`
GROUP BY traffic_source
ORDER BY num_rows DESC;

SELECT DISTINCT browser, COUNT(*) AS num_rows 
FROM `bigquery-public-data.thelook_ecommerce.events`
GROUP BY browser
ORDER BY num_rows DESC;
