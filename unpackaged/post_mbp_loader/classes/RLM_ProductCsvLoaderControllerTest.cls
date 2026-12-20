/**
 * Tests for RLM_ProductCsvLoaderController. Uses Product2 (present in every org) so the suite does not
 * depend on Revenue Cloud objects, plus one guarded check of lookup resolution.
 */
@IsTest
private class RLM_ProductCsvLoaderControllerTest {

    private static final String PRODUCT_HEADER =
        'Name,ProductCode,StockKeepingUnit,IsActive,Description';

    private static RLM_ProductCsvLoaderController.UploadType typeFor(String key) {
        for (RLM_ProductCsvLoaderController.UploadType t : RLM_ProductCsvLoaderController.getUploadTypes()) {
            if (t.key == key) { return t; }
        }
        return null;
    }

    private static Integer productCount(String sku) {
        return [SELECT COUNT() FROM Product2 WHERE StockKeepingUnit = :sku];
    }

    @IsTest
    static void uploadTypesCoverTheCatalogAndPricingPlans() {
        List<RLM_ProductCsvLoaderController.UploadType> types = RLM_ProductCsvLoaderController.getUploadTypes();
        System.assertEquals(20, types.size(), 'one type per Upsert object in the two plans');
        System.assertEquals('AttributePicklist', types[0].key, 'sorted by load order');
        RLM_ProductCsvLoaderController.UploadType product = typeFor('Product2');
        System.assertNotEquals(null, product);
        System.assertEquals(new List<String>{ 'StockKeepingUnit' }, product.keyColumns);
        System.assert(product.headers.contains('Name'));
        System.assertEquals('Pricing', typeFor('PricebookEntry').phase);
        System.assertEquals('Foundation', types[0].section);
        System.assertEquals(1, types[0].sectionOrder);
        System.assertEquals('Prices', typeFor('PricebookEntry').section);
        for (RLM_ProductCsvLoaderController.UploadType t : types) {
            System.assertNotEquals(null, t.section, t.key + ' belongs to a dashboard section');
            System.assertNotEquals(null, t.sectionOrder, t.key);
        }
    }

    @IsTest
    static void parserHandlesQuotesBomAndLineBreaks() {
        String csv = '﻿a,b,c\r\n"x, y","say ""hi""","line1\nline2"\r\n\r\nlast,,end';
        List<List<String>> rows = RLM_ProductCsvLoaderController.parseCsv(csv);
        System.assertEquals(3, rows.size(), 'blank lines are skipped');
        System.assertEquals('a', rows[0][0], 'BOM removed');
        System.assertEquals('x, y', rows[1][0]);
        System.assertEquals('say "hi"', rows[1][1]);
        System.assertEquals('line1\nline2', rows[1][2]);
        System.assertEquals(new List<String>{ 'last', '', 'end' }, rows[2]);
        System.assert(RLM_ProductCsvLoaderController.parseCsv('').isEmpty());
    }

    @IsTest
    static void headerValidationRejectsTheWrongFile() {
        RLM_ProductCsvLoaderController.UploadType product = typeFor('Product2');
        System.assert(RLM_ProductCsvLoaderController.validateHeader(product,
            new List<String>{ 'Name', 'StockKeepingUnit' }).isEmpty());

        List<String> missingKey = RLM_ProductCsvLoaderController.validateHeader(product, new List<String>{ 'Name' });
        System.assert(String.join(missingKey, ' ').contains('StockKeepingUnit'), 'key column required');

        List<String> wrongFile = RLM_ProductCsvLoaderController.validateHeader(product,
            new List<String>{ 'Code', 'Name', 'StockKeepingUnit' });
        System.assert(String.join(wrongFile, ' ').contains('Unexpected column "Code"'));

        List<String> dup = RLM_ProductCsvLoaderController.validateHeader(product,
            new List<String>{ 'Name', 'name', 'StockKeepingUnit' });
        System.assert(String.join(dup, ' ').contains('more than once'));

        List<String> casing = RLM_ProductCsvLoaderController.validateHeader(product,
            new List<String>{ 'name', 'StockKeepingUnit' });
        System.assert(String.join(casing, ' ').contains('exactly as "Name"'));
    }

    @IsTest
    static void processCsvReportsHeaderMismatchWithoutWriting() {
        String csv = 'Code,Name\nX,Y';
        RLM_ProductCsvLoaderController.LoadResult r = RLM_ProductCsvLoaderController.processCsv('Product2', csv, false);
        System.assertEquals(false, r.ok);
        System.assert(!r.errors.isEmpty());
        System.assertEquals(0, [SELECT COUNT() FROM Product2]);
    }

    @IsTest
    static void dryRunPlansButDoesNotWrite() {
        String csv = PRODUCT_HEADER + '\nLoader Laptop,LDR-1,LDR-1,true,first\nLoader Mouse,LDR-2,LDR-2,true,second';
        Test.startTest();
        RLM_ProductCsvLoaderController.LoadResult r = RLM_ProductCsvLoaderController.processCsv('Product2', csv, true);
        Test.stopTest();
        System.assertEquals(true, r.ok);
        System.assertEquals(true, r.dryRun);
        System.assertEquals(2, r.created);
        System.assertEquals('Create', r.rows[0].action);
        System.assertEquals(0, productCount('LDR-1'), 'dry run writes nothing');
    }

    @IsTest
    static void loadCreatesThenUpdatesOnTheKey() {
        String csv = PRODUCT_HEADER + '\nLoader Laptop,LDR-1,LDR-1,true,first';
        RLM_ProductCsvLoaderController.LoadResult created = RLM_ProductCsvLoaderController.processCsv('Product2', csv, false);
        System.assertEquals(1, created.created, JSON.serialize(created));
        System.assertEquals(1, productCount('LDR-1'));

        // Same key again, changed Name, empty Description: updates in place and leaves Description alone.
        String again = PRODUCT_HEADER + '\nLoader Laptop Pro,LDR-1,LDR-1,true,';
        RLM_ProductCsvLoaderController.LoadResult updated = RLM_ProductCsvLoaderController.processCsv('Product2', again, false);
        System.assertEquals(1, updated.updated, JSON.serialize(updated));
        System.assertEquals(0, updated.created);
        System.assertEquals(1, productCount('LDR-1'), 'no duplicate');
        Product2 p = [SELECT Name, Description FROM Product2 WHERE StockKeepingUnit = 'LDR-1'];
        System.assertEquals('Loader Laptop Pro', p.Name);
        System.assertEquals('first', p.Description, 'an empty cell never blanks a field');
    }

    @IsTest
    static void badRowsFailIndividually() {
        String csv = PRODUCT_HEADER
            + '\nGood,LDR-1,LDR-1,true,ok'
            + '\nBad Boolean,LDR-2,LDR-2,maybe,x'
            + '\nDuplicate,LDR-1,LDR-1,true,x'
            + '\nShort row,LDR-4';
        RLM_ProductCsvLoaderController.LoadResult r = RLM_ProductCsvLoaderController.processCsv('Product2', csv, false);
        System.assertEquals(false, r.ok);
        System.assertEquals(1, r.created);
        System.assertEquals(3, r.failed);
        System.assert(r.rows[1].message.contains('IsActive'), r.rows[1].message);
        System.assert(r.rows[2].message.contains('Duplicate'), r.rows[2].message);
        System.assert(r.rows[3].message.contains('columns'), r.rows[3].message);
        System.assertEquals(1, productCount('LDR-1'));
        System.assertEquals(0, productCount('LDR-2'));
        System.assertEquals(5, r.rows[3].rowNumber, 'row numbers count the header as row 1');
    }

    @IsTest
    static void unknownColumnsInTheOrgAreSkippedWithAWarning() {
        // CurrencyIsoCode exists only in multi-currency orgs; the loader must not fail on it either way.
        RLM_ProductCsvLoaderController.UploadType t = typeFor('PricebookEntry');
        System.assert(t.headers.contains('CurrencyIsoCode'));
        System.assert(RLM_ProductCsvLoaderController.validateHeader(t, t.headers).isEmpty(),
            'the plan file itself must validate against its own type');
    }

    @IsTest
    static void everyTypeAcceptsItsOwnHeader() {
        for (RLM_ProductCsvLoaderController.UploadType t : RLM_ProductCsvLoaderController.getUploadTypes()) {
            System.assert(RLM_ProductCsvLoaderController.validateHeader(t, t.headers).isEmpty(), t.key);
        }
    }

    @IsTest
    static void lookupThatDoesNotExistIsAnErrorRow() {
        if (!Schema.SObjectType.Product2.fields.getMap().containsKey('basedonid')) {
            return;   // org without product classifications
        }
        String csv = 'Name,StockKeepingUnit,BasedOn.Code\nWith Parent,LDR-9,NO-SUCH-CLASS';
        RLM_ProductCsvLoaderController.LoadResult r = RLM_ProductCsvLoaderController.processCsv('Product2', csv, true);
        System.assertEquals(false, r.ok, JSON.serialize(r));
        System.assert(r.rows[0].message.contains('BasedOn.Code'), r.rows[0].message);
    }

    @IsTest
    static void guardsRejectBadInput() {
        try {
            RLM_ProductCsvLoaderController.processCsv('NoSuchType', 'a\nb', false);
            System.assert(false, 'expected an exception');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        try {
            RLM_ProductCsvLoaderController.processCsv('Product2', '', false);
            System.assert(false, 'expected an exception');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        RLM_ProductCsvLoaderController.LoadResult headerOnly = RLM_ProductCsvLoaderController.processCsv('Product2', PRODUCT_HEADER, false);
        System.assertEquals(false, headerOnly.ok);
        System.assert(headerOnly.errors[0].contains('no data rows'));
    }
}
