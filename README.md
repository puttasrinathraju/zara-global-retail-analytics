# Zara Global Retail Analytics

Capstone project for the WsCube Tech Data Analytics Mentorship Program (Cohort 13).

I analysed 6.4 million sale and return lines from 35 Zara stores in 7 countries (1 Jan 2023 to 18 Mar 2025) to find which stores, products, discounts and customers make money, and where margin is lost. All money is converted to USD at fixed rates (EUR 1.08, GBP 1.27, CNY 0.14).

| Part | Tool | Folder |
|---|---|---|
| 1. SQL analysis (10 business questions) | MySQL 8 | [`1_SQL`](1_SQL) |
| 2. Six-page interactive dashboard | Power BI | [`2_Power_BI`](2_Power_BI) |
| 3. Exploratory data analysis | Python (pandas, NumPy, Matplotlib, seaborn) | [`3_Python_EDA`](3_Python_EDA) |
| 4. Prompt engineering and a weekly store alert | Gemini, n8n | [`4_Generative_AI`](4_Generative_AI) |
| 5. Summary for leadership | Word | [`5_Final_Report`](5_Final_Report) |

## Main results

| Finding | Number |
|---|---|
| Net sales | $283.4M (gross $299.2M minus $15.8M refunds) |
| Gross margin | 61.3% |
| Growth, 2024 vs 2023 | +13.0%, every month up |
| Margin at full price vs 60% off | 65.8% vs 19.5% |
| Campaigns at 20–35% off that beat the days before and after | 38 of 38 |
| Active customers / repeat rate | 1,283,707 / 73.9% |
| Champions: share of buyers vs share of net sales | 24% vs 44.6% |
| Weekend day vs weekday sales | 1.96x |
| Return rate, discounted vs full price | 5.20% vs 5.30% (discounts do not raise returns) |
| Staff in employees.csv vs stores.csv | 404 vs 299 (3 more in every store) |

SQL and Python give the same headline numbers. Net sales differ by $33 because of 12 duplicate returns with the same timestamp.

## Files

**1_SQL**
- `zara_part1.sql`: setup (tables, exchange rates, `sales_clean` view, indexes) and one commented block per question
- `Zara_SQL_Part1.pptx`: 28 slides with the query, a MySQL Workbench screenshot of the output and the insights for each question; metric definitions are on slide 2

**2_Power_BI**
- `Zara_Global_Retail_Dashboard.pbix` (181 MB) is over GitHub's 100 MB file limit, so it is split into three parts: `.pbix.001`, `.pbix.002`, `.pbix.003`. Download all three into one folder, then either open the `.001` file in 7-Zip and choose **Combine files**, or run this in Command Prompt in that folder:

  ```
  copy /b Zara_Global_Retail_Dashboard.pbix.001 + Zara_Global_Retail_Dashboard.pbix.002 + Zara_Global_Retail_Dashboard.pbix.003 Zara_Global_Retail_Dashboard.pbix
  ```
- `Zara_Dashboard_Screenshots_and_Insights.pdf`: a screenshot of each page with its insight note
- `screenshots/`: the same six pages as PNG files

**3_Python_EDA**
- `Zara_Part3_Python_EDA_Submission.ipynb`: loading, data-quality audit, cleaning, features, customer table, charts and the five statements tested
- `Zara_Part3_EDA_Summary.pdf`: one page on the five strongest profit drivers
- `outputs/`: `customer_summary.zip` (one row per active customer, 166 MB unzipped), `monthly_store_summary.csv`, `weekly_store_summary.csv` and the chart images

**4_Generative_AI**
- `1_Prompt_log.xlsx`: every prompt version for A1 to A3 and the store alert
- `2_A1_A2_A3_outputs.docx`: before and after outputs for A1, the accuracy check for A2 and the corrected SQL for A3
- `3_Automation/`: the n8n workflow (`zara_weekly_store_alert.json`), a canvas screenshot and a sample alert
- `4_AI_reflection_note.docx`: where AI helped, where it got things wrong, and what to check by hand
- `Supporting_files/`: the prompts, raw AI answers, answer keys and scripts behind A1 to A3

**5_Final_Report**
- `Zara_leadership_summary.docx`: drivers, discount policy, customer and store actions, and how the AI alert fits the weekly review

## Running it

The raw data (about 1 GB) is not in this repository. To run the notebook, put the six CSV files (`transactions.csv`, `customers.csv`, `products.csv`, `stores.csv`, `employees.csv`, `discounts.csv`) in the folder above the notebook. For the SQL, load the same files into MySQL and run the SETUP blocks at the top of `zara_part1.sql` first.

No customer names, emails or phone numbers were loaded or sent to an AI tool. Only totals by store, sub-category, segment or month were used in prompts.

Srinath Raju Putta, December 2026
