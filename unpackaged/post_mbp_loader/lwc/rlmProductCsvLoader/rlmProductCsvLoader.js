/**
 * rlmProductCsvLoader.js
 *
 * Business users create and update catalog and pricing records from CSV files. The flow is:
 *   1. choose what the file contains (an upload type),
 *   2. choose the file; it is checked against that type in the browser,
 *   3. "Check with Salesforce" is a dry run that resolves lookups and reports what would be created or updated,
 *   4. "Load records" writes, only after a clean dry run.
 * Upload types and their columns come from Apex, which generates them from the SFDMU plans, so the
 * browser, the server and the data files share one definition.
 */
import { LightningElement, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getUploadTypes from '@salesforce/apex/RLM_ProductCsvLoaderController.getUploadTypes';
import processCsv from '@salesforce/apex/RLM_ProductCsvLoaderController.processCsv';
import { validateFile, buildTemplate, userColumns } from './csvTools';

const RESULT_COLUMNS = [
    {
        label: 'Row',
        fieldName: 'rowNumber',
        type: 'number',
        initialWidth: 70,
        cellAttributes: { alignment: 'left' }
    },
    { label: 'Result', fieldName: 'action', type: 'text', initialWidth: 110 },
    { label: 'Message', fieldName: 'message', type: 'text', wrapText: true },
    {
        label: 'Record',
        fieldName: 'recordUrl',
        type: 'url',
        typeAttributes: { label: { fieldName: 'recordId' }, target: '_blank' }
    }
];

export default class RlmProductCsvLoader extends LightningElement {
    types = [];
    typesError;
    selectedKey;
    fileName;
    validation;
    dryRun;
    loadResult;
    isBusy = false;
    errorsOnly = false;
    resultColumns = RESULT_COLUMNS;
    _fileText;
    _fileSize = 0;

    @wire(getUploadTypes)
    wiredTypes({ data, error }) {
        if (data) {
            this.types = data;
            this.typesError = undefined;
        } else if (error) {
            console.error('getUploadTypes failed', error);
            this.typesError = 'The upload types could not be loaded. Refresh the page or ask an administrator to check your access.';
        }
    }

    // ─── Type selection ─────────────────────────────────────────────────

    get typeOptions() {
        return this.types.map((t) => ({
            label: t.sequence + '. ' + t.label + ' (' + t.phase + ')',
            value: t.key
        }));
    }

    get selectedType() {
        return this.types.find((t) => t.key === this.selectedKey);
    }

    get hasType() {
        return !!this.selectedType;
    }

    get noType() {
        return !this.hasType;
    }

    get typeSummary() {
        const t = this.selectedType;
        return t ? 'Records are matched on ' + t.keyColumns.join(', ') + '. Matching records are updated, new ones are created.' : '';
    }

    get columnPills() {
        const t = this.selectedType;
        if (!t) {
            return [];
        }
        const keyBases = t.keyColumns.map((k) => (k.includes('.') ? k.split('.')[0] + '.' : k));
        return userColumns(t).map((c) => ({
            name: c,
            isKey: t.keyColumns.includes(c) || keyBases.some((b) => b.endsWith('.') && c.startsWith(b)),
            cls: 'column-pill'
        }));
    }

    handleTypeChange(event) {
        this.selectedKey = event.detail.value;
        this.resetFile();
    }

    handleDownloadTemplate() {
        const t = this.selectedType;
        if (!t) {
            return;
        }
        const link = document.createElement('a');
        link.href = 'data:text/csv;charset=utf-8,' + encodeURIComponent(buildTemplate(t));
        link.download = t.fileName;
        link.click();
    }

    // ─── File selection and client-side validation ──────────────────────

    handleFileChange(event) {
        const file = event.target.files && event.target.files[0];
        this.dryRun = undefined;
        this.loadResult = undefined;
        if (!file) {
            this.resetFile();
            return;
        }
        this.fileName = file.name;
        this._fileSize = file.size;
        const reader = new FileReader();
        reader.onload = () => {
            this._fileText = String(reader.result || '');
            this.runClientValidation();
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

    runClientValidation() {
        const t = this.selectedType;
        if (!t) {
            return;
        }
        this.validation = validateFile({ name: this.fileName, size: this._fileSize, text: this._fileText }, t, this.types);
    }

    resetFile() {
        this.fileName = undefined;
        this.validation = undefined;
        this.dryRun = undefined;
        this.loadResult = undefined;
        this._fileText = undefined;
        this._fileSize = 0;
        const input = this.template.querySelector('lightning-input[data-id="file"]');
        if (input) {
            input.value = null;
        }
    }

    handleReset() {
        this.selectedKey = undefined;
        this.resetFile();
    }

    get hasFile() {
        return !!this.fileName;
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

    get canCheck() {
        return this.clientPassed && !this.isBusy && !this.loadResult;
    }

    get checkDisabled() {
        return !this.canCheck;
    }

    get canLoad() {
        return !!this.dryRun && this.dryRun.ok && !this.isBusy && !this.loadResult;
    }

    get loadDisabled() {
        return !this.canLoad;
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
            const result = await processCsv({
                typeKey: this.selectedKey,
                csvText: this._fileText,
                dryRun: dry
            });
            if (dry) {
                this.dryRun = result;
            } else {
                this.loadResult = result;
                this.toast(
                    result.ok ? 'Records saved' : 'Saved with errors',
                    result.created + ' created, ' + result.updated + ' updated, ' + result.failed + ' failed.',
                    result.ok ? 'success' : 'warning'
                );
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
        const r = this.activeResult;
        if (!r) {
            return '';
        }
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
            {
                key: 'f',
                label: verb[2],
                value: r.failed,
                cls: r.failed > 0 ? 'tile tile-error' : 'tile'
            }
        ];
    }

    get resultRows() {
        const r = this.activeResult;
        if (!r || !r.rows) {
            return [];
        }
        const rows = this.errorsOnly ? r.rows.filter((x) => x.action === 'Error') : r.rows;
        return rows.map((x) => ({
            ...x,
            recordUrl: x.recordId ? '/' + x.recordId : undefined
        }));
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
                ? 'Done. Load the next file, in the order shown in the type list.'
                : 'Fix the rows marked Error in your file and upload it again. Rows that were saved are updated in place, not duplicated.';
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
