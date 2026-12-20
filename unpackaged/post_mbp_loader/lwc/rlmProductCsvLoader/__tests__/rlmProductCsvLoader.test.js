import { createElement } from 'lwc';
import RlmProductCsvLoader from 'c/rlmProductCsvLoader';
import getUploadTypes from '@salesforce/apex/RLM_ProductCsvLoaderController.getUploadTypes';

jest.mock(
    '@salesforce/apex/RLM_ProductCsvLoaderController.getUploadTypes',
    () => {
        const { createApexTestWireAdapter: adapter } = jest.requireActual('@salesforce/sfdx-lwc-jest');
        return { default: adapter(jest.fn()) };
    },
    { virtual: true }
);
jest.mock('@salesforce/apex/RLM_ProductCsvLoaderController.processCsv', () => ({ default: jest.fn() }), { virtual: true });

const type = (key, label, section, sectionOrder, sequence) => ({
    key,
    label,
    section,
    sectionOrder,
    sequence,
    summary: section + ' summary',
    fileName: key + '.csv',
    keyColumns: ['Code'],
    headers: ['Code', 'Name']
});
const TYPES = [
    type('AttributeDefinition', 'Attribute definitions', 'Foundation', 1, 3),
    type('AttributePicklist', 'Attribute picklists', 'Foundation', 1, 1),
    type('Product2', 'Products', 'Product Management', 2, 8),
    type('PricebookEntry', 'Price book entries', 'Prices', 6, 20)
];

const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

async function mount() {
    const element = createElement('c-rlm-product-csv-loader', { is: RlmProductCsvLoader });
    document.body.appendChild(element);
    getUploadTypes.emit(TYPES);
    await flush();
    return element;
}

const cards = (el) => Array.from(el.shadowRoot.querySelectorAll('section.card'));
const cardTitles = (el) =>
    cards(el).map((c) => c.querySelector('.card-title').firstChild.textContent.trim() + ' ' + c.querySelector('.badge').textContent.trim());
const tabLabels = (el) => Array.from(el.shadowRoot.querySelectorAll('[role="tab"]')).map((t) => t.textContent.trim());
const openType = (el, key) => el.shadowRoot.querySelector('button.type-open[data-key="' + key + '"]').click();

describe('c-rlm-product-csv-loader dashboard', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('groups the upload types into numbered cards in load order', async () => {
        const element = await mount();
        expect(cardTitles(element)).toEqual(['Foundation 1', 'Product Management 2', 'Prices 6']);
        const foundationRows = Array.from(cards(element)[0].querySelectorAll('.type-label')).map((s) => s.textContent.trim());
        expect(foundationRows).toEqual(['Attribute picklists', 'Attribute definitions']);
        expect(cards(element)[0].querySelector('.card-progress').textContent).toBe('0 of 2 loaded');
        expect(tabLabels(element)).toEqual(['Dashboard']);
    });

    it('opens a type in its own tab, keeps the dashboard reachable, and closes the tab again', async () => {
        const element = await mount();
        openType(element, 'Product2');
        await flush();
        expect(tabLabels(element)).toEqual(['Dashboard', 'Products']);
        const uploader = element.shadowRoot.querySelector('c-rlm-product-csv-uploader');
        expect(uploader.type.key).toBe('Product2');
        expect(element.shadowRoot.querySelector('[role="tab"][aria-selected="true"]').textContent.trim()).toBe('Products');

        element.shadowRoot.querySelector('[role="tab"][data-key="dashboard"]').click();
        await flush();
        expect(element.shadowRoot.querySelector('[role="tab"][aria-selected="true"]').textContent.trim()).toBe('Dashboard');
        expect(element.shadowRoot.querySelector('c-rlm-product-csv-uploader')).not.toBeNull();

        element.shadowRoot.querySelector('lightning-button-icon[data-id="close"][data-key="Product2"]').click();
        await flush();
        expect(tabLabels(element)).toEqual(['Dashboard']);
        expect(element.shadowRoot.querySelector('c-rlm-product-csv-uploader')).toBeNull();
    });

    it('does not open the same type twice', async () => {
        const element = await mount();
        openType(element, 'Product2');
        element.shadowRoot.querySelector('[role="tab"][data-key="dashboard"]').click();
        await flush();
        openType(element, 'Product2');
        await flush();
        expect(tabLabels(element)).toEqual(['Dashboard', 'Products']);
    });

    it('ticks a type and counts progress once its uploader reports a load', async () => {
        const element = await mount();
        openType(element, 'AttributePicklist');
        await flush();
        element.shadowRoot
            .querySelector('c-rlm-product-csv-uploader')
            .dispatchEvent(new CustomEvent('loaded', { detail: { key: 'AttributePicklist' } }));
        await flush();
        expect(cards(element)[0].querySelector('.card-progress').textContent).toBe('1 of 2 loaded');
        expect(cards(element)[0].querySelector('li.type-row-loaded')).not.toBeNull();
    });

    it('filters the cards by what the user types', async () => {
        const element = await mount();
        const search = element.shadowRoot.querySelector('lightning-input[data-id="search"]');
        search.value = 'price';
        search.dispatchEvent(new CustomEvent('change'));
        await flush();
        expect(cardTitles(element)).toEqual(['Prices 6']);
        search.value = 'zzz';
        search.dispatchEvent(new CustomEvent('change'));
        await flush();
        expect(cards(element)).toHaveLength(0);
        expect(element.shadowRoot.textContent).toContain('No upload type matches "zzz"');
    });

    it('shows a short message when the upload types cannot be loaded', async () => {
        const spy = jest.spyOn(console, 'error').mockImplementation(() => {});
        const element = createElement('c-rlm-product-csv-loader', { is: RlmProductCsvLoader });
        document.body.appendChild(element);
        getUploadTypes.error();
        await flush();
        expect(element.shadowRoot.querySelector('[role="alert"]').textContent).toContain('could not be loaded');
        spy.mockRestore();
    });
});
