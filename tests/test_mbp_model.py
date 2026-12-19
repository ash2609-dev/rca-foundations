#!/usr/bin/env python3
"""Offline validation of the MacBook Pro PROLED XDR model (no org, no network).

Run:  python tests/test_mbp_model.py        (or: python -m pytest tests/test_mbp_model.py)

It reads the generated artifacts, not the generator's Python data:
  * the constraint model blob is parsed and executed by a small CML evaluator (domains, the
    table constraint, the conditional `require` rules, `parent()` copies);
  * the pricing plan CSVs are executed by a small attribute-based-price evaluator that follows
    the documented matching rule (a line's whole price-impacting attribute set must equal one
    rule's conditions; Override replaces the unit price; zero matches leaves it unchanged).

The evaluators model documented behaviour; they do not replace running the configurator in an
org (see docs/features/macbook-pro-proled-xdr-model.md, "What still needs a live org").
"""

import csv
import itertools
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

REF = ROOT / "datasets/sfdmu/mbp/en-US/reference"
PCM = ROOT / "datasets/sfdmu/mbp/en-US/mbp-pcm"
PRICING = ROOT / "datasets/sfdmu/mbp/en-US/mbp-pricing"
CML = ROOT / "datasets/constraints/mbp/MacBookPro"
ROOT_SKU = "MBP-PROLED-XDR"

CAPTURE = json.loads((REF / "apple-macbook-pro-capture.json").read_text())
ILLUSTRATIVE = json.loads((REF / "illustrative-pricing.json").read_text())
ATTR_KEYS = ["screen_size", "chip", "cpu_cores", "gpu_cores", "unified_memory", "storage", "display_glass", "finish"]
DEV = {  # attribute key -> CML variable / AttributeDefinition.DeveloperName
    "screen_size": "MBP_Screen_Size", "chip": "MBP_Chip", "cpu_cores": "MBP_CPU_Cores", "gpu_cores": "MBP_GPU_Cores",
    "unified_memory": "MBP_Unified_Memory", "storage": "MBP_Storage", "display_glass": "MBP_Display_Glass", "finish": "MBP_Finish",
}
KEY_OF_DEV = {v: k for k, v in DEV.items()}


def rows(path):
    with open(path, newline="") as fh:
        return list(csv.DictReader(fh))


# ------------------------------------------------------------------ CML evaluator
class CmlModel:
    """Just enough of CML to execute this model's blob."""

    def __init__(self, text):
        self.text = text
        root = re.search(r"type MacBookProProledXdr : LineItem \{(.*?)\n\}\n", text, re.S).group(1)
        self.domains = {m.group(1): re.findall(r'"([^"]*)"', m.group(2))
                        for m in re.finditer(r"string (\w+) = \[(.*?)\];", root)}
        self.defaults = {m.group(2): m.group(1)
                         for m in re.finditer(r'@\(defaultValue = "([^"]*)"\)\s+string (\w+) =', root)}
        self.relations = dict(re.findall(r"relation (\w+) : (\w+);", root))
        tm = re.search(r"constraint\(table\(([\w,]+?),(\{.*\})\), \"([^\"]*)\"\);", root, re.S)
        self.table_cols = tm.group(1).split(",")
        self.table_rows = {tuple(re.findall(r'"([^"]*)"', r)) for r in re.findall(r"\{([^{}]*)\}", tm.group(2))}
        self.table_msg = tm.group(3)
        self.requires = [(m.group(1), m.group(2), m.group(3), m.group(4)) for m in
                         re.finditer(r"require\((.*?), (\w+)\[(\w+)\] == 1, \"([^\"]*)\"\);", root)]
        self.child_vars = {}  # type -> variable copied with parent()
        for m in re.finditer(r"type (\w+) : LineItem \{\s*string (\w+) = parent\((\w+)\);\s*\}", text):
            assert m.group(2) == m.group(3), "child must copy the same-named parent variable"
            self.child_vars[m.group(1)] = m.group(2)

    def configure(self, selection):
        """selection: {dev var -> value}. Returns {'errors': [...], 'lines': {relation: {type, attrs}}}."""
        sel = dict(self.defaults)
        sel.update(selection)
        errors = []
        for var, dom in self.domains.items():
            if sel.get(var) not in dom:
                errors.append(f"{var}={sel.get(var)!r} is not in its domain")
        if errors:
            return {"errors": errors, "lines": {}}
        key = tuple(sel[c] for c in self.table_cols)
        if key not in self.table_rows:
            errors.append(self.table_msg)
        lines = {}
        for rel, typ in self.relations.items():
            if typ in self.child_vars:  # always-present pricing components, attribute copied from the root
                var = self.child_vars[typ]
                lines[rel] = {"type": typ, "attrs": {var: sel[var]}}
        for cond, rel, typ, _msg in self.requires:
            if eval(cond.replace("&&", " and ").replace("||", " or "), {"__builtins__": {}}, dict(sel)):
                lines[rel] = {"type": typ, "attrs": {}}
        adapters = [r for r, t in lines.items() if t["type"].startswith("PowerAdapter")]
        if len(adapters) != 1:
            errors.append(f"expected exactly one power adapter, got {adapters}")
        return {"errors": errors, "lines": lines}


# ------------------------------------------------------------------ pricing evaluator
class PricingPlan:
    def __init__(self):
        self.pbe = {r["Product2.StockKeepingUnit"]: float(r["UnitPrice"]) for r in rows(PRICING / "PricebookEntry.csv")}
        conds = {}
        for r in rows(PRICING / "AttributeAdjustmentCondition.csv"):
            conds.setdefault((r["AttributeBasedAdjRule.Name"], r["Product.StockKeepingUnit"]), set()).add(
                (r["AttributeDefinition.Code"], r["StringValue"]))
        self.adjustments = []
        for r in rows(PRICING / "AttributeBasedAdjustment.csv"):
            self.adjustments.append({
                "sku": r["Product.StockKeepingUnit"], "type": r["AdjustmentType"], "value": float(r["AdjustmentValue"]),
                "conds": conds[(r["AttributeBasedAdjRule.Name"], r["Product.StockKeepingUnit"])]})
        # catalog side: which attributes are price-impacting on each product's classification, and the code <-> developer name map
        self.dev_of_code = {r["Code"]: r["DeveloperName"] for r in rows(PCM / "AttributeDefinition.csv")}
        pi = {}
        for r in rows(PCM / "ProductClassificationAttr.csv"):
            if r["IsPriceImpacting"] == "true":
                pi.setdefault(r["ProductClassification.Code"], []).append(r["AttributeDefinition.Code"])
        self.sku_pi = {}
        for p in rows(PCM / "Product2.csv"):
            if p["BasedOn.Code"] in pi:
                self.sku_pi[p["StockKeepingUnit"]] = pi[p["BasedOn.Code"]]
        self.includes_child = {r["ChildProduct.StockKeepingUnit"]: r["DoesBundlePriceIncludeChild"] == "true"
                               for r in rows(PCM / "ProductRelatedComponent.csv")}
        self.sku_of_type = {}  # CML type -> sku, through the ESC Type rows and the Product2 map
        names = {r["Id"]: r["Name"] for r in rows(CML / "Product2.csv")}
        sku_by_name = {p["Name"]: p["StockKeepingUnit"] for p in rows(PCM / "Product2.csv")}
        for r in rows(CML / "ExpressionSetConstraintObj.csv"):
            if r["ConstraintModelTagType"] == "Type":
                self.sku_of_type[r["ConstraintModelTag"]] = sku_by_name[names[r["ReferenceObjectId"]]]

    def net_price(self, sku, attrs):
        """Unit price of one line after the attribute-based step. attrs: {dev name: value}."""
        price = self.pbe[sku]
        line = {(code, attrs[self.dev_of_code[code]]) for code in self.sku_pi.get(sku, []) if self.dev_of_code[code] in attrs}
        matches = [a for a in self.adjustments if a["sku"] == sku and a["conds"] == line]
        if len(matches) > 1:
            raise AssertionError(f"DUPLICATE_VALUE_FOUND_IN_LOOKUP for {sku} {line}")
        if matches:
            assert matches[0]["type"] == "Override"
            price = matches[0]["value"]
        return price

    def quote(self, model, selection):
        result = model.configure(selection)
        if result["errors"]:
            return {"errors": result["errors"], "total": None, "lines": []}
        sel = dict(model.defaults)
        sel.update(selection)
        lines = [{"sku": ROOT_SKU, "label": "Base price", "net": self.pbe[ROOT_SKU]}]
        for rel, line in result["lines"].items():
            sku = self.sku_of_type[line["type"]]
            net = self.net_price(sku, line["attrs"])
            lines.append({"sku": sku, "label": rel, "net": net, "included": self.includes_child[sku]})
        total = lines[0]["net"] + sum(l["net"] for l in lines[1:] if not l["included"])
        return {"errors": [], "total": total, "lines": lines}


MODEL = CmlModel((CML / "blobs/ESDV_MacBookPro_V1.ffxblob").read_text())
PLAN = PricingPlan()


def sel_from(cfg):
    """{screen, chip, cpu, gpu, mem, storage[, glass, finish]} -> CML selection."""
    return {DEV[k]: v for k, v in cfg.items()}


def expected_total(cfg):
    """Independent price: base + the illustrative premiums for the chosen values. Defaults carry no premium."""
    total = ILLUSTRATIVE["base"]["unit_price"]
    for k, v in cfg.items():
        total += ILLUSTRATIVE["premiums"].get(k, {}).get(v, 0)
    return total


def all_valid():
    out = []
    for s in CAPTURE["silicon"]:
        for screen, mems in s["memory_by_screen"].items():
            for mem, sto in itertools.product(mems, s["storage"]):
                out.append({"screen_size": screen, "chip": s["chip"], "cpu_cores": s["cpu_cores"], "gpu_cores": s["gpu_cores"],
                            "unified_memory": mem, "storage": sto})
    return out


# ------------------------------------------------------------------ validation scenarios (task section 9)
def test_s1_valid_14_inch_m5_pro():
    cfg = {"screen_size": "14-inch", "chip": "M5 Pro", "cpu_cores": "15-core", "gpu_cores": "16-core", "unified_memory": "24GB", "storage": "1TB"}
    q = PLAN.quote(MODEL, sel_from(cfg))
    assert q["errors"] == [] and q["total"] == 2000
    assert any(l["sku"] == "MBP-PWR-70W" for l in q["lines"])


def test_s2_valid_16_inch_m5_pro():
    cfg = {"screen_size": "16-inch", "chip": "M5 Pro", "cpu_cores": "18-core", "gpu_cores": "20-core", "unified_memory": "48GB", "storage": "1TB"}
    q = PLAN.quote(MODEL, sel_from(cfg))
    # base 2000 + 16-inch 400 + 18-core 200 + 20-core GPU 200 + 48GB 400
    assert q["errors"] == [] and q["total"] == 3200
    assert any(l["sku"] == "MBP-PWR-140W" for l in q["lines"])


def test_s3_valid_16_inch_m5_max():
    cfg = {"screen_size": "16-inch", "chip": "M5 Max", "cpu_cores": "18-core", "gpu_cores": "32-core", "unified_memory": "36GB", "storage": "2TB"}
    q = PLAN.quote(MODEL, sel_from(cfg))
    # base 2000 + 400 + Max 600 + 18-core 200 + 32-core GPU 300 + 36GB 200 + 2TB 200
    assert q["errors"] == [] and q["total"] == 3900


def test_s3b_40_core_gpu_only_with_m5_max():
    cfg = {"screen_size": "16-inch", "chip": "M5 Max", "cpu_cores": "18-core", "gpu_cores": "40-core", "unified_memory": "48GB", "storage": "2TB"}
    q = PLAN.quote(MODEL, sel_from(cfg))
    assert q["errors"] == [] and q["total"] == 2000 + 400 + 600 + 200 + 600 + 400 + 200
    for chip_cpu in (("M5 Pro", "18-core"), ("M5 Pro", "15-core")):
        bad = dict(cfg, chip=chip_cpu[0], cpu_cores=chip_cpu[1], storage="1TB")
        assert PLAN.quote(MODEL, sel_from(bad))["errors"], f"40-core GPU must be refused with {chip_cpu}"


def test_s4_invalid_cpu_gpu_combination():
    base = {"screen_size": "14-inch", "chip": "M5 Pro", "cpu_cores": "15-core", "gpu_cores": "20-core", "unified_memory": "24GB", "storage": "1TB"}
    assert PLAN.quote(MODEL, sel_from(base))["errors"]            # 15-core CPU belongs with the 16-core GPU
    assert PLAN.quote(MODEL, sel_from(dict(base, cpu_cores="18-core", gpu_cores="16-core")))["errors"]
    assert PLAN.quote(MODEL, sel_from(dict(base, chip="M5 Max", cpu_cores="15-core", gpu_cores="32-core", unified_memory="36GB", storage="2TB")))["errors"]
    assert PLAN.quote(MODEL, sel_from(dict(base, chip="M5 Max", cpu_cores="18-core", gpu_cores="20-core", unified_memory="36GB", storage="2TB")))["errors"]


def test_s5_invalid_chip_and_memory_combination():
    pro = {"screen_size": "16-inch", "chip": "M5 Pro", "cpu_cores": "18-core", "gpu_cores": "20-core", "unified_memory": "24GB", "storage": "1TB"}
    assert PLAN.quote(MODEL, sel_from(dict(pro, unified_memory="128GB")))["errors"]      # 128GB is Max / 40-core only
    assert PLAN.quote(MODEL, sel_from(dict(pro, unified_memory="36GB")))["errors"]       # 36GB is the Max 32-core configuration
    mx = {"screen_size": "16-inch", "chip": "M5 Max", "cpu_cores": "18-core", "gpu_cores": "32-core", "unified_memory": "36GB", "storage": "2TB"}
    assert PLAN.quote(MODEL, sel_from(dict(mx, unified_memory="24GB")))["errors"]        # Max has no 24GB
    assert PLAN.quote(MODEL, sel_from(dict(mx, unified_memory="64GB")))["errors"]        # 64GB needs the 40-core GPU
    assert PLAN.quote(MODEL, sel_from(dict(mx, storage="1TB")))["errors"]                # Max storage starts at 2TB
    assert PLAN.quote(MODEL, sel_from(dict(pro, storage="8TB")))["errors"]               # 8TB is Max only
    assert PLAN.quote(MODEL, sel_from(dict(mx, screen_size="14-inch", chip="M5 Pro", cpu_cores="15-core", gpu_cores="16-core",
                                               unified_memory="64GB", storage="1TB")))["errors"]   # 15/16 stops at 48GB


def test_s5b_16_inch_has_no_15_core_m5_pro():
    cfg = {"screen_size": "16-inch", "chip": "M5 Pro", "cpu_cores": "15-core", "gpu_cores": "16-core", "unified_memory": "24GB", "storage": "1TB"}
    assert PLAN.quote(MODEL, sel_from(cfg))["errors"]


def test_s6_storage_upgrade_pricing():
    cfg = {"screen_size": "14-inch", "chip": "M5 Pro", "cpu_cores": "18-core", "gpu_cores": "20-core", "unified_memory": "24GB", "storage": "1TB"}
    prices = {sto: PLAN.quote(MODEL, sel_from(dict(cfg, storage=sto)))["total"] for sto in ("1TB", "2TB", "4TB")}
    assert prices == {"1TB": 2400, "2TB": 2600, "4TB": 3000}
    assert prices["2TB"] - prices["1TB"] == ILLUSTRATIVE["premiums"]["storage"]["2TB"]


def test_s7_memory_upgrade_pricing():
    cfg = {"screen_size": "14-inch", "chip": "M5 Pro", "cpu_cores": "18-core", "gpu_cores": "20-core", "unified_memory": "24GB", "storage": "1TB"}
    prices = {m: PLAN.quote(MODEL, sel_from(dict(cfg, unified_memory=m)))["total"] for m in ("24GB", "48GB", "64GB")}
    assert prices == {"24GB": 2400, "48GB": 2800, "64GB": 3200}


def test_s8_nano_texture_pricing():
    cfg = {"screen_size": "16-inch", "chip": "M5 Pro", "cpu_cores": "18-core", "gpu_cores": "20-core", "unified_memory": "24GB", "storage": "1TB"}
    std = PLAN.quote(MODEL, sel_from(dict(cfg, display_glass="Standard")))["total"]
    nano = PLAN.quote(MODEL, sel_from(dict(cfg, display_glass="Nano-texture")))["total"]
    assert (std, nano) == (2800, 2950)   # 2000 + 400 (16-inch) + 200 (18-core) + 200 (20-core GPU); nano adds 150
    # finish is not a price dimension
    assert PLAN.quote(MODEL, sel_from(dict(cfg, finish="Silver")))["total"] == std


def test_s9_final_configuration_price_every_valid_configuration():
    """Engine over the real CSVs must equal the independent base + premiums sum, for all 192 buyable combinations."""
    n = 0
    for cfg in all_valid():
        for glass, finish in itertools.product(("Standard", "Nano-texture"), ("Space Black", "Silver")):
            full = dict(cfg, display_glass=glass, finish=finish)
            q = PLAN.quote(MODEL, sel_from(full))
            assert q["errors"] == [], (full, q["errors"])
            assert q["total"] == expected_total(full), (full, q["total"], expected_total(full))
            n += 1
    assert n == 192


def test_every_value_of_every_priced_dimension_prices_to_its_premium():
    """Price each component line in isolation for every picklist value (including values no valid configuration pairs singly)."""
    sku_of_key = {}
    for sku, codes in PLAN.sku_pi.items():
        sku_of_key[KEY_OF_DEV[PLAN.dev_of_code[codes[0]]]] = sku
    assert set(sku_of_key) == set(ILLUSTRATIVE["premiums"]) - {"finish"}
    for key, sku in sku_of_key.items():
        for value in CAPTURE["attributes"][key]:
            got = PLAN.net_price(sku, {DEV[key]: value})
            assert got == ILLUSTRATIVE["premiums"][key].get(value, 0), (key, value, got)


def test_price_output_moves_with_each_attribute_and_never_double_counts():
    """Change exactly one attribute between two valid configurations: the price moves by that dimension's premium difference.

    Only screen size, memory, storage and (via the 14/16 split) some chip pairs have single-attribute neighbours among the
    valid combinations; the per-value test above covers every other dimension."""
    for cfg in all_valid():
        base = PLAN.quote(MODEL, sel_from(cfg))["total"]
        for other in all_valid():
            diff = [k for k in cfg if cfg[k] != other[k]]
            if len(diff) != 1:
                continue
            k = diff[0]
            prem = ILLUSTRATIVE["premiums"][k]
            delta = prem.get(other[k], 0) - prem.get(cfg[k], 0)
            assert PLAN.quote(MODEL, sel_from(other))["total"] - base == delta, (cfg, other)


def test_presets_on_apple_proled_page_are_valid():
    seen = 0
    for p in CAPTURE["presets_on_proled_page"]:
        cfg = {k: p[k] for k in ATTR_KEYS}
        q = PLAN.quote(MODEL, sel_from(cfg))
        assert q["errors"] == [], (p["n"], q["errors"])
        seen += 1
    assert seen == 14


def test_user_named_configurations():
    named = [("14-inch", "M5 Pro", "15-core", "16-core", "24GB", "1TB"), ("16-inch", "M5 Pro", "18-core", "20-core", "48GB", "1TB"),
             ("16-inch", "M5 Max", "18-core", "32-core", "36GB", "2TB"), ("16-inch", "M5 Max", "18-core", "40-core", "48GB", "2TB")]
    for t in named:
        cfg = dict(zip(["screen_size", "chip", "cpu_cores", "gpu_cores", "unified_memory", "storage"], t))
        assert PLAN.quote(MODEL, sel_from(cfg))["errors"] == [], t


def test_valid_set_is_exactly_48_of_640_and_everything_else_is_refused():
    valid = {tuple(c[k] for k in ATTR_KEYS[:6]) for c in all_valid()}
    assert len(valid) == 48
    attrs = CAPTURE["attributes"]
    space = list(itertools.product(*[attrs[k] for k in ATTR_KEYS[:6]]))
    assert len(space) == 640
    for combo in space:
        ok = not PLAN.quote(MODEL, sel_from(dict(zip(ATTR_KEYS[:6], combo))))["errors"]
        assert ok == (combo in valid), combo


def test_exactly_one_power_adapter_matches_apple_in_the_box_rules():
    expected = {}
    for rule in CAPTURE["power_adapter_in_box"]:
        expected[rule["sku"]] = rule
    for cfg in all_valid():
        q = PLAN.quote(MODEL, sel_from(cfg))
        adapters = [l["sku"] for l in q["lines"] if l["sku"].startswith("MBP-PWR")]
        assert len(adapters) == 1
        watts = int(re.search(r"(\d+)W", adapters[0]).group(1))
        if cfg["screen_size"] == "16-inch":
            assert watts == 140
        elif cfg["chip"] == "M5 Max" or cfg["cpu_cores"] == "18-core":
            assert watts == 96
        else:
            assert watts == 70


# ------------------------------------------------------------------ model integrity
def test_attribute_values_in_csv_match_cml_domains_and_capture():
    values = {}
    for r in rows(PCM / "AttributePicklistValue.csv"):
        values.setdefault(r["Picklist.Name"], []).append(r["Value"])
    pl_of_dev = {r["DeveloperName"]: r["Picklist.Name"] for r in rows(PCM / "AttributeDefinition.csv") if r["Picklist.Name"]}
    for dev, dom in MODEL.domains.items():
        assert values[pl_of_dev[dev]] == dom == CAPTURE["attributes"][KEY_OF_DEV[dev]], dev
        assert MODEL.defaults[dev] == CAPTURE["defaults"][KEY_OF_DEV[dev]]
    for r in rows(PCM / "AttributeDefinition.csv"):
        if r["Picklist.Name"]:
            assert r["DefaultValue"] in values[r["Picklist.Name"]]


def test_attribute_definition_defaults_equal_classification_rows():
    """An insert copies IsRequired/DefaultValue from the definition over the classification row, so they must already agree."""
    defs = {r["Code"]: r for r in rows(PCM / "AttributeDefinition.csv")}
    for r in rows(PCM / "ProductClassificationAttr.csv"):
        d = defs[r["AttributeDefinition.Code"]]
        assert (r["DefaultValue"], r["IsRequired"]) == (d["DefaultValue"], d["IsRequired"]), r["Name"]
        assert r["AttributeNameOverride"] == d["Name"]


def test_classification_tree_and_attribute_placement():
    pcs = {r["Code"]: r for r in rows(PCM / "ProductClassification.csv")}
    assert pcs["PC-MBP-PROLED"]["ParentProductClassification.Code"] == "PC-MBP-APPLE-MBP"
    assert pcs["PC-MBP-APPLE-MBP"]["ParentProductClassification.Code"] == "PC-MBP-LAPTOP"
    by_pc = {}
    for r in rows(PCM / "ProductClassificationAttr.csv"):
        by_pc.setdefault(r["ProductClassification.Code"], []).append(r)
    labels = lambda pc: {r["Name"] for r in by_pc[pc]}
    assert labels("PC-MBP-LAPTOP") == {"Device Type", "Product Segment"}
    assert labels("PC-MBP-APPLE-MBP") == {"Manufacturer", "Product Family"}
    assert labels("PC-MBP-PROLED") == {"Display Technology", "MBP Screen Size", "MBP Chip", "MBP CPU Cores", "MBP GPU Cores", "MBP Unified Memory", "MBP Storage",
                                      "MBP Display Glass", "MBP Finish"}
    # root attributes are never price-impacting; each price component has exactly one, and it is not inherited
    assert not any(r["IsPriceImpacting"] == "true" for r in by_pc["PC-MBP-PROLED"])
    for pc, pc_rows in by_pc.items():
        if pc.startswith("PC-MBP-PRC-"):
            assert len(pc_rows) == 1 and pc_rows[0]["IsPriceImpacting"] == "true"
            assert pcs[pc]["ParentProductClassification.Code"] == ""
    required = {r["Name"]: r["IsRequired"] for r in by_pc["PC-MBP-PROLED"]}
    assert required["MBP Display Glass"] == "false" and all(required[n] == "true" for n in ("MBP Screen Size", "MBP Chip", "MBP CPU Cores", "MBP GPU Cores", "MBP Unified Memory", "MBP Storage", "MBP Finish"))


def test_every_pricing_dimension_value_is_priced_or_is_the_default():
    """No gaps and no double rows: each non-default value of each priced attribute has exactly one Override rule."""
    rules = {}
    for a in PLAN.adjustments:
        (code, value), = a["conds"]
        rules.setdefault(code, []).append(value)
    for r in rows(PCM / "AttributeDefinition.csv"):
        if r["Code"] in PLAN.dev_of_code and r["Code"] in {c for v in PLAN.sku_pi.values() for c in v}:
            vals = [v["Value"] for v in rows(PCM / "AttributePicklistValue.csv") if v["Picklist.Name"] == r["Picklist.Name"]]
            expected = sorted(v for v in vals if v != r["DefaultValue"] and ILLUSTRATIVE["premiums"][KEY_OF_DEV[r["DeveloperName"]]].get(v, 0))
            assert sorted(rules.get(r["Code"], [])) == expected, r["Code"]
    assert all(a["type"] == "Override" and a["value"] > 0 for a in PLAN.adjustments)


def test_each_price_component_prices_from_exactly_one_attribute():
    for sku, codes in PLAN.sku_pi.items():
        assert len(codes) == 1, sku
    assert set(PLAN.sku_pi) == {c for c in PLAN.pbe if c.startswith("MBP-PRC-")}
    assert all(PLAN.pbe[s] == 0 for s in PLAN.pbe if s != ROOT_SKU)


def test_bundle_structure_follows_catalog_rules():
    prods = {p["StockKeepingUnit"]: p for p in rows(PCM / "Product2.csv")}
    root = prods[ROOT_SKU]
    assert root["Type"] == "Bundle" and root["ConfigureDuringSale"] == "Allowed" and root["IsAssetizable"] == "true"
    groups = {g["Code"]: g for g in rows(PCM / "ProductComponentGroup.csv")}
    comps = rows(PCM / "ProductRelatedComponent.csv")
    assert comps and all(c["ProductComponentGroup.Code"] in groups for c in comps), "components live under groups, never directly under the root"
    for c in comps:
        child = prods[c["ChildProduct.StockKeepingUnit"]]
        assert child["IsSoldOnlyWithOtherProds"] == "true" and child["Type"] == ""
        assert c["ChildSellingModel.$$Name$SellingModelType"] == "" and c["ParentSellingModel.$$Name$SellingModelType"] == ""
    power = [c for c in comps if c["ProductComponentGroup.Code"] == "PCG-MBP-POWER"]
    assert groups["PCG-MBP-POWER"]["MinBundleComponents"] == groups["PCG-MBP-POWER"]["MaxBundleComponents"] == "1"
    assert len(power) == 3 and not any(c["IsComponentRequired"] == "true" or c["IsDefaultComponent"] == "true" for c in power)
    pricing = [c for c in comps if c["ProductComponentGroup.Code"] == "PCG-MBP-PRICING"]
    assert len(pricing) == 7 and all(c["IsComponentRequired"] == c["IsDefaultComponent"] == "true" and c["DoesBundlePriceIncludeChild"] == "false" for c in pricing)
    default_per_product = {}
    for o in rows(PCM / "ProductSellingModelOption.csv"):
        default_per_product[o["Product2.StockKeepingUnit"]] = default_per_product.get(o["Product2.StockKeepingUnit"], 0) + (o["IsDefault"] == "true")
    assert set(default_per_product) == set(prods) and set(default_per_product.values()) == {1}
    # only the root is categorised (an IsSoldOnlyWithOtherProds product cannot be)
    assert [r["Product.StockKeepingUnit"] for r in rows(PCM / "ProductCategoryProduct.csv")] == [ROOT_SKU]


def test_catalog_hierarchy():
    cats = {c["Code"]: c for c in rows(PCM / "ProductCategory.csv")}
    chain, code = [], "MBP-CAT-MACBOOKPRO"
    while code:
        chain.append(cats[code]["Name"])
        code = cats[code]["ParentCategory.Code"]
    assert chain[::-1] == ["Computers", "Laptops", "Apple", "MacBook Pro"]
    assert [c["Name"] for c in rows(PCM / "ProductCatalog.csv")] == ["Electronics"]
    assert all(c["Catalog.Code"] == "MBP-CAT-ELECTRONICS" for c in cats.values())


def test_constraint_wiring_four_records_per_member():
    esc = rows(CML / "ExpressionSetConstraintObj.csv")
    types = {r["ConstraintModelTag"] for r in esc if r["ConstraintModelTagType"] == "Type"}
    ports = {r["ConstraintModelTag"] for r in esc if r["ConstraintModelTagType"] == "Port"}
    blob_types = set(re.findall(r"^type (\w+) : LineItem", MODEL.text, re.M)) - {"LineItem"}
    assert types == blob_types and ports == set(MODEL.relations)
    # Sequence is part of import_cml's composite key: the model's PRC map must equal the catalog's
    cat_seq = {c["ChildProduct.StockKeepingUnit"]: c["Sequence"] for c in rows(PCM / "ProductRelatedComponent.csv")}
    cml_names = {r["Id"]: r["Name"] for r in rows(CML / "Product2.csv")}
    sku_by_name = {p["Name"]: p["StockKeepingUnit"] for p in rows(PCM / "Product2.csv")}
    for r in rows(CML / "ProductRelatedComponent.csv"):
        assert r["Sequence"] == cat_seq[sku_by_name[r["ChildProduct.Name"]]], r["ChildProduct.Name"]
        assert cml_names[r["ParentProductId"]] == r["ParentProduct.Name"]
    ids = {r["Id"] for r in rows(CML / "ProductRelatedComponent.csv")} | set(cml_names)
    assert all(r["ReferenceObjectId"] in ids for r in esc)
    # CML variables are the attribute developer names, so the configurator can bind them
    devs = {r["DeveloperName"] for r in rows(PCM / "AttributeDefinition.csv")}
    assert set(MODEL.domains) <= devs and set(MODEL.child_vars.values()) <= devs


def test_codes_do_not_collide_with_other_plans():
    """Category/classification/attribute/SKU codes must be unique org-wide, case-insensitively."""
    mine = {"Product2.csv": "StockKeepingUnit", "ProductCategory.csv": "Code", "ProductClassification.csv": "Code",
            "AttributeDefinition.csv": "Code", "AttributeCategory.csv": "Code", "ProductCatalog.csv": "Code",
            "ProductComponentGroup.csv": "Code"}
    ours = {fname: {r[col].lower() for r in rows(PCM / fname)} for fname, col in mine.items()}
    for other in (ROOT / "datasets/sfdmu").glob("*/*/*-pcm"):
        for fname, col in mine.items():
            f = other / fname
            if f.exists() and other != PCM:
                theirs = {r[col].lower() for r in rows(f) if col in r}
                assert not (ours[fname] & theirs), (other.name, fname, ours[fname] & theirs)
    dev_names = {r["DeveloperName"].lower() for r in rows(PCM / "AttributeDefinition.csv")}
    for other in (ROOT / "datasets/sfdmu").glob("*/*/*-pcm"):
        if other != PCM and (other / "AttributeDefinition.csv").exists():
            assert not dev_names & {r["DeveloperName"].lower() for r in rows(other / "AttributeDefinition.csv")}


def test_prices_are_labelled_illustrative():
    assert "ILLUSTRATIVE" in ILLUSTRATIVE["_comment"] and "NOT Apple" in ILLUSTRATIVE["_comment"]
    assert CAPTURE["capture"]["prices_captured"] is False
    assert not any("Apple price" in r.get("Description", "") for r in rows(PCM / "Product2.csv"))


def test_generated_files_are_up_to_date():
    from scripts.mbp import build_mbp_model
    stale = [str(p.relative_to(ROOT)) for p, t in build_mbp_model.all_outputs().items() if not p.exists() or p.read_text() != t]
    assert not stale, f"run python scripts/mbp/build_mbp_model.py: {stale}"


def test_configurator_rules_accept_exactly_what_the_constraint_model_accepts():
    """The page and the agent enforce RLM_MbpConfigRules; the org enforces the CML model. They must agree on all 640 combinations."""
    from scripts.mbp import build_configurator_rules
    rules = build_configurator_rules.rules()
    assert rules["constrained"] == ATTR_KEYS[:6]
    configs = {tuple(c) for c in rules["configs"]}
    assert len(configs) == 48
    attrs = CAPTURE["attributes"]
    for combo in itertools.product(*[attrs[k] for k in ATTR_KEYS[:6]]):
        cml_ok = not PLAN.quote(MODEL, sel_from(dict(zip(ATTR_KEYS[:6], combo))))["errors"]
        assert cml_ok == (combo in configs), combo
    defaults = {a["key"]: a["default"] for a in rules["attributes"]}
    assert defaults == CAPTURE["defaults"]


def test_configurator_rules_class_is_up_to_date():
    from scripts.mbp import build_configurator_rules
    out = build_configurator_rules.OUT
    assert out.exists() and out.read_text() == build_configurator_rules.render(), "run python scripts/mbp/build_configurator_rules.py"


if __name__ == "__main__":
    failures = 0
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for name, fn in tests:
        try:
            fn()
            print(f"PASS {name}")
        except Exception as exc:  # noqa: BLE001 - report every failure
            failures += 1
            print(f"FAIL {name}: {type(exc).__name__}: {exc}")
    print(f"\n{len(tests) - failures}/{len(tests)} passed")
    sys.exit(1 if failures else 0)
