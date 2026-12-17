import { createElement } from 'lwc';
import RlmProductCsvLoader from 'c/rlmProductCsvLoader';
import getUploadTypes from '@salesforce/apex/RLM_ProductCsvLoaderController.getUploadTypes';
import processCsv from '@salesforce/apex/RLM_ProductCsvLoaderController.processCsv';

jest.mock(
    '@salesforce/apex/RLM_ProductCsvLoaderController.getUploadTypes',
    () => {
        const { createApexTestWireAdapter: adapter } = jest.requireActual('@salesforce/sfdx-lwc-jest');
        return { default: adapter(jest.fn()) };
    },
    { virtual: true }
);
jest.mock('@salesforce/apex/RLM_ProductCsvLoaderController.processCsv', () => ({ default: jest.fn() }), { virtual: true });

const TYPES = [
    {
        key: 'Product2',
        label: 'Products',
        objectName: 'Product2',
        phase: 'Catalog',
        fileName: 'Product2.csv',
        sequence: 1,
        keyColumns: ['StockKeepingUnit'],
        headers: ['Name', 'StockKeepingUnit', 'IsActive']
    },
    {
        key: 'ProductCategory',
        label: 'Product categories',
        objectName: 'ProductCategory',
        phase: 'Catalog',
        fileName: 'ProductCategory.csv',
        sequence: 2,
        keyColumns: ['Code'],
        headers: ['Code', 'Name']
    }
];

const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

async function mount() {
    const element = createElement('c-rlm-product-csv-loader', {
        is: RlmProductCsvLoader
    });
    document.body.appendChild(element);
    getUploadTypes.emit(TYPES);
    await flush();
    return element;
}

async function chooseType(element, key) {
    element.shadowRoot.querySelector('lightning-combobox').dispatchEvent(new CustomEvent('change', { detail: { value: key } }));
    await flush();
}

async function chooseFile(element, name, text) {
    const input = element.shadowRoot.querySelector('lightning-input[data-id="file"]');
    const f = new File([text], name, { type: 'text/csv' });
    Object.defineProperty(input, 'files', { value: [f], configurable: true });
    input.dispatchEvent(new CustomEvent('change'));
    await flush();
    await flush();
}

const buttons = (element) => Array.from(element.shadowRoot.querySelectorAll('lightning-button'));
const button = (element, label) => buttons(element).find((b) => b.label === label);

describe('c-rlm-product-csv-loader', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('offers one option per upload type, in load order, and blocks the file until a type is chosen', async () => {
        const element = await mount();
        const combo = element.shadowRoot.querySelector('lightning-combobox');
        expect(combo.options.map((o) => o.label)).toEqual(['1. Products (Catalog)', '2. Product categories (Catalog)']);
        expect(element.shadowRoot.querySelector('lightning-input[data-id="file"]').disabled).toBe(true);
        expect(button(element, 'Check with Salesforce').disabled).toBe(true);
        expect(button(element, 'Load records').disabled).toBe(true);
    });

    it('shows the expected columns and marks the key column once a type is chosen', async () => {
        const element = await mount();
        await chooseType(element, 'Product2');
        const pills = Array.from(element.shadowRoot.querySelectorAll('.column-pill')).map((li) =>
            li.textContent.replace(/\s+/g, ' ').trim()
        );
        expect(pills).toEqual(['Name', 'StockKeepingUnit *', 'IsActive']);
        expect(element.shadowRoot.querySelector('lightning-input[data-id="file"]').disabled).toBe(false);
    });

    it('rejects a file that does not match the chosen type, names the right type, and never calls Apex', async () => {
        const element = await mount();
        await chooseType(element, 'Product2');
        await chooseFile(element, 'cats.csv', 'Code,Name\nC1,Computers');
        const text = element.shadowRoot.textContent;
        expect(text).toContain('does not match the chosen type');
        expect(text).toContain('This file matches "Product categories"');
        expect(button(element, 'Check with Salesforce').disabled).toBe(true);
        expect(processCsv).not.toHaveBeenCalled();
    });

    it('accepts a matching file, shows a preview, then dry-runs and loads in order', async () => {
        processCsv
            .mockResolvedValueOnce({
                ok: true,
                dryRun: true,
                created: 2,
                updated: 0,
                failed: 0,
                errors: [],
                warnings: [],
                rows: [
                    { rowNumber: 2, action: 'Create' },
                    { rowNumber: 3, action: 'Create' }
                ]
            })
            .mockResolvedValueOnce({
                ok: true,
                dryRun: false,
                created: 2,
                updated: 0,
                failed: 0,
                errors: [],
                warnings: [],
                rows: [
                    { rowNumber: 2, action: 'Create', recordId: '01t000000000001' },
                    { rowNumber: 3, action: 'Create', recordId: '01t000000000002' }
                ]
            });
        const element = await mount();
        await chooseType(element, 'Product2');
        await chooseFile(element, 'Product2.csv', 'Name,StockKeepingUnit,IsActive\nLaptop,L-1,true\nMouse,M-1,true');

        expect(element.shadowRoot.querySelector('lightning-datatable')).not.toBeNull();
        expect(button(element, 'Check with Salesforce').disabled).toBe(false);
        expect(button(element, 'Load records').disabled).toBe(true);

        button(element, 'Check with Salesforce').click();
        await flush();
        expect(processCsv).toHaveBeenLastCalledWith(expect.objectContaining({ typeKey: 'Product2', dryRun: true }));
        expect(button(element, 'Load records').disabled).toBe(false);
        expect(element.shadowRoot.textContent).toContain('nothing saved yet');

        button(element, 'Load records').click();
        await flush();
        expect(processCsv).toHaveBeenLastCalledWith(expect.objectContaining({ typeKey: 'Product2', dryRun: false }));
        expect(processCsv).toHaveBeenCalledTimes(2);
        expect(element.shadowRoot.textContent).toContain('Load result');
        expect(button(element, 'Load records').disabled).toBe(true);
    });

    it('keeps Load disabled when the dry run reports errors and lets the user see only the error rows', async () => {
        processCsv.mockResolvedValueOnce({
            ok: false,
            dryRun: true,
            created: 1,
            updated: 0,
            failed: 1,
            errors: [],
            warnings: ['Column "X" is skipped.'],
            rows: [
                { rowNumber: 2, action: 'Create' },
                { rowNumber: 3, action: 'Error', message: 'No Product found' }
            ]
        });
        const element = await mount();
        await chooseType(element, 'Product2');
        await chooseFile(element, 'Product2.csv', 'Name,StockKeepingUnit\nA,1\nB,2');
        button(element, 'Check with Salesforce').click();
        await flush();
        expect(button(element, 'Load records').disabled).toBe(true);
        expect(element.shadowRoot.textContent).toContain('Column "X" is skipped.');
        const table = () => element.shadowRoot.querySelector('.result-table lightning-datatable');
        expect(table().data).toHaveLength(2);
        const errorsOnly = element.shadowRoot.querySelector('lightning-input[data-id="errorsOnly"]');
        errorsOnly.checked = true;
        errorsOnly.dispatchEvent(new CustomEvent('change'));
        await flush();
        expect(table().data).toHaveLength(1);
    });

    it('changing the type clears the file and any result', async () => {
        const element = await mount();
        await chooseType(element, 'Product2');
        await chooseFile(element, 'Product2.csv', 'Name,StockKeepingUnit\nA,1');
        expect(element.shadowRoot.textContent).toContain('Checks on Product2.csv');
        await chooseType(element, 'ProductCategory');
        expect(element.shadowRoot.textContent).not.toContain('Checks on');
    });

    it('does not leak raw errors to the user when Apex fails', async () => {
        const spy = jest.spyOn(console, 'error').mockImplementation(() => {});
        processCsv.mockRejectedValueOnce({
            body: { message: 'The file is empty.' }
        });
        const element = await mount();
        await chooseType(element, 'Product2');
        await chooseFile(element, 'Product2.csv', 'Name,StockKeepingUnit\nA,1');
        button(element, 'Check with Salesforce').click();
        await flush();
        expect(spy).toHaveBeenCalled();
        spy.mockRestore();
        expect(button(element, 'Load records').disabled).toBe(true);
    });

    it('shows a short message when the upload types cannot be loaded', async () => {
        const spy = jest.spyOn(console, 'error').mockImplementation(() => {});
        const element = createElement('c-rlm-product-csv-loader', {
            is: RlmProductCsvLoader
        });
        document.body.appendChild(element);
        getUploadTypes.error();
        await flush();
        expect(element.shadowRoot.querySelector('[role="alert"]').textContent).toContain('could not be loaded');
        spy.mockRestore();
    });
});
