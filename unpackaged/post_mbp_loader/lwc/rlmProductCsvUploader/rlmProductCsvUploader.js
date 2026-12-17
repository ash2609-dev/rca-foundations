/**
 * rlmProductCsvUploader.js
 *
 * One upload tab of the Product CSV Loader: choose a file for a fixed upload type, check it in the browser,
 * dry-run it against Salesforce, then load it. The parent (rlmProductCsvLoader) owns the dashboard and the tabs;
 * this component owns everything about a single file.
 *
 * Fires `loaded` ({ key }) after a load that saved at least one record, so the dashboard can tick the type off.
 */
import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import processCsv from '@salesforce/apex/RLM_ProductCsvLoaderController.processCsv';
import { validateFile, buildTemplate, userColumns, downloadCsv } from 'c/csvTools';

const RESULT_COLUMNS = [
    { label: 'Row', fieldName: 'rowNumber', type: 'number', initialWidth: 70, cellAttributes: { alignment: 'left' } },
    { label: 'Result', fieldName: 'action', type: 'text', initialWidth: 110 },
    { label: 'Message', fieldName: 'message', type: 'text', wrapText: true },
    { label: 'Record', fieldName: 'recordUrl', type: 'url', typeAttributes: { label: { fieldName: 'recordId' }, target: '_blank' } }
];

export default class RlmProductCsvUploader extends LightningElement {
    @api type;
    @api allTypes = [];

    fileName;
    validation;
    dryRun;
    loadResult;
    isBusy = false;
    errorsOnly = false;
    resultColumns = RESULT_COLUMNS;
    _fileText;
    _fileSize = 0;

    // ─── Header ─────────────────────────────────────────────────────────

    get title() {
        return this.type ? this.type.label : '';
    }

    get subtitle() {
        return this.type ? this.type.section + ' · ' + this.type.summary : '';
    }

    get matchText() {
        return this.type
            ? 'Records are matched on ' + this.type.keyColumns.join(', ') + '. Matching records are updated, new ones are created.'
            : '';
    }

    get columnPills() {
        const t = this.type;
        if (!t) {
            return [];
        }
        const keyBases = t.keyColumns.map((k) => (k.includes('.') ? k.split('.')[0] + '.' : k));
        return userColumns(t).map((c) => ({
            name: c,
            isKey: t.keyColumns.includes(c) || keyBases.some((b) => b.endsWith('.') && c.startsWith(b))
        }));
    }

    handleDownloadTemplate() {
        if (this.type) {
            downloadCsv(this.type.fileName, buildTemplate(this.type));
        }
    }

    // ─── File selection and client-side validation ──────────────────────

    handleFileChange(event) {
        const file = event.target.files && event.target.files[0];
        this.dryRun = undefined;
        this.loadResult = undefined;
        if (!file) {
            this.clearFile();
            return;
        }
        this.fileName = file.name;
        this._fileSize = file.size;
        const reader = new FileReader();
        reader.onload = () => {
            this._fileText = String(reader.result || '');
            this.validation = validateFile({ name: this.fileName, size: this._fileSize, text: this._fileText }, this.type, this.allTypes);
        };
        reader.onerror = () => {
            console.error('FileReader failed', reader.error);
            this._fileText = '';
            this.validation = {
                passed: false,
                suggestion: '',
                checks: [
                    {
                        id: 'read',
                        label: 'File can be read',
                        passed: false,
                        detail: 'The browser could not read this file. Try saving it again.'
                    }
                ]
            };
        };
        reader.readAsText(file);
    }

    clearFile() {
        this.fileName = undefined;
        this.validation = undefined;
        this._fileText = undefined;
        this._fileSize = 0;
    }

    handleChooseAnother() {
        this.clearFile();
        this.dryRun = undefined;
        this.loadResult = undefined;
        const input = this.template.querySelector('lightning-input[data-id="file"]');
        if (input) {
            input.value = null;
        }
    }

    get hasFile() {
        return !!this.fileName;
    }

    get noFile() {
        return !this.fileName;
    }

    get checks() {
        return ((this.validation && this.validation.checks) || []).map((c) => ({
            ...c,
            iconName: c.passed ? 'utility:success' : 'utility:error',
            iconVariant: c.passed ? 'success' : 'error',
            iconText: c.passed ? 'Passed' : 'Failed',
            itemClass: c.passed ? 'check-item' : 'check-item check-item-failed'
        }));
    }

    get clientPassed() {
        return !!(this.validation && this.validation.passed);
    }

    get clientFailed() {
        return !!this.validation && !this.validation.passed;
    }

    get suggestion() {
        return (this.validation && this.validation.suggestion) || '';
    }

    get previewColumns() {
        const v = this.validation;
        return v && v.header
            ? v.header
                  .filter((h) => !h.startsWith('$$'))
                  .slice(0, 8)
                  .map((h) => ({ label: h, fieldName: h, type: 'text' }))
            : [];
    }

    get previewRows() {
        const v = this.validation;
        if (!v || !v.passed) {
            return [];
        }
        return v.rows.slice(0, 5).map((r, i) => {
            const o = { id: 'r' + i };
            v.header.forEach((h, idx) => {
                o[h] = r[idx];
            });
            return o;
        });
    }

    get previewNote() {
        const v = this.validation;
        return v && v.passed ? 'First ' + Math.min(5, v.rows.length) + ' of ' + v.rows.length + ' rows, first 8 columns.' : '';
    }

    // ─── Server dry run and load ────────────────────────────────────────

    get checkDisabled() {
        return !(this.clientPassed && !this.isBusy && !this.loadResult);
    }

    get loadDisabled() {
        return !(this.dryRun && this.dryRun.ok && !this.isBusy && !this.loadResult);
    }

    async handleCheck() {
        await this.run(true);
    }

    async handleLoad() {
        await this.run(false);
    }

    async run(dry) {
        this.isBusy = true;
        try {
            const result = await processCsv({ typeKey: this.type.key, csvText: this._fileText, dryRun: dry });
            if (dry) {
                this.dryRun = result;
            } else {
                this.loadResult = result;
                this.toast(
                    result.ok ? 'Records saved' : 'Saved with errors',
                    this.type.label + ': ' + result.created + ' created, ' + result.updated + ' updated, ' + result.failed + ' failed.',
                    result.ok ? 'success' : 'warning'
                );
                if (result.created + result.updated > 0) {
                    this.dispatchEvent(new CustomEvent('loaded', { detail: { key: this.type.key } }));
                }
            }
        } catch (error) {
            console.error('processCsv failed', error);
            this.toast('Upload failed', this.reduceError(error), 'error');
        } finally {
            this.isBusy = false;
        }
    }

    // ─── Results ────────────────────────────────────────────────────────

    get activeResult() {
        return this.loadResult || this.dryRun;
    }

    get hasResult() {
        return !!this.activeResult;
    }

    get resultTitle() {
        return this.loadResult ? 'Load result' : 'Check result (nothing saved yet)';
    }

    get serverErrors() {
        const r = this.activeResult;
        return r && r.errors ? r.errors : [];
    }

    get serverWarnings() {
        const r = this.activeResult;
        return r && r.warnings ? r.warnings : [];
    }

    get hasServerErrors() {
        return this.serverErrors.length > 0;
    }

    get hasServerWarnings() {
        return this.serverWarnings.length > 0;
    }

    get tiles() {
        const r = this.activeResult;
        if (!r) {
            return [];
        }
        const verb = this.loadResult ? ['Created', 'Updated', 'Failed'] : ['Will create', 'Will update', 'Errors'];
        return [
            { key: 'c', label: verb[0], value: r.created, cls: 'tile' },
            { key: 'u', label: verb[1], value: r.updated, cls: 'tile' },
            { key: 'f', label: verb[2], value: r.failed, cls: r.failed > 0 ? 'tile tile-error' : 'tile' }
        ];
    }

    get resultRows() {
        const r = this.activeResult;
        if (!r || !r.rows) {
            return [];
        }
        const rows = this.errorsOnly ? r.rows.filter((x) => x.action === 'Error') : r.rows;
        return rows.map((x) => ({ ...x, recordUrl: x.recordId ? '/' + x.recordId : undefined }));
    }

    get hasResultRows() {
        return this.resultRows.length > 0;
    }

    get hasRowErrors() {
        const r = this.activeResult;
        return !!r && r.failed > 0;
    }

    get nextStepText() {
        if (this.loadResult) {
            return this.loadResult.ok
                ? 'Done. Go back to the Dashboard and open the next type in the numbered order.'
                : 'Fix the rows marked Error in your file and choose it again. Rows that were saved are updated in place, not duplicated.';
        }
        if (this.dryRun) {
            return this.dryRun.ok ? 'The check passed. Select Load records to save.' : 'Fix the errors in your file, then choose it again.';
        }
        return '';
    }

    handleErrorsOnly(event) {
        this.errorsOnly = event.target.checked;
    }

    // ─── Utilities ──────────────────────────────────────────────────────

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    reduceError(error) {
        if (error && error.body && typeof error.body.message === 'string') {
            return error.body.message;
        }
        return 'Something went wrong. Check the file and try again.';
    }
}
