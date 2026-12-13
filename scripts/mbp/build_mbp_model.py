#!/usr/bin/env python3
"""Generate the MacBook Pro PROLED XDR product model from its two reference files.

Inputs (single source of truth, both under datasets/sfdmu/mbp/en-US/reference/):
  apple-macbook-pro-capture.json   valid configurations captured from public Apple pages
  illustrative-pricing.json        ILLUSTRATIVE base price and attribute premiums (not Apple prices)

Outputs (all deterministic; rerun after editing either input):
  datasets/sfdmu/mbp/en-US/mbp-pcm/       SFDMU plan: catalog, classifications, attributes, products, bundle
  datasets/sfdmu/mbp/en-US/mbp-pricing/   SFDMU plan: price book entries and attribute-based adjustments
  datasets/constraints/mbp/MacBookPro/    constraint model (CML blob + ESC association CSVs)

Run:   python scripts/mbp/build_mbp_model.py            # write
       python scripts/mbp/build_mbp_model.py --check    # exit 1 if the files on disk differ
"""

import argparse
import csv
import io
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REF = ROOT / "datasets/sfdmu/mbp/en-US/reference"
PCM_DIR = ROOT / "datasets/sfdmu/mbp/en-US/mbp-pcm"
PRICING_DIR = ROOT / "datasets/sfdmu/mbp/en-US/mbp-pricing"
CML_DIR = ROOT / "datasets/constraints/mbp/MacBookPro"

ROOT_SKU = "MBP-PROLED-XDR"
ROOT_NAME = "MacBook Pro with PROLED XDR Display"
SELLING_MODEL = ("One Time", "OneTime")
SCHEDULE = "Standard Attribute Based Adjustment"
EFFECTIVE_FROM = "2026-01-01T00:00:00.000+0000"
REL_TYPE = "Bundle to Bundle Component Relationship"

# key -> (code, developer name = CML variable, label, picklist name, category code)
ATTRS = {
    "screen_size": ("ATTR-MBP-SCREEN", "MBP_Screen_Size", "Screen Size", "MBP Screen Size Picklist", "AC-MBP-DISPLAY"),
    "chip": ("ATTR-MBP-CHIP", "MBP_Chip", "Chip", "MBP Chip Picklist", "AC-MBP-PERFORMANCE"),
    "cpu_cores": ("ATTR-MBP-CPU", "MBP_CPU_Cores", "CPU Cores", "MBP CPU Cores Picklist", "AC-MBP-PERFORMANCE"),
    "gpu_cores": ("ATTR-MBP-GPU", "MBP_GPU_Cores", "GPU Cores", "MBP GPU Cores Picklist", "AC-MBP-PERFORMANCE"),
    "finish": ("ATTR-MBP-FINISH", "MBP_Finish", "Finish", "MBP Finish Picklist", "AC-MBP-DISPLAY"),
    "display_glass": ("ATTR-MBP-GLASS", "MBP_Display_Glass", "Display Glass", "MBP Display Glass Picklist", "AC-MBP-DISPLAY"),
    "unified_memory": ("ATTR-MBP-MEMORY", "MBP_Unified_Memory", "Unified Memory", "MBP Unified Memory Picklist", "AC-MBP-MEMSTORAGE"),
    "storage": ("ATTR-MBP-STORAGE", "MBP_Storage", "Storage", "MBP Storage Picklist", "AC-MBP-MEMSTORAGE"),
}
CONFIG_ORDER = ["screen_size", "chip", "cpu_cores", "gpu_cores", "unified_memory", "storage", "display_glass", "finish"]
REQUIRED = {"screen_size", "chip", "cpu_cores", "gpu_cores", "unified_memory", "storage", "finish"}  # glass optional

# descriptive attributes: key -> (code, dev name, label, category, value, classification)
DESCRIPTORS = {
    "device_type": ("ATTR-MBP-DEVTYPE", "MBP_Device_Type", "Device Type", "Laptop", "PC-MBP-LAPTOP"),
    "product_segment": ("ATTR-MBP-SEGMENT", "MBP_Product_Segment", "Product Segment", "Professional Computing", "PC-MBP-LAPTOP"),
    "manufacturer": ("ATTR-MBP-MANUFACTURER", "MBP_Manufacturer", "Manufacturer", "Apple", "PC-MBP-APPLE-MBP"),
    "product_family": ("ATTR-MBP-FAMILY", "MBP_Product_Family", "Product Family", "MacBook Pro", "PC-MBP-APPLE-MBP"),
    "display_technology": ("ATTR-MBP-DISPLAYTECH", "MBP_Display_Technology", "Display Technology", "PROLED XDR", "PC-MBP-PROLED"),
}

# price component: attr key -> (sku, product name, classification code, group sequence)
COMPONENTS = {
    "screen_size": ("MBP-PRC-SCREEN", "Screen Size Premium", "PC-MBP-PRC-SCREEN", "screensizepremium", "ScreenSizePremium"),
    "chip": ("MBP-PRC-CHIP", "Chip Premium", "PC-MBP-PRC-CHIP", "chippremium", "ChipPremium"),
    "cpu_cores": ("MBP-PRC-CPU", "CPU Cores Premium", "PC-MBP-PRC-CPU", "cpucorespremium", "CPUCoresPremium"),
    "gpu_cores": ("MBP-PRC-GPU", "GPU Cores Premium", "PC-MBP-PRC-GPU", "gpucorespremium", "GPUCoresPremium"),
    "unified_memory": ("MBP-PRC-MEMORY", "Unified Memory Premium", "PC-MBP-PRC-MEMORY", "memorypremium", "MemoryPremium"),
    "storage": ("MBP-PRC-STORAGE", "Storage Premium", "PC-MBP-PRC-STORAGE", "storagepremium", "StoragePremium"),
    "display_glass": ("MBP-PRC-GLASS", "Display Glass Premium", "PC-MBP-PRC-GLASS", "displayglasspremium", "DisplayGlassPremium"),
}
PRICE_ORDER = ["screen_size", "chip", "cpu_cores", "gpu_cores", "unified_memory", "storage", "display_glass"]
ADAPTERS = {
    "MBP-PWR-70W": ("70W USB-C Power Adapter", "poweradapter70w", "PowerAdapter70W"),
    "MBP-PWR-96W": ("96W USB-C Power Adapter", "poweradapter96w", "PowerAdapter96W"),
    "MBP-PWR-140W": ("140W USB-C Power Adapter", "poweradapter140w", "PowerAdapter140W"),
}
GROUP_PRICING = "PCG-MBP-PRICING"
GROUP_POWER = "PCG-MBP-POWER"


def load():
    capture = json.loads((REF / "apple-macbook-pro-capture.json").read_text())
    pricing = json.loads((REF / "illustrative-pricing.json").read_text())
    return capture, pricing


def valid_configs(capture):
    """Every (screen, chip, cpu, gpu, memory, storage) the capture allows."""
    out = []
    for s in capture["silicon"]:
        for screen, mems in s["memory_by_screen"].items():
            for mem in mems:
                for sto in s["storage"]:
                    out.append((screen, s["chip"], s["cpu_cores"], s["gpu_cores"], mem, sto))
    return out


def csv_text(header, rows):
    buf = io.StringIO()
    w = csv.writer(buf, lineterminator="\n")
    w.writerow(header)
    for r in rows:
        w.writerow([r.get(h, "") for h in header])
    return buf.getvalue()


def b(v):
    return "true" if v else "false"


# ----------------------------------------------------------------------------- PCM plan
def build_pcm(capture):
    files = {}
    values = capture["attributes"]
    defaults = capture["defaults"]

    # picklists + values
    pl_rows, plv_rows = [], []
    for key, (code, dev, label, pl_name, cat) in ATTRS.items():
        pl_rows.append({"DataType": "Text", "Name": pl_name, "Code": pl_name, "Status": "Active"})
        for i, v in enumerate(values[key], 1):
            plv_rows.append({
                "Code": f"{code}:{v}", "DisplayValue": v, "IsDefault": b(v == defaults[key]),
                "Name": v, "Picklist.Name": pl_name, "Sequence": i, "Status": "Active", "Value": v,
            })
    files["AttributePicklist.csv"] = csv_text(["DataType", "Description", "Name", "Code", "Status", "UnitOfMeasure.UnitCode"], pl_rows)
    files["AttributePicklistValue.csv"] = csv_text(
        ["Abbreviation", "Code", "DisplayValue", "IsDefault", "Name", "Picklist.Name", "Sequence", "Status", "Value"], plv_rows)

    # attribute definitions (IsRequired and DefaultValue equal the classification rows: an insert copies them from here)
    ad_rows = []
    for key, (code, dev, label, pl_name, cat) in ATTRS.items():
        ad_rows.append({"Code": code, "DataType": "Picklist", "DefaultValue": defaults[key], "DeveloperName": dev,
                        "IsActive": "true", "IsRequired": b(key in REQUIRED), "Label": label, "Name": f"MBP {label}", "Picklist.Name": pl_name})
    for key, (code, dev, label, value, pc) in DESCRIPTORS.items():
        ad_rows.append({"Code": code, "DataType": "Text", "DefaultValue": value, "DeveloperName": dev,
                        "IsActive": "true", "IsRequired": "true", "Label": label, "Name": label})
    files["AttributeDefinition.csv"] = csv_text(
        ["Code", "DataType", "DefaultHelpText", "DefaultValue", "Description", "DeveloperName", "IsActive", "IsRequired", "Label", "Name",
         "Picklist.Name", "SourceSystemIdentifier", "UnitOfMeasure.UnitCode", "ValueDescription"], ad_rows)

    # categories (reusable groups)
    cats = [("AC-MBP-IDENTITY", "Product Identity"), ("AC-MBP-DISPLAY", "Display and Design"),
            ("AC-MBP-PERFORMANCE", "Performance"), ("AC-MBP-MEMSTORAGE", "Memory and Storage")]
    files["AttributeCategory.csv"] = csv_text(["Code", "Description", "Name"], [{"Code": c, "Name": n} for c, n in cats])
    cat_links = [(v[4], v[0]) for v in ATTRS.values()] + [("AC-MBP-IDENTITY", v[0]) for v in DESCRIPTORS.values()]
    files["AttributeCategoryAttribute.csv"] = csv_text(
        ["$$AttributeCategory.Code$AttributeDefinition.Code", "AttributeCategory.Code", "AttributeDefinition.Code"],
        [{"$$AttributeCategory.Code$AttributeDefinition.Code": f"{c};{a}", "AttributeCategory.Code": c, "AttributeDefinition.Code": a}
         for c, a in cat_links])

    # classifications: Laptop > Apple MacBook Pro > MacBook Pro PROLED XDR ; plus one per price component
    pcs = [("PC-MBP-LAPTOP", "Laptop", ""), ("PC-MBP-APPLE-MBP", "Apple MacBook Pro", "PC-MBP-LAPTOP"),
           ("PC-MBP-PROLED", "MacBook Pro PROLED XDR", "PC-MBP-APPLE-MBP")]
    pcs += [(c[2], c[1], "") for c in COMPONENTS.values()]
    files["ProductClassification.csv"] = csv_text(
        ["Code", "Name", "ParentProductClassification.Code", "Status"],
        [{"Code": c, "Name": n, "ParentProductClassification.Code": p, "Status": "Active"} for c, n, p in pcs])

    # classification attributes
    pca_rows = []

    def pca(pc, attr_code, cat, name, default, required, price_impacting, read_only, seq, display):
        pca_rows.append({
            "$$ProductClassification.Code$AttributeDefinition.Code$AttributeCategory.Code": f"{pc};{attr_code};{cat}",
            "AttributeCategory.Code": cat, "AttributeDefinition.Code": attr_code, "AttributeNameOverride": name,
            "DefaultValue": default, "DisplayType": display, "IsHidden": "false", "IsPriceImpacting": b(price_impacting),
            "IsReadOnly": b(read_only), "IsRequired": b(required), "Name": name, "ProductClassification.Code": pc,
            "Sequence": seq, "Status": "Active"})

    desc_seq = {}  # Sequence must be unique within a classification (Salesforce rejects duplicates)
    for key, (code, dev, label, value, pc) in DESCRIPTORS.items():
        desc_seq[pc] = desc_seq.get(pc, 0) + 10
        pca(pc, code, "AC-MBP-IDENTITY", label, value, True, False, True, desc_seq[pc], "")
    for i, key in enumerate(CONFIG_ORDER, 1):
        code, dev, label, pl, cat = ATTRS[key]
        pca("PC-MBP-PROLED", code, cat, f"MBP {label}", defaults[key], key in REQUIRED, False, False, (i + 1) * 10, "RadioButton")
    for key in PRICE_ORDER:
        code, dev, label, pl, cat = ATTRS[key]
        pca(COMPONENTS[key][2], code, cat, f"MBP {label}", defaults[key], key in REQUIRED, True, False, 10, "RadioButton")
    pca_header = ["$$ProductClassification.Code$AttributeDefinition.Code$AttributeCategory.Code", "AttributeCategory.Code",
                  "AttributeDefinition.Code", "AttributeNameOverride", "DefaultValue", "Description", "DisplayType", "HelpText",
                  "IsHidden", "IsPriceImpacting", "IsReadOnly", "IsRequired", "MaximumCharacterCount", "MaximumValue",
                  "MinimumCharacterCount", "MinimumValue", "Name", "ProductClassification.Code", "Sequence", "Status", "StepValue",
                  "UnitOfMeasure.UnitCode", "ValueDescription"]
    files["ProductClassificationAttr.csv"] = csv_text(pca_header, pca_rows)

    # products
    p_header = ["BasedOn.Code", "CanRamp", "ConfigureDuringSale", "Description", "DisplayUrl", "Family", "IsActive", "IsAssetizable",
                "IsSoldOnlyWithOtherProds", "Name", "ProductCode", "QuantityUnitOfMeasure", "SpecificationType", "StockKeepingUnit",
                "Type", "UnitOfMeasure.UnitCode"]
    prods = [{"BasedOn.Code": "PC-MBP-PROLED", "CanRamp": "false", "ConfigureDuringSale": "Allowed",
              "Description": "Configurable MacBook Pro with PROLED XDR display. Price = base price + attribute-driven premiums.",
              "Family": "Hardware", "IsActive": "true", "IsAssetizable": "true", "IsSoldOnlyWithOtherProds": "false",
              "Name": ROOT_NAME, "ProductCode": ROOT_SKU, "StockKeepingUnit": ROOT_SKU, "Type": "Bundle"}]
    for key in PRICE_ORDER:
        sku, name, pc, _, _ = COMPONENTS[key]
        prods.append({"BasedOn.Code": pc, "CanRamp": "false", "Description": f"Pricing component: carries the {ATTRS[key][2]} premium via a price-impacting attribute.",
                      "Family": "Hardware", "IsActive": "true", "IsAssetizable": "true", "IsSoldOnlyWithOtherProds": "true",
                      "Name": name, "ProductCode": sku, "StockKeepingUnit": sku})
    for sku, (name, _, _) in ADAPTERS.items():
        prods.append({"CanRamp": "false", "Description": "Power adapter included in the box (price included in the base price).",
                      "Family": "Hardware", "IsActive": "true", "IsAssetizable": "true", "IsSoldOnlyWithOtherProds": "true",
                      "Name": name, "ProductCode": sku, "StockKeepingUnit": sku})
    files["Product2.csv"] = csv_text(p_header, prods)

    sm_key = "$$Name$SellingModelType"
    files["ProductSellingModel.csv"] = csv_text(
        [sm_key, "DoesAutoRenewAssetByDefault", "Name", "PricingTerm", "PricingTermUnit", "SellingModelType", "Status"],
        [{sm_key: "One Time;OneTime", "DoesAutoRenewAssetByDefault": "false", "Name": "One Time", "SellingModelType": "OneTime", "Status": "Active"}])
    skus = [p["StockKeepingUnit"] for p in prods]
    k = "$$Product2.StockKeepingUnit$ProductSellingModel.Name$ProductSellingModel.SellingModelType"
    files["ProductSellingModelOption.csv"] = csv_text(
        [k, "IsDefault", "Product2.StockKeepingUnit", "ProductSellingModel.$$Name$SellingModelType", "ProrationPolicy.Name"],
        [{k: f"{s};One Time;OneTime", "IsDefault": "true", "Product2.StockKeepingUnit": s,
          "ProductSellingModel.$$Name$SellingModelType": "One Time;OneTime"} for s in skus])

    files["ProductRelationshipType.csv"] = csv_text(
        ["AssociatedProductRoleCat", "MainProductRoleCat", "Name"],
        [{"AssociatedProductRoleCat": "BundleComponent", "MainProductRoleCat": "Bundle", "Name": REL_TYPE}])
    files["ProductComponentGroup.csv"] = csv_text(
        ["Code", "Description", "MaxBundleComponents", "MinBundleComponents", "Name", "ParentGroup.Code", "ParentProduct.StockKeepingUnit", "Sequence"],
        [{"Code": GROUP_PRICING, "Description": "Attribute-priced premium lines, one per pricing dimension.", "Name": "Configuration Pricing",
          "ParentProduct.StockKeepingUnit": ROOT_SKU, "Sequence": 10},
         {"Code": GROUP_POWER, "Description": "Power adapter in the box, chosen by the configuration.", "MaxBundleComponents": 1,
          "MinBundleComponents": 1, "Name": "Power Adapter", "ParentProduct.StockKeepingUnit": ROOT_SKU, "Sequence": 20}])

    prc_key = "$$ChildProductClassification.Code$ChildProduct.StockKeepingUnit$ParentProduct.StockKeepingUnit$ProductComponentGroup.Code$ProductRelationshipType.Name"
    prc_header = [prc_key, "ChildProduct.StockKeepingUnit", "ChildProductClassification.Code", "ChildSellingModel.$$Name$SellingModelType",
                  "DoesBundlePriceIncludeChild", "IsComponentRequired", "IsDefaultComponent", "IsQuantityEditable", "MaxQuantity",
                  "MinQuantity", "ParentProduct.StockKeepingUnit", "ParentSellingModel.$$Name$SellingModelType",
                  "ProductComponentGroup.Code", "ProductRelationshipType.Name", "Quantity", "QuantityScaleMethod", "QuoteVisibility", "Sequence"]
    prc_rows = []
    for seq, (sku, group, required, includes) in enumerate(
            [(COMPONENTS[k][0], GROUP_PRICING, True, False) for k in PRICE_ORDER] +
            [(s, GROUP_POWER, False, True) for s in ADAPTERS], 1):
        prc_rows.append({prc_key: f"{sku};{ROOT_SKU};{group};{REL_TYPE}", "ChildProduct.StockKeepingUnit": sku,
                         "DoesBundlePriceIncludeChild": b(includes), "IsComponentRequired": b(required),
                         "IsDefaultComponent": b(required), "IsQuantityEditable": "false", "ParentProduct.StockKeepingUnit": ROOT_SKU,
                         "ProductComponentGroup.Code": group, "ProductRelationshipType.Name": REL_TYPE, "Quantity": 1,
                         "QuoteVisibility": "Always", "Sequence": seq * 10})
    files["ProductRelatedComponent.csv"] = csv_text(prc_header, prc_rows)

    files["ProductCatalog.csv"] = csv_text(
        ["CatalogType", "Code", "Description", "EffectiveEndDate", "EffectiveStartDate", "Name"],
        [{"CatalogType": "Sales", "Code": "MBP-CAT-ELECTRONICS", "Description": "Consumer and professional electronics", "Name": "Electronics"}])
    chain = [("MBP-CAT-COMPUTERS", "Computers", ""), ("MBP-CAT-LAPTOPS", "Laptops", "MBP-CAT-COMPUTERS"),
             ("MBP-CAT-APPLE", "Apple", "MBP-CAT-LAPTOPS"), ("MBP-CAT-MACBOOKPRO", "MacBook Pro", "MBP-CAT-APPLE")]
    files["ProductCategory.csv"] = csv_text(
        ["Catalog.Code", "Code", "Description", "IsNavigational", "Name", "ParentCategory.Code", "SortOrder"],
        [{"Catalog.Code": "MBP-CAT-ELECTRONICS", "Code": c, "IsNavigational": "true", "Name": n, "ParentCategory.Code": p, "SortOrder": 10}
         for c, n, p in chain])
    files["ProductCategoryProduct.csv"] = csv_text(
        ["$$ProductCategory.Code$Product.StockKeepingUnit", "IsPrimaryCategory", "Product.StockKeepingUnit", "ProductCategory.Code"],
        [{"$$ProductCategory.Code$Product.StockKeepingUnit": f"MBP-CAT-MACBOOKPRO;{ROOT_SKU}", "IsPrimaryCategory": "true",
          "Product.StockKeepingUnit": ROOT_SKU, "ProductCategory.Code": "MBP-CAT-MACBOOKPRO"}])

    files["export.json"] = pcm_export_json()
    return files


def pcm_export_json():
    q = {
        "AttributePicklist": ("SELECT Code, DataType, Description, Id, Name, Status, UnitOfMeasureId FROM AttributePicklist ORDER BY Name ASC", "Name"),
        "AttributePicklistValue": ("SELECT Abbreviation, Code, DisplayValue, Id, IsDefault, Name, PicklistId, Sequence, Status, Value FROM AttributePicklistValue ORDER BY Code ASC", "Code"),
        "AttributeDefinition": ("SELECT Code, DataType, DefaultHelpText, DefaultValue, Description, DeveloperName, Id, IsActive, IsRequired, Label, Name, PicklistId, SourceSystemIdentifier, UnitOfMeasureId, ValueDescription FROM AttributeDefinition ORDER BY Code ASC", "Code"),
        "AttributeCategory": ("SELECT Code, Description, Id, Name FROM AttributeCategory ORDER BY Code ASC", "Code"),
        "AttributeCategoryAttribute": ("SELECT AttributeCategoryId, AttributeDefinitionId, Id, AttributeCategory.Code, AttributeDefinition.Code FROM AttributeCategoryAttribute ORDER BY AttributeCategory.Code ASC, AttributeDefinition.Code ASC", "AttributeCategory.Code;AttributeDefinition.Code"),
        "ProductClassification": ("SELECT Code, Id, Name, ParentProductClassificationId, Status FROM ProductClassification ORDER BY Code ASC", "Code"),
        "ProductClassificationAttr": ("SELECT AttributeCategoryId, AttributeDefinitionId, AttributeNameOverride, DefaultValue, Description, DisplayType, HelpText, Id, IsHidden, IsPriceImpacting, IsReadOnly, IsRequired, MaximumCharacterCount, MaximumValue, MinimumCharacterCount, MinimumValue, Name, ProductClassificationId, Sequence, Status, StepValue, UnitOfMeasureId, ValueDescription, ProductClassification.Code, AttributeDefinition.Code, AttributeCategory.Code FROM ProductClassificationAttr ORDER BY ProductClassification.Code ASC, AttributeDefinition.Code ASC, AttributeCategory.Code ASC, Name ASC", "ProductClassification.Code;AttributeDefinition.Code;AttributeCategory.Code"),
        "Product2": ("SELECT BasedOnId, CanRamp, ConfigureDuringSale, Description, DisplayUrl, Family, Id, IsActive, IsAssetizable, IsSoldOnlyWithOtherProds, Name, ProductCode, QuantityUnitOfMeasure, SpecificationType, StockKeepingUnit, Type, UnitOfMeasureId FROM Product2 ORDER BY StockKeepingUnit ASC", "StockKeepingUnit"),
        "ProductSellingModel": ("SELECT DoesAutoRenewAssetByDefault, Id, Name, PricingTerm, PricingTermUnit, SellingModelType, Status FROM ProductSellingModel ORDER BY Name ASC, SellingModelType ASC", "Name;SellingModelType"),
        "ProductSellingModelOption": ("SELECT Id, IsDefault, Product2Id, ProductSellingModelId, ProrationPolicyId, Product2.StockKeepingUnit, ProductSellingModel.Name, ProductSellingModel.SellingModelType FROM ProductSellingModelOption ORDER BY Product2.StockKeepingUnit ASC, ProductSellingModel.Name ASC, ProductSellingModel.SellingModelType ASC", "Product2.StockKeepingUnit;ProductSellingModel.Name;ProductSellingModel.SellingModelType"),
        "ProductRelationshipType": ("SELECT AssociatedProductRoleCat, Id, MainProductRoleCat, Name FROM ProductRelationshipType ORDER BY Name ASC", "Name"),
        "ProductComponentGroup": ("SELECT Code, Description, Id, MaxBundleComponents, MinBundleComponents, Name, ParentGroupId, ParentGroup.Code, ParentGroup.ParentProduct.StockKeepingUnit, ParentProductId, Sequence FROM ProductComponentGroup ORDER BY ParentProduct.StockKeepingUnit ASC, Code ASC", "Code"),
        "ProductRelatedComponent": ("SELECT ChildProductClassificationId, ChildProductId, ChildSellingModelId, DoesBundlePriceIncludeChild, Id, IsComponentRequired, IsDefaultComponent, IsQuantityEditable, MaxQuantity, MinQuantity, ParentProductId, ParentSellingModelId, ProductComponentGroupId, ProductRelationshipTypeId, Quantity, QuantityScaleMethod, QuoteVisibility, Sequence, ChildProductClassification.Code, ChildProduct.StockKeepingUnit, ParentProduct.StockKeepingUnit, ProductComponentGroup.Code, ProductRelationshipType.Name FROM ProductRelatedComponent ORDER BY ChildProductClassification.Code ASC, ChildProduct.StockKeepingUnit ASC, ParentProduct.StockKeepingUnit ASC, ProductComponentGroup.Code ASC, ProductRelationshipType.Name ASC", "ChildProductClassification.Code;ChildProduct.StockKeepingUnit;ParentProduct.StockKeepingUnit;ProductComponentGroup.Code;ProductRelationshipType.Name"),
        "ProductCatalog": ("SELECT CatalogType, Code, Description, EffectiveEndDate, EffectiveStartDate, Id, Name FROM ProductCatalog ORDER BY Code ASC", "Code"),
        "ProductCategory": ("SELECT CatalogId, Code, Description, Id, IsNavigational, Name, ParentCategoryId, SortOrder FROM ProductCategory ORDER BY Catalog.Code ASC, ParentCategory.Code ASC, Name ASC", "Code"),
        "ProductCategoryProduct": ("SELECT Id, IsPrimaryCategory, ProductCategoryId, ProductId, ProductCategory.Code, Product.StockKeepingUnit FROM ProductCategoryProduct ORDER BY ProductCategory.Code ASC, Product.StockKeepingUnit ASC", "ProductCategory.Code;Product.StockKeepingUnit"),
    }
    objs = [{"query": query, "operation": "Upsert", "externalId": ext} for query, ext in q.values()]
    return json.dumps({"objects": objs, "apiVersion": "68.0", "excludeIdsFromCSVFiles": "true", "orgs": []}, indent=2) + "\n"


# ----------------------------------------------------------------------------- pricing plan
def rule_name(key, value):
    return f"MBP ABA {ATTRS[key][2]} {value}"


def build_pricing(capture, pricing):
    files = {}
    files["Product2.csv"] = csv_text(["StockKeepingUnit"], [{"StockKeepingUnit": s} for s in
                                                            [ROOT_SKU] + [COMPONENTS[k][0] for k in PRICE_ORDER] + list(ADAPTERS)])
    sm_key = "$$Name$SellingModelType"
    files["ProductSellingModel.csv"] = csv_text(
        [sm_key, "Name", "PricingTerm", "PricingTermUnit", "SellingModelType", "Status"],
        [{sm_key: "One Time;OneTime", "Name": "One Time", "SellingModelType": "OneTime", "Status": "Active"}])
    files["AttributeDefinition.csv"] = csv_text(["Code"], [{"Code": ATTRS[k][0]} for k in PRICE_ORDER])
    pb_key = "$$Name$IsStandard"
    files["Pricebook2.csv"] = csv_text([pb_key, "IsActive", "IsStandard", "Name"],
                                       [{pb_key: "Standard Price Book;true", "IsActive": "true", "IsStandard": "true", "Name": "Standard Price Book"}])
    files["PriceAdjustmentSchedule.csv"] = csv_text(["Name"], [{"Name": SCHEDULE}])

    pbe_key = "$$Product2.StockKeepingUnit$ProductSellingModel.Name$CurrencyIsoCode"
    pbe_header = [pbe_key, "CurrencyIsoCode", "IsActive", "IsDerived", "Pricebook2.$$Name$IsStandard", "Product2.StockKeepingUnit",
                  "ProductSellingModel.$$Name$SellingModelType", "UnitPrice"]
    pbe_rows = []
    base = pricing["base"]["unit_price"]
    for sku in [ROOT_SKU] + [COMPONENTS[k][0] for k in PRICE_ORDER] + list(ADAPTERS):
        price = base if sku == ROOT_SKU else 0
        pbe_rows.append({pbe_key: f"{sku};One Time;USD", "CurrencyIsoCode": "USD", "IsActive": "true", "IsDerived": "false",
                         "Pricebook2.$$Name$IsStandard": "Standard Price Book;true", "Product2.StockKeepingUnit": sku,
                         "ProductSellingModel.$$Name$SellingModelType": "One Time;OneTime", "UnitPrice": f"{price:g}"})
    files["PricebookEntry.csv"] = csv_text(pbe_header, pbe_rows)

    rules, conds, adjs = [], [], []
    c_key = "$$AttributeBasedAdjRule.Name$AttributeDefinition.Code$Product.StockKeepingUnit"
    a_key = "$$AttributeBasedAdjRule.Name$PriceAdjustmentSchedule.Name$Product.StockKeepingUnit$ProductSellingModel.Name$CurrencyIsoCode"
    for key in PRICE_ORDER:
        sku = COMPONENTS[key][0]
        code = ATTRS[key][0]
        for value, amount in pricing["premiums"][key].items():
            rn = rule_name(key, value)
            rules.append({"Name": rn})
            conds.append({c_key: f"{rn};{code};{sku}", "AttributeBasedAdjRule.Name": rn, "AttributeDefinition.Code": code,
                          "Operator": "equals", "Product.StockKeepingUnit": sku, "StringValue": value})
            adjs.append({a_key: f"{rn};{SCHEDULE};{sku};One Time;USD", "AdjustmentType": "Override", "AdjustmentValue": f"{amount:g}",
                         "AttributeBasedAdjRule.Name": rn, "CurrencyIsoCode": "USD", "EffectiveFrom": EFFECTIVE_FROM,
                         "PriceAdjustmentSchedule.Name": SCHEDULE, "Product.StockKeepingUnit": sku,
                         "ProductSellingModel.$$Name$SellingModelType": "One Time;OneTime"})
    files["AttributeBasedAdjRule.csv"] = csv_text(["Name"], rules)
    files["AttributeAdjustmentCondition.csv"] = csv_text(
        [c_key, "AttributeBasedAdjRule.Name", "AttributeDefinition.Code", "BooleanValue", "DateTimeValue", "DateValue", "DoubleValue",
         "IntegerValue", "Operator", "Product.StockKeepingUnit", "StringValue"], conds)
    files["AttributeBasedAdjustment.csv"] = csv_text(
        [a_key, "AdjustmentType", "AdjustmentValue", "AttributeBasedAdjRule.Name", "CurrencyIsoCode", "EffectiveFrom", "EffectiveTo",
         "PriceAdjustmentSchedule.Name", "Product.StockKeepingUnit", "ProductSellingModel.$$Name$SellingModelType"], adjs)

    objs = [
        {"query": "SELECT Name, Status, PricingTerm, PricingTermUnit, SellingModelType FROM ProductSellingModel ORDER BY Name ASC, SellingModelType ASC",
         "operation": "Readonly", "externalId": "Name;SellingModelType"},
        {"query": "SELECT Code FROM AttributeDefinition ORDER BY Code ASC", "operation": "Readonly", "externalId": "Code"},
        {"query": "SELECT StockKeepingUnit FROM Product2 ORDER BY StockKeepingUnit ASC", "operation": "Readonly", "externalId": "StockKeepingUnit"},
        {"$comment": "The platform seeds the Standard Price Book; it is a lookup anchor only.",
         "query": "SELECT Name, IsActive, IsStandard FROM Pricebook2", "operation": "Readonly", "externalId": "Name;IsStandard"},
        {"$comment": "The platform seeds this schedule and prepare_price_adjustment_schedules activates it; lookup anchor only.",
         "query": "SELECT Name FROM PriceAdjustmentSchedule WHERE ContractId = NULL ORDER BY Name ASC", "operation": "Readonly", "externalId": "Name"},
        {"query": "SELECT Name FROM AttributeBasedAdjRule ORDER BY Name ASC", "operation": "Upsert", "externalId": "Name"},
        {"query": "SELECT AttributeBasedAdjRuleId, AttributeDefinitionId, BooleanValue, DateValue, DateTimeValue, DoubleValue, IntegerValue, Operator, ProductId, StringValue, AttributeBasedAdjRule.Name, AttributeDefinition.Code, Product.StockKeepingUnit FROM AttributeAdjustmentCondition ORDER BY AttributeBasedAdjRule.Name ASC, AttributeDefinition.Code ASC, Product.StockKeepingUnit ASC",
         "operation": "Upsert", "externalId": "AttributeBasedAdjRule.Name;AttributeDefinition.Code;Product.StockKeepingUnit"},
        {"query": "SELECT AdjustmentType, AdjustmentValue, AttributeBasedAdjRuleId, CurrencyIsoCode, EffectiveFrom, EffectiveTo, PriceAdjustmentScheduleId, ProductId, ProductSellingModelId, AttributeBasedAdjRule.Name, PriceAdjustmentSchedule.Name, Product.StockKeepingUnit, ProductSellingModel.Name FROM AttributeBasedAdjustment ORDER BY AttributeBasedAdjRule.Name ASC, PriceAdjustmentSchedule.Name ASC, Product.StockKeepingUnit ASC, ProductSellingModel.Name ASC, CurrencyIsoCode DESC",
         "operation": "Upsert", "externalId": "AttributeBasedAdjRule.Name;PriceAdjustmentSchedule.Name;Product.StockKeepingUnit;ProductSellingModel.Name;CurrencyIsoCode"},
        {"$comment": "Scoped to the Standard Price Book: the externalId has no price-book part (see qb-pricing README).",
         "query": "SELECT IsActive, IsDerived, Pricebook2Id, Product2Id, ProductSellingModelId, UnitPrice, CurrencyIsoCode, Product2.StockKeepingUnit, ProductSellingModel.Name FROM PricebookEntry WHERE Pricebook2.IsStandard = true ORDER BY Product2.StockKeepingUnit ASC, Pricebook2.Name ASC, CurrencyIsoCode DESC, ProductSellingModel.Name ASC",
         "operation": "Upsert", "externalId": "Product2.StockKeepingUnit;ProductSellingModel.Name;CurrencyIsoCode"},
    ]
    for o in objs:
        o["excluded"] = False
    files["export.json"] = json.dumps({"apiVersion": "68.0", "excludeIdsFromCSVFiles": "true", "objectSets": [{"objects": objs}], "orgs": []}, indent=2) + "\n"
    return files


# ----------------------------------------------------------------------------- constraint model
def cml_name(s):
    return s


def build_cml(capture):
    rows = valid_configs(capture)
    order = ["screen_size", "chip", "cpu_cores", "gpu_cores", "unified_memory", "storage"]
    dev = {k: ATTRS[k][1] for k in ATTRS}
    defaults = capture["defaults"]
    L = ["type LineItem;", "", "type MacBookProProledXdr : LineItem {"]
    for k in PRICE_ORDER:
        L.append(f"    relation {COMPONENTS[k][3]} : {COMPONENTS[k][4]};")
    L.append("")
    for sku, (_, rel, typ) in ADAPTERS.items():
        L.append(f"    relation {rel} : {typ};")
    L.append("")
    for k in CONFIG_ORDER:
        L.append(f'    @(defaultValue = "{defaults[k]}")')
        vals = ", ".join(f'"{v}"' for v in capture["attributes"][k])
        L.append(f"    string {dev[k]} = [{vals}];")
        L.append("")
    cols = ",".join(dev[k] for k in order)
    tuples = ",".join("{" + ",".join(f'"{v}"' for v in r) + "}" for r in rows)
    L.append(f'    constraint(table({cols},{tuples}), "This chip, core, memory and storage combination is not offered for the selected screen size");')
    L.append("")
    s, c, p = dev["screen_size"], dev["chip"], dev["cpu_cores"]
    L.append(f'    require({s} == "14-inch" && {c} == "M5 Pro" && {p} == "15-core", poweradapter70w[PowerAdapter70W] == 1, "14-inch M5 Pro with the 15-core CPU ships with the 70W adapter");')
    L.append(f'    require({s} == "14-inch" && (({c} == "M5 Pro" && {p} == "18-core") || {c} == "M5 Max"), poweradapter96w[PowerAdapter96W] == 1, "14-inch M5 Pro (18-core CPU) and M5 Max ship with the 96W adapter");')
    L.append(f'    require({s} == "16-inch", poweradapter140w[PowerAdapter140W] == 1, "16-inch models ship with the 140W adapter");')
    L.append("}")
    L.append("")
    for k in PRICE_ORDER:
        L.append(f"type {COMPONENTS[k][4]} : LineItem {{")
        L.append(f"    string {dev[k]} = parent({dev[k]});")
        L.append("}")
        L.append("")
    for sku, (_, rel, typ) in ADAPTERS.items():
        L.append(f"type {typ} : LineItem;")
    blob = "\n".join(L) + "\n"

    # ids are authoring-org placeholders; import_cml remaps Product2 by Name and PRC by composite key
    pid = {ROOT_SKU: "01tMBP000000001"}
    names = {ROOT_SKU: ROOT_NAME}
    for i, k in enumerate(PRICE_ORDER, 2):
        pid[COMPONENTS[k][0]] = f"01tMBP{i:09d}"
        names[COMPONENTS[k][0]] = COMPONENTS[k][1]
    for j, (sku, (n, _, _)) in enumerate(ADAPTERS.items(), 10):
        pid[sku] = f"01tMBP{j:09d}"
        names[sku] = n
    prc = {}
    comp_order = [COMPONENTS[k][0] for k in PRICE_ORDER] + list(ADAPTERS)
    for i, sku in enumerate(comp_order, 1):
        prc[sku] = (f"0dSMBP{i:09d}", f"PRC-MBP-{i:06d}", i * 10)

    es_id, esd_id, esdv_id, ctx_id = "9QLMBP000000001", "9QAMBP000000001", "9QBMBP000000001", "11OMBP000000001"
    files = {}
    files["ExpressionSet.csv"] = csv_text(
        ["ApiName", "Description", "ExpressionSetDefinitionId", "Id", "InterfaceSourceType", "Name", "ResourceInitializationType", "UsageType"],
        [{"ApiName": "MacBookPro", "ExpressionSetDefinitionId": esd_id, "Id": es_id, "InterfaceSourceType": "Constraint",
          "Name": "MacBook Pro PROLED XDR", "ResourceInitializationType": "Off", "UsageType": "Constraint"}])
    files["ExpressionSetDefinitionVersion.csv"] = csv_text(
        ["ConstraintModel", "DeveloperName", "ExpressionSetDefinition.DeveloperName", "ExpressionSetDefinitionId", "Id", "Language",
         "MasterLabel", "Status", "VersionNumber"],
        [{"ConstraintModel": f"/services/data/v66.0/sobjects/ExpressionSetDefinitionVersion/{esdv_id}/ConstraintModel",
          "DeveloperName": "MacBookPro_V1", "ExpressionSetDefinition.DeveloperName": "MacBookPro", "ExpressionSetDefinitionId": esd_id,
          "Id": esdv_id, "Language": "en_US", "MasterLabel": "MacBook Pro V1", "Status": "Active", "VersionNumber": 1}])
    files["ExpressionSetDefinitionContextDefinition.csv"] = csv_text(
        ["ContextDefinitionApiName", "ContextDefinitionId", "ExpressionSetApiName", "ExpressionSetDefinitionId"],
        [{"ContextDefinitionApiName": "RLM_SalesTransactionContext", "ContextDefinitionId": ctx_id, "ExpressionSetApiName": "MacBookPro",
          "ExpressionSetDefinitionId": esd_id}])
    files["ProductClassification.csv"] = "Id,Name\n"
    files["Product2.csv"] = csv_text(["Id", "Name"], [{"Id": pid[s], "Name": names[s]} for s in pid])
    rel_type_id = "0yoMBP000000001"
    files["ProductRelatedComponent.csv"] = csv_text(
        ["Id", "Name", "ParentProductId", "ParentProduct.Name", "ChildProductId", "ChildProduct.Name", "ChildProductClassificationId",
         "ChildProductClassification.Name", "ProductRelationshipTypeId", "ProductRelationshipType.Name", "Sequence"],
        [{"Id": prc[s][0], "Name": prc[s][1], "ParentProductId": pid[ROOT_SKU], "ParentProduct.Name": ROOT_NAME, "ChildProductId": pid[s],
          "ChildProduct.Name": names[s], "ProductRelationshipTypeId": rel_type_id, "ProductRelationshipType.Name": REL_TYPE,
          "Sequence": prc[s][2]} for s in comp_order])
    esc = []
    n = 1

    def add(ref, tag, typ):
        nonlocal n
        esc.append({"Name": f"ECO-MBP-{n:06d}", "ExpressionSetId": es_id, "ExpressionSet.ApiName": "MacBookPro", "ReferenceObjectId": ref,
                    "ConstraintModelTag": tag, "ConstraintModelTagType": typ})
        n += 1

    add(pid[ROOT_SKU], "MacBookProProledXdr", "Type")
    for k in PRICE_ORDER:
        add(pid[COMPONENTS[k][0]], COMPONENTS[k][4], "Type")
        add(prc[COMPONENTS[k][0]][0], COMPONENTS[k][3], "Port")
    for sku, (_, rel, typ) in ADAPTERS.items():
        add(pid[sku], typ, "Type")
        add(prc[sku][0], rel, "Port")
    files["ExpressionSetConstraintObj.csv"] = csv_text(
        ["Name", "ExpressionSetId", "ExpressionSet.ApiName", "ReferenceObjectId", "ConstraintModelTag", "ConstraintModelTagType"], esc)
    files["blobs/ESDV_MacBookPro_V1.ffxblob"] = blob
    return files


# ----------------------------------------------------------------------------- driver
def all_outputs():
    capture, pricing = load()
    out = {}
    for d, files in ((PCM_DIR, build_pcm(capture)), (PRICING_DIR, build_pricing(capture, pricing)), (CML_DIR, build_cml(capture))):
        for name, text in files.items():
            out[d / name] = text
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--check", action="store_true", help="do not write; exit 1 if any generated file differs")
    args = ap.parse_args()
    outputs = all_outputs()
    stale = [p for p, t in outputs.items() if not p.exists() or p.read_text() != t]
    if args.check:
        for p in stale:
            print(f"stale: {p.relative_to(ROOT)}")
        return 1 if stale else 0
    for p, t in outputs.items():
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(t)
    print(f"wrote {len(outputs)} files ({len(stale)} changed)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
