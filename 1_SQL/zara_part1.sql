-- =====================================================================
-- Zara Global Retail Analytics: Part 1 (Advanced SQL, MySQL 8.0)
-- Author: Srinath Raju Putta
-- All money in USD (fixed rates: USD 1.00, EUR 1.08, GBP 1.27, CNY 0.14)
-- =====================================================================
--
-- BEFORE YOU RUN THIS FILE (one-time Workbench settings)
--   1. Copy the 6 CSVs AND python_eda\lookups\name_translations.csv into
--      C:\ProgramData\MySQL\MySQL Server 8.0\Uploads\
--      (that folder is your server's secure_file_priv: the only folder
--       LOAD DATA INFILE may read from).
--   2. Edit > Preferences > SQL Editor > "DBMS connection read timeout"
--      -> set 3600. Loading 6.4M rows takes a few minutes and Workbench
--      would otherwise give up after 30 seconds ("Lost connection").
--   3. Run the SETUP section once, top to bottom (lightning bolt).
--      Then run each question block on its own: select it, Ctrl+Shift+Enter.
--
-- SPEED: SETUP 8 saves the cleaned data once as a table, so each question
--   then takes seconds instead of re-cleaning 6.4M rows every time.
--
-- CONTENTS
--   SETUP 0   : server memory settings (speed only)
--   SETUP 1-7 : database, tables, loads, translations, exchange rates,
--               indexes, sales_clean view (+ check against Python)
--   SETUP 8   : sales_clean_tbl = the view saved once as a table (fast)
--   Q1  Store and country performance        Q6  Returns
--   Q2  Sales trend and seasonality          Q7  Customer purchase behaviour
--   Q3  Discount depth and margin            Q8  RFM segmentation
--   Q4  Campaign performance                 Q9  Cohort retention
--   Q5  Category and product performance     Q10 Shopping patterns and staff
--
-- HOW TO READ THE COMMENTS
--   "HOW IT WORKS" = the plan of the query in plain English, step by step.
--   "WATCH OUT"    = a hidden SQL rule the query depends on.
--   "CHECK"        = the number your Python notebook got (should match).
-- =====================================================================


-- =====================================================================
-- SETUP 0. Server memory settings (run once per computer; speed only)
-- =====================================================================
-- MySQL's default memory is tiny (128 MB for table data), so 6.4M rows keep
-- being re-read from disk. These settings let it keep the data and big
-- temporary results in RAM. They change SPEED only, never the answers.
-- SET PERSIST = remember the setting after a restart (saved in mysqld-auto.cnf).
-- Measured on this laptop: setup check 335 s -> 97 s.
-- Undo any of them later with: RESET PERSIST <name>; then restart MySQL80.
SET PERSIST innodb_buffer_pool_size = 17179869184;  -- 16 GB for table data and indexes
SET PERSIST temptable_max_ram       = 8589934592;   -- 8 GB for temporary tables in total
SET PERSIST tmp_table_size          = 4294967296;   -- one temporary table may use 4 GB of RAM
SET PERSIST max_heap_table_size     = 4294967296;
SET SESSION tmp_table_size          = 4294967296;   -- apply to this open connection too
SET SESSION max_heap_table_size     = 4294967296;


-- =====================================================================
-- SETUP 1. Create the database
-- =====================================================================
-- WATCH OUT: utf8mb4 is MySQL's "real" UTF-8. The data has Chinese names
-- (中国, 上海 ...). With the old 'utf8' / latin1 they would turn into ???.
DROP DATABASE IF EXISTS zara;
CREATE DATABASE zara CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE zara;


-- =====================================================================
-- SETUP 2. Create the tables (types chosen after looking at the CSVs)
-- =====================================================================
-- HOW I CHOSE THE TYPES (look first, then decide):
--   * IDs and counts -> INT / SMALLINT (whole numbers).
--   * Money -> DECIMAL(10,2): every price in the files has at most 2 decimals,
--     and DECIMAL stores them exactly (FLOAT would store 18.9 as 18.8999...).
--   * ZIP code -> VARCHAR, not INT: UK codes have letters ('B1 1AA') and
--     some codes start with 0 ('06000' Nice). INT would break both.
--   * Dates -> DATE / DATETIME so we can use YEAR(), MONTH(), DATEDIFF().
--   * Text -> VARCHAR(n), n a bit above the longest value I measured.
-- I renamed columns to snake_case (store_id instead of `Store ID`)
-- so we never need backticks.

CREATE TABLE stores (
    store_id            SMALLINT     PRIMARY KEY,
    country             VARCHAR(30),
    city                VARCHAR(40),
    store_name          VARCHAR(60),
    number_of_employees SMALLINT,
    zip_code            VARCHAR(12),
    latitude            DECIMAL(9,6),
    longitude           DECIMAL(9,6)
);

CREATE TABLE employees (
    employee_id   SMALLINT    PRIMARY KEY,
    store_id      SMALLINT,
    employee_name VARCHAR(60),
    position      VARCHAR(30)
);

CREATE TABLE products (
    product_id      INT          PRIMARY KEY,
    category        VARCHAR(20),
    sub_category    VARCHAR(50),
    description_pt  VARCHAR(150),
    description_de  VARCHAR(150),
    description_fr  VARCHAR(150),
    description_es  VARCHAR(150),
    description_en  VARCHAR(150),
    description_zh  VARCHAR(150),
    color           VARCHAR(20),
    sizes           VARCHAR(30),
    production_cost DECIMAL(8,2)
);

-- Privacy: we load ONLY the columns the analysis needs.
-- Name, Email, Telephone and Job Title are skipped during the load (see SETUP 3).
CREATE TABLE customers (
    customer_id   INT         PRIMARY KEY,
    city          VARCHAR(50),
    country       VARCHAR(30),
    gender        CHAR(1),
    date_of_birth DATE
);

-- campaign_id is a row number we add ourselves (AUTO_INCREMENT = 1, 2, 3 ...),
-- because discounts.csv has no ID column. 'Discont' (typo) becomes 'discount'.
CREATE TABLE discounts (
    campaign_id  INT AUTO_INCREMENT PRIMARY KEY,
    start_date   DATE,
    end_date     DATE,
    discount     DECIMAL(3,2),
    description  VARCHAR(100),
    category     VARCHAR(20),       -- NULL = store-wide campaign
    sub_category VARCHAR(50)        -- NULL = store-wide campaign
);

-- tx_id is our own row number. The file has no unique ID per row, and we need
-- one to tell two identical rows apart when removing duplicates.
--
-- SMALLEST TYPE THAT FITS (the SQL version of shrinking dtypes in pandas)
-- LOOK first (MAX / DISTINCT on the loaded data), then DECIDE:
--   column            looked at                      type            bytes/row
--   line_no           max 7                          TINYINT UNSIGNED     1  (0-255)
--   quantity          1 to 3                         TINYINT UNSIGNED     1
--   store_id          max 35                         TINYINT UNSIGNED     1
--   employee_id       max 404                        SMALLINT UNSIGNED    2  (0-65,535)
--   product_id        max 17,940                     SMALLINT UNSIGNED    2
--   customer_id       max 1,643,306                  MEDIUMINT UNSIGNED   3  (0-16.7M)
--   currency          4 values                       ENUM                 1  (like pandas 'category')
--   transaction_type  'Sale' / 'Return'              ENUM                 1
--   payment_method    'Cash' / 'Credit Card'         ENUM                 1
--   size, color       longest 3 and 9 characters     VARCHAR(4/12)
-- RESULT (measured): transactions data 834 MB -> 683 MB (about 18% smaller),
--   and the headline check query ran ~20% faster. Totals did not change.
-- WATCH OUT: UNSIGNED = no negative numbers, so the range starts at 0 and
--   reaches twice as high. Fine for IDs and counts, never for money.
-- WATCH OUT: an ENUM stores a tiny number but shows and compares as text,
--   so WHERE transaction_type = 'Sale' works exactly as before.
CREATE TABLE transactions (
    tx_id            INT AUTO_INCREMENT PRIMARY KEY,
    invoice_id       VARCHAR(25),
    line_no          TINYINT UNSIGNED,
    customer_id      MEDIUMINT UNSIGNED,
    product_id       SMALLINT UNSIGNED,
    size             VARCHAR(4),
    color            VARCHAR(12),
    unit_price       DECIMAL(10,2),
    quantity         TINYINT UNSIGNED,
    tx_datetime      DATETIME,
    discount         DECIMAL(3,2),
    line_total       DECIMAL(10,2),     -- negative on Return lines
    store_id         TINYINT UNSIGNED,
    employee_id      SMALLINT UNSIGNED,
    currency         ENUM('USD','EUR','GBP','CNY'),
    currency_symbol  VARCHAR(3),
    sku              VARCHAR(30),
    transaction_type ENUM('Sale','Return'),
    payment_method   ENUM('Cash','Credit Card'),
    invoice_total    DECIMAL(12,2)
);

-- English names for Chinese / German / Spanish / Portuguese places
-- (the same lookup file the Python notebook used).
CREATE TABLE name_translations (
    field    VARCHAR(10),     -- 'City' or 'Country'
    original VARCHAR(60),
    english  VARCHAR(60)
);


-- =====================================================================
-- SETUP 3. Load the CSVs with LOAD DATA INFILE
-- =====================================================================
-- HOW IT WORKS (same pattern for every file):
--   FIELDS TERMINATED BY ','       -> columns are separated by commas
--   OPTIONALLY ENCLOSED BY '"'     -> some text is in quotes because it holds
--                                    a comma ("Shirts, Blouses")
--   LINES TERMINATED BY '\n'       -> one row per line
--   IGNORE 1 LINES                 -> skip the header row
--   (@a, @b, ...)                  -> read each CSV column into a variable first
--   SET col = NULLIF(@b, '')       -> then clean it on the way in
-- WATCH OUT: LOAD DATA stores an empty cell as '' (empty text), NOT NULL.
--   COUNT(color) would count '' as a value. NULLIF(@x,'') turns '' into NULL,
--   so blanks behave like pandas NaN.
-- WATCH OUT: use forward slashes in the path. Inside a MySQL string '\'
--   is an escape character, so 'C:\ProgramData\...' would break.

LOAD DATA INFILE 'C:/ProgramData/MySQL/MySQL Server 8.0/Uploads/stores.csv'
INTO TABLE stores
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\n'
IGNORE 1 LINES
(store_id, country, city, store_name, number_of_employees, zip_code, latitude, longitude);

LOAD DATA INFILE 'C:/ProgramData/MySQL/MySQL Server 8.0/Uploads/employees.csv'
INTO TABLE employees
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\n'
IGNORE 1 LINES
(employee_id, store_id, employee_name, position);

LOAD DATA INFILE 'C:/ProgramData/MySQL/MySQL Server 8.0/Uploads/products.csv'
INTO TABLE products
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\n'
IGNORE 1 LINES
(product_id, category, sub_category, description_pt, description_de, description_fr,
 description_es, description_en, description_zh, @color, @sizes, production_cost)
SET color = NULLIF(@color, ''),
    sizes = NULLIF(@sizes, '');

-- @skip = a throw-away variable: the Name, Email, Telephone and Job Title
-- columns are read but never stored.
LOAD DATA INFILE 'C:/ProgramData/MySQL/MySQL Server 8.0/Uploads/customers.csv'
INTO TABLE customers
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\n'
IGNORE 1 LINES
(customer_id, @skip, @skip, @skip, city, country, gender, date_of_birth, @skip);

-- campaign_id is not in the file, so it is left out of the list:
-- AUTO_INCREMENT fills it 1, 2, 3 ... in file order.
LOAD DATA INFILE 'C:/ProgramData/MySQL/MySQL Server 8.0/Uploads/discounts.csv'
INTO TABLE discounts
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\n'
IGNORE 1 LINES
(start_date, end_date, discount, description, @cat, @subcat)
SET category     = NULLIF(@cat, ''),
    sub_category = NULLIF(@subcat, '');

-- The big one: 6,416,827 rows. Takes a few minutes. Be patient.
LOAD DATA INFILE 'C:/ProgramData/MySQL/MySQL Server 8.0/Uploads/transactions.csv'
INTO TABLE transactions
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\n'
IGNORE 1 LINES
(invoice_id, line_no, customer_id, product_id, @size, @color, unit_price, quantity,
 tx_datetime, discount, line_total, store_id, employee_id, currency, currency_symbol,
 sku, transaction_type, payment_method, invoice_total)
SET size  = NULLIF(@size, ''),
    color = NULLIF(@color, '');

-- The lookup file lives in python_eda\lookups\ : copy it into Uploads too.
-- (Its first line starts with a hidden BOM character; IGNORE 1 LINES skips it.)
LOAD DATA INFILE 'C:/ProgramData/MySQL/MySQL Server 8.0/Uploads/name_translations.csv'
INTO TABLE name_translations
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\n'
IGNORE 1 LINES
(field, original, english);

-- CHECK: row counts. Expected: stores 35, employees 404, products 17940,
-- customers 1643306, discounts 181, transactions 6416827, name_translations 109.
SELECT 'stores' AS table_name, COUNT(*) AS row_count FROM stores
UNION ALL SELECT 'employees',         COUNT(*) FROM employees
UNION ALL SELECT 'products',          COUNT(*) FROM products
UNION ALL SELECT 'customers',         COUNT(*) FROM customers
UNION ALL SELECT 'discounts',         COUNT(*) FROM discounts
UNION ALL SELECT 'transactions',      COUNT(*) FROM transactions
UNION ALL SELECT 'name_translations', COUNT(*) FROM name_translations;


-- =====================================================================
-- SETUP 4. Translate country and city names to English
-- =====================================================================
-- HOW IT WORKS: UPDATE ... JOIN is SQL's version of a VLOOKUP that writes
-- the answer back into the cell: for every store whose country matches an
-- 'original' in the lookup, replace it with the 'english' value.
-- WATCH OUT: Workbench has "safe updates" ON by default and refuses an
-- UPDATE that doesn't filter on a key column (Error 1175).
-- SET SQL_SAFE_UPDATES = 0 switches that off for this session only.
SET SQL_SAFE_UPDATES = 0;

UPDATE stores s
JOIN name_translations t ON t.field = 'Country' AND t.original = s.country
SET s.country = t.english;

UPDATE stores s
JOIN name_translations t ON t.field = 'City' AND t.original = s.city
SET s.city = t.english;

-- 'Store 上海' -> 'Store Shanghai' (rebuild the name from the English city)
UPDATE stores SET store_name = CONCAT('Store ', city);

UPDATE customers c
JOIN name_translations t ON t.field = 'Country' AND t.original = c.country
SET c.country = t.english;

UPDATE customers c
JOIN name_translations t ON t.field = 'City' AND t.original = c.city
SET c.city = t.english;

SET SQL_SAFE_UPDATES = 1;

-- CHECK: 7 English country names
SELECT country, COUNT(*) AS stores FROM stores GROUP BY country;


-- =====================================================================
-- SETUP 5. Exchange-rate table (fixed rates from the brief)
-- =====================================================================
CREATE TABLE exchange_rates (
    currency    CHAR(3)      PRIMARY KEY,
    rate_to_usd DECIMAL(6,4)               -- value of 1 unit in USD
);

INSERT INTO exchange_rates (currency, rate_to_usd) VALUES
    ('USD', 1.00),
    ('EUR', 1.08),
    ('GBP', 1.27),
    ('CNY', 0.14);


-- =====================================================================
-- SETUP 6. Indexes
-- =====================================================================
-- An index is like the index at the back of a book: MySQL can jump straight
-- to the rows for one customer / product / store / date instead of reading
-- all 6.4M rows. We add them AFTER loading (loading is faster without them).
-- The last one (invoice_id + product_id) is extra: Q6 uses it to find the
-- sale line that each return belongs to.
CREATE INDEX idx_tx_customer     ON transactions (customer_id);
CREATE INDEX idx_tx_product      ON transactions (product_id);
CREATE INDEX idx_tx_store        ON transactions (store_id);
CREATE INDEX idx_tx_date         ON transactions (tx_datetime);
CREATE INDEX idx_tx_invoice_prod ON transactions (invoice_id, product_id);


-- =====================================================================
-- SETUP 7. The sales_clean view
-- =====================================================================
-- A VIEW is a saved SELECT. It stores no data: every time you query
-- sales_clean, MySQL runs this SELECT on the raw table (like a pandas
-- function you call again and again).
--
-- HOW IT WORKS:
--   Step 1 (CTE returns_ranked): number the copies of each return.
--     PARTITION BY invoice_id, product_id = "restart the count for every
--     invoice + product pair"; ORDER BY tx_datetime, tx_id = earliest first.
--     So the earliest copy gets copy_no = 1, later duplicates get 2, 3 ...
--     This also removes the fully identical rows (they are copies too).
--   Step 2 (CTE clean_lines): keep ALL sale lines + only return copy 1.
--   Step 3: add USD values (join exchange_rates on currency), product info
--     (join products) and handy date parts.
--
-- Tiny example of Step 1:
--   invoice_id   product  date        copy_no   kept?
--   RET-..-002   1795     2023-01-01  1         yes (earliest)
--   RET-..-002   1795     2023-01-16  2         no  (duplicate)
--
-- WATCH OUT: line_total_usd keeps its sign (returns are negative), so
--   SUM(line_total_usd) over all lines = NET sales directly.
--   Gross sales = SUM over Sale lines; refunds = -SUM over Return lines.
-- WATCH OUT: cogs_usd is 0 on return lines (the brief counts cost of goods
--   on Sale lines only). Production cost is already in USD.
CREATE OR REPLACE VIEW sales_clean AS
WITH returns_ranked AS (
    SELECT t.*,
           ROW_NUMBER() OVER (PARTITION BY t.invoice_id, t.product_id
                              ORDER BY t.tx_datetime, t.tx_id) AS copy_no
    FROM transactions t
    WHERE t.transaction_type = 'Return'
),
clean_lines AS (
    SELECT tx_id, invoice_id, line_no, customer_id, product_id, size, color,
           unit_price, quantity, tx_datetime, discount, line_total, store_id,
           employee_id, currency, transaction_type, payment_method
    FROM transactions
    WHERE transaction_type = 'Sale'
    UNION ALL
    SELECT tx_id, invoice_id, line_no, customer_id, product_id, size, color,
           unit_price, quantity, tx_datetime, discount, line_total, store_id,
           employee_id, currency, transaction_type, payment_method
    FROM returns_ranked
    WHERE copy_no = 1
)
SELECT
    c.tx_id,
    c.invoice_id,
    SUBSTRING(c.invoice_id, 5)            AS invoice_number,   -- drops 'INV-' / 'RET-'
    c.line_no,
    c.customer_id,
    c.product_id,
    COALESCE(c.size,  'No size')          AS size,             -- blank -> label
    COALESCE(c.color, 'No colour')        AS color,
    c.quantity,
    c.tx_datetime,
    DATE(c.tx_datetime)                   AS tx_date,
    c.discount,
    c.currency,
    c.unit_price * r.rate_to_usd          AS unit_price_usd,
    c.line_total * r.rate_to_usd          AS line_total_usd,   -- Line Total (USD)
    c.store_id,
    c.employee_id,
    c.transaction_type,
    c.payment_method,
    p.category,
    p.sub_category,
    p.production_cost,
    CASE WHEN c.transaction_type = 'Sale'
         THEN p.production_cost * c.quantity ELSE 0 END AS cogs_usd
FROM clean_lines c
JOIN exchange_rates r ON r.currency   = c.currency
JOIN products       p ON p.product_id = c.product_id;


-- CHECK: the headline numbers must match the Python notebook.
-- Python: sale lines 6,077,200 | return lines 320,058 | gross $299,201,712
--         refunds $15,782,412 | net $283,419,299 | GM 61.27% | discounted share 29.44%
-- SQL gives the same, except refunds $15,782,380 and net $283,419,332 ($32 apart,
-- 0.0002%). Why: in 12 duplicate pairs both copies have the SAME earliest date
-- but different amounts. SQL keeps the first one in the file (lowest tx_id);
-- pandas' sort picked either one. Both follow the "keep the earliest" rule.
-- HOW IT WORKS: SUM(CASE WHEN ... THEN x ELSE 0 END) = Excel SUMIF.
--   AVG(discount > 0) works because a TRUE comparison counts as 1 and FALSE as 0,
--   so the average of 1s and 0s is the share of 1s.
SELECT
    SUM(transaction_type = 'Sale')                                                AS sale_lines,
    SUM(transaction_type = 'Return')                                              AS return_lines,
    ROUND(SUM(CASE WHEN transaction_type = 'Sale'   THEN line_total_usd ELSE 0 END), 0) AS gross_sales,
    ROUND(-SUM(CASE WHEN transaction_type = 'Return' THEN line_total_usd ELSE 0 END), 0) AS refunds,
    ROUND(SUM(line_total_usd), 0)                                                 AS net_sales,
    ROUND(100 * (SUM(CASE WHEN transaction_type = 'Sale' THEN line_total_usd ELSE 0 END) - SUM(cogs_usd))
              / SUM(CASE WHEN transaction_type = 'Sale' THEN line_total_usd ELSE 0 END), 2) AS gross_margin_pct,
    ROUND(100 * AVG(CASE WHEN transaction_type = 'Sale' THEN discount > 0 END), 2) AS discounted_share_pct
FROM sales_clean;


-- =====================================================================
-- SETUP 8. Save the view once as a table (speed: build once, read many times)
-- =====================================================================
-- WHY: a VIEW stores no data. Every question that reads sales_clean makes
--   MySQL redo the whole cleaning (dedupe returns, convert to USD, join
--   products) on 6.4M rows: about 1.5 minutes EACH time.
--   A TABLE built from the view does that work ONCE and saves the result.
--   Same rows, same numbers: the questions below read sales_clean_tbl.
--   (Like saving a cleaned DataFrame to a file instead of re-cleaning the
--   raw CSV in every notebook cell.)
-- The view stays: it is the cleaning rule the brief asks for, and the
--   table is just its saved output.
-- WATCH OUT: a saved table does not update itself. If the raw data ever
--   changes, run this block again (DROP + CREATE) to rebuild it.
DROP TABLE IF EXISTS sales_clean_tbl;
CREATE TABLE sales_clean_tbl AS
SELECT * FROM sales_clean;

ALTER TABLE sales_clean_tbl ADD PRIMARY KEY (tx_id);
CREATE INDEX idx_sct_type_date ON sales_clean_tbl (transaction_type, tx_date);

-- CHECK: same row count as the view (6,077,200 sales + 320,058 returns).
SELECT transaction_type, COUNT(*) AS line_count
FROM sales_clean_tbl
GROUP BY transaction_type;


-- #####################################################################
-- BUSINESS QUESTIONS
-- Run each block on its own: select it with the mouse, press Ctrl+Shift+Enter.
-- Every query reads sales_clean_tbl (SETUP 8): duplicates already removed,
-- all money already in USD, and the cleaning was done only once.
-- #####################################################################


-- =====================================================================
-- Q1. Store and country performance
-- For each country and store: net sales, units sold, sale invoices,
-- basket value and gross margin %. Rank stores within their country (RANK)
-- and name the strongest and weakest store in each country.
-- =====================================================================

-- Q1a. Country totals
-- HOW IT WORKS:
--   1. Join each line to its store to get the store's country.
--   2. GROUP BY country and add up the money with "SUMIF"-style CASE sums:
--      gross = Sale lines only, net = all lines (returns are negative).
--   3. Basket value = gross sales / number of sale invoices.
--      Gross margin % = (gross - cost of goods) / gross.
--   4. share_of_net_pct: SUM(...) OVER () is a window over the finished groups,
--      so it gives the grand total on every row (like a $B$10 total in Excel).
-- WATCH OUT: COUNT(DISTINCT CASE WHEN ... THEN invoice_id END)
--   CASE with no ELSE gives NULL for return lines, and COUNT skips NULLs,
--   so only sale invoices are counted, each one once.
SELECT
    st.country,
    ROUND(SUM(s.line_total_usd), 0)                                               AS net_sales,
    SUM(CASE WHEN s.transaction_type = 'Sale' THEN s.quantity ELSE 0 END)          AS units_sold,
    COUNT(DISTINCT CASE WHEN s.transaction_type = 'Sale' THEN s.invoice_id END)    AS sale_invoices,
    ROUND(SUM(CASE WHEN s.transaction_type = 'Sale' THEN s.line_total_usd ELSE 0 END)
          / COUNT(DISTINCT CASE WHEN s.transaction_type = 'Sale' THEN s.invoice_id END), 2) AS basket_value,
    ROUND(100 * (SUM(CASE WHEN s.transaction_type = 'Sale' THEN s.line_total_usd ELSE 0 END) - SUM(s.cogs_usd))
              / SUM(CASE WHEN s.transaction_type = 'Sale' THEN s.line_total_usd ELSE 0 END), 2) AS gross_margin_pct,
    ROUND(100 * SUM(s.line_total_usd) / SUM(SUM(s.line_total_usd)) OVER (), 2)    AS share_of_net_pct
FROM sales_clean_tbl s
JOIN stores st ON st.store_id = s.store_id
GROUP BY st.country
ORDER BY net_sales DESC;


-- Q1b. Store ranking within each country (RANK)
-- HOW IT WORKS:
--   1. CTE store_kpis: one row per store with its totals (same sums as Q1a).
--   2. RANK() OVER (PARTITION BY country ORDER BY net_sales DESC)
--      PARTITION BY = "restart the ranking for every country",
--      ORDER BY net_sales DESC = biggest store gets rank 1.
--   3. A second RANK in the opposite order (ASC) finds the weakest store
--      (rank 1 from the bottom). CASE turns those two ranks into a label.
-- WATCH OUT: window functions add a column; they never remove rows
--   (unlike WHERE). All 35 stores stay in the output.
-- WATCH OUT: RANK gives ties the same number and then skips (1, 1, 3).
WITH store_kpis AS (
    SELECT
        st.country,
        st.store_name,
        SUM(s.line_total_usd)                                                       AS net_sales,
        SUM(CASE WHEN s.transaction_type = 'Sale' THEN s.line_total_usd ELSE 0 END)  AS gross_sales,
        SUM(s.cogs_usd)                                                             AS cogs,
        SUM(CASE WHEN s.transaction_type = 'Sale' THEN s.quantity ELSE 0 END)        AS units_sold,
        COUNT(DISTINCT CASE WHEN s.transaction_type = 'Sale' THEN s.invoice_id END)  AS sale_invoices
    FROM sales_clean_tbl s
    JOIN stores st ON st.store_id = s.store_id
    GROUP BY st.country, st.store_name
)
SELECT
    country,
    store_name,
    ROUND(net_sales, 0)                                AS net_sales,
    units_sold,
    sale_invoices,
    ROUND(gross_sales / sale_invoices, 2)              AS basket_value,
    ROUND(100 * (gross_sales - cogs) / gross_sales, 2) AS gross_margin_pct,
    RANK() OVER (PARTITION BY country ORDER BY net_sales DESC) AS rank_in_country,
    CASE
        WHEN RANK() OVER (PARTITION BY country ORDER BY net_sales DESC) = 1 THEN 'Strongest'
        WHEN RANK() OVER (PARTITION BY country ORDER BY net_sales ASC)  = 1 THEN 'Weakest'
        ELSE ''
    END AS store_flag
FROM store_kpis
ORDER BY country, rank_in_country;


-- =====================================================================
-- Q2. Sales trend and seasonality
-- Monthly net sales for 2023 and 2024 with year-over-year growth (LAG).
-- Name the three peak months and the weakest month, and say how much of
-- December's sales came at a discount.
-- =====================================================================

-- Q2a. Monthly net sales with YoY growth
-- HOW IT WORKS:
--   1. CTE monthly: net sales per year + month (returns count in the month
--      they happened, same as the Python notebook).
--   2. LAG(net_sales) OVER (PARTITION BY month_num ORDER BY yr)
--      = "the value in the row before me, inside the same month number".
--      For January 2024 the row before is January 2023 -> last year's value.
--   3. The outer query keeps 2024 rows only. Each row then shows
--      2023, 2024 and the growth % side by side.
-- Tiny example:
--   yr    month  net      LAG(net) = net_2023
--   2023  1      5.80M    NULL      (no earlier January)
--   2024  1      6.17M    5.80M  -> growth = (6.17 - 5.80) / 5.80 = +6.3%
-- WATCH OUT: you cannot write WHERE yr = 2024 in the same SELECT as LAG.
--   WHERE runs BEFORE window functions, so the 2023 rows would be gone and
--   LAG would find nothing. That's why we filter in an outer query.
WITH monthly AS (
    SELECT
        YEAR(tx_date)        AS yr,
        MONTH(tx_date)       AS month_num,
        MONTHNAME(tx_date)   AS month_name,
        SUM(line_total_usd)  AS net_sales
    FROM sales_clean_tbl
    WHERE tx_date BETWEEN '2023-01-01' AND '2024-12-31'
    GROUP BY YEAR(tx_date), MONTH(tx_date), MONTHNAME(tx_date)
),
with_lag AS (
    SELECT
        yr, month_num, month_name, net_sales,
        LAG(net_sales) OVER (PARTITION BY month_num ORDER BY yr) AS net_sales_last_year
    FROM monthly
)
SELECT
    month_num,
    month_name,
    ROUND(net_sales_last_year, 0)                                              AS net_sales_2023,
    ROUND(net_sales, 0)                                                        AS net_sales_2024,
    ROUND(100 * (net_sales - net_sales_last_year) / net_sales_last_year, 2)    AS yoy_growth_pct
FROM with_lag
WHERE yr = 2024
ORDER BY month_num;
-- CHECK (Python Q7.1): Jan 2023 5,804,426 / 2024 6,172,603 (+6.34%);
--   Dec 2023 23,559,657 / 2024 26,185,188 (+11.14%). A few months differ by
--   a few dollars because of the 12 tied duplicate returns (see SETUP 7).


-- Q2b. Peak and weakest months (2023 + 2024 combined)
-- HOW IT WORKS: add up each calendar month over both years, then RANK them.
--   rank_high = 1, 2, 3 are the peak months; rank_low = 1 is the weakest.
WITH by_month AS (
    SELECT
        MONTH(tx_date)      AS month_num,
        MONTHNAME(tx_date)  AS month_name,
        SUM(line_total_usd) AS net_sales_2023_2024
    FROM sales_clean_tbl
    WHERE tx_date BETWEEN '2023-01-01' AND '2024-12-31'
    GROUP BY MONTH(tx_date), MONTHNAME(tx_date)
)
SELECT
    month_num,
    month_name,
    ROUND(net_sales_2023_2024, 0)                          AS net_sales_2023_2024,
    RANK() OVER (ORDER BY net_sales_2023_2024 DESC)        AS rank_high,
    RANK() OVER (ORDER BY net_sales_2023_2024 ASC)         AS rank_low
FROM by_month
ORDER BY rank_high;
-- CHECK (Python): peak months December, September, October; weakest February.


-- Q2c. How much of December's sales came at a discount?
-- HOW IT WORKS: December sale lines only. The discounted part is
--   SUM of gross where discount > 0, divided by all December gross.
--   Also shown as a share of lines, so you can quote either.
SELECT
    YEAR(tx_date)                                                               AS yr,
    ROUND(SUM(line_total_usd), 0)                                               AS december_gross_sales,
    ROUND(SUM(CASE WHEN discount > 0 THEN line_total_usd ELSE 0 END), 0)        AS discounted_gross_sales,
    ROUND(100 * SUM(CASE WHEN discount > 0 THEN line_total_usd ELSE 0 END)
              / SUM(line_total_usd), 2)                                         AS discounted_share_of_sales_pct,
    ROUND(100 * AVG(discount > 0), 2)                                           AS discounted_share_of_lines_pct
FROM sales_clean_tbl
WHERE transaction_type = 'Sale'
  AND MONTH(tx_date) = 12
GROUP BY YEAR(tx_date)
ORDER BY yr;
-- WATCH OUT: AVG(discount > 0) works because TRUE counts as 1 and FALSE as 0.


-- =====================================================================
-- Q3. Discount depth and margin
-- For each discount depth: sale lines, units, gross sales and gross margin %.
-- Show how much margin each extra step of discount gives up.
-- =====================================================================
-- HOW IT WORKS:
--   1. CTE by_depth: GROUP BY discount on Sale lines only.
--      Gross margin % = (gross - cost) / gross, worked out AFTER summing
--      ("sum first, then divide"; averaging line percentages would be wrong).
--   2. LAG(gm_pct) OVER (ORDER BY discount) = the margin of the previous,
--      shallower depth. previous - current = points of margin given up.
--   3. margin_vs_full_price_pts compares every depth with 0% (full price).
--      FIRST_VALUE(...) OVER (ORDER BY discount) = the first row's value (depth 0).
-- WATCH OUT: there are 8 depths (0, .20, .25, .35, .40, .45, .50, .60),
--   not neat 0.10 steps. Read each "step" as "the next depth in the list".
WITH by_depth AS (
    SELECT
        discount                                            AS discount_depth,
        COUNT(*)                                            AS sale_lines,
        SUM(quantity)                                       AS units,
        SUM(line_total_usd)                                 AS gross_sales,
        100 * (SUM(line_total_usd) - SUM(cogs_usd)) / SUM(line_total_usd) AS gm_pct
    FROM sales_clean_tbl
    WHERE transaction_type = 'Sale'
    GROUP BY discount
)
SELECT
    discount_depth,
    sale_lines,
    units,
    ROUND(gross_sales, 0)                                                   AS gross_sales,
    ROUND(gm_pct, 2)                                                        AS gross_margin_pct,
    ROUND(LAG(gm_pct) OVER (ORDER BY discount_depth) - gm_pct, 2)           AS margin_given_up_vs_previous_step_pts,
    ROUND(FIRST_VALUE(gm_pct) OVER (ORDER BY discount_depth) - gm_pct, 2)   AS margin_given_up_vs_full_price_pts
FROM by_depth
ORDER BY discount_depth;
-- CHECK (Python Q7.2): 0% -> 65.79% GM, 0.20 -> 60.20%, 0.40 -> 23.79%,
--   0.50 -> 35.63%, 0.60 -> 19.45%. 4,288,334 full-price lines.


-- =====================================================================
-- Q4. Campaign performance
-- Join sales to discounts.csv by date window and category (include the
-- store-wide campaigns). For each campaign in 2023 and 2024: units, gross
-- sales and gross margin %. Compare each with the same number of days just
-- before the campaign started.
-- =====================================================================
-- Each campaign = one row of discounts.csv (one sub-category, or store-wide),
-- so 2023 + 2024 give 68 rows. Campaigns never overlap in time for the same
-- sub-category, so no sale is counted in two campaigns.
-- HOW IT WORKS:
--   1. CTE daily: shrink 6M sale lines to one row per day + category +
--      sub-category (about 27,000 rows). Joining campaigns to this small
--      table is much faster than joining to every sale line.
--   2. CTE campaigns: the 68 campaign rows that start in 2023 or 2024, with
--      their length in days and the "before" window:
--      before_start = start - days, before_end = start - 1 day.
--   3. The RANGE JOIN: a day belongs to a campaign when
--        d.tx_date BETWEEN c.start_date AND c.end_date        (date window)
--        AND (c.category IS NULL                              (store-wide)
--             OR (category and sub-category match))           (targeted)
--      This is a join on a range, not on equal keys: one campaign row
--      matches many days.
--   4. Same join again for the "before" window, then put the two side by side.
-- Tiny example (Black Friday 2023, 1 day, store-wide):
--   campaign window  2023-11-27 .. 2023-11-27   (1 day)
--   before window    2023-11-26 .. 2023-11-26   (the 1 day before)
-- WATCH OUT: "c.category IS NULL OR (...)" needs the brackets. Without them
--   AND binds tighter than OR and the date filter would only apply to one side.
-- WATCH OUT: DATE_SUB(date, INTERVAL n DAY) is MySQL's "date minus n days".
WITH daily AS (
    SELECT
        tx_date,
        category,
        sub_category,
        SUM(quantity)       AS units,
        SUM(line_total_usd) AS gross_sales,
        SUM(cogs_usd)       AS cogs
    FROM sales_clean_tbl
    WHERE transaction_type = 'Sale'
    GROUP BY tx_date, category, sub_category
),
campaigns AS (
    SELECT
        campaign_id,
        description,
        COALESCE(category, 'All (store-wide)')   AS campaign_scope,
        sub_category,
        category,
        discount,
        start_date,
        end_date,
        DATEDIFF(end_date, start_date) + 1                                          AS days,
        DATE_SUB(start_date, INTERVAL DATEDIFF(end_date, start_date) + 1 DAY)       AS before_start,
        DATE_SUB(start_date, INTERVAL 1 DAY)                                        AS before_end
    FROM discounts
    WHERE YEAR(start_date) IN (2023, 2024)
),
during AS (
    SELECT c.campaign_id,
           SUM(d.units) AS units, SUM(d.gross_sales) AS gross_sales, SUM(d.cogs) AS cogs
    FROM campaigns c
    JOIN daily d
      ON d.tx_date BETWEEN c.start_date AND c.end_date
     AND (c.category IS NULL OR (d.category = c.category AND d.sub_category = c.sub_category))
    GROUP BY c.campaign_id
),
before_campaign AS (
    SELECT c.campaign_id,
           SUM(d.units) AS units, SUM(d.gross_sales) AS gross_sales, SUM(d.cogs) AS cogs
    FROM campaigns c
    JOIN daily d
      ON d.tx_date BETWEEN c.before_start AND c.before_end
     AND (c.category IS NULL OR (d.category = c.category AND d.sub_category = c.sub_category))
    GROUP BY c.campaign_id
)
SELECT
    c.campaign_id,
    CONCAT(c.description, ' (', c.start_date, ')')                          AS campaign,
    c.campaign_scope                                                       AS category,
    COALESCE(c.sub_category, 'All')                                        AS sub_category,
    c.start_date,
    c.end_date,
    c.days,
    dr.units                                                               AS units_during,
    b.units                                                                AS units_before,
    ROUND(100 * (dr.units - b.units) / b.units, 1)                         AS units_change_pct,
    ROUND(dr.gross_sales, 0)                                               AS gross_sales_during,
    ROUND(b.gross_sales, 0)                                                AS gross_sales_before,
    ROUND(100 * (dr.gross_sales - b.gross_sales) / b.gross_sales, 1)       AS gross_sales_change_pct,
    ROUND(100 * (dr.gross_sales - dr.cogs) / dr.gross_sales, 2)            AS gm_pct_during,
    ROUND(100 * (b.gross_sales - b.cogs) / b.gross_sales, 2)               AS gm_pct_before,
    ROUND(dr.gross_sales - dr.cogs, 0)                                     AS gross_margin_during,
    ROUND(b.gross_sales - b.cogs, 0)                                       AS gross_margin_before
FROM campaigns c
JOIN during dr               ON dr.campaign_id = c.campaign_id
LEFT JOIN before_campaign b  ON b.campaign_id  = c.campaign_id
ORDER BY c.start_date, c.campaign_id;
-- Note: a LEFT JOIN for "before" keeps a campaign even if the days before it
-- had no sales (e.g. a campaign starting on 1 Jan 2023, the first day of data:
-- its "before" window falls outside the data, so those columns show NULL).


-- Q4b. The same campaigns, one row per sale event (used on the PPT slide)
-- HOW IT WORKS:
--   1. Everything down to campaign_result is the Q4 query above (68 rows,
--      one per sub-category).
--   2. The last SELECT adds those rows up by campaign name and start date,
--      so 68 rows become 14 campaigns.
--   3. SUBSTRING_INDEX cuts the name out of the description:
--      '35% discount during our Early Spring Collection Refresh (2023-03-15)'
--      -> text after 'during our ' -> text before ' ('
--      -> 'Early Spring Collection Refresh'
-- WATCH OUT: add up first, then divide. Averaging the 68 percentages would
--   give small sub-categories the same weight as big ones.
-- WATCH OUT: New Year 2023 shows NULL for the changes. It starts on the
--   first day of data, so there are no days before it.
WITH daily AS (
    SELECT
        tx_date,
        category,
        sub_category,
        SUM(quantity)       AS units,
        SUM(line_total_usd) AS gross_sales,
        SUM(cogs_usd)       AS cogs
    FROM sales_clean_tbl
    WHERE transaction_type = 'Sale'
    GROUP BY tx_date, category, sub_category
),
campaigns AS (
    SELECT
        campaign_id,
        description,
        COALESCE(category, 'All (store-wide)')   AS campaign_scope,
        sub_category,
        category,
        discount,
        start_date,
        end_date,
        DATEDIFF(end_date, start_date) + 1                                          AS days,
        DATE_SUB(start_date, INTERVAL DATEDIFF(end_date, start_date) + 1 DAY)       AS before_start,
        DATE_SUB(start_date, INTERVAL 1 DAY)                                        AS before_end
    FROM discounts
    WHERE YEAR(start_date) IN (2023, 2024)
),
during AS (
    SELECT c.campaign_id,
           SUM(d.units) AS units, SUM(d.gross_sales) AS gross_sales, SUM(d.cogs) AS cogs
    FROM campaigns c
    JOIN daily d
      ON d.tx_date BETWEEN c.start_date AND c.end_date
     AND (c.category IS NULL OR (d.category = c.category AND d.sub_category = c.sub_category))
    GROUP BY c.campaign_id
),
before_campaign AS (
    SELECT c.campaign_id,
           SUM(d.units) AS units, SUM(d.gross_sales) AS gross_sales, SUM(d.cogs) AS cogs
    FROM campaigns c
    JOIN daily d
      ON d.tx_date BETWEEN c.before_start AND c.before_end
     AND (c.category IS NULL OR (d.category = c.category AND d.sub_category = c.sub_category))
    GROUP BY c.campaign_id
),
campaign_result AS (
SELECT
    c.campaign_id,
    CONCAT(c.description, ' (', c.start_date, ')')                          AS campaign,
    c.campaign_scope                                                       AS category,
    COALESCE(c.sub_category, 'All')                                        AS sub_category,
    c.start_date,
    c.end_date,
    c.days,
    dr.units                                                               AS units_during,
    b.units                                                                AS units_before,
    ROUND(100 * (dr.units - b.units) / b.units, 1)                         AS units_change_pct,
    ROUND(dr.gross_sales, 0)                                               AS gross_sales_during,
    ROUND(b.gross_sales, 0)                                                AS gross_sales_before,
    ROUND(100 * (dr.gross_sales - b.gross_sales) / b.gross_sales, 1)       AS gross_sales_change_pct,
    ROUND(100 * (dr.gross_sales - dr.cogs) / dr.gross_sales, 2)            AS gm_pct_during,
    ROUND(100 * (b.gross_sales - b.cogs) / b.gross_sales, 2)               AS gm_pct_before,
    ROUND(dr.gross_sales - dr.cogs, 0)                                     AS gross_margin_during,
    ROUND(b.gross_sales - b.cogs, 0)                                       AS gross_margin_before
FROM campaigns c
JOIN during dr               ON dr.campaign_id = c.campaign_id
LEFT JOIN before_campaign b  ON b.campaign_id  = c.campaign_id
ORDER BY c.start_date, c.campaign_id
)
SELECT SUBSTRING_INDEX(SUBSTRING_INDEX(campaign, 'during our ', -1), ' (', 1) AS campaign_name,
       start_date, days, COUNT(*) AS sub_categories,
       SUM(units_during)                                                        AS units,
       SUM(gross_sales_during)                                                  AS gross_sales,
       ROUND(100 * SUM(gross_margin_during) / SUM(gross_sales_during), 1)       AS gm_pct,
       ROUND(100 * (SUM(units_during) / SUM(units_before) - 1), 1)              AS units_change_pct,
       ROUND(100 * (SUM(gross_margin_during) / SUM(gross_margin_before) - 1), 1) AS margin_change_pct
FROM campaign_result
GROUP BY campaign_name, start_date, days
ORDER BY start_date;


-- Q4c. Which discount depths beat the days before AND after?
-- HOW IT WORKS:
--   1. Same daily table and campaigns list as Q4, plus an "after" window of
--      the same length: after_start = end + 1 day, after_end = end + days.
--   2. during / before_c / after_c: gross margin dollars in each window.
--   3. SUM(d.margin > b.margin) counts the campaigns where it is true
--      (TRUE = 1, FALSE = 0). beat_both needs both comparisons to be true.
-- Tiny example (10-day campaign, 1 Oct to 10 Oct):
--   before = 21 Sep to 30 Sep | during = 1 Oct to 10 Oct | after = 11 Oct to 20 Oct
-- WATCH OUT: 6 of the 12 campaigns at 40% start on 1 Jan 2023, so they have
--   no "before" days. SUM skips those NULLs: only 6 can be compared. Do not
--   compare the margin_before and margin_during totals on the 40% row.
WITH daily AS (
    SELECT
        tx_date,
        category,
        sub_category,
        SUM(quantity)       AS units,
        SUM(line_total_usd) AS gross_sales,
        SUM(cogs_usd)       AS cogs
    FROM sales_clean_tbl
    WHERE transaction_type = 'Sale'
    GROUP BY tx_date, category, sub_category
),
campaigns AS (
    SELECT
        campaign_id,
        description,
        COALESCE(category, 'All (store-wide)')   AS campaign_scope,
        sub_category,
        category,
        discount,
        start_date,
        end_date,
        DATEDIFF(end_date, start_date) + 1                                          AS days,
        DATE_SUB(start_date, INTERVAL DATEDIFF(end_date, start_date) + 1 DAY)       AS before_start,
        DATE_SUB(start_date, INTERVAL 1 DAY)                                        AS before_end,
        DATE_ADD(end_date, INTERVAL 1 DAY)                                          AS after_start,
        DATE_ADD(end_date, INTERVAL DATEDIFF(end_date, start_date) + 1 DAY)         AS after_end
    FROM discounts
    WHERE YEAR(start_date) IN (2023, 2024)
),
during AS (
    SELECT c.campaign_id, SUM(d.gross_sales - d.cogs) AS margin
    FROM campaigns c
    JOIN daily d
      ON d.tx_date BETWEEN c.start_date AND c.end_date
     AND (c.category IS NULL OR (d.category = c.category AND d.sub_category = c.sub_category))
    GROUP BY c.campaign_id
),
before_c AS (
    SELECT c.campaign_id, SUM(d.gross_sales - d.cogs) AS margin
    FROM campaigns c
    JOIN daily d
      ON d.tx_date BETWEEN c.before_start AND c.before_end
     AND (c.category IS NULL OR (d.category = c.category AND d.sub_category = c.sub_category))
    GROUP BY c.campaign_id
),
after_c AS (
    SELECT c.campaign_id, SUM(d.gross_sales - d.cogs) AS margin
    FROM campaigns c
    JOIN daily d
      ON d.tx_date BETWEEN c.after_start AND c.after_end
     AND (c.category IS NULL OR (d.category = c.category AND d.sub_category = c.sub_category))
    GROUP BY c.campaign_id
)
SELECT
    c.discount                                            AS discount_depth,
    COUNT(*)                                              AS campaigns,
    SUM(d.margin > b.margin)                              AS beat_days_before,
    SUM(d.margin > a.margin)                              AS beat_days_after,
    SUM(d.margin > b.margin AND d.margin > a.margin)      AS beat_both,
    ROUND(SUM(d.margin), 0)                               AS margin_during,
    ROUND(SUM(b.margin), 0)                               AS margin_before,
    ROUND(SUM(a.margin), 0)                               AS margin_after
FROM campaigns c
JOIN during d        ON d.campaign_id = c.campaign_id
LEFT JOIN before_c b ON b.campaign_id = c.campaign_id
LEFT JOIN after_c  a ON a.campaign_id = c.campaign_id
GROUP BY c.discount
ORDER BY c.discount;
-- RESULT: 20%, 25% and 35%: 38 of 38 campaigns beat both windows.
--   45%: 9 of 14. 40%, 50% and 60%: none.


-- =====================================================================
-- Q5. Category and product performance
-- Net sales, units, gross margin % and share of net sales by Category and
-- Sub Category. Then ROW_NUMBER: top 5 products by net sales in each
-- Category, with their English description.
-- =====================================================================

-- Q5a. By Category
-- HOW IT WORKS: same sums as Q1, grouped by category.
--   share = this category's net / all net (window SUM over the groups).
SELECT
    category,
    ROUND(SUM(line_total_usd), 0)                                                   AS net_sales,
    SUM(CASE WHEN transaction_type = 'Sale' THEN quantity ELSE 0 END)                AS units_sold,
    ROUND(100 * (SUM(CASE WHEN transaction_type = 'Sale' THEN line_total_usd ELSE 0 END) - SUM(cogs_usd))
              / SUM(CASE WHEN transaction_type = 'Sale' THEN line_total_usd ELSE 0 END), 2) AS gross_margin_pct,
    ROUND(100 * SUM(line_total_usd) / SUM(SUM(line_total_usd)) OVER (), 2)          AS share_of_net_pct
FROM sales_clean_tbl
GROUP BY category
ORDER BY net_sales DESC;


-- Q5b. By Category + Sub Category
-- Two shares: of ALL net sales, and of the category's own net sales.
-- WATCH OUT: SUM(SUM(x)) OVER (PARTITION BY category) = the inner SUM is the
--   GROUP BY total for this row; the outer SUM ... OVER adds those group
--   totals up inside each category. Window functions run after GROUP BY.
SELECT
    category,
    sub_category,
    ROUND(SUM(line_total_usd), 0)                                                   AS net_sales,
    SUM(CASE WHEN transaction_type = 'Sale' THEN quantity ELSE 0 END)                AS units_sold,
    ROUND(100 * (SUM(CASE WHEN transaction_type = 'Sale' THEN line_total_usd ELSE 0 END) - SUM(cogs_usd))
              / SUM(CASE WHEN transaction_type = 'Sale' THEN line_total_usd ELSE 0 END), 2) AS gross_margin_pct,
    ROUND(100 * SUM(line_total_usd) / SUM(SUM(line_total_usd)) OVER (), 2)          AS share_of_total_net_pct,
    ROUND(100 * SUM(line_total_usd)
              / SUM(SUM(line_total_usd)) OVER (PARTITION BY category), 2)           AS share_of_category_net_pct
FROM sales_clean_tbl
GROUP BY category, sub_category
ORDER BY category, net_sales DESC;


-- Q5c. Top 5 products by net sales in each Category (ROW_NUMBER)
-- HOW IT WORKS:
--   1. CTE product_sales: net sales per product.
--   2. ROW_NUMBER() OVER (PARTITION BY category ORDER BY net_sales DESC)
--      numbers the products 1, 2, 3 ... inside each category.
--   3. Outer query keeps row numbers 1 to 5.
-- WATCH OUT: ROW_NUMBER never gives ties (1, 2, 3 even if equal), so you
--   always get exactly 5 rows per category. RANK could give 6 if two tie.
-- WATCH OUT: again, the filter "<= 5" must be in the OUTER query (WHERE runs
--   before window functions, so it can't see product_rank in the same SELECT).
WITH product_sales AS (
    SELECT
        s.category,
        s.product_id,
        p.description_en,
        p.sub_category,
        SUM(s.line_total_usd)                                              AS net_sales,
        SUM(CASE WHEN s.transaction_type = 'Sale' THEN s.quantity ELSE 0 END) AS units_sold
    FROM sales_clean_tbl s
    JOIN products p ON p.product_id = s.product_id
    GROUP BY s.category, s.product_id, p.description_en, p.sub_category
),
ranked AS (
    SELECT *,
           ROW_NUMBER() OVER (PARTITION BY category ORDER BY net_sales DESC) AS product_rank
    FROM product_sales
)
SELECT category, product_rank, product_id, description_en, sub_category,
       ROUND(net_sales, 0) AS net_sales, units_sold
FROM ranked
WHERE product_rank <= 5
ORDER BY category, product_rank;


-- Q5d. The big sub-categories only (GROUP BY + HAVING)
-- Which sub-categories bring in more than $10M of net sales, and how much
-- margin do they keep?
-- HOW IT WORKS:
--   WHERE  filters single ROWS before grouping (it can't see totals yet).
--   HAVING filters whole GROUPS after GROUP BY, so it can use SUM(...).
-- Tiny example:
--   sub_category        net_sales     kept by HAVING > 10,000,000?
--   Sub-category A      27,000,000    yes
--   Sub-category B       4,000,000    no
-- WATCH OUT: HAVING repeats SUM(line_total_usd) instead of the alias
--   net_sales. MySQL allows the alias, but repeating the SUM works in every
--   SQL database.
SELECT
    category,
    sub_category,
    ROUND(SUM(line_total_usd), 0)                                                   AS net_sales,
    ROUND(100 * (SUM(CASE WHEN transaction_type = 'Sale' THEN line_total_usd ELSE 0 END) - SUM(cogs_usd))
              / SUM(CASE WHEN transaction_type = 'Sale' THEN line_total_usd ELSE 0 END), 2) AS gross_margin_pct
FROM sales_clean_tbl
GROUP BY category, sub_category
HAVING SUM(line_total_usd) > 10000000
ORDER BY net_sales DESC;


-- =====================================================================
-- Q6. Returns
-- Return rate (units and value) by Category, Sub Category, country and the
-- original sale's discount depth. Link each return to its sale through the
-- invoice number and Product ID, and return the average days to return.
-- Say whether discounted items are returned more often.
-- =====================================================================
-- Definitions: return rate (units) = units returned / units sold
--              return rate (value) = refunds / gross sales

-- Q6 helper view: returns_linked (each clean return + its original sale)
-- HOW IT WORKS:
--   1. Return invoice 'RET-US-003-04035398' belongs to sale invoice
--      'INV-US-003-04035398': same number, different prefix.
--      CONCAT('INV-', invoice_number) rebuilds the sale's invoice_id.
--   2. Join each return to the SALE line with that invoice_id and the same
--      product_id (idx_tx_invoice_prod from SETUP 6 makes this fast).
--   3. If an invoice sold the same product on two lines (e.g. two sizes),
--      ROW_NUMBER keeps just the first sale line, so a return is never counted twice.
--   4. days_to_return = DATEDIFF(return date, sale date). We use DATES, not
--      times: return lines are all stamped 00:00.
-- Tiny example:
--   return RET-..-398  product 105  2023-01-10   ->  sale INV-..-398  product 105  2023-01-07
--   days_to_return = DATEDIFF('2023-01-10', '2023-01-07') = 3
-- WATCH OUT: 2,088 returns are dated BEFORE their sale (negative days).
--   We keep them, but Q6e leaves them out of the average (a data error).
CREATE OR REPLACE VIEW returns_linked AS
WITH ret AS (
    SELECT * FROM sales_clean_tbl WHERE transaction_type = 'Return'
),
sale_match AS (
    SELECT
        r.tx_id                       AS return_tx_id,
        DATE(sl.tx_datetime)          AS sale_date,
        sl.discount                   AS sale_discount,
        ROW_NUMBER() OVER (PARTITION BY r.tx_id ORDER BY sl.tx_datetime, sl.tx_id) AS rn
    FROM ret r
    JOIN transactions sl
      ON sl.invoice_id       = CONCAT('INV-', r.invoice_number)
     AND sl.product_id       = r.product_id
     AND sl.transaction_type = 'Sale'
)
SELECT
    r.*,
    m.sale_date,
    m.sale_discount,
    DATEDIFF(r.tx_date, m.sale_date) AS days_to_return
FROM ret r
LEFT JOIN sale_match m ON m.return_tx_id = r.tx_id AND m.rn = 1;


-- Q6a. Return rate by Category and Sub Category
-- HOW IT WORKS: one pass over sales_clean_tbl. Sale lines give units sold and
--   gross; Return lines give units returned and refunds (made positive).
--   A returned item keeps its own product's category, so no link is needed here.
SELECT
    category,
    sub_category,
    SUM(CASE WHEN transaction_type = 'Sale'   THEN quantity ELSE 0 END)        AS units_sold,
    SUM(CASE WHEN transaction_type = 'Return' THEN quantity ELSE 0 END)        AS units_returned,
    ROUND(100 * SUM(CASE WHEN transaction_type = 'Return' THEN quantity ELSE 0 END)
              / SUM(CASE WHEN transaction_type = 'Sale'   THEN quantity ELSE 0 END), 2) AS return_rate_units_pct,
    ROUND(-SUM(CASE WHEN transaction_type = 'Return' THEN line_total_usd ELSE 0 END), 0) AS refunds,
    ROUND(100 * -SUM(CASE WHEN transaction_type = 'Return' THEN line_total_usd ELSE 0 END)
              / SUM(CASE WHEN transaction_type = 'Sale'   THEN line_total_usd ELSE 0 END), 2) AS return_rate_value_pct
FROM sales_clean_tbl
GROUP BY category, sub_category
ORDER BY return_rate_units_pct DESC, category, sub_category;   -- names break ties, so the order never changes


-- Q6b. Return rate by Category (totals)
SELECT
    category,
    SUM(CASE WHEN transaction_type = 'Sale'   THEN quantity ELSE 0 END)        AS units_sold,
    SUM(CASE WHEN transaction_type = 'Return' THEN quantity ELSE 0 END)        AS units_returned,
    ROUND(100 * SUM(CASE WHEN transaction_type = 'Return' THEN quantity ELSE 0 END)
              / SUM(CASE WHEN transaction_type = 'Sale'   THEN quantity ELSE 0 END), 2) AS return_rate_units_pct,
    ROUND(100 * -SUM(CASE WHEN transaction_type = 'Return' THEN line_total_usd ELSE 0 END)
              / SUM(CASE WHEN transaction_type = 'Sale'   THEN line_total_usd ELSE 0 END), 2) AS return_rate_value_pct
FROM sales_clean_tbl
GROUP BY category
ORDER BY return_rate_units_pct DESC;


-- Q6c. Return rate by country (country of the store)
SELECT
    st.country,
    SUM(CASE WHEN s.transaction_type = 'Sale'   THEN s.quantity ELSE 0 END)    AS units_sold,
    SUM(CASE WHEN s.transaction_type = 'Return' THEN s.quantity ELSE 0 END)    AS units_returned,
    ROUND(100 * SUM(CASE WHEN s.transaction_type = 'Return' THEN s.quantity ELSE 0 END)
              / SUM(CASE WHEN s.transaction_type = 'Sale'   THEN s.quantity ELSE 0 END), 2) AS return_rate_units_pct,
    ROUND(100 * -SUM(CASE WHEN s.transaction_type = 'Return' THEN s.line_total_usd ELSE 0 END)
              / SUM(CASE WHEN s.transaction_type = 'Sale'   THEN s.line_total_usd ELSE 0 END), 2) AS return_rate_value_pct
FROM sales_clean_tbl s
JOIN stores st ON st.store_id = s.store_id
GROUP BY st.country
ORDER BY return_rate_units_pct DESC, st.country;


-- Q6d. Return rate by the ORIGINAL sale's discount depth
-- WATCH OUT: return lines always show discount 0 in the raw file, so the
--   depth must come from the linked sale (returns_linked.sale_discount).
-- HOW IT WORKS:
--   1. CTE sold: units and gross sold at each depth (sale lines).
--   2. CTE returned: units and refunds per depth of the ORIGINAL sale.
--   3. Join the two on the depth and divide.
WITH sold AS (
    SELECT discount AS discount_depth,
           SUM(quantity) AS units_sold,
           SUM(line_total_usd) AS gross_sales
    FROM sales_clean_tbl
    WHERE transaction_type = 'Sale'
    GROUP BY discount
),
returned AS (
    SELECT sale_discount AS discount_depth,
           SUM(quantity) AS units_returned,
           -SUM(line_total_usd) AS refunds
    FROM returns_linked
    GROUP BY sale_discount
)
SELECT
    s.discount_depth,
    s.units_sold,
    r.units_returned,
    ROUND(100 * r.units_returned / s.units_sold, 2)  AS return_rate_units_pct,
    ROUND(100 * r.refunds / s.gross_sales, 2)        AS return_rate_value_pct
FROM sold s
LEFT JOIN returned r ON r.discount_depth = s.discount_depth
ORDER BY s.discount_depth;
-- CHECK (Python Q7.5): 0% -> 5.30%, 0.20 -> 5.48%, 0.60 -> 6.05%.


-- Q6e. Full price vs discounted, and days to return
-- HOW IT WORKS: CASE puts every depth into one of two buckets, then the same
--   sold / returned logic as Q6d. AVG(CASE WHEN days >= 0 THEN days END)
--   averages only the valid days: CASE gives NULL for negative ones and
--   AVG skips NULLs (it does NOT treat them as 0).
WITH sold AS (
    SELECT CASE WHEN discount > 0 THEN 'Discounted' ELSE 'Full price' END AS price_type,
           SUM(quantity) AS units_sold
    FROM sales_clean_tbl
    WHERE transaction_type = 'Sale'
    GROUP BY price_type
),
returned AS (
    SELECT CASE WHEN sale_discount > 0 THEN 'Discounted' ELSE 'Full price' END AS price_type,
           SUM(quantity)                                         AS units_returned,
           ROUND(AVG(CASE WHEN days_to_return >= 0 THEN days_to_return END), 2) AS avg_days_to_return,
           SUM(days_to_return < 0)                               AS returns_dated_before_sale
    FROM returns_linked
    GROUP BY price_type
)
SELECT s.price_type, s.units_sold, r.units_returned,
       ROUND(100 * r.units_returned / s.units_sold, 2) AS return_rate_units_pct,
       r.avg_days_to_return, r.returns_dated_before_sale
FROM sold s
JOIN returned r ON r.price_type = s.price_type;
-- CHECK (Python Q8.B): full price 5.30%, discounted 5.20%.


-- Q6f. Average days to return (all returns) and data-quality check
SELECT
    COUNT(*)                                                       AS return_lines,
    SUM(sale_date IS NULL)                                         AS returns_without_a_sale,
    SUM(days_to_return < 0)                                        AS returns_dated_before_sale,
    ROUND(100 * AVG(days_to_return < 0), 2)                        AS pct_dated_before_sale,
    ROUND(AVG(CASE WHEN days_to_return >= 0 THEN days_to_return END), 2) AS avg_days_to_return,
    MAX(days_to_return)                                            AS max_days_to_return
FROM returns_linked;
-- CHECK (Python Q4.5): 320,058 returns, 0 unmatched, 2,088 dated before the
--   sale (0.65%), average 5.05 days, max 30.


-- =====================================================================
-- Q7. Customer purchase behaviour
-- Active customers, repeat customers and repeat rate, average sale invoices
-- and average spend per active customer, and the number and % of registered
-- customers who never bought. Break down by country and gender.
-- =====================================================================

-- Q7 helper table: customer_summary (one row per REGISTERED customer)
-- It's a TABLE, not a view: we build it once (about a minute) and Q7, Q8 and
-- Q9 then read 1.6M small rows instead of 6.4M transaction lines each time.
-- HOW IT WORKS:
--   1. CTE per_customer: one pass over sales_clean_tbl, GROUP BY customer.
--      MIN / MAX of the sale dates = first and last purchase.
--      COUNT(DISTINCT sale invoice) = frequency.
--   2. LEFT JOIN from customers: people who never bought still get a row,
--      with NULL / 0 in the purchase columns (that's how we count them).
--   3. Age = TIMESTAMPDIFF(YEAR, birth date, '2025-01-01'): whole years,
--      and it already knows whether the birthday has passed.
-- WATCH OUT: COALESCE(x, 0) turns the NULLs from the LEFT JOIN into 0.
DROP TABLE IF EXISTS customer_summary;
CREATE TABLE customer_summary AS
WITH per_customer AS (
    SELECT
        customer_id,
        MIN(CASE WHEN transaction_type = 'Sale' THEN tx_datetime END)         AS first_purchase,
        MAX(CASE WHEN transaction_type = 'Sale' THEN tx_datetime END)         AS last_purchase,
        COUNT(DISTINCT CASE WHEN transaction_type = 'Sale' THEN invoice_id END) AS sale_invoices,
        SUM(CASE WHEN transaction_type = 'Sale' THEN line_total_usd ELSE 0 END)  AS gross_sales,
        -SUM(CASE WHEN transaction_type = 'Return' THEN line_total_usd ELSE 0 END) AS refunds
    FROM sales_clean_tbl
    GROUP BY customer_id
)
SELECT
    c.customer_id,
    c.country,
    c.gender,
    TIMESTAMPDIFF(YEAR, c.date_of_birth, '2025-01-01')     AS age,
    CASE
        WHEN TIMESTAMPDIFF(YEAR, c.date_of_birth, '2025-01-01') < 25 THEN 'Under 25'
        WHEN TIMESTAMPDIFF(YEAR, c.date_of_birth, '2025-01-01') < 35 THEN '25-34'
        WHEN TIMESTAMPDIFF(YEAR, c.date_of_birth, '2025-01-01') < 45 THEN '35-44'
        WHEN TIMESTAMPDIFF(YEAR, c.date_of_birth, '2025-01-01') < 55 THEN '45-54'
        ELSE '55+'
    END                                                    AS age_band,
    p.first_purchase,
    p.last_purchase,
    COALESCE(p.sale_invoices, 0)                           AS sale_invoices,
    COALESCE(p.gross_sales, 0)                             AS gross_sales,
    COALESCE(p.refunds, 0)                                 AS refunds,
    COALESCE(p.gross_sales, 0) - COALESCE(p.refunds, 0)    AS net_sales
FROM customers c
LEFT JOIN per_customer p ON p.customer_id = c.customer_id;

ALTER TABLE customer_summary ADD PRIMARY KEY (customer_id);

-- Q7a. Overall
-- HOW IT WORKS: COUNT(*) = registered customers; SUM(sale_invoices > 0)
--   counts active ones (TRUE = 1); SUM(sale_invoices >= 2) counts repeat ones.
--   Averages are over ACTIVE customers only: CASE WHEN sale_invoices > 0
--   THEN ... END gives NULL for never-buyers, and AVG skips NULLs.
-- Spend = gross sales per active customer (what they paid at the till).
SELECT
    COUNT(*)                                                         AS registered_customers,
    SUM(sale_invoices > 0)                                           AS active_customers,
    SUM(sale_invoices >= 2)                                          AS repeat_customers,
    ROUND(100 * SUM(sale_invoices >= 2) / SUM(sale_invoices > 0), 2) AS repeat_rate_pct,
    ROUND(AVG(CASE WHEN sale_invoices > 0 THEN sale_invoices END), 2) AS avg_sale_invoices,
    ROUND(AVG(CASE WHEN sale_invoices > 0 THEN gross_sales END), 2)   AS avg_spend_usd,
    SUM(sale_invoices = 0)                                           AS never_bought,
    ROUND(100 * SUM(sale_invoices = 0) / COUNT(*), 2)                AS never_bought_pct
FROM customer_summary;
-- CHECK (Python Q5.1): 1,283,707 active of 1,643,306; never bought 359,599 (21.9%).

-- Q7b. By country (the customer's home country)
SELECT
    country,
    COUNT(*)                                                         AS registered_customers,
    SUM(sale_invoices > 0)                                           AS active_customers,
    ROUND(100 * SUM(sale_invoices >= 2) / SUM(sale_invoices > 0), 2) AS repeat_rate_pct,
    ROUND(AVG(CASE WHEN sale_invoices > 0 THEN sale_invoices END), 2) AS avg_sale_invoices,
    ROUND(AVG(CASE WHEN sale_invoices > 0 THEN gross_sales END), 2)   AS avg_spend_usd,
    SUM(sale_invoices = 0)                                           AS never_bought,
    ROUND(100 * SUM(sale_invoices = 0) / COUNT(*), 2)                AS never_bought_pct
FROM customer_summary
GROUP BY country
ORDER BY active_customers DESC;

-- Q7c. By gender (M, F and D = the third value in the data, kept with its label)
SELECT
    gender,
    COUNT(*)                                                         AS registered_customers,
    SUM(sale_invoices > 0)                                           AS active_customers,
    ROUND(100 * SUM(sale_invoices >= 2) / SUM(sale_invoices > 0), 2) AS repeat_rate_pct,
    ROUND(AVG(CASE WHEN sale_invoices > 0 THEN sale_invoices END), 2) AS avg_sale_invoices,
    ROUND(AVG(CASE WHEN sale_invoices > 0 THEN gross_sales END), 2)   AS avg_spend_usd,
    SUM(sale_invoices = 0)                                           AS never_bought,
    ROUND(100 * SUM(sale_invoices = 0) / COUNT(*), 2)                AS never_bought_pct
FROM customer_summary
GROUP BY gender
ORDER BY active_customers DESC;


-- =====================================================================
-- Q8. RFM segmentation
-- Recency, Frequency and Monetary for each active customer, scored 1-5 with
-- NTILE(5). Group into segments and return each segment's customer count
-- and share of net sales.
-- =====================================================================
-- HOW IT WORKS:
--   1. CTE rfm: for active customers, as of 18 Mar 2025:
--        recency   = days since the last sale (DATEDIFF on dates)
--        frequency = number of sale invoices
--        monetary  = gross sales
--   2. CTE scored: NTILE(5) sorts the customers and cuts them into 5 equal
--      groups (20% each), numbered 1-5.
--        R: ORDER BY recency DESC -> the most recent buyers land in group 5.
--        F and M: ORDER BY ASC    -> the biggest values land in group 5.
--      customer_id is a tie-breaker so the result is the same every run.
--   3. CTE segmented: CASE checks the rules top to bottom and stops at the
--      FIRST true one (like np.select in the notebook), so the strictest
--      rule goes first.
--   4. Final: count customers and add up net sales per segment; the shares
--      use SUM(...) OVER () for the grand totals.
-- Tiny example of NTILE(5) on 10 customers sorted by frequency:
--   freq: 1 1 2 2 3 3 4 5 6 9   ->   NTILE: 1 1 2 2 3 3 4 4 5 5
WITH rfm AS (
    SELECT
        customer_id,
        DATEDIFF('2025-03-18', DATE(last_purchase)) AS recency,
        sale_invoices                               AS frequency,
        gross_sales                                 AS monetary,
        net_sales
    FROM customer_summary
    WHERE sale_invoices > 0
),
scored AS (
    SELECT *,
        NTILE(5) OVER (ORDER BY recency DESC, customer_id DESC) AS r_score,
        NTILE(5) OVER (ORDER BY frequency, customer_id)         AS f_score,
        NTILE(5) OVER (ORDER BY monetary, customer_id)          AS m_score
    FROM rfm
),
segmented AS (
    SELECT *,
        CASE
            WHEN r_score >= 4 AND f_score >= 4 THEN 'Champions'   -- recent and frequent
            WHEN f_score >= 4                  THEN 'Loyal'       -- frequent, less recent
            WHEN r_score >= 4 AND f_score <= 2 THEN 'Potential'   -- recent, few purchases
            WHEN r_score <= 2 AND f_score >= 3 THEN 'At Risk'     -- used to buy, not lately
            WHEN r_score <= 2 AND f_score <= 2 THEN 'Lost'        -- long ago and rarely
            ELSE 'Others'
        END AS segment
    FROM scored
)
SELECT
    segment,
    COUNT(*)                                                    AS customers,
    ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 2)            AS share_of_customers_pct,
    ROUND(SUM(net_sales), 0)                                    AS net_sales,
    ROUND(100 * SUM(net_sales) / SUM(SUM(net_sales)) OVER (), 2) AS share_of_net_sales_pct,
    ROUND(AVG(recency), 0)                                      AS avg_recency_days,
    ROUND(AVG(frequency), 2)                                    AS avg_frequency,
    ROUND(AVG(monetary), 2)                                     AS avg_monetary
FROM segmented
GROUP BY segment
ORDER BY net_sales DESC;
-- CHECK (Python Q5.3): Champions 310,714 (44.64% of net sales), Loyal 202,769,
--   Lost 321,384, At Risk 104,184, Potential 108,555, Others 236,101.


-- =====================================================================
-- Q9. Cohort retention
-- Group active customers by first-purchase quarter and return the % of each
-- cohort that bought again in each later quarter. Explain why the 2023 Q1
-- cohort is so much larger than the later ones.
-- =====================================================================
-- HOW IT WORKS:
--   1. Turn every quarter into ONE number: year * 4 + quarter.
--      2023-Q1 = 8093, 2023-Q2 = 8094 ... 2024-Q1 = 8097. Then "how many
--      quarters later" is a simple subtraction (it even works across years).
--   2. CTE active_quarters: one row per customer per quarter they bought in
--      (DISTINCT removes repeats inside the same quarter).
--   3. CTE cohorts: each customer's first-purchase quarter (from customer_summary).
--   4. Join them: quarters_later = purchase quarter - cohort quarter
--      (0 = the first quarter, 1 = the next one ...).
--   5. Pivot with SUM(quarters_later = n): counts the customers active n
--      quarters later (TRUE = 1, so SUM counts the TRUEs). Divide by the
--      cohort size (quarters_later = 0) for the %. One column per n, like
--      an Excel pivot table with "quarters later" across the top.
-- Tiny example (one customer, first bought 2023-Q2 = 8094):
--   bought in 8094, 8095, 8098 -> quarters_later 0, 1, 4 -> counted in Q+1 and Q+4
WITH active_quarters AS (
    SELECT DISTINCT
        customer_id,
        YEAR(tx_date) * 4 + QUARTER(tx_date) AS purchase_q
    FROM sales_clean_tbl
    WHERE transaction_type = 'Sale'
),
cohorts AS (
    SELECT
        customer_id,
        YEAR(first_purchase) * 4 + QUARTER(first_purchase)            AS cohort_q,
        CONCAT(YEAR(first_purchase), '-Q', QUARTER(first_purchase))   AS cohort
    FROM customer_summary
    WHERE sale_invoices > 0
),
activity AS (
    SELECT c.cohort, c.cohort_q, a.purchase_q - c.cohort_q AS quarters_later
    FROM cohorts c
    JOIN active_quarters a ON a.customer_id = c.customer_id
)
SELECT
    cohort,
    SUM(quarters_later = 0)                                            AS cohort_size,
    CASE WHEN cohort_q + 1 <= 8101 THEN ROUND(100 * SUM(quarters_later = 1) / SUM(quarters_later = 0), 1) END AS q_plus_1_pct,
    CASE WHEN cohort_q + 2 <= 8101 THEN ROUND(100 * SUM(quarters_later = 2) / SUM(quarters_later = 0), 1) END AS q_plus_2_pct,
    CASE WHEN cohort_q + 3 <= 8101 THEN ROUND(100 * SUM(quarters_later = 3) / SUM(quarters_later = 0), 1) END AS q_plus_3_pct,
    CASE WHEN cohort_q + 4 <= 8101 THEN ROUND(100 * SUM(quarters_later = 4) / SUM(quarters_later = 0), 1) END AS q_plus_4_pct,
    CASE WHEN cohort_q + 5 <= 8101 THEN ROUND(100 * SUM(quarters_later = 5) / SUM(quarters_later = 0), 1) END AS q_plus_5_pct,
    CASE WHEN cohort_q + 6 <= 8101 THEN ROUND(100 * SUM(quarters_later = 6) / SUM(quarters_later = 0), 1) END AS q_plus_6_pct,
    CASE WHEN cohort_q + 7 <= 8101 THEN ROUND(100 * SUM(quarters_later = 7) / SUM(quarters_later = 0), 1) END AS q_plus_7_pct,
    CASE WHEN cohort_q + 8 <= 8101 THEN ROUND(100 * SUM(quarters_later = 8) / SUM(quarters_later = 0), 1) END AS q_plus_8_pct
FROM activity
GROUP BY cohort, cohort_q
ORDER BY cohort_q;
-- WATCH OUT: the data ends in 2025-Q1 (= 2025 * 4 + 1 = 8101). A later quarter
-- that hasn't happened yet would show 0%, which looks like "nobody came back".
-- CASE WHEN cohort_q + n <= 8101 ... END shows NULL instead = "no data yet".
-- CHECK (Python Q7.4): 2023-Q1 cohort 312,882; Q+1 27.6%, Q+3 47.4%, Q+7 49.4%.
--
-- WHY IS THE 2023-Q1 COHORT SO BIG?
-- The data starts on 1 Jan 2023. Customers who had been shopping at Zara for
-- years show their "first purchase" in 2023-Q1 simply because nothing earlier
-- is in the file. So 2023-Q1 = truly new customers + every existing regular.
-- Later cohorts hold only genuinely new customers. (Same reason the "new
-- customers fell sharply in 2024" claim in Part 3 is misleading.)

-- Q9b. New customers per quarter (supports the explanation above)
-- WATCH OUT: with ONLY_FULL_GROUP_BY (MySQL 8 default), every column in the
--   SELECT must be in the GROUP BY or inside an aggregate. Building the
--   quarter label in a CTE first and grouping by that label keeps it simple.
WITH firsts AS (
    SELECT
        CONCAT(YEAR(first_purchase), '-Q', QUARTER(first_purchase)) AS first_purchase_quarter
    FROM customer_summary
    WHERE sale_invoices > 0
)
SELECT first_purchase_quarter, COUNT(*) AS new_customers
FROM firsts
GROUP BY first_purchase_quarter
ORDER BY first_purchase_quarter;
-- CHECK (Python Q8.E): 2023-Q1 312,882 ... 2024-Q4 89,508, 2025-Q1 25,605.


-- =====================================================================
-- Q10. Shopping patterns and staff productivity
-- Net sales by day of week and by hour, payment-method mix by country.
-- Each Sales Associate's net sales, invoices and basket value, ranked within
-- their store (DENSE_RANK). Compare each store's staff count in stores.csv
-- and employees.csv.
-- =====================================================================

-- Q10a. Net sales by day of week
-- HOW IT WORKS: DAYOFWEEK() gives 1 = Sunday ... 7 = Saturday (used to sort),
--   DAYNAME() gives the name. The data has a different number of Mondays,
--   Tuesdays ..., so avg_net_sales_per_day divides by the number of
--   distinct dates of that weekday: a fair day-to-day comparison.
SELECT
    DAYOFWEEK(tx_date)                                    AS day_num,
    DAYNAME(tx_date)                                      AS day_name,
    ROUND(SUM(line_total_usd), 0)                         AS net_sales,
    COUNT(DISTINCT tx_date)                               AS days_in_data,
    ROUND(SUM(line_total_usd) / COUNT(DISTINCT tx_date), 0) AS avg_net_sales_per_day
FROM sales_clean_tbl
GROUP BY DAYOFWEEK(tx_date), DAYNAME(tx_date)
ORDER BY day_num;
-- CHECK (Python Q8.C): weekend day ~ $540K vs weekday ~ $275K (1.96x).

-- Q10b. Sales by hour of day (Sale lines only)
-- WATCH OUT: return lines are all stamped 00:00, so including them would
--   dump every refund into hour 0. We use sale lines only here.
SELECT
    HOUR(tx_datetime)                                     AS hour_of_day,
    ROUND(SUM(line_total_usd), 0)                         AS gross_sales,
    COUNT(DISTINCT invoice_id)                            AS sale_invoices,
    RANK() OVER (ORDER BY SUM(line_total_usd) DESC)       AS sales_rank
FROM sales_clean_tbl
WHERE transaction_type = 'Sale'
GROUP BY HOUR(tx_datetime)
ORDER BY hour_of_day;
-- CHECK (Python Q7.3): peak hour 18.

-- Q10c. Payment-method mix by country (share of sale invoices)
-- HOW IT WORKS: count sale invoices per country + payment method, then
--   SUM(...) OVER (PARTITION BY country) = that country's total invoices,
--   so the shares add up to 100% inside each country.
SELECT
    st.country,
    s.payment_method,
    COUNT(DISTINCT s.invoice_id)                                       AS sale_invoices,
    ROUND(100 * COUNT(DISTINCT s.invoice_id)
              / SUM(COUNT(DISTINCT s.invoice_id)) OVER (PARTITION BY st.country), 2) AS share_pct
FROM sales_clean_tbl s
JOIN stores st ON st.store_id = s.store_id
WHERE s.transaction_type = 'Sale'
GROUP BY st.country, s.payment_method
ORDER BY st.country, share_pct DESC;

-- Q10d. Sales Associate leaderboard within each store (DENSE_RANK)
-- HOW IT WORKS:
--   1. CTE assoc: totals per employee who is a 'Sales Associate'
--      (net = their sales minus the returns they processed).
--   2. DENSE_RANK() OVER (PARTITION BY store ORDER BY net_sales DESC)
--      ranks associates inside each store.
-- WATCH OUT: DENSE_RANK vs RANK on ties: RANK = 1, 1, 3; DENSE_RANK = 1, 1, 2
--   (no gap). ROW_NUMBER = 1, 2, 3 (never ties).
WITH assoc AS (
    SELECT
        st.store_name,
        e.employee_id,
        e.employee_name,
        SUM(s.line_total_usd)                                                       AS net_sales,
        COUNT(DISTINCT CASE WHEN s.transaction_type = 'Sale' THEN s.invoice_id END)  AS sale_invoices,
        SUM(CASE WHEN s.transaction_type = 'Sale' THEN s.line_total_usd ELSE 0 END)  AS gross_sales
    FROM sales_clean_tbl s
    JOIN employees e ON e.employee_id = s.employee_id
    JOIN stores st   ON st.store_id   = e.store_id
    WHERE e.position = 'Sales Associate'
    GROUP BY st.store_name, e.employee_id, e.employee_name
)
SELECT
    store_name,
    DENSE_RANK() OVER (PARTITION BY store_name ORDER BY net_sales DESC) AS rank_in_store,
    employee_id,
    employee_name,
    ROUND(net_sales, 0)                    AS net_sales,
    sale_invoices,
    ROUND(gross_sales / sale_invoices, 2)  AS basket_value
FROM assoc
ORDER BY store_name, rank_in_store;

-- Q10e. Sales per associate by store
-- Definition: net sales / number of Sales Associates who made sales in that store.
SELECT
    st.store_name,
    st.country,
    ROUND(SUM(s.line_total_usd), 0)                                              AS store_net_sales,
    COUNT(DISTINCT CASE WHEN e.position = 'Sales Associate' THEN e.employee_id END) AS associates_with_sales,
    ROUND(SUM(s.line_total_usd)
          / COUNT(DISTINCT CASE WHEN e.position = 'Sales Associate' THEN e.employee_id END), 0) AS sales_per_associate
FROM sales_clean_tbl s
JOIN stores st   ON st.store_id   = s.store_id
JOIN employees e ON e.employee_id = s.employee_id
GROUP BY st.store_name, st.country
ORDER BY sales_per_associate DESC;

-- Q10f. Staff count: stores.csv vs employees.csv
-- HOW IT WORKS: LEFT JOIN a per-store COUNT of employees onto stores and
--   compare it with the "Number of Employees" column.
WITH staff AS (
    SELECT store_id,
           COUNT(*)                         AS employees_listed,
           SUM(position = 'Sales Associate') AS sales_associates
    FROM employees
    GROUP BY store_id
)
SELECT
    st.store_id,
    st.store_name,
    st.number_of_employees                          AS staff_in_stores_csv,
    COALESCE(f.employees_listed, 0)                 AS staff_in_employees_csv,
    COALESCE(f.employees_listed, 0) - st.number_of_employees AS difference,
    CASE WHEN COALESCE(f.employees_listed, 0) = st.number_of_employees
         THEN 'Match' ELSE 'Mismatch' END           AS status,
    f.sales_associates
FROM stores st
LEFT JOIN staff f ON f.store_id = st.store_id
ORDER BY ABS(COALESCE(f.employees_listed, 0) - st.number_of_employees) DESC, st.store_id;
-- WHAT THE RESULT SHOWS: all 35 stores are off by exactly 3. employees.csv
-- lists the Sales Associates plus 4 other roles (Store Manager, Assistant
-- Manager, Cashier, Stock Clerk). stores.csv "Number of Employees" equals the
-- Sales Associates + 1 in every store, so it seems to leave out 3 roles.
-- That's the record mismatch to fix.
