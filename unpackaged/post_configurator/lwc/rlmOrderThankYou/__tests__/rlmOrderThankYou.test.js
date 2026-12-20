import { createElement } from 'lwc';
import RlmOrderThankYou from 'c/rlmOrderThankYou';
import getConfirmation from '@salesforce/apex/RLM_CfgCheckoutController.getConfirmation';
import { CurrentPageReference } from 'lightning/navigation';

jest.mock('@salesforce/apex/RLM_CfgCheckoutController.getConfirmation', () => ({ default: jest.fn() }), { virtual: true });

const CONF = {
    orderNumber: '00000200',
    status: 'Draft',
    currencyCode: 'USD',
    total: 2600,
    emailSent: true,
    extras: ['96W USB-C Power Adapter'],
    productLabel: 'MacBook Pro',
    extrasLabel: 'In the box',
    contact: { firstName: 'Ada', lastName: 'Lovelace', email: 'ada@example.com', phone: '555-0100', company: '' },
    lines: [
        { label: 'Chip', value: 'M5 Max', amount: 600 },
        { label: 'Finish', value: 'Silver', amount: 0 }
    ]
};
const flush = () => new Promise((resolve) => setTimeout(resolve, 0));
const q = (el, sel) => el.shadowRoot.querySelector(sel);
const text = (el, sel) => q(el, sel).textContent.replace(/\s+/g, ' ').trim();

function create() {
    const el = createElement('c-rlm-order-thank-you', { is: RlmOrderThankYou });
    document.body.appendChild(el);
    return el;
}

describe('c-rlm-order-thank-you', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
        window.history.replaceState({}, '', '/');
    });

    it('shows the order number, configuration and contact details it is handed', async () => {
        const el = createElement('c-rlm-order-thank-you', { is: RlmOrderThankYou });
        el.confirmation = CONF;
        document.body.appendChild(el);
        await flush();
        expect(getConfirmation).not.toHaveBeenCalled();
        expect(text(el, '.title')).toBe('Thank you, Ada.');
        expect(text(el, '.order-number')).toBe('00000200');
        expect(text(el, '.order-note')).toContain('ada@example.com');
        expect(text(el, '.panel')).toContain('M5 Max');
        expect(text(el, '.panel')).toContain('600');
        expect(text(el, '.total-amount')).toContain('2,600');
        const details = el.shadowRoot.querySelectorAll('.panel')[1].textContent;
        expect(details).toContain('Ada Lovelace');
        expect(details).toContain('555-0100');
        expect(details).not.toContain('Company');
        expect(text(el, '.inbox')).toContain('96W');
    });

    it('finds the order from the token in the page reference', async () => {
        getConfirmation.mockResolvedValue(CONF);
        const el = create();
        // eslint-disable-next-line @lwc/lwc/no-unexpected-wire-adapter-usages
        CurrentPageReference.emit({ state: { t: 'b'.repeat(32) } });
        await flush();
        await flush();
        expect(getConfirmation).toHaveBeenCalledWith({ token: 'b'.repeat(32) });
        expect(text(el, '.order-number')).toBe('00000200');
    });

    it('falls back to the token in the address bar', async () => {
        window.history.replaceState({}, '', '/?t=' + 'c'.repeat(32));
        getConfirmation.mockResolvedValue(CONF);
        const el = create();
        await flush();
        await flush();
        expect(getConfirmation).toHaveBeenCalledWith({ token: 'c'.repeat(32) });
        expect(text(el, '.order-number')).toBe('00000200');
    });

    it('says plainly when the email could not be sent', async () => {
        const el = createElement('c-rlm-order-thank-you', { is: RlmOrderThankYou });
        el.confirmation = { ...CONF, emailSent: false };
        document.body.appendChild(el);
        await flush();
        expect(text(el, '.order-note')).toContain('keep this order number');
    });

    it('shows a not-found message for a bad token', async () => {
        getConfirmation.mockRejectedValue({ body: { message: 'We could not find that order.' } });
        const el = create();
        // eslint-disable-next-line @lwc/lwc/no-unexpected-wire-adapter-usages
        CurrentPageReference.emit({ state: { t: 'd'.repeat(32) } });
        await flush();
        await flush();
        expect(text(el, '.state.error')).toContain('We could not find that order.');
        expect(q(el, '.order-number')).toBeNull();
    });
});
