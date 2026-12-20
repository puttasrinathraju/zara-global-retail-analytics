"""
Part 4, Task A1: build the aggregated table that goes into the AI prompts.
Output: a1_table.csv (no customer data, only totals by sub-category and discount depth)

Same cleaning rules as Part 1 (SQL) and Part 3 (EDA):
  - money in USD with the fixed rates
  - duplicate return = same Invoice ID + Product ID, keep the earliest
  - a return belongs to the depth of its ORIGINAL sale
"""
from pathlib import Path
import pandas as pd

DATA = next(p for p in Path(__file__).resolve().parents if (p / "transactions.csv").exists())          # the folder that holds the CSVs
OUT = Path(__file__).resolve().parent / "a1_table.csv"
RATES = {"USD": 1.00, "EUR": 1.08, "GBP": 1.27, "CNY": 0.14}
KEY = ["Category", "Sub Category"]                  # both: "Coats and Blazers" exists twice

# 1. READ only the columns we need, in chunks (the file has 6.4M rows)
cols = ["Invoice ID", "Product ID", "Quantity", "Date", "Discount",
        "Line Total", "Currency", "Transaction Type"]
parts = []
for c in pd.read_csv(DATA / "transactions.csv", usecols=cols, chunksize=800_000):
    c["is_return"] = c["Transaction Type"] == "Return"
    c["day"] = pd.to_datetime(c["Date"].str[:10])
    c["usd"] = c["Line Total"] * c["Currency"].map(RATES)
    c["depth"] = (c["Discount"] * 100).round().astype("int8")      # 0.40 -> 40
    # INV-US-001-03558761 and RET-US-001-03558761 share everything after the prefix
    p = c["Invoice ID"].str[4:].str.split("-", expand=True)
    country_no = p[0].map(lambda x: ord(x[0]) * 256 + ord(x[1])).astype("int64")
    c["invoice_no"] = country_no * 10**12 + p[1].astype("int64") * 10**9 + p[2].astype("int64")
    parts.append(c[["invoice_no", "Product ID", "Quantity", "day", "depth", "usd", "is_return"]])
tx = pd.concat(parts, ignore_index=True)

# 2. CLEAN: keep all sales, and only the earliest copy of each return
products = pd.read_csv(DATA / "products.csv", usecols=["Product ID", *KEY, "Production Cost"])
sales = tx[~tx["is_return"]].merge(products, on="Product ID")
sales["cogs"] = sales["Production Cost"] * sales["Quantity"]
returns = (tx[tx["is_return"]].sort_values("day", kind="stable")
           .drop_duplicates(["invoice_no", "Product ID"], keep="first"))

# CHECK against Part 1 before going on
print(f"gross ${sales.usd.sum():,.0f} | refunds ${-returns.usd.sum():,.0f} | "
      f"GM {100 * (1 - sales.cogs.sum() / sales.usd.sum()):.1f}%")
assert round(sales.usd.sum()) == 299_201_712 and round(-returns.usd.sum()) == 15_782_380

# 3. Give each return the discount depth of its original sale
first_sale = sales.drop_duplicates(["invoice_no", "Product ID"])[["invoice_no", "Product ID", "depth"]]
returns = (returns.drop(columns="depth").merge(first_sale, on=["invoice_no", "Product ID"])
           .merge(products, on="Product ID"))

# 4. Top 5 sub-categories by net sales (gross - refunds)
net = sales.groupby(KEY)["usd"].sum() + returns.groupby(KEY)["usd"].sum()   # returns are negative
top5 = net.sort_values(ascending=False).head(5)
print(top5.round(0))

# 5. One row per sub-category + depth: sum first, then divide
t = sales.groupby([*KEY, "depth"]).agg(units=("Quantity", "sum"), gross=("usd", "sum"), cogs=("cogs", "sum"))
t["units_returned"] = returns.groupby([*KEY, "depth"])["Quantity"].sum()
t["gross_margin_pct"] = (100 * (t.gross - t.cogs) / t.gross).round(1)
t["return_rate_pct"] = (100 * t.units_returned / t.units).round(1)

# 6. Margin $ per day during each campaign vs the same number of days just before (SQL Q4 method)
camp = pd.read_csv(DATA / "discounts.csv", parse_dates=["Start", "End"])
camp = camp[camp["Start"] >= "2023-01-01"]
daily = sales.groupby([*KEY, "day"])[["usd", "cogs"]].sum()
daily = daily.usd - daily.cogs
rows = []
for cat, sub in t.index.droplevel("depth").unique():
    m = daily.loc[(cat, sub)]
    for r in camp.itertuples():
        targeted = isinstance(r.Category, str)                     # blank category = store-wide
        if targeted and (r.Category, r[6]) != (cat, sub):
            continue
        n = (r.End - r.Start).days + 1
        during = m[r.Start:r.End].sum()
        before = m[r.Start - pd.Timedelta(days=n): r.Start - pd.Timedelta(days=1)]
        rows.append((cat, sub, round(r.Discont * 100), n, during,
                     n if len(before) else 0, before.sum(), during if len(before) else 0))
w = pd.DataFrame(rows, columns=[*KEY, "depth", "campaign_days", "during", "cmp_days", "before", "cmp_during"])
w = w.groupby([*KEY, "depth"]).sum()                               # add up the 2-3 runs of each campaign
t["campaign_days"] = w.campaign_days
t["margin_per_day_during"] = (w.cmp_during / w.cmp_days).round(0)  # only runs that have a "before"
t["margin_per_day_before"] = (w.before / w.cmp_days).round(0)

# 7. SAVE the top 5 (for the prompt) and everything (for the few-shot examples)
t = t.reset_index().rename(columns={"depth": "discount_pct", "gross": "gross_sales_usd"})
t["gross_sales_usd"] = t["gross_sales_usd"].round(0).astype("int64")
t.insert(2, "top5_rank", [list(top5.index).index(k) + 1 if k in top5.index else None
                          for k in zip(t["Category"], t["Sub Category"])])
t = t.drop(columns=["cogs", "units_returned"]).sort_values(["top5_rank", *KEY, "discount_pct"])
t.to_csv(OUT, index=False)
print(t[t.top5_rank.notna()].to_string(index=False))
