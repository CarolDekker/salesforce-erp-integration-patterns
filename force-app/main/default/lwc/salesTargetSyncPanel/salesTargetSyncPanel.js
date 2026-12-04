import { LightningElement, wire } from 'lwc';
import getCompanies from '@salesforce/apex/SalesTargetSyncController.getCompanies';
import startSync from '@salesforce/apex/SalesTargetSyncController.startSync';
import getRun from '@salesforce/apex/SalesTargetSyncController.getRun';

const POLL_INTERVAL_MS = 3000;
const FINAL_STATUSES = new Set(['Completed', 'Failed']);
const MONTH_NAMES = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/**
 * Starts a paged sales target import and follows it.
 * The import runs as a chain of Queueables, so a single AsyncApexJob Id is not enough
 * to track it: every page has its own job. The panel polls the SyncRun__c record that
 * all jobs of the chain update instead.
 */
export default class SalesTargetSyncPanel extends LightningElement {
    companyOptions = [];
    companyCode;
    year;
    month;
    run;
    runId;
    isStarting = false;
    errorMessage;
    pollTimer;

    connectedCallback() {
        const today = new Date();
        this.year = today.getFullYear();
        this.month = String(today.getMonth() + 1);
    }

    disconnectedCallback() {
        this.stopPolling();
    }

    @wire(getCompanies)
    wiredCompanies({ data, error }) {
        if (data) {
            this.companyOptions = data;
            if (!this.companyCode && data.length > 0) {
                this.companyCode = data[0].value;
            }
        } else if (error) {
            this.errorMessage = this.reduceError(error);
        }
    }

    get monthOptions() {
        return MONTH_NAMES.map((name, index) => ({ label: name, value: String(index + 1) }));
    }

    get isRunning() {
        return !!this.run && !FINAL_STATUSES.has(this.run.Status__c);
    }

    get disableStart() {
        return this.isStarting || this.isRunning || !this.companyCode || !this.year || !this.month;
    }

    get hasRun() {
        return !!this.run;
    }

    get hasTotalPages() {
        return !!this.run && this.run.TotalPages__c > 0;
    }

    get progressPercent() {
        if (!this.hasTotalPages) {
            return 0;
        }
        return Math.min(100, Math.round(((this.run.PagesProcessed__c || 0) / this.run.TotalPages__c) * 100));
    }

    get statusClass() {
        const status = this.run?.Status__c;
        if (status === 'Completed') {
            return 'slds-badge slds-theme_success';
        }
        if (status === 'Failed') {
            return 'slds-badge slds-theme_error';
        }
        return 'slds-badge slds-theme_info';
    }

    get isFailed() {
        return this.run?.Status__c === 'Failed';
    }

    handleCompanyChange(event) {
        this.companyCode = event.detail.value;
    }

    handleYearChange(event) {
        this.year = event.detail.value;
    }

    handleMonthChange(event) {
        this.month = event.detail.value;
    }

    async handleStart() {
        this.errorMessage = undefined;
        this.isStarting = true;
        this.stopPolling();
        try {
            this.runId = await startSync({
                companyCode: this.companyCode,
                year: parseInt(this.year, 10),
                month: parseInt(this.month, 10)
            });
            await this.poll();
        } catch (error) {
            this.errorMessage = this.reduceError(error);
        } finally {
            this.isStarting = false;
        }
    }

    async poll() {
        try {
            this.run = await getRun({ runId: this.runId });
        } catch (error) {
            this.errorMessage = this.reduceError(error);
            return;
        }
        if (this.isRunning) {
            // Polling the run record is how the panel follows a chain of Queueables.
            this.pollTimer = setTimeout(() => this.poll(), POLL_INTERVAL_MS);
        }
    }

    stopPolling() {
        if (this.pollTimer) {
            clearTimeout(this.pollTimer);
            this.pollTimer = undefined;
        }
    }

    reduceError(error) {
        return error?.body?.message || error?.message || 'Unexpected error.';
    }
}
