import { parseCsv, validateFile, buildTemplate, headerProblems, MAX_ROWS } from '../csvTools';

const PRODUCT = {
    key: 'Product2',
    label: 'Products',
    fileName: 'Product2.csv',
    keyColumns: ['StockKeepingUnit'],
    headers: ['BasedOn.Code', 'Name', 'StockKeepingUnit', 'IsActive']
};
const PBE = {
    key: 'PricebookEntry',
    label: 'Price book entries',
    fileName: 'PricebookEntry.csv',
    keyColumns: ['Product2.StockKeepingUnit', 'ProductSellingModel.Name', 'CurrencyIsoCode'],
    headers: [
        '$$Product2.StockKeepingUnit$ProductSellingModel.Name',
        'CurrencyIsoCode',
        'Product2.StockKeepingUnit',
        'ProductSellingModel.$$Name$SellingModelType',
        'UnitPrice'
    ]
};
const TYPES = [PRODUCT, PBE];

const file = (name, text) => ({ name, size: text.length, text });

describe('parseCsv', () => {
    it('handles quotes, doubled quotes, embedded line breaks, CRLF and a BOM', () => {
        const rows = parseCsv('﻿a,b,c\r\n"x, y","say ""hi""","l1\nl2"\r\n\r\nlast,,end');
        expect(rows).toEqual([
            ['a', 'b', 'c'],
            ['x, y', 'say "hi"', 'l1\nl2'],
            ['last', '', 'end']
        ]);
    });

    it('returns no rows for empty input', () => {
        expect(parseCsv('')).toEqual([]);
        expect(parseCsv(undefined)).toEqual([]);
    });
});

describe('buildTemplate', () => {
    it('lists the columns a user supplies and drops SFDMU $$ key columns', () => {
        expect(buildTemplate(PBE)).toBe(
            'CurrencyIsoCode,Product2.StockKeepingUnit,ProductSellingModel.$$Name$SellingModelType,UnitPrice\n'
        );
    });
});

describe('headerProblems', () => {
    it('accepts a header with the key column and a subset of columns', () => {
        expect(headerProblems(PRODUCT, ['Name', 'StockKeepingUnit'])).toEqual([]);
    });

    it('requires the key column, rejects unknown, duplicate and mis-cased columns', () => {
        const problems = headerProblems(PRODUCT, ['name', 'Name', 'Colour']).join(' | ');
        expect(problems).toContain('must be written exactly as "Name"');
        expect(problems).toContain('appears more than once');
        expect(problems).toContain('Unexpected column "Colour"');
        expect(problems).toContain('Required key column "StockKeepingUnit" is missing');
    });

    it('treats a composite lookup column as satisfying its relationship key and does not require CurrencyIsoCode', () => {
        expect(headerProblems(PBE, ['Product2.StockKeepingUnit', 'ProductSellingModel.$$Name$SellingModelType', 'UnitPrice'])).toEqual([]);
    });
});

describe('validateFile', () => {
    const good = 'Name,StockKeepingUnit,IsActive\nLaptop,L-1,true\nMouse,M-1,true';

    it('passes a well-formed file of the right type', () => {
        const r = validateFile(file('Product2.csv', good), PRODUCT, TYPES);
        expect(r.passed).toBe(true);
        expect(r.rows).toHaveLength(2);
        expect(r.checks.every((c) => c.passed)).toBe(true);
    });

    it('fails a file that is not .csv', () => {
        const r = validateFile(file('Product2.xlsx', good), PRODUCT, TYPES);
        expect(r.passed).toBe(false);
        expect(r.checks.find((c) => c.id === 'ext').passed).toBe(false);
    });

    it('fails a file over the size limit and an empty file', () => {
        const big = { name: 'Product2.csv', size: 3000000, text: good };
        expect(validateFile(big, PRODUCT, TYPES).checks.find((c) => c.id === 'size').passed).toBe(false);
        const empty = validateFile({ name: 'Product2.csv', size: 0, text: '' }, PRODUCT, TYPES);
        expect(empty.passed).toBe(false);
    });

    it('fails a header with no data rows', () => {
        const r = validateFile(file('Product2.csv', 'Name,StockKeepingUnit\n'), PRODUCT, TYPES);
        expect(r.checks.find((c) => c.id === 'rows').passed).toBe(false);
    });

    it('fails a file with more rows than the limit', () => {
        const lines = ['Name,StockKeepingUnit'];
        for (let i = 0; i <= MAX_ROWS; i++) {
            lines.push('P' + i + ',S' + i);
        }
        const r = validateFile(file('Product2.csv', lines.join('\n')), PRODUCT, TYPES);
        expect(r.checks.find((c) => c.id === 'count').passed).toBe(false);
    });

    it('names the type a mismatched file belongs to', () => {
        const priceFile = 'Product2.StockKeepingUnit,ProductSellingModel.$$Name$SellingModelType,UnitPrice\nL-1,One Time;OneTime,10';
        const r = validateFile(file('prices.csv', priceFile), PRODUCT, TYPES);
        expect(r.passed).toBe(false);
        expect(r.checks.find((c) => c.id === 'columns').passed).toBe(false);
        expect(r.suggestion).toContain('Price book entries');
    });

    it('falls back to the file name when no type matches the header', () => {
        const r = validateFile(file('PricebookEntry.csv', 'Foo,Bar\n1,2'), PRODUCT, TYPES);
        expect(r.suggestion).toContain('Price book entries');
    });

    it('flags rows whose column count differs from the header', () => {
        const r = validateFile(file('Product2.csv', 'Name,StockKeepingUnit\nLaptop,L-1\nBroken'), PRODUCT, TYPES);
        const shape = r.checks.find((c) => c.id === 'shape');
        expect(shape.passed).toBe(false);
        expect(shape.detail).toContain('row 3');
    });
});
