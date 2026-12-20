-- Gemini (Auto mode), temporary chat, 18 Dec 2026. Answer to prompt_v2_data_facts.txt, unchanged.
-- All results match Part 1. See A3_error_log.md.

-- Q3
SELECT
    t.discount AS discount_depth,
    COUNT(*) AS sale_lines,
    SUM(t.quantity) AS units,
    ROUND(SUM(t.line_total * er.rate_to_usd)) AS gross_sales,
    ROUND(
        100.0 * (
            SUM(t.line_total * er.rate_to_usd)
            - SUM(p.production_cost * t.quantity)
        ) / NULLIF(SUM(t.line_total * er.rate_to_usd), 0),
        2
    ) AS gross_margin_pct
FROM zara.transactions t
JOIN zara.exchange_rates er
    ON er.currency = t.currency
JOIN zara.products p
    ON p.product_id = t.product_id
WHERE t.transaction_type = 'Sale'
GROUP BY t.discount
ORDER BY t.discount;

-- Q6, query 1: return rate by discount depth
WITH dedup_returns AS (
    SELECT
        r.tx_id,
        r.invoice_id,
        SUBSTR(r.invoice_id, 5) AS invoice_core,
        r.product_id,
        r.quantity,
        r.tx_datetime,
        r.line_total * er.rate_to_usd AS refund_usd_signed,
        ROW_NUMBER() OVER (
            PARTITION BY r.invoice_id, r.product_id
            ORDER BY r.tx_datetime ASC, r.tx_id ASC
        ) AS rn
    FROM zara.transactions r
    JOIN zara.exchange_rates er
        ON er.currency = r.currency
    WHERE r.transaction_type = 'Return'
),
clean_returns AS (
    SELECT
        tx_id,
        invoice_id,
        invoice_core,
        product_id,
        quantity,
        tx_datetime,
        refund_usd_signed
    FROM dedup_returns
    WHERE rn = 1
),
sale_lines_ranked AS (
    SELECT
        s.tx_id,
        s.invoice_id,
        SUBSTR(s.invoice_id, 5) AS invoice_core,
        s.product_id,
        s.discount AS discount_depth,
        s.quantity,
        s.tx_datetime,
        s.line_total * er.rate_to_usd AS gross_usd
    FROM zara.transactions s
    JOIN zara.exchange_rates er
        ON er.currency = s.currency
    WHERE s.transaction_type = 'Sale'
),
return_sale_links AS (
    SELECT
        r.tx_id AS ret_tx_id,
        r.invoice_core,
        r.product_id,
        r.quantity AS ret_units,
        -r.refund_usd_signed AS refund_usd,
        r.tx_datetime AS ret_datetime,
        s.discount_depth,
        s.tx_datetime AS sale_datetime,
        ROW_NUMBER() OVER (
            PARTITION BY r.tx_id
            ORDER BY s.tx_datetime ASC, s.tx_id ASC
        ) AS link_rn
    FROM clean_returns r
    JOIN sale_lines_ranked s
        ON s.invoice_core = r.invoice_core
       AND s.product_id = r.product_id
),
linked_returns AS (
    SELECT
        ret_tx_id,
        invoice_core,
        product_id,
        ret_units,
        refund_usd,
        ret_datetime,
        discount_depth,
        sale_datetime
    FROM return_sale_links
    WHERE link_rn = 1
),
sales_by_depth AS (
    SELECT
        discount_depth,
        SUM(quantity) AS units_sold,
        SUM(gross_usd) AS gross_sales_usd
    FROM sale_lines_ranked
    GROUP BY discount_depth
),
returns_by_depth AS (
    SELECT
        discount_depth,
        SUM(ret_units) AS units_returned,
        SUM(refund_usd) AS refunds_usd
    FROM linked_returns
    GROUP BY discount_depth
)
SELECT
    sb.discount_depth,
    ROUND(sb.gross_sales_usd) AS gross_sales,
    ROUND(COALESCE(rb.refunds_usd, 0)) AS refunds,
    ROUND(
        100.0 * COALESCE(rb.units_returned, 0) / NULLIF(sb.units_sold, 0),
        2
    ) AS return_rate_units_pct,
    ROUND(
        100.0 * COALESCE(rb.refunds_usd, 0) / NULLIF(sb.gross_sales_usd, 0),
        2
    ) AS return_rate_value_pct
FROM sales_by_depth sb
LEFT JOIN returns_by_depth rb
    ON rb.discount_depth = sb.discount_depth
ORDER BY sb.discount_depth;

-- Q6, query 2: average days to return
WITH dedup_returns AS (
    SELECT
        r.tx_id,
        SUBSTR(r.invoice_id, 5) AS invoice_core,
        r.product_id,
        r.tx_datetime AS ret_datetime,
        ROW_NUMBER() OVER (
            PARTITION BY r.invoice_id, r.product_id
            ORDER BY r.tx_datetime ASC, r.tx_id ASC
        ) AS rn
    FROM zara.transactions r
    WHERE r.transaction_type = 'Return'
),
clean_returns AS (
    SELECT
        tx_id,
        invoice_core,
        product_id,
        ret_datetime
    FROM dedup_returns
    WHERE rn = 1
),
linked_returns AS (
    SELECT
        r.tx_id AS ret_tx_id,
        r.ret_datetime,
        s.tx_datetime AS sale_datetime,
        ROW_NUMBER() OVER (
            PARTITION BY r.tx_id
            ORDER BY s.tx_datetime ASC, s.tx_id ASC
        ) AS link_rn
    FROM clean_returns r
    JOIN zara.transactions s
        ON s.transaction_type = 'Sale'
       AND SUBSTR(s.invoice_id, 5) = r.invoice_core
       AND s.product_id = r.product_id
)
SELECT
    ROUND(AVG(DATEDIFF(DATE(ret_datetime), DATE(sale_datetime))), 2) AS avg_days_to_return
FROM linked_returns
WHERE link_rn = 1
  AND DATE(ret_datetime) >= DATE(sale_datetime);

-- Q8
WITH dedup_returns AS (
    SELECT
        r.customer_id,
        r.line_total * er.rate_to_usd AS refund_usd_signed,
        ROW_NUMBER() OVER (
            PARTITION BY r.invoice_id, r.product_id
            ORDER BY r.tx_datetime ASC, r.tx_id ASC
        ) AS rn
    FROM zara.transactions r
    JOIN zara.exchange_rates er
        ON er.currency = r.currency
    WHERE r.transaction_type = 'Return'
),
customer_refunds AS (
    SELECT
        customer_id,
        SUM(-refund_usd_signed) AS refunds_usd
    FROM dedup_returns
    WHERE rn = 1
    GROUP BY customer_id
),
customer_sales AS (
    SELECT
        t.customer_id,
        DATEDIFF('2025-03-18', MAX(DATE(t.tx_datetime))) AS recency,
        COUNT(DISTINCT t.invoice_id) AS frequency,
        SUM(t.line_total * er.rate_to_usd) AS monetary
    FROM zara.transactions t
    JOIN zara.exchange_rates er
        ON er.currency = t.currency
    WHERE t.transaction_type = 'Sale'
    GROUP BY t.customer_id
),
rfm_scored AS (
    SELECT
        cs.customer_id,
        cs.recency,
        cs.frequency,
        cs.monetary,
        COALESCE(cr.refunds_usd, 0) AS refunds_usd,
        cs.monetary - COALESCE(cr.refunds_usd, 0) AS net_sales_usd,
        NTILE(5) OVER (ORDER BY cs.recency DESC, cs.customer_id DESC) AS r_score,
        NTILE(5) OVER (ORDER BY cs.frequency ASC, cs.customer_id ASC) AS f_score,
        NTILE(5) OVER (ORDER BY cs.monetary ASC, cs.customer_id ASC) AS m_score
    FROM customer_sales cs
    LEFT JOIN customer_refunds cr
        ON cr.customer_id = cs.customer_id
),
rfm_segmented AS (
    SELECT
        customer_id,
        net_sales_usd,
        CASE
            WHEN r_score >= 4 AND f_score >= 4 THEN 'Champions'
            WHEN f_score >= 4 THEN 'Loyal'
            WHEN r_score >= 4 AND f_score <= 2 THEN 'Potential'
            WHEN r_score <= 2 AND f_score >= 3 THEN 'At Risk'
            WHEN r_score <= 2 AND f_score <= 2 THEN 'Lost'
            ELSE 'Others'
        END AS segment
    FROM rfm_scored
),
segment_totals AS (
    SELECT
        segment,
        COUNT(*) AS customer_count,
        SUM(net_sales_usd) AS segment_net_sales
    FROM rfm_segmented
    GROUP BY segment
),
grand_total AS (
    SELECT SUM(segment_net_sales) AS total_net_sales
    FROM segment_totals
)
SELECT
    st.segment,
    st.customer_count,
    ROUND(st.segment_net_sales) AS net_sales,
    ROUND(
        100.0 * st.segment_net_sales / NULLIF(gt.total_net_sales, 0),
        2
    ) AS net_sales_share_pct
FROM segment_totals st
CROSS JOIN grand_total gt
ORDER BY st.segment_net_sales DESC;
