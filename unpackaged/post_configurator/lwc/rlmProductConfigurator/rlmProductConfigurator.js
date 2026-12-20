import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import getModel from '@salesforce/apex/RLM_CfgController.getModel';
import evaluate from '@salesforce/apex/RLM_CfgController.evaluate';
import choose from '@salesforce/apex/RLM_CfgController.choose';
import prepareCustomer from '@salesforce/apex/RLM_CfgCheckoutController.prepareCustomer';
import placeOrder from '@salesforce/apex/RLM_CfgCheckoutController.placeOrder';

// One page for every configurable product: set its Product Code and it shows that product's attributes, options and prices.
// The page never decides a rule or a price, and knows nothing about the product. Every click asks RLM_CfgService, which asks
// Revenue Cloud (Product Discovery for what to show, Place Sales Transaction with the constraint model and pricing procedure for
// what works and what it costs). Wording, presets and step hints come from the product's Configurator Profile record. The AI
// agent actions call the same service, so what is shown here is what the agent would quote.

export default class RlmProductConfigurator extends NavigationMixin(LightningElement) {
    // ProductCode of the root product to configure. Required.
    @api productCode = '';
    // Optional. Blank uses the heading from the product's Configurator Profile.
    @api heading = '';
    // API name of the site page that shows the order confirmation. Blank on a Lightning page, where the
    // confirmation is shown in place instead.
    @api thankYouPage = '';

    model;
    selection = {};
    loading = true;
    busy = false;
    errorMessage;
    notice = [];
    chosen = false;
    copied = false;
    contact = {};
    placing = false;
    formError;
    confirmation;

    connectedCallback() {
        this.start();
    }

    async start() {
        try {
            const fromLink = this.selectionFromUrl();
            if (!this.productCode) {
                throw new Error('This page has no product to configure. Set its Product Code.');
            }
            const model = Object.keys(fromLink).length
                ? await evaluate({ productCode: this.productCode, selection: fromLink })
                : await getModel({ productCode: this.productCode });
            this.apply(model);
            if (model.changes && model.changes.length) {
                this.notice = model.changes;
            }
        } catch (e) {
            this.errorMessage = this.messageOf(e);
        } finally {
            this.loading = false;
        }
    }

    // A link like ?chip=M5%20Max&unified_memory=64GB opens the page on that configuration. The AI agent returns
    // such a link, so a conversation can hand the customer straight to the page.
    selectionFromUrl() {
        const out = {};
        if (typeof window === 'undefined' || !window.location) {
            return out;
        }
        const params = new URLSearchParams(window.location.search);
        params.forEach((value, key) => {
            out[key] = value;
        });
        return out;
    }

    apply(model) {
        this.model = model;
        this.selection = { ...model.selection };
    }

    messageOf(e) {
        return (e && e.body && e.body.message) || (e && e.message) || 'Something went wrong. Please try again.';
    }

    // ---- view model ------------------------------------------------------------------------------

    get profile() {
        return (this.model && this.model.profile) || {};
    }

    get pageHeading() {
        return this.heading || this.profile.heading || '';
    }

    get eyebrow() {
        return this.profile.eyebrow || '';
    }

    get productLabel() {
        return this.profile.label || 'product';
    }

    get extrasLabel() {
        return this.profile.extrasLabel || 'Also included';
    }

    get extrasText() {
        return this.model && this.model.extras ? this.model.extras.map((x) => x.label).join(', ') : '';
    }

    get imageUrl() {
        return this.profile.imageUrl || '';
    }

    get hasImage() {
        return !!this.profile.imageUrl;
    }

    // The choices made, shown as chips above the summary: the same view for any product.
    get highlights() {
        if (!this.model) {
            return [];
        }
        return this.model.attributes.filter((a) => this.selection[a.key]).map((a) => ({ key: a.key, value: this.selection[a.key] }));
    }

    get ready() {
        return !!this.model && !this.errorMessage;
    }

    get currency() {
        return (this.model && this.model.currencyCode) || 'USD';
    }

    money(amount) {
        return new Intl.NumberFormat(undefined, { style: 'currency', currency: this.currency, maximumFractionDigits: 0 }).format(
            amount || 0
        );
    }

    get totalLabel() {
        return this.model ? this.money(this.model.total) : '';
    }

    get steps() {
        if (!this.model) {
            return [];
        }
        const order = [];
        const byStep = {};
        this.model.attributes.forEach((a) => {
            if (!byStep[a.step]) {
                byStep[a.step] = [];
                order.push(a.step);
            }
            byStep[a.step].push(a);
        });
        return order.map((name, i) => ({
            name,
            number: i + 1,
            hint: (this.profile.stepHints && this.profile.stepHints[name]) || '',
            attributes: byStep[name].map((a) => ({
                key: a.key,
                label: a.label,
                options: a.options.map((o) => this.optionView(a, o))
            }))
        }));
    }

    optionView(attr, o) {
        const selected = this.selection[attr.key] === o.value;
        // Revenue Cloud prices the configuration as a whole, so a price is shown only for the option that is selected.
        let price = '';
        if (selected) {
            price = o.premium > 0 ? '+' + this.money(o.premium) : 'Included';
        }
        const classes = ['option'];
        if (selected) {
            classes.push('selected');
        }
        if (!o.compatible) {
            classes.push('other-changes');
        }
        return {
            value: o.value,
            key: attr.key + ':' + o.value,
            attrKey: attr.key,
            price,
            note: !o.compatible && !selected ? 'Also changes other options' : '',
            className: classes.join(' '),
            checked: selected ? 'true' : 'false'
        };
    }

    get specLines() {
        if (!this.model) {
            return [];
        }
        return this.model.lines.map((l) => ({
            key: l.label,
            label: l.label,
            value: l.value,
            price: l.amount > 0 ? '+' + this.money(l.amount) : ''
        }));
    }

    get basePriceLabel() {
        return this.model ? this.money(this.model.basePrice) : '';
    }

    get hasNotice() {
        return this.notice.length > 0;
    }

    get presets() {
        return this.profile.presets || [];
    }

    get presetOptions() {
        return this.presets.map((p, i) => ({
            value: String(i),
            label: Object.values(p).join(' · ')
        }));
    }

    get hasPresets() {
        return this.presets.length > 0;
    }

    get shareLink() {
        const params = new URLSearchParams(this.selection).toString();
        if (typeof window === 'undefined' || !window.location) {
            return '?' + params;
        }
        return window.location.origin + window.location.pathname + '?' + params;
    }

    get copyLabel() {
        return this.copied ? 'Link copied' : 'Copy link to this configuration';
    }

    get selectLabel() {
        return this.busy ? 'Updating…' : 'Select this ' + this.productLabel;
    }

    get selectDisabled() {
        return this.busy;
    }

    // ---- actions ---------------------------------------------------------------------------------

    async handleOption(event) {
        const { key, value } = event.currentTarget.dataset;
        if (this.busy || this.selection[key] === value) {
            return;
        }
        await this.run(() => choose({ cartId: this.model.cartId, cartToken: this.model.cartToken, key, value }));
    }

    async handlePreset(event) {
        const preset = this.presets[Number(event.target.value)];
        if (preset) {
            await this.run(() => evaluate({ productCode: this.productCode, selection: preset }));
        }
    }

    handleReset() {
        return this.run(() => getModel({ productCode: this.productCode }));
    }

    async run(call) {
        this.busy = true;
        this.chosen = false;
        this.copied = false;
        try {
            const model = await call();
            this.apply(model);
            this.notice = model.changes || [];
            this.errorMessage = undefined;
        } catch (e) {
            this.errorMessage = this.messageOf(e);
        } finally {
            this.busy = false;
        }
    }

    handleSelect() {
        this.chosen = true;
        // The next step (quote or cart) listens for this. Nothing is created in Salesforce here.
        this.dispatchEvent(
            new CustomEvent('configurationselected', {
                detail: {
                    selection: { ...this.selection },
                    total: this.model.total,
                    currencyCode: this.model.currencyCode,
                    summary: this.model.summary
                }
            })
        );
    }

    handleEdit() {
        this.chosen = false;
        this.formError = undefined;
    }

    handleField(event) {
        this.contact = { ...this.contact, [event.target.dataset.field]: event.target.value };
    }

    async handleSubmit(event) {
        event.preventDefault();
        const inputs = Array.from(this.template.querySelectorAll('input[data-field]'));
        const ok = inputs.reduce((all, input) => input.reportValidity() && all, true);
        if (!ok || this.placing) {
            return;
        }
        this.placing = true;
        this.formError = undefined;
        try {
            const cart = { cartId: this.model.cartId, cartToken: this.model.cartToken };
            await prepareCustomer({ ...cart, contact: this.contact });
            const result = await placeOrder(cart);
            this.dispatchEvent(new CustomEvent('orderplaced', { detail: { orderNumber: result.orderNumber, token: result.token } }));
            this.finish(result);
        } catch (e) {
            this.formError = this.messageOf(e);
            this.placing = false;
        }
    }

    finish(result) {
        if (this.thankYouPage) {
            try {
                this[NavigationMixin.Navigate]({
                    type: 'comm__namedPage',
                    attributes: { name: this.thankYouPage },
                    state: { t: result.token }
                });
                return;
            } catch {
                // Fall through to showing the confirmation here.
            }
        }
        this.confirmation = result;
        this.placing = false;
    }

    get placed() {
        return !!this.confirmation;
    }

    get placeLabel() {
        return this.placing ? 'Placing your order…' : 'Place order';
    }

    get hasFormError() {
        return !!this.formError;
    }

    async handleCopy() {
        try {
            await navigator.clipboard.writeText(this.shareLink);
            this.copied = true;
        } catch {
            this.copied = false;
        }
    }

    handleDismissNotice() {
        this.notice = [];
    }

    handleRetry() {
        this.errorMessage = undefined;
        this.loading = true;
        this.start();
    }
}
