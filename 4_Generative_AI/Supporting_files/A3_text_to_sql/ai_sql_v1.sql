-- Gemini (Auto mode), temporary chat, 18 Dec 2026. Answer to prompt_v1_schema_metrics.txt, unchanged.
-- Do not use these queries: Q6 and Q8 are wrong. See A3_error_log.md.

-- Q3
SELECT
    t.discount AS discount_depth,
    COUNT(*) AS sale_lines,
    SUM(t.quantity) AS units,
    SUM(t.line_total * COALESCE(er.rate_to_usd, 1.00)) AS gross_sales_usd,
    (
        SUM(t.line_total * COALESCE(er.rate_to_usd, 1.00))
        - SUM(p.production_cost * t.quantity)
    ) / NULLIF(SUM(t.line_total * COALESCE(er.rate_to_usd, 1.00)), 0) AS gross_margin_pct
FROM zara.transactions t
LEFT JOIN zara.exchange_rates er
    ON er.currency = t.currency
LEFT JOIN zara.products p
    ON p.product_id = t.product_id
WHERE t.transaction_type = 'Sale'
GROUP BY t.discount
ORDER BY t.discount;

-- Q6
WITH sales_usd AS (
    SELECT
        t.invoice_id,
        t.product_id,
        t.discount AS discount_depth,
        t.quantity,
        t.tx_datetime,
        t.line_total * COALESCE(er.rate_to_usd, 1.00) AS line_total_usd
    FROM zara.transactions t
    LEFT JOIN zara.exchange_rates er
        ON er.currency = t.currency
    WHERE t.transaction_type = 'Sale'
),
sale_summary AS (
    SELECT
        discount_depth,
        SUM(quantity) AS units_sold,
        SUM(line_total_usd) AS gross_sales_usd
    FROM sales_usd
    GROUP BY discount_depth
),
dedup_returns AS (
    SELECT
        tx_id,
        invoice_id,
        product_id,
        quantity,
        tx_datetime,
        line_total_usd,
        ROW_NUMBER() OVER (
            PARTITION BY invoice_id, product_id, quantity, line_total_usd, DATE(tx_datetime)
            ORDER BY tx_id
        ) AS rn
    FROM (
        SELECT
            t.tx_id,
            t.invoice_id,
            t.product_id,
            t.quantity,
            t.tx_datetime,
            ABS(t.line_total) * COALESCE(er.rate_to_usd, 1.00) AS line_total_usd
        FROM zara.transactions t
        LEFT JOIN zara.exchange_rates er
            ON er.currency = t.currency
        WHERE t.transaction_type = 'Return'
    ) r
),
matched_returns AS (
    SELECT
        s.discount_depth,
        r.quantity AS units_returned,
        r.line_total_usd AS refund_usd,
        TIMESTAMPDIFF(DAY, s.tx_datetime, r.tx_datetime) AS days_to_return
    FROM dedup_returns r
    JOIN sales_usd s
        ON s.invoice_id = r.invoice_id
       AND s.product_id = r.product_id
    WHERE r.rn = 1
),
return_summary AS (
    SELECT
        discount_depth,
        SUM(units_returned) AS units_returned,
        SUM(refund_usd) AS refunds_usd,
        AVG(days_to_return) AS avg_days_to_return
    FROM matched_returns
    GROUP BY discount_depth
)
SELECT
    ss.discount_depth,
    COALESCE(rs.units_returned, 0) / NULLIF(ss.units_sold, 0) AS return_rate_units,
    COALESCE(rs.refunds_usd, 0) / NULLIF(ss.gross_sales_usd, 0) AS return_rate_value,
    rs.avg_days_to_return
FROM sale_summary ss
LEFT JOIN return_summary rs
    ON rs.discount_depth = ss.discount_depth
ORDER BY ss.discount_depth;

-- Q8
WITH sales_usd AS (
    SELECT
        t.customer_id,
        t.invoice_id,
        t.tx_datetime,
        t.line_total * COALESCE(er.rate_to_usd, 1.00) AS line_total_usd
    FROM zara.transactions t
    LEFT JOIN zara.exchange_rates er
        ON er.currency = t.currency
    WHERE t.transaction_type = 'Sale'
      AND t.tx_datetime < '2025-03-19 00:00:00'
),
dedup_returns_usd AS (
    SELECT
        customer_id,
        line_total_usd
    FROM (
        SELECT
            t.customer_id,
            ABS(t.line_total) * COALESCE(er.rate_to_usd, 1.00) AS line_total_usd,
            ROW_NUMBER() OVER (
                PARTITION BY t.invoice_id, t.product_id, t.quantity, t.line_total, DATE(t.tx_datetime)
                ORDER BY t.tx_id
            ) AS rn
        FROM zara.transactions t
        LEFT JOIN zara.exchange_rates er
            ON er.currency = t.currency
        WHERE t.transaction_type = 'Return'
          AND t.tx_datetime < '2025-03-19 00:00:00'
    ) r
    WHERE rn = 1
),
customer_sales AS (
    SELECT
        customer_id,
        DATEDIFF('2025-03-18', MAX(DATE(tx_datetime))) AS recency_days,
        COUNT(DISTINCT invoice_id) AS frequency,
        SUM(line_total_usd) AS gross_sales_usd
    FROM sales_usd
    GROUP BY customer_id
),
customer_refunds AS (
    SELECT
        customer_id,
        SUM(line_total_usd) AS refunds_usd
    FROM dedup_returns_usd
    GROUP BY customer_id
),
customer_rfm_base AS (
    SELECT
        cs.customer_id,
        cs.recency_days,
        cs.frequency,
        cs.gross_sales_usd,
        GREATEST(cs.gross_sales_usd - COALESCE(cr.refunds_usd, 0), 0) AS net_sales_usd
    FROM customer_sales cs
    LEFT JOIN customer_refunds cr
        ON cr.customer_id = cs.customer_id
),
rfm_scores AS (
    SELECT
        customer_id,
        net_sales_usd,
        6 - NTILE(5) OVER (ORDER BY recency_days ASC) AS r_score,
        NTILE(5) OVER (ORDER BY frequency ASC) AS f_score,
        NTILE(5) OVER (ORDER BY gross_sales_usd ASC) AS m_score
    FROM customer_rfm_base
),
segmented AS (
    SELECT
        customer_id,
        net_sales_usd,
        CASE
            WHEN r_score >= 4 AND f_score >= 4 AND m_score >= 4 THEN 'Champions'
            WHEN r_score >= 3 AND f_score >= 3 THEN 'Loyal Customers'
            WHEN r_score >= 4 AND f_score <= 2 THEN 'Recent Customers'
            WHEN r_score <= 2 AND f_score >= 3 THEN 'At Risk'
            WHEN r_score <= 2 AND f_score <= 2 AND m_score >= 3 THEN 'Hibernating High-Value'
            ELSE 'Lost / Low Engagement'
        END AS segment
    FROM rfm_scores
)
SELECT
    segment,
    COUNT(*) AS customer_count,
    SUM(net_sales_usd) / NULLIF(SUM(SUM(net_sales_usd)) OVER (), 0) AS net_sales_share
FROM segmented
GROUP BY segment
ORDER BY net_sales_share DESC;
