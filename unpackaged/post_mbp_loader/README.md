# Product CSV Loader (`post_mbp_loader`)

Lets business users create and update catalog and pricing records from CSV files instead of running a
data-load tool. It accepts the same files as the `mbp-pcm` and `mbp-pricing` SFDMU plans
(`datasets/sfdmu/mbp/en-US/`), so a product can be modeled in a spreadsheet and loaded in minutes.

Opt-in: deployed by `deploy_post_mbp_loader` (the last step of `prepare_macbook_pro_demo`), not part of
`prepare_rlm_org`.

## What the user does

1. Open the **Product CSV Loader** app and choose an **upload type** (the list is in load order: catalog
   first, then pricing).
2. Choose the CSV. The browser checks it against the type before anything is sent: `.csv`, size, header and
   at least one row, column names (unknown, duplicate or mis-cased), the key columns, and a consistent column
   count. If the file matches a different type the message names it.
3. **Check with Salesforce** is a dry run: lookups are resolved and each row is reported as Create, Update or
   Error. Nothing is saved.
4. **Load records** saves, enabled only after a clean check. Each row reports its own result, so a bad row
   never blocks the good ones, and a file can be corrected and uploaded again (existing rows update in place).

A blank template per type can be downloaded from the page.

## How it works

| Piece | Role |
|-------|------|
| `lwc/rlmProductCsvLoader` | The page. `csvTools.js` holds the pure parsing and validation, unit-tested on its own. |
| `RLM_ProductCsvLoaderController` | `getUploadTypes()` and `processCsv(typeKey, csvText, dryRun)`: server-side header check, lookup resolution, match on key, insert or update. |
| `RLM_ProductCsvLoaderTypes` | **Generated** table of upload types (header, match key, order) from the plans. |
| `RLM_ProductCsvLoader` permission set | Class access and the tab. No object permissions (see below). |
| Flexipage, tab, `RLM_Product_Loader` app | A standalone app, so the `RLM Revenue Cloud` app is untouched. |

Regenerate the type table after changing a plan's columns or match key:

```bash
python scripts/mbp/build_loader_types.py          # write
python scripts/mbp/build_loader_types.py --check  # CI-style drift check
```

### Column conventions (same as the SFDMU CSVs)

- `$$...` columns are SFDMU composite keys and are ignored.
- `Rel.Field` is a lookup (the value is found on the related object by `Field`); `Rel.$$A$B` is a composite
  lookup with the value `a;b`. A lookup to a record created by the same file (a parent category, say) is linked
  in a second pass.
- A column the org does not have (`CurrencyIsoCode` in a single-currency org) is skipped with a warning.
- An empty cell is never written, so an update does not blank a field.

## Security and permissions

`with sharing`; every query and DML runs in `USER_MODE`, and every field name used in dynamic SOQL is checked
against describe first. The permission set deliberately grants **no** object or field permissions: assign it
together with the Revenue Cloud catalog and pricing sets the user already needs (for example
`RLM_Product_and_Pricing_Admin`). Without them a row reports an access error instead of saving.

```bash
sf org assign permset --name RLM_ProductCsvLoader --target-org <sf_alias>
```

## Limits

2,000 rows and 2 MB per file; rows save with partial success (one transaction per file, `allOrNone=false`).
Binary content (the constraint model `.ffxblob`) is not loaded here: use `import_cml`.

## Tests

```bash
npm test -- unpackaged/post_mbp_loader          # Jest
sf apex run test --tests RLM_ProductCsvLoaderControllerTest --target-org <sf_alias>
```
