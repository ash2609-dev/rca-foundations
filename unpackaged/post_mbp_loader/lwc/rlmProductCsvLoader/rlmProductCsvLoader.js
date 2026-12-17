/**
 * rlmProductCsvLoader.js
 *
 * Dashboard for loading the product model from CSV files. Upload types are grouped into numbered cards
 * (Foundation, Product Management, Bundles, Catalog, Pricing Rules, Prices) in the order they should be
 * loaded. Choosing a type opens it in a tab; each tab is an rlmProductCsvUploader that keeps its own file
 * and results while the user moves between tabs. A type is ticked once something has been loaded for it in
 * this session. Types and their columns come from Apex, generated from the SFDMU plans.
 */
import { LightningElement, wire } from 'lwc';
import getUploadTypes from '@salesforce/apex/RLM_ProductCsvLoaderController.getUploadTypes';
import { buildTemplate, downloadCsv } from 'c/csvTools';

const DASHBOARD = 'dashboard';

export default class RlmProductCsvLoader extends LightningElement {
    types = [];
    typesError;
    searchTerm = '';
    openKeys = [];
    activeKey = DASHBOARD;
    loadedKeys = [];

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

    // ─── Dashboard ──────────────────────────────────────────────────────

    get showDashboard() {
        return this.activeKey === DASHBOARD;
    }

    get dashboardPanelClass() {
        return this.showDashboard ? 'panel' : 'panel panel-hidden';
    }

    get sections() {
        const term = this.searchTerm.trim().toLowerCase();
        const bySection = new Map();
        this.types.forEach((t) => {
            if (!bySection.has(t.section)) {
                bySection.set(t.section, { name: t.section, order: t.sectionOrder, summary: t.summary, types: [] });
            }
            bySection.get(t.section).types.push(t);
        });
        return Array.from(bySection.values())
            .sort((a, b) => a.order - b.order)
            .map((s) => {
                const sorted = s.types.slice().sort((a, b) => a.sequence - b.sequence);
                const loaded = sorted.filter((t) => this.loadedKeys.includes(t.key)).length;
                const rows = sorted
                    .filter((t) => !term || t.label.toLowerCase().includes(term) || s.name.toLowerCase().includes(term))
                    .map((t) => {
                        const isLoaded = this.loadedKeys.includes(t.key);
                        return {
                            key: t.key,
                            label: t.label,
                            isLoaded,
                            rowClass: isLoaded ? 'type-row type-row-loaded' : 'type-row',
                            openLabel: 'Upload ' + t.label,
                            templateLabel: 'Download blank ' + t.label + ' template',
                            loadedText: isLoaded ? 'Loaded in this session' : ''
                        };
                    });
                return {
                    name: s.name,
                    order: s.order,
                    summary: s.summary,
                    rows,
                    progress: loaded + ' of ' + sorted.length + ' loaded',
                    done: loaded === sorted.length,
                    badgeClass: loaded === sorted.length ? 'badge badge-done' : 'badge'
                };
            })
            .filter((s) => s.rows.length > 0);
    }

    get hasSections() {
        return this.sections.length > 0;
    }

    get noMatches() {
        return this.types.length > 0 && !this.hasSections;
    }

    handleSearch(event) {
        this.searchTerm = event.target.value || '';
    }

    handleOpen(event) {
        const key = event.currentTarget.dataset.key;
        if (!this.openKeys.includes(key)) {
            this.openKeys = [...this.openKeys, key];
        }
        this.activeKey = key;
    }

    handleTemplate(event) {
        const type = this.types.find((t) => t.key === event.currentTarget.dataset.key);
        if (type) {
            downloadCsv(type.fileName, buildTemplate(type));
        }
    }

    // ─── Tabs ───────────────────────────────────────────────────────────

    get tabs() {
        const dash = {
            key: DASHBOARD,
            label: 'Dashboard',
            closable: false,
            selected: this.showDashboard,
            tabClass: this.showDashboard ? 'tab tab-selected' : 'tab',
            ariaSelected: this.showDashboard ? 'true' : 'false',
            closeLabel: ''
        };
        const open = this.openKeys
            .map((k) => this.types.find((t) => t.key === k))
            .filter((t) => !!t)
            .map((t) => {
                const selected = this.activeKey === t.key;
                return {
                    key: t.key,
                    label: t.label,
                    closable: true,
                    selected,
                    tabClass: selected ? 'tab tab-selected' : 'tab',
                    ariaSelected: selected ? 'true' : 'false',
                    closeLabel: 'Close ' + t.label
                };
            });
        return [dash, ...open];
    }

    get panels() {
        return this.openKeys
            .map((k) => this.types.find((t) => t.key === k))
            .filter((t) => !!t)
            .map((t) => ({ key: t.key, type: t, panelClass: this.activeKey === t.key ? 'panel' : 'panel panel-hidden' }));
    }

    handleSelectTab(event) {
        this.activeKey = event.currentTarget.dataset.key;
    }

    handleCloseTab(event) {
        event.stopPropagation();
        const key = event.currentTarget.dataset.key;
        this.openKeys = this.openKeys.filter((k) => k !== key);
        if (this.activeKey === key) {
            this.activeKey = DASHBOARD;
        }
    }

    handleLoaded(event) {
        const key = event.detail.key;
        if (!this.loadedKeys.includes(key)) {
            this.loadedKeys = [...this.loadedKeys, key];
        }
    }
}
