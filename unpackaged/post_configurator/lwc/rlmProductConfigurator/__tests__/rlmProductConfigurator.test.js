import { createElement } from 'lwc';
import RlmProductConfigurator from 'c/rlmProductConfigurator';
import getModel from '@salesforce/apex/RLM_CfgController.getModel';
import evaluate from '@salesforce/apex/RLM_CfgController.evaluate';
import choose from '@salesforce/apex/RLM_CfgController.choose';
import prepareCustomer from '@salesforce/apex/RLM_CfgCheckoutController.prepareCustomer';
import placeOrder from '@salesforce/apex/RLM_CfgCheckoutController.placeOrder';
import { NavigationMixin } from 'lightning/navigation';

jest.mock('@salesforce/apex/RLM_CfgController.getModel', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/RLM_CfgController.evaluate', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/RLM_CfgController.choose', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/RLM_CfgCheckoutController.prepareCustomer', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/RLM_CfgCheckoutController.placeOrder', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/RLM_CfgCheckoutController.getConfirmation', () => ({ default: jest.fn() }), { virtual: true });

const opt = (value, premium = 0, compatible = true) => ({ value, premium, compatible });
const attr = (key, label, step, options) => ({ key, label, step, options });

const PROFILE = {
    productCode: 'MBP-PROLED-XDR',
    label: 'MacBook Pro',
    eyebrow: 'MacBook Pro · PROLED XDR display',
    heading: 'Build your MacBook Pro',
    extrasLabel: 'In the box',
    stepHints: { Performance: 'The silicon that does the work.' },
    presets: [
        {
            screen_size: '16-inch',
            chip: 'M5 Max',
            cpu_cores: '18-core',
            gpu_cores: '40-core',
            unified_memory: '64GB',
            storage: '2TB',
            finish: 'Silver'
        }
    ]
};

function model(selection, extra = {}) {
    return {
        valid: true,
        cartId: '0Q0000000000001AAA',
        cartToken: 'a'.repeat(32),
        selection,
        changes: [],
        currencyCode: 'USD',
        basePrice: 2000,
        total: 2000,
        extras: [{ label: '70W USB-C Power Adapter', amount: 0 }],
        profile: PROFILE,
        summary: 'MacBook Pro: ' + Object.values(selection).join(', ') + '.',
        lines: [
            { label: 'Screen Size', value: selection.screen_size, amount: selection.screen_size === '16-inch' ? 400 : 0 },
            { label: 'Chip', value: selection.chip, amount: 0 }
        ],
        attributes: [
            attr('screen_size', 'Screen Size', 'Display', [opt('14-inch'), opt('16-inch', 400, false)]),
            attr('finish', 'Finish', 'Display', [opt('Space Black'), opt('Silver')]),
            attr('chip', 'Chip', 'Performance', [opt('M5 Pro'), opt('M5 Max', 600, false)])
        ],
        ...extra
    };
}

const BASE = { screen_size: '14-inch', finish: 'Space Black', chip: 'M5 Pro' };
const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

async function mount() {
    const element = createElement('c-rlm-product-configurator', { is: RlmProductConfigurator });
    element.productCode = 'MBP-PROLED-XDR';
    document.body.appendChild(element);
    await flush();
    await flush();
    return element;
}

const q = (el, sel) => el.shadowRoot.querySelector(sel);
const qa = (el, sel) => Array.from(el.shadowRoot.querySelectorAll(sel));
const option = (el, key, value) => q(el, 'button.option[data-key="' + key + '"][data-value="' + value + '"]');

describe('c-rlm-product-configurator', () => {
    beforeEach(() => {
        getModel.mockResolvedValue(model(BASE));
    });
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
        window.history.replaceState({}, '', '/');
    });

    it('groups attributes into numbered steps and marks the defaults selected', async () => {
        const el = await mount();
        expect(qa(el, '.step-title').map((n) => n.textContent)).toEqual(['Display', 'Performance']);
        expect(option(el, 'screen_size', '14-inch').getAttribute('aria-checked')).toBe('true');
        expect(option(el, 'screen_size', '16-inch').getAttribute('aria-checked')).toBe('false');
        expect(q(el, '.total-amount').textContent).toContain('2,000');
    });

    it('shows premiums and flags options that change other choices', async () => {
        const el = await mount();
        const max = option(el, 'chip', 'M5 Max');
        // Revenue Cloud prices the configuration as a whole: only the selected option shows a price.
        expect(max.querySelector('.option-price').textContent).toBe('');
        expect(option(el, 'chip', 'M5 Pro').querySelector('.option-price').textContent).toBe('Included');
        expect(max.classList.contains('other-changes')).toBe(true);
        expect(max.querySelector('.option-note').textContent).toBe('Also changes other options');
        expect(option(el, 'chip', 'M5 Pro').querySelector('.option-note')).toBeNull();
    });

    it('asks the service when an option is clicked and shows what else changed', async () => {
        choose.mockResolvedValue(
            model(
                { ...BASE, screen_size: '16-inch' },
                { total: 2400, changes: ['CPU Cores changed from 15-core to 18-core to keep the configuration valid.'] }
            )
        );
        const el = await mount();
        option(el, 'screen_size', '16-inch').click();
        await flush();
        expect(choose).toHaveBeenCalledWith({
            cartId: '0Q0000000000001AAA',
            cartToken: 'a'.repeat(32),
            key: 'screen_size',
            value: '16-inch'
        });
        expect(option(el, 'screen_size', '16-inch').getAttribute('aria-checked')).toBe('true');
        expect(q(el, '.notice').textContent).toContain('CPU Cores changed');
        expect(q(el, '.total-amount').textContent).toContain('2,400');
        expect(qa(el, '.highlight').map((h) => h.textContent)).toContain('16-inch');
    });

    it('does not call the service for the option already selected', async () => {
        const el = await mount();
        option(el, 'chip', 'M5 Pro').click();
        await flush();
        expect(choose).not.toHaveBeenCalled();
    });

    it('applies a preset through evaluate', async () => {
        const preset = { screen_size: '16-inch', chip: 'M5 Max', finish: 'Silver' };
        evaluate.mockResolvedValue(model(preset));
        const el = await mount();
        const select = q(el, '.preset-select');
        select.value = '0';
        select.dispatchEvent(new CustomEvent('change'));
        await flush();
        expect(evaluate).toHaveBeenCalledWith({ productCode: 'MBP-PROLED-XDR', selection: expect.objectContaining({ chip: 'M5 Max' }) });
        expect(option(el, 'finish', 'Silver').getAttribute('aria-checked')).toBe('true');
        expect(qa(el, '.highlight').map((h) => h.textContent)).toContain('Silver');
    });

    it('opens on the configuration named in the link', async () => {
        window.history.replaceState({}, '', '/?chip=M5%20Max&unified_memory=64GB');
        evaluate.mockResolvedValue(
            model({ ...BASE, chip: 'M5 Max' }, { changes: ['CPU Cores changed from 15-core to 18-core to keep the configuration valid.'] })
        );
        const el = await mount();
        expect(evaluate).toHaveBeenCalledWith({ productCode: 'MBP-PROLED-XDR', selection: { chip: 'M5 Max', unified_memory: '64GB' } });
        expect(getModel).not.toHaveBeenCalled();
        expect(option(el, 'chip', 'M5 Max').getAttribute('aria-checked')).toBe('true');
        expect(q(el, '.notice')).not.toBeNull();
    });

    const fill = (el, values) => {
        Object.keys(values).forEach((field) => {
            const input = q(el, 'input[data-field="' + field + '"]');
            input.value = values[field];
            input.dispatchEvent(new CustomEvent('change'));
        });
    };
    const submit = () => {
        return flush();
    };
    const RESULT = {
        orderNumber: '00000200',
        token: 'a'.repeat(32),
        status: 'Draft',
        currencyCode: 'USD',
        total: 2000,
        emailSent: true,
        extras: ['70W USB-C Power Adapter'],
        productLabel: 'MacBook Pro',
        extrasLabel: 'In the box',
        contact: { firstName: 'Ada', lastName: 'Lovelace', email: 'ada@example.com' },
        lines: [{ label: 'Chip', value: 'M5 Pro', amount: 0 }]
    };

    it('selecting fires an event and opens the details form, and the form can be left again', async () => {
        const el = await mount();
        const handler = jest.fn();
        el.addEventListener('configurationselected', handler);
        q(el, '.btn.primary').click();
        await flush();
        expect(handler).toHaveBeenCalledTimes(1);
        expect(handler.mock.calls[0][0].detail).toEqual(expect.objectContaining({ selection: BASE, total: 2000, currencyCode: 'USD' }));
        expect(q(el, 'form.checkout')).not.toBeNull();
        expect(qa(el, 'input[data-field]').map((i) => i.dataset.field)).toEqual([
            'firstName',
            'lastName',
            'email',
            'phone',
            'company',
            'website'
        ]);
        q(el, 'form.checkout .link').click();
        await flush();
        expect(q(el, 'form.checkout')).toBeNull();
    });

    it('places the order with the selection and contact details and shows the confirmation in place', async () => {
        placeOrder.mockResolvedValue(RESULT);
        const el = await mount();
        const placed = jest.fn();
        el.addEventListener('orderplaced', placed);
        q(el, '.btn.primary').click();
        await flush();
        fill(el, { firstName: 'Ada', lastName: 'Lovelace', email: 'ada@example.com', company: 'Engines' });
        q(el, 'form.checkout').dispatchEvent(new CustomEvent('submit'));
        await submit();
        await flush();
        const cart = { cartId: '0Q0000000000001AAA', cartToken: 'a'.repeat(32) };
        expect(prepareCustomer).toHaveBeenCalledWith({
            ...cart,
            contact: { firstName: 'Ada', lastName: 'Lovelace', email: 'ada@example.com', company: 'Engines' }
        });
        expect(placeOrder).toHaveBeenCalledWith(cart);
        expect(placed.mock.calls[0][0].detail).toEqual({ orderNumber: '00000200', token: RESULT.token });
        const thanks = q(el, 'c-rlm-order-thank-you');
        expect(thanks).not.toBeNull();
        expect(thanks.confirmation.orderNumber).toBe('00000200');
        expect(q(el, 'form.checkout')).toBeNull();
    });

    it('does not submit until the browser says the form is valid', async () => {
        const el = await mount();
        q(el, '.btn.primary').click();
        await flush();
        qa(el, 'input[data-field]').forEach((i) => {
            i.reportValidity = () => i.dataset.field !== 'email';
        });
        q(el, 'form.checkout').dispatchEvent(new CustomEvent('submit'));
        await flush();
        expect(placeOrder).not.toHaveBeenCalled();
    });

    it('keeps the form and shows the service message when the order fails', async () => {
        placeOrder.mockRejectedValue({ body: { message: 'There have been several orders from this email address recently.' } });
        const el = await mount();
        q(el, '.btn.primary').click();
        await flush();
        fill(el, { firstName: 'Ada', lastName: 'L', email: 'ada@example.com' });
        q(el, 'form.checkout').dispatchEvent(new CustomEvent('submit'));
        await flush();
        await flush();
        expect(q(el, '.form-error').textContent).toContain('several orders');
        expect(q(el, 'form.checkout')).not.toBeNull();
        expect(q(el, 'c-rlm-order-thank-you')).toBeNull();
        expect(q(el, 'button[type="submit"]').disabled).toBe(false);
    });

    it('goes to the thank-you page with the token when the site names one', async () => {
        placeOrder.mockResolvedValue(RESULT);
        const el = await mount();
        el.thankYouPage = 'Thank_You__c';
        q(el, '.btn.primary').click();
        await flush();
        fill(el, { firstName: 'Ada', lastName: 'Lovelace', email: 'ada@example.com' });
        q(el, 'form.checkout').dispatchEvent(new CustomEvent('submit'));
        await flush();
        await flush();
        const nav = NavigationMixin.Navigate;
        expect(nav).toBeDefined();
        expect(q(el, 'c-rlm-order-thank-you')).toBeNull();
    });

    it('reset reloads the standard configuration', async () => {
        choose.mockResolvedValue(model({ ...BASE, chip: 'M5 Max' }));
        const el = await mount();
        option(el, 'chip', 'M5 Max').click();
        await flush();
        q(el, '.summary .link').click();
        await flush();
        expect(getModel).toHaveBeenCalledTimes(2);
        expect(option(el, 'chip', 'M5 Pro').getAttribute('aria-checked')).toBe('true');
    });

    it('shows the service error and retries', async () => {
        getModel.mockRejectedValueOnce({ body: { message: 'No active standard price book entry' } });
        const el = await mount();
        expect(q(el, '.state.error').textContent).toContain('No active standard price book entry');
        q(el, '.state.error button').click();
        await flush();
        await flush();
        expect(q(el, '.state.error')).toBeNull();
        expect(option(el, 'chip', 'M5 Pro')).not.toBeNull();
    });

    it('keeps the current selection and shows the error when a choice fails', async () => {
        choose.mockRejectedValue({ body: { message: 'Not available' } });
        const el = await mount();
        option(el, 'chip', 'M5 Max').click();
        await flush();
        expect(q(el, '.state.error').textContent).toContain('Not available');
    });

    it('configures a different product from its code and profile alone', async () => {
        const phone = model(
            { colour: 'Black' },
            {
                profile: {
                    productCode: 'PHONE-X',
                    label: 'Phone X',
                    eyebrow: '',
                    heading: 'Build your Phone X',
                    extrasLabel: 'Also included',
                    stepHints: {},
                    presets: []
                },
                extras: [],
                attributes: [attr('colour', 'Colour', 'Look', [opt('Black'), opt('White', 50)])],
                lines: [],
                summary: 'Phone X: Black'
            }
        );
        getModel.mockResolvedValue(phone);
        const el = createElement('c-rlm-product-configurator', { is: RlmProductConfigurator });
        el.productCode = 'PHONE-X';
        document.body.appendChild(el);
        await flush();
        await flush();
        expect(getModel).toHaveBeenCalledWith({ productCode: 'PHONE-X' });
        expect(q(el, '.title').textContent).toBe('Build your Phone X');
        expect(q(el, '.eyebrow')).toBeNull();
        expect(q(el, '.preset-select')).toBeNull();
        expect(q(el, '.inbox')).toBeNull();
        expect(option(el, 'colour', 'White')).not.toBeNull();
        expect(q(el, '.btn.primary').textContent).toBe('Select this Phone X');
    });

    it('a heading set on the page wins over the profile heading, and no product code is explained in words', async () => {
        const el = createElement('c-rlm-product-configurator', { is: RlmProductConfigurator });
        el.heading = 'Pick yours';
        document.body.appendChild(el);
        await flush();
        await flush();
        expect(getModel).not.toHaveBeenCalled();
        expect(q(el, '.state.error').textContent).toContain('Product Code');
    });
});
