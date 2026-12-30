# Working with AI

## Prompt given
You are a senior analytics engineer documenting an undocumented e-commerce data warehouse.

### Context
The dataset is Google's public BigQuery dataset bigquery-public-data.thelook_ecommerce, a synthetic online clothing retailer. I will use this documentation to build a star schema and a Power BI dashboard on revenue, margin, returns and customer retention.

### Input 1: The csv file is attached (thelook_columns.csv)

### Input 2: sample rows 
order_id    user_id    status    gender    created_at    returned_at    shipped_at    delivered_at    num_of_item
70    55    Cancelled    F    2026-01-01 23:01:34.000000 UTC                1
75    58    Cancelled    F    2026-01-30 08:25:53.000000 UTC                1
113    90    Cancelled    F    2025-03-01 02:20:41.000000 UTC                1
135    103    Cancelled    F    2026-05-20 00:56:16.000000 UTC                2
159    117    Cancelled    F    2024-07-13 07:24:50.000000 UTC                1

*Similar sample was given for rest of the 6 tables.

### Input 3: profiling results
all the profiling excel files have been uploaded with respective names for respective tables.

### Task
Write a data dictionary in Markdown. For EACH table, give:

Purpose: one sentence on what the table represents in the business.
Grain: what exactly one row represents.
Primary key and foreign keys (which table and column each foreign key points to).
Column table with these columns: Column | Data type | Meaning | Example or allowed values | Notes (nulls, units, data-quality concerns).

Then add three sections at the end:

Relationships: how the tables join (e.g. order_items.order_id → orders.order_id), with cardinality (one-to-many etc.).
Denormalized or duplicated columns: columns copied across tables (e.g. product details in inventory_items) and which table should be treated as the source of truth.
Data-quality risks: nulls, inconsistent values, timestamp columns that are often empty, anything that could cause double-counting in joins.

### Rules
- Base every statement on the inputs I gave you. If you are inferring something (for example, the meaning of a column from its name), mark it **(inferred)**.
- Do not invent columns or values that are not in the inputs.
- For each primary key and foreign key you claim, give a short SQL query I can run in BigQuery to verify it (e.g. checking that a key is unique).
- Keep meanings short: one line per column.

### Result

Claude Opus responded with data_dictionary_llm_generated.md in within 20minutes
The further process of verifying AI claims and fixing formatting and polishing the dictionary took additional 5-6 hours of human effort. (Data_Dictionary.md)
