import { LightningElement, api, wire } from 'lwc';
import { CurrentPageReference, NavigationMixin } from 'lightning/navigation';
import getConfirmation from '@salesforce/apex/RLM_CfgCheckoutController.getConfirmation';

// Shows what was ordered. Used two ways: on the site's /thank-you page, where it finds the order from the
// ?t=<token> in the link (the order number alone never opens it), and inline right after checkout, where the
// configurator hands it the confirmation it just received.
export default class RlmOrderThankYou extends NavigationMixin(LightningElement) {
    @api homePage = '';

    _confirmation;
    loading = false;
    errorMessage;
    _token;
    _requested;

    @api
    get confirmation() {
        return this._confirmation;
    }
    set confirmation(value) {
        this._confirmation = value;
    }

    @wire(CurrentPageReference)
    pageRef(ref) {
        const token = ref && ref.state && ref.state.t;
        if (token) {
            this.load(token);
        }
    }

    connectedCallback() {
        // Outside a site there is no page reference; fall back to the address bar.
        if (!this._confirmation && typeof window !== 'undefined' && window.location) {
            const token = new URLSearchParams(window.location.search).get('t');
            if (token) {
                this.load(token);
            }
        }
    }

    async load(token) {
        if (this._confirmation || this._requested === token) {
            return;
        }
        this._requested = token;
        this.loading = true;
        try {
            this._confirmation = await getConfirmation({ token });
            this.errorMessage = undefined;
        } catch (e) {
            this.errorMessage = (e && e.body && e.body.message) || 'We could not find that order.';
        } finally {
            this.loading = false;
        }
    }

    get configTitle() {
        return 'Your ' + ((this._confirmation && this._confirmation.productLabel) || 'order');
    }

    get anotherLabel() {
        return 'Configure another ' + ((this._confirmation && this._confirmation.productLabel) || 'product');
    }

    get extrasText() {
        return this._confirmation && this._confirmation.extras ? this._confirmation.extras.join(', ') : '';
    }

    get hasConfirmation() {
        return !!this._confirmation && !this.errorMessage;
    }

    get notFound() {
        return !this.loading && !this._confirmation;
    }

    get c() {
        return this._confirmation || { contact: {}, lines: [] };
    }

    money(amount) {
        const code = this.c.currencyCode || 'USD';
        return new Intl.NumberFormat(undefined, { style: 'currency', currency: code, maximumFractionDigits: 0 }).format(amount || 0);
    }

    get firstName() {
        return this.c.contact.firstName;
    }

    get totalLabel() {
        return this.money(this.c.total);
    }

    get lines() {
        return (this.c.lines || []).map((l) => ({
            key: l.label,
            label: l.label,
            value: l.value,
            price: l.amount > 0 ? '+' + this.money(l.amount) : ''
        }));
    }

    get contactRows() {
        const k = this.c.contact;
        const rows = [
            { key: 'name', label: 'Name', value: [k.firstName, k.lastName].filter(Boolean).join(' ') },
            { key: 'email', label: 'Email', value: k.email },
            { key: 'phone', label: 'Phone', value: k.phone },
            { key: 'company', label: 'Company', value: k.company }
        ];
        return rows.filter((r) => r.value);
    }

    get emailNote() {
        if (this.c.emailSent) {
            return 'We sent a confirmation with this order number to ' + this.c.contact.email + '.';
        }
        return 'We could not email your confirmation, so please keep this order number.';
    }

    get statusLabel() {
        return this.c.status === 'Draft' ? 'Order received' : this.c.status;
    }

    get canGoHome() {
        return !!this.homePage;
    }

    handleAnother() {
        try {
            this[NavigationMixin.Navigate]({ type: 'comm__namedPage', attributes: { name: this.homePage } });
        } catch {
            // Not on a site page: nothing to navigate to.
        }
    }

    handlePrint() {
        window.print();
    }
}
