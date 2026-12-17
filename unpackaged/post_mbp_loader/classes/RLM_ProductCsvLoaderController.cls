/**
 * RLM_ProductCsvLoaderController
 *
 * Backs the rlmProductCsvLoader LWC: business users upload the product-model CSVs (the same
 * files as the mbp-pcm and mbp-pricing SFDMU plans) and the records are created or updated
 * without a data-load tool.
 *
 * Contract
 *  - getUploadTypes(): one entry per loadable CSV (header, match key, load order), generated from the
 *    plans in RLM_ProductCsvLoaderTypes.
 *  - processCsv(typeKey, csvText, dryRun): validates the file against the type, resolves lookups, matches
 *    existing records on the type's key and, unless dryRun, inserts or updates in one pass.
 *
 * Column conventions (same as the SFDMU CSVs)
 *  - `$$...` columns are SFDMU composite keys and are ignored.
 *  - `Rel.Field` is a lookup: the value is looked up on the related object by Field and written to the
 *    relationship's Id field. `Rel.$$A$B` is a composite lookup and the value is `a;b`.
 *  - A column that does not exist in the target org (for example CurrencyIsoCode in a single-currency
 *    org) is skipped with a warning.
 *  - An empty cell is not written, so an update never blanks a field.
 *
 * Security: `with sharing`; every query and DML runs in USER_MODE, so the running user's own object and
 * field permissions decide what can be read or written. Every field name that reaches dynamic SOQL is
 * checked against describe first.
 *
 * Partial success: rows are written with allOrNone=false; each row reports its own result.
 */
public with sharing class RLM_ProductCsvLoaderController {

    @TestVisible static final Integer MAX_ROWS = 2000;
    @TestVisible static final Integer MAX_CHARS = 2000000;
    private static final String ACTION_CREATE = 'Create';
    private static final String ACTION_UPDATE = 'Update';
    private static final String ACTION_ERROR = 'Error';

    // ─── Result types ───────────────────────────────────────────────────

    public class UploadType {
        @AuraEnabled public String key;
        @AuraEnabled public String label;
        @AuraEnabled public String objectName;
        @AuraEnabled public String phase;
        @AuraEnabled public String fileName;
        @AuraEnabled public String section;
        @AuraEnabled public String summary;
        @AuraEnabled public Integer sequence;
        @AuraEnabled public Integer sectionOrder;
        @AuraEnabled public List<String> keyColumns;
        @AuraEnabled public List<String> headers;
    }

    public class RowResult {
        @AuraEnabled public Integer rowNumber;
        @AuraEnabled public String action;
        @AuraEnabled public String recordId;
        @AuraEnabled public String message;
    }

    public class LoadResult {
        @AuraEnabled public Boolean dryRun = false;
        @AuraEnabled public Boolean ok = true;
        @AuraEnabled public Integer totalRows = 0;
        @AuraEnabled public Integer created = 0;
        @AuraEnabled public Integer updated = 0;
        @AuraEnabled public Integer failed = 0;
        @AuraEnabled public List<String> errors = new List<String>();
        @AuraEnabled public List<String> warnings = new List<String>();
        @AuraEnabled public List<RowResult> rows = new List<RowResult>();
    }

    private class ColPlan {
        String header;
        Integer index;
        Boolean isLookup = false;
        String fieldName;                 // plain: the field; lookup: the Id field written
        Schema.DescribeFieldResult dfr;   // plain: the field; lookup: the Id field
        String relName;                   // lookup only
        String targetObject;              // lookup only
        List<String> targetFields = new List<String>();
        Map<String, Schema.DescribeFieldResult> targetDescribes = new Map<String, Schema.DescribeFieldResult>();
    }

    private class RowState {
        Integer rowNumber;
        List<String> cells;
        Map<String, Object> values = new Map<String, Object>();
        Map<Integer, Id> lookupIds = new Map<Integer, Id>();
        Map<Integer, String> deferred = new Map<Integer, String>();   // col index -> raw value, self-reference
        String error;
        Id existingId;
        Id savedId;
    }

    // ─── Public API ─────────────────────────────────────────────────────

    @AuraEnabled(cacheable=true)
    public static List<UploadType> getUploadTypes() {
        List<UploadType> types = (List<UploadType>) JSON.deserialize(RLM_ProductCsvLoaderTypes.TABLE, List<UploadType>.class);
        types.sort(new TypeSorter());
        return types;
    }

    @AuraEnabled
    public static LoadResult processCsv(String typeKey, String csvText, Boolean dryRun) {
        UploadType type = findType(typeKey);
        if (type == null) {
            throw new AuraHandledException('Unknown upload type. Reload the page and choose a type from the list.');
        }
        if (String.isBlank(csvText)) {
            throw new AuraHandledException('The file is empty.');
        }
        if (csvText.length() > MAX_CHARS) {
            throw new AuraHandledException('The file is too large. Split it into files under 2 MB.');
        }
        LoadResult result = new LoadResult();
        result.dryRun = dryRun == true;

        List<List<String>> table = parseCsv(csvText);
        if (table.isEmpty()) {
            throw new AuraHandledException('The file is empty.');
        }
        List<String> header = new List<String>();
        for (String h : table[0]) {
            header.add(h == null ? '' : h.trim());
        }
        List<String> headerErrors = validateHeader(type, header);
        if (!headerErrors.isEmpty()) {
            result.errors = headerErrors;
            result.ok = false;
            return result;
        }
        result.totalRows = table.size() - 1;
        if (result.totalRows == 0) {
            result.errors.add('The file has a header but no data rows.');
            result.ok = false;
            return result;
        }
        if (result.totalRows > MAX_ROWS) {
            result.errors.add('The file has ' + result.totalRows + ' rows. The limit is ' + MAX_ROWS + ' per upload.');
            result.ok = false;
            return result;
        }

        Schema.SObjectType sot = Schema.getGlobalDescribe().get(type.objectName);
        if (sot == null) {
            result.errors.add(type.objectName + ' is not available in this org.');
            result.ok = false;
            return result;
        }
        Map<String, Schema.SObjectField> fieldMap = sot.getDescribe().fields.getMap();

        List<ColPlan> plans = planColumns(type, header, fieldMap, result);
        if (!result.errors.isEmpty()) {
            result.ok = false;
            return result;
        }
        List<RowState> rows = readRows(table, plans, header.size(), result);

        resolveLookups(type, plans, rows, result);
        List<ColPlan> keyPlans = keyPlans(type, plans, result);
        matchExisting(type, keyPlans, rows, result);

        if (result.dryRun) {
            fillDryRun(rows, result);
        } else {
            write(type, sot, plans, rows, result);
        }
        result.ok = result.failed == 0;
        return result;
    }

    // ─── Header validation (mirrors the client-side check in the LWC) ───

    @TestVisible
    static List<String> validateHeader(UploadType type, List<String> header) {
        List<String> errors = new List<String>();
        Set<String> expected = new Set<String>();
        Map<String, String> expectedByLower = new Map<String, String>();
        for (String h : type.headers) {
            expected.add(h);
            expectedByLower.put(h.toLowerCase(), h);
        }
        Set<String> seen = new Set<String>();
        for (String h : header) {
            if (String.isBlank(h)) {
                errors.add('The header row has an empty column name.');
                continue;
            }
            if (!seen.add(h.toLowerCase())) {
                errors.add('Column "' + h + '" appears more than once.');
            }
            if (!expectedByLower.containsKey(h.toLowerCase())) {
                errors.add('Unexpected column "' + h + '". This does not look like a ' + type.label + ' file.');
            } else if (!expected.contains(h)) {
                errors.add('Column "' + h + '" must be written exactly as "' + expectedByLower.get(h.toLowerCase()) + '".');
            }
        }
        for (String part : type.keyColumns) {
            if (!hasKeyColumn(header, part)) {
                errors.add('Required key column "' + part + '" is missing.');
            }
        }
        return errors;
    }

    private static Boolean hasKeyColumn(List<String> header, String keyPart) {
        // CurrencyIsoCode is only a key part in a multi-currency org: it is skipped when the org has no such field.
        if (keyPart == 'CurrencyIsoCode') {
            return true;
        }
        String rel = keyPart.contains('.') ? keyPart.substringBefore('.') + '.' : null;
        for (String h : header) {
            if (h == keyPart || (rel != null && h.startsWith(rel))) {
                return true;
            }
        }
        return false;
    }

    // ─── Column planning ────────────────────────────────────────────────

    private static List<ColPlan> planColumns(UploadType type, List<String> header,
                                             Map<String, Schema.SObjectField> fieldMap, LoadResult result) {
        List<ColPlan> plans = new List<ColPlan>();
        Map<String, String> relToIdField = new Map<String, String>();
        for (Schema.SObjectField f : fieldMap.values()) {
            Schema.DescribeFieldResult d = f.getDescribe();
            String rel = d.getRelationshipName();
            if (rel != null && d.getReferenceTo().size() == 1) {
                relToIdField.put(rel.toLowerCase(), d.getName());
            }
        }
        Map<String, Schema.SObjectType> allObjects = Schema.getGlobalDescribe();
        for (Integer i = 0; i < header.size(); i++) {
            String h = header[i];
            if (h.startsWith('$$')) {
                continue;
            }
            ColPlan p = new ColPlan();
            p.header = h;
            p.index = i;
            if (h.contains('.')) {
                p.isLookup = true;
                p.relName = h.substringBefore('.');
                String rest = h.substringAfter('.');
                String idField = relToIdField.get(p.relName.toLowerCase());
                if (idField == null) {
                    result.warnings.add('Column "' + h + '" is skipped: ' + type.objectName + ' has no relationship "' + p.relName + '" in this org.');
                    continue;
                }
                p.fieldName = idField;
                p.dfr = fieldMap.get(idField.toLowerCase()).getDescribe();
                p.targetObject = p.dfr.getReferenceTo()[0].getDescribe().getName();
                Map<String, Schema.SObjectField> targetFields = allObjects.get(p.targetObject).getDescribe().fields.getMap();
                List<String> parts = rest.startsWith('$$') ? rest.substring(2).split('\\$') : new List<String>{ rest };
                Boolean ok = true;
                for (String part : parts) {
                    Schema.SObjectField tf = targetFields.get(part.toLowerCase());
                    if (tf == null) {
                        result.warnings.add('Column "' + h + '" is skipped: ' + p.targetObject + ' has no field "' + part + '" in this org.');
                        ok = false;
                        break;
                    }
                    Schema.DescribeFieldResult td = tf.getDescribe();
                    p.targetFields.add(td.getName());
                    p.targetDescribes.put(td.getName(), td);
                }
                if (!ok) {
                    continue;
                }
            } else {
                Schema.SObjectField f = fieldMap.get(h.toLowerCase());
                if (f == null) {
                    result.warnings.add('Column "' + h + '" is skipped: ' + type.objectName + ' has no such field in this org.');
                    continue;
                }
                p.fieldName = f.getDescribe().getName();
                p.dfr = f.getDescribe();
                if (!p.dfr.isCreateable() && !p.dfr.isUpdateable()) {
                    result.warnings.add('Column "' + h + '" is skipped: the field cannot be written.');
                    continue;
                }
            }
            plans.add(p);
        }
        return plans;
    }

    private static List<ColPlan> keyPlans(UploadType type, List<ColPlan> plans, LoadResult result) {
        List<ColPlan> out = new List<ColPlan>();
        for (String part : type.keyColumns) {
            ColPlan hit = null;
            for (ColPlan p : plans) {
                Boolean match = p.isLookup
                    ? (part.contains('.') && p.relName.equalsIgnoreCase(part.substringBefore('.')))
                    : (!part.contains('.') && p.header.equalsIgnoreCase(part));
                if (match) {
                    hit = p;
                    break;
                }
            }
            if (hit == null) {
                if (part != 'CurrencyIsoCode') {
                    result.warnings.add('Key column "' + part + '" is not usable in this org, so rows match on the remaining key columns.');
                }
                continue;
            }
            if (!out.contains(hit)) {
                out.add(hit);
            }
        }
        return out;
    }

    // ─── Reading rows ───────────────────────────────────────────────────

    private static List<RowState> readRows(List<List<String>> table, List<ColPlan> plans, Integer width, LoadResult result) {
        List<RowState> rows = new List<RowState>();
        for (Integer r = 1; r < table.size(); r++) {
            RowState rs = new RowState();
            rs.rowNumber = r + 1;           // spreadsheet row, header is row 1
            rs.cells = table[r];
            if (rs.cells.size() != width) {
                rs.error = 'Expected ' + width + ' columns but found ' + rs.cells.size() + '.';
            } else {
                for (ColPlan p : plans) {
                    String raw = rs.cells[p.index];
                    if (String.isBlank(raw) || p.isLookup) {
                        continue;
                    }
                    try {
                        rs.values.put(p.fieldName, convert(p.dfr, raw.trim()));
                    } catch (Exception e) {
                        rs.error = 'Invalid value "' + raw + '" for ' + p.header + '.';
                        break;
                    }
                }
            }
            rows.add(rs);
        }
        return rows;
    }

    private static Object convert(Schema.DescribeFieldResult dfr, String raw) {
        Schema.DisplayType t = dfr.getType();
        if (t == Schema.DisplayType.BOOLEAN) {
            if (raw.equalsIgnoreCase('true')) { return true; }
            if (raw.equalsIgnoreCase('false')) { return false; }
            throw new IllegalArgumentException('boolean');
        }
        if (t == Schema.DisplayType.INTEGER) {
            return Integer.valueOf(raw);
        }
        if (t == Schema.DisplayType.DOUBLE || t == Schema.DisplayType.CURRENCY || t == Schema.DisplayType.PERCENT) {
            return Decimal.valueOf(raw);
        }
        if (t == Schema.DisplayType.DATE) {
            return Date.valueOf(raw.left(10));
        }
        if (t == Schema.DisplayType.DATETIME) {
            try {
                return (Datetime) JSON.deserialize('"' + raw + '"', Datetime.class);
            } catch (Exception e) {
                return Datetime.valueOf(raw.replace('T', ' ').left(19));
            }
        }
        return raw;
    }

    // ─── Lookups ────────────────────────────────────────────────────────

    private static void resolveLookups(UploadType type, List<ColPlan> plans, List<RowState> rows, LoadResult result) {
        for (ColPlan p : plans) {
            if (!p.isLookup) {
                continue;
            }
            Set<String> firstValues = new Set<String>();
            for (RowState rs : rows) {
                if (rs.error != null) { continue; }
                String raw = rs.cells[p.index];
                if (String.isNotBlank(raw)) {
                    firstValues.add(raw.trim().split(';', -1)[0]);
                }
            }
            if (firstValues.isEmpty()) {
                continue;
            }
            Map<String, Id> found = queryLookup(p, firstValues);
            Set<String> inFile = p.targetObject == type.objectName ? keysInFile(p, plans, rows) : new Set<String>();
            for (RowState rs : rows) {
                if (rs.error != null) { continue; }
                String raw = rs.cells[p.index];
                if (String.isBlank(raw)) { continue; }
                String key = normalizeKey(p, raw.trim());
                if (found.containsKey(key)) {
                    rs.lookupIds.put(p.index, found.get(key));
                } else if (inFile.contains(key)) {
                    rs.deferred.put(p.index, raw.trim());    // a parent created by this same file
                } else {
                    rs.error = 'No ' + p.targetObject + ' found for ' + p.header + ' = "' + raw.trim() + '".';
                }
            }
        }
    }

    private static Map<String, Id> queryLookup(ColPlan p, Set<String> firstValues) {
        String first = p.targetFields[0];
        Schema.DisplayType ft = p.targetDescribes.get(first).getType();
        Boolean stringy = isStringy(ft);
        String soql = 'SELECT Id, ' + String.join(p.targetFields, ', ') + ' FROM ' + p.targetObject
            + (stringy ? ' WHERE ' + first + ' IN :vals' : '') + ' LIMIT 50000';
        List<SObject> recs = Database.queryWithBinds(soql, new Map<String, Object>{ 'vals' => firstValues }, AccessLevel.USER_MODE);
        Map<String, Id> out = new Map<String, Id>();
        for (SObject rec : recs) {
            List<String> parts = new List<String>();
            for (String f : p.targetFields) {
                parts.add(rec.get(f) == null ? '' : String.valueOf(rec.get(f)));
            }
            String key = String.join(parts, ';');
            if (!out.containsKey(key)) {
                out.put(key, rec.Id);
            }
        }
        return out;
    }

    private static Boolean isStringy(Schema.DisplayType t) {
        return t == Schema.DisplayType.STRING || t == Schema.DisplayType.PICKLIST || t == Schema.DisplayType.EMAIL
            || t == Schema.DisplayType.URL || t == Schema.DisplayType.PHONE;
    }

    private static String normalizeKey(ColPlan p, String raw) {
        List<String> parts = raw.split(';', -1);
        for (Integer i = 0; i < parts.size() && i < p.targetFields.size(); i++) {
            if (p.targetDescribes.get(p.targetFields[i]).getType() == Schema.DisplayType.BOOLEAN) {
                parts[i] = parts[i].toLowerCase();
            }
        }
        return String.join(parts, ';');
    }

    // Values this file itself creates for the lookup's target fields (self-references such as a parent category).
    private static Set<String> keysInFile(ColPlan lookup, List<ColPlan> plans, List<RowState> rows) {
        Set<String> keys = new Set<String>();
        List<ColPlan> cols = new List<ColPlan>();
        for (String f : lookup.targetFields) {
            ColPlan hit = null;
            for (ColPlan p : plans) {
                if (!p.isLookup && p.fieldName == f) { hit = p; break; }
            }
            if (hit == null) { return keys; }
            cols.add(hit);
        }
        for (RowState rs : rows) {
            List<String> parts = new List<String>();
            for (ColPlan c : cols) {
                parts.add(rs.cells.size() > c.index && rs.cells[c.index] != null ? rs.cells[c.index].trim() : '');
            }
            keys.add(String.join(parts, ';'));
        }
        return keys;
    }

    // ─── Matching existing records ──────────────────────────────────────

    private static String rowKey(List<ColPlan> keyPlans, RowState rs) {
        List<String> parts = new List<String>();
        for (ColPlan p : keyPlans) {
            if (p.isLookup) {
                Id v = rs.lookupIds.get(p.index);
                parts.add(v == null ? '' : String.valueOf(v));
            } else {
                Object v = rs.values.get(p.fieldName);
                parts.add(v == null ? '' : String.valueOf(v));
            }
        }
        return String.join(parts, '|');
    }

    private static void matchExisting(UploadType type, List<ColPlan> keyPlans, List<RowState> rows, LoadResult result) {
        if (keyPlans.isEmpty()) {
            for (RowState rs : rows) {
                if (rs.error == null) { rs.error = 'This file has no usable key column, so existing records cannot be matched.'; }
            }
            return;
        }
        // Filter the query on the first key column that every row fills; otherwise read the object (capped).
        ColPlan filter = null;
        for (ColPlan p : keyPlans) {
            Boolean full = p.isLookup || isStringy(p.dfr.getType());
            for (RowState rs : rows) {
                if (!full) { break; }
                if (rs.error != null) { continue; }
                Boolean has = p.isLookup ? rs.lookupIds.containsKey(p.index) : rs.values.containsKey(p.fieldName);
                if (!has) { full = false; break; }
            }
            if (full) { filter = p; break; }
        }
        List<String> cols = new List<String>{ 'Id' };
        for (ColPlan p : keyPlans) { cols.add(p.fieldName); }
        String soql = 'SELECT ' + String.join(cols, ', ') + ' FROM ' + type.objectName;
        Map<String, Object> binds = new Map<String, Object>();
        if (filter != null) {
            Set<Id> ids = new Set<Id>();
            Set<String> strs = new Set<String>();
            for (RowState rs : rows) {
                if (rs.error != null) { continue; }
                if (filter.isLookup) { ids.add(rs.lookupIds.get(filter.index)); }
                else { strs.add(String.valueOf(rs.values.get(filter.fieldName))); }
            }
            if (ids.isEmpty() && strs.isEmpty()) { return; }
            soql += ' WHERE ' + filter.fieldName + ' IN :vals';
            binds.put('vals', filter.isLookup ? (Object) ids : (Object) strs);
        }
        soql += ' LIMIT 50000';
        Map<String, Id> existing = new Map<String, Id>();
        for (SObject rec : Database.queryWithBinds(soql, binds, AccessLevel.USER_MODE)) {
            List<String> parts = new List<String>();
            for (ColPlan p : keyPlans) {
                Object v = rec.get(p.fieldName);
                parts.add(v == null ? '' : String.valueOf(v));
            }
            String k = String.join(parts, '|');
            if (!existing.containsKey(k)) { existing.put(k, rec.Id); }
        }
        Set<String> seen = new Set<String>();
        for (RowState rs : rows) {
            if (rs.error != null) { continue; }
            String k = rowKey(keyPlans, rs);
            if (!seen.add(k)) {
                rs.error = 'Duplicate of an earlier row with the same key.';
                continue;
            }
            rs.existingId = existing.get(k);
        }
    }

    // ─── Dry run and write ──────────────────────────────────────────────

    private static void fillDryRun(List<RowState> rows, LoadResult result) {
        for (RowState rs : rows) {
            RowResult rr = newRow(rs);
            if (rs.error != null) {
                rr.action = ACTION_ERROR; rr.message = rs.error; result.failed++;
            } else if (rs.existingId != null) {
                rr.action = ACTION_UPDATE; rr.recordId = rs.existingId; result.updated++;
            } else {
                rr.action = ACTION_CREATE; result.created++;
            }
            result.rows.add(rr);
        }
    }

    private static void write(UploadType type, Schema.SObjectType sot, List<ColPlan> plans, List<RowState> rows, LoadResult result) {
        List<SObject> inserts = new List<SObject>();
        List<RowState> insertRows = new List<RowState>();
        List<SObject> updates = new List<SObject>();
        List<RowState> updateRows = new List<RowState>();
        for (RowState rs : rows) {
            if (rs.error != null) { continue; }
            SObject rec = rs.existingId == null ? sot.newSObject() : sot.newSObject(rs.existingId);
            for (String f : rs.values.keySet()) {
                rec.put(f, rs.values.get(f));
            }
            for (ColPlan p : plans) {
                if (p.isLookup && rs.lookupIds.containsKey(p.index)) {
                    rec.put(p.fieldName, rs.lookupIds.get(p.index));
                }
            }
            if (rs.existingId == null) { inserts.add(rec); insertRows.add(rs); }
            else { updates.add(rec); updateRows.add(rs); }
        }
        Map<Integer, Boolean> inserted = new Map<Integer, Boolean>();   // row number -> true when created
        if (!inserts.isEmpty()) {
            List<Database.SaveResult> res = Database.insert(inserts, false, AccessLevel.USER_MODE);
            for (Integer i = 0; i < res.size(); i++) {
                RowState rs = insertRows[i];
                if (res[i].isSuccess()) { rs.savedId = res[i].getId(); inserted.put(rs.rowNumber, true); }
                else { rs.error = firstError(res[i].getErrors()); }
            }
        }
        if (!updates.isEmpty()) {
            List<Database.SaveResult> res = Database.update(updates, false, AccessLevel.USER_MODE);
            for (Integer i = 0; i < res.size(); i++) {
                RowState rs = updateRows[i];
                if (res[i].isSuccess()) { rs.savedId = rs.existingId; inserted.put(rs.rowNumber, false); }
                else { rs.error = firstError(res[i].getErrors()); }
            }
        }
        writeDeferred(type, sot, plans, rows);
        for (RowState rs : rows) {
            RowResult rr = newRow(rs);
            if (rs.error != null) {
                rr.action = ACTION_ERROR; rr.message = rs.error; result.failed++;
            } else if (inserted.get(rs.rowNumber) == true) {
                rr.action = ACTION_CREATE; rr.recordId = rs.savedId; result.created++;
            } else {
                rr.action = ACTION_UPDATE; rr.recordId = rs.savedId; result.updated++;
            }
            result.rows.add(rr);
        }
    }

    // Second pass: parents created by this same file (self-references) can only be linked once they exist.
    private static void writeDeferred(UploadType type, Schema.SObjectType sot, List<ColPlan> plans, List<RowState> rows) {
        for (ColPlan p : plans) {
            if (!p.isLookup) { continue; }
            Set<String> firstValues = new Set<String>();
            for (RowState rs : rows) {
                if (rs.error == null && rs.deferred.containsKey(p.index)) {
                    firstValues.add(rs.deferred.get(p.index).split(';', -1)[0]);
                }
            }
            if (firstValues.isEmpty()) { continue; }
            Map<String, Id> found = queryLookup(p, firstValues);
            List<SObject> fix = new List<SObject>();
            List<RowState> fixRows = new List<RowState>();
            for (RowState rs : rows) {
                if (rs.error != null || !rs.deferred.containsKey(p.index)) { continue; }
                Id parent = found.get(normalizeKey(p, rs.deferred.get(p.index)));
                if (parent == null) {
                    rs.error = 'Saved, but the parent for ' + p.header + ' = "' + rs.deferred.get(p.index) + '" was not found afterwards.';
                    continue;
                }
                SObject rec = sot.newSObject(rs.savedId);
                rec.put(p.fieldName, parent);
                fix.add(rec);
                fixRows.add(rs);
            }
            if (fix.isEmpty()) { continue; }
            List<Database.SaveResult> res = Database.update(fix, false, AccessLevel.USER_MODE);
            for (Integer i = 0; i < res.size(); i++) {
                if (!res[i].isSuccess()) {
                    fixRows[i].error = 'Saved, but linking ' + p.header + ' failed: ' + firstError(res[i].getErrors());
                }
            }
        }
    }

    private static RowResult newRow(RowState rs) {
        RowResult rr = new RowResult();
        rr.rowNumber = rs.rowNumber;
        return rr;
    }

    private static String firstError(List<Database.Error> errs) {
        return errs.isEmpty() ? 'Save failed.' : errs[0].getMessage();
    }

    // ─── CSV parsing ────────────────────────────────────────────────────

    /** RFC 4180 subset: quoted fields, doubled quotes, commas and line breaks inside quotes, CRLF or LF, optional BOM. */
    @TestVisible
    static List<List<String>> parseCsv(String text) {
        List<List<String>> rows = new List<List<String>>();
        if (String.isBlank(text)) {
            return rows;
        }
        List<Integer> chars = text.getChars();
        Integer start = (chars.size() > 0 && chars[0] == 65279) ? 1 : 0;
        List<String> row = new List<String>();
        List<Integer> buf = new List<Integer>();
        Boolean inQuotes = false;
        Boolean quoted = false;
        for (Integer i = start; i < chars.size(); i++) {
            Integer c = chars[i];
            if (inQuotes) {
                if (c == 34) {
                    if (i + 1 < chars.size() && chars[i + 1] == 34) { buf.add(34); i++; }
                    else { inQuotes = false; }
                } else {
                    buf.add(c);
                }
            } else if (c == 34 && buf.isEmpty()) {
                inQuotes = true;
                quoted = true;
            } else if (c == 44) {
                row.add(String.fromCharArray(buf)); buf.clear(); quoted = false;
            } else if (c == 10 || c == 13) {
                if (c == 13 && i + 1 < chars.size() && chars[i + 1] == 10) { i++; }
                row.add(String.fromCharArray(buf)); buf.clear();
                if (!(row.size() == 1 && String.isEmpty(row[0]) && !quoted)) { rows.add(row); }
                row = new List<String>(); quoted = false;
            } else {
                buf.add(c);
            }
        }
        if (!buf.isEmpty() || !row.isEmpty()) {
            row.add(String.fromCharArray(buf));
            rows.add(row);
        }
        return rows;
    }

    // ─── Helpers ────────────────────────────────────────────────────────

    private static UploadType findType(String typeKey) {
        for (UploadType t : getUploadTypes()) {
            if (t.key == typeKey) { return t; }
        }
        return null;
    }

    private class TypeSorter implements System.Comparator<UploadType> {
        public Integer compare(UploadType a, UploadType b) {
            return a.sequence - b.sequence;
        }
    }
}
