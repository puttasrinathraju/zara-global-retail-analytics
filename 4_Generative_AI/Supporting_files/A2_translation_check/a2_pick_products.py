"""Part 4, Task A2: pick 20 products at random (8 Feminine, 8 Masculine, 4 Children).
random_state=42 makes the pick repeatable: run it again and you get the same 20."""
from pathlib import Path
import pandas as pd
HERE = Path(__file__).resolve().parent
p = pd.read_csv(next(p for p in HERE.parents if (p / "products.csv").exists()) / "products.csv").drop_duplicates("Description EN")
HOW_MANY = {"Feminine": 8, "Masculine": 8, "Children": 4}
s = pd.concat([g.sample(HOW_MANY[c], random_state=42) for c, g in p.groupby("Category")])
s = s[["Product ID", "Category", "Sub Category", "Description EN", "Description PT",
       "Description DE", "Description FR", "Description ES", "Description ZH"]]
s.columns = ["product_id", "category", "sub_category", "EN", "PT", "DE", "FR", "ES", "ZH"]
s.to_csv(HERE / "a2_products.csv", index=False, encoding="utf-8-sig")
print(s)
