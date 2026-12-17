import { createElement } from 'lwc';
import RlmProductCsvUploader from 'c/rlmProductCsvUploader';
import processCsv from '@salesforce/apex/RLM_ProductCsvLoaderController.processCsv';

jest.mock('@salesforce/apex/RLM_ProductCsvLoaderController.processCsv', () => ({ default: jest.fn() }), { virtual: true });

const PRODUCT = {
    key: 'Product2',
    label: 'Products',
    section: 'Product Management',
    summary: 'Classifications, products and how they are sold.',
    fileName: 'Product2.csv',
    sequence: 8,
    keyColumns: ['StockKeepingUnit'],
    headers: ['Name', 'StockKeepingUnit', 'IsActive']
};
const CATEGORY = {
    key: 'ProductCategory',
    label: 'Product categories',
    section: 'Catalog',
    summary: 'Catalogs, categories and the products in them.',
    fileName: 'ProductCategory.csv',
    sequence: 15,
    keyColumns: ['Code'],
    headers: ['Code', 'Name']
};
const TYPES = [PRODUCT, CATEGORY];

const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

function mount() {
    const element = createElement('c-rlm-product-csv-uploader', { is: RlmProductCsvUploader });
    element.type = PRODUCT;
    element.allTypes = TYPES;
    document.body.appendChild(element);
    return element;
}

async function chooseFile(element, name, text) {
    const input = element.shadowRoot.querySelector('lightning-input[data-id="file"]');
    const f = new File([text], name, { type: 'text/csv' });
    Object.defineProperty(input, 'files', { value: [f], configurable: true });
    input.dispatchEvent(new CustomEvent('change'));
    await flush();
    await flush();
}

const button = (element, label) => Array.from(element.shadowRoot.querySelectorAll('lightning-button')).find((b) => b.label === label);

describe('c-rlm-product-csv-uploader', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('shows the type, where it sits, how records match, and which columns are keys', async () => {
        const element = mount();
        await flush();
        const text = element.shadowRoot.textContent;
        expect(text).toContain('Products');
        expect(text).toContain('Product Management');
        expect(text).toContain('matched on StockKeepingUnit');
        const pills = Array.from(element.shadowRoot.querySelectorAll('.column-pill')).map((li) =>
            li.textContent.replace(/\s+/g, ' ').trim()
        );
        expect(pills).toEqual(['Name', 'StockKeepingUnit *', 'IsActive']);
        expect(button(element, 'Check with Salesforce').disabled).toBe(true);
        expect(button(element, 'Load records').disabled).toBe(true);
    });

    it('rejects a file that belongs to another type, names that type, and never calls Apex', async () => {
        const element = mount();
        await chooseFile(element, 'cats.csv', 'Code,Name\nC1,Computers');
        const text = element.shadowRoot.textContent;
        expect(text).toContain('does not match "Products"');
        expect(text).toContain('This file matches "Product categories"');
        expect(button(element, 'Check with Salesforce').disabled).toBe(true);
        expect(processCsv).not.toHaveBeenCalled();
    });

    it('rejects a file that is not a csv', async () => {
        const element = mount();
        await chooseFile(element, 'Product2.txt', 'Name,StockKeepingUnit\nA,1');
        expect(element.shadowRoot.textContent).toContain('File is a .csv');
        expect(button(element, 'Check with Salesforce').disabled).toBe(true);
    });

    it('checks a matching file, then loads it, then tells the dashboard', async () => {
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
        const element = mount();
        const loaded = jest.fn();
        element.addEventListener('loaded', loaded);
        await chooseFile(element, 'Product2.csv', 'Name,StockKeepingUnit,IsActive\nLaptop,L-1,true\nMouse,M-1,true');

        expect(element.shadowRoot.querySelector('lightning-datatable')).not.toBeNull();
        expect(button(element, 'Check with Salesforce').disabled).toBe(false);
        expect(button(element, 'Load records').disabled).toBe(true);

        button(element, 'Check with Salesforce').click();
        await flush();
        expect(processCsv).toHaveBeenLastCalledWith(expect.objectContaining({ typeKey: 'Product2', dryRun: true }));
        expect(button(element, 'Load records').disabled).toBe(false);
        expect(element.shadowRoot.textContent).toContain('nothing saved yet');
        expect(loaded).not.toHaveBeenCalled();

        button(element, 'Load records').click();
        await flush();
        expect(processCsv).toHaveBeenLastCalledWith(expect.objectContaining({ typeKey: 'Product2', dryRun: false }));
        expect(element.shadowRoot.textContent).toContain('Load result');
        expect(button(element, 'Load records').disabled).toBe(true);
        expect(loaded).toHaveBeenCalledTimes(1);
        expect(loaded.mock.calls[0][0].detail).toEqual({ key: 'Product2' });
    });

    it('keeps Load disabled when the dry run reports errors and can show only the error rows', async () => {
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
        const element = mount();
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

    it('does not tick the type off when nothing was saved', async () => {
        processCsv
            .mockResolvedValueOnce({ ok: true, dryRun: true, created: 0, updated: 0, failed: 0, errors: [], warnings: [], rows: [] })
            .mockResolvedValueOnce({
                ok: false,
                dryRun: false,
                created: 0,
                updated: 0,
                failed: 1,
                errors: [],
                warnings: [],
                rows: [{ rowNumber: 2, action: 'Error', message: 'Insufficient access' }]
            });
        const element = mount();
        const loaded = jest.fn();
        element.addEventListener('loaded', loaded);
        await chooseFile(element, 'Product2.csv', 'Name,StockKeepingUnit\nA,1');
        button(element, 'Check with Salesforce').click();
        await flush();
        button(element, 'Load records').click();
        await flush();
        expect(loaded).not.toHaveBeenCalled();
    });

    it('keeps the raw error out of the page when Apex fails', async () => {
        const spy = jest.spyOn(console, 'error').mockImplementation(() => {});
        processCsv.mockRejectedValueOnce({ body: { message: 'The file is empty.' } });
        const element = mount();
        await chooseFile(element, 'Product2.csv', 'Name,StockKeepingUnit\nA,1');
        button(element, 'Check with Salesforce').click();
        await flush();
        expect(spy).toHaveBeenCalled();
        spy.mockRestore();
        expect(button(element, 'Load records').disabled).toBe(true);
    });
});
