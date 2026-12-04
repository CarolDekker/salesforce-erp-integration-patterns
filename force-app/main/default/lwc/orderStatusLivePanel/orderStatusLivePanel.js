import { LightningElement, api, wire } from 'lwc';
import { getRecord, getFieldValue, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { subscribe, unsubscribe, onError, isEmpEnabled } from 'lightning/empApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import simulateOrder from '@salesforce/apex/SalesOrderController.simulateOrder';
import submitOrder from '@salesforce/apex/SalesOrderController.submitOrder';
import refreshStatus from '@salesforce/apex/SalesOrderController.refreshStatus';
import STATUS_FIELD from '@salesforce/schema/SalesOrder__c.Status__c';
import ERP_NUMBER_FIELD from '@salesforce/schema/SalesOrder__c.ErpOrderNumber__c';
import ERP_MESSAGE_FIELD from '@salesforce/schema/SalesOrder__c.ErpStatusMessage__c';
import ERP_TOTAL_FIELD from '@salesforce/schema/SalesOrder__c.ErpTotalAmount__c';
import CREDIT_FIELD from '@salesforce/schema/SalesOrder__c.CreditDecision__c';
import LAST_SYNCED_FIELD from '@salesforce/schema/SalesOrder__c.LastSyncedAt__c';

const CHANNEL = '/event/OrderStatusChanged__e';
const REPLAY_NEW_EVENTS_ONLY = -1;
const FIELDS = [STATUS_FIELD, ERP_NUMBER_FIELD, ERP_MESSAGE_FIELD, ERP_TOTAL_FIELD, CREDIT_FIELD, LAST_SYNCED_FIELD];

/**
 * Sales Order panel: simulate, submit and refresh against the ERP, and refresh live when
 * an OrderStatusChanged__e arrives for this record, whoever triggered the change.
 */
export default class OrderStatusLivePanel extends LightningElement {
    @api recordId;

    subscription;
    liveState = 'connecting';
    lastEvent;
    simulation;
    isBusy = false;

    @wire(getRecord, { recordId: '$recordId', fields: FIELDS })
    order;

    get status() {
        return getFieldValue(this.order.data, STATUS_FIELD);
    }

    get erpOrderNumber() {
        return getFieldValue(this.order.data, ERP_NUMBER_FIELD);
    }

    get erpMessage() {
        return getFieldValue(this.order.data, ERP_MESSAGE_FIELD);
    }

    get erpTotal() {
        return getFieldValue(this.order.data, ERP_TOTAL_FIELD);
    }

    get creditDecision() {
        return getFieldValue(this.order.data, CREDIT_FIELD);
    }

    get lastSyncedAt() {
        return getFieldValue(this.order.data, LAST_SYNCED_FIELD);
    }

    get isDraft() {
        return this.status === 'Draft';
    }

    get cannotSubmit() {
        return this.isBusy || !this.isDraft;
    }

    get cannotRefresh() {
        return this.isBusy || !this.erpOrderNumber;
    }

    get liveLabel() {
        if (this.liveState === 'connected') {
            return 'Live updates on';
        }
        if (this.liveState === 'error') {
            return 'Live updates unavailable';
        }
        return 'Connecting…';
    }

    get liveIcon() {
        return this.liveState === 'connected' ? 'utility:success' : 'utility:warning';
    }

    get creditClass() {
        const decision = this.simulation?.credit?.decision;
        if (decision === 'APPROVED') {
            return 'slds-badge slds-theme_success';
        }
        if (decision === 'BLOCKED') {
            return 'slds-badge slds-theme_error';
        }
        return 'slds-badge slds-theme_warning';
    }

    async connectedCallback() {
        onError(() => {
            this.liveState = 'error';
        });
        try {
            const enabled = await isEmpEnabled();
            if (!enabled) {
                this.liveState = 'error';
                return;
            }
            this.subscription = await subscribe(CHANNEL, REPLAY_NEW_EVENTS_ONLY, (message) => this.handleEvent(message));
            this.liveState = 'connected';
        } catch {
            this.liveState = 'error';
        }
    }

    disconnectedCallback() {
        if (this.subscription) {
            unsubscribe(this.subscription, () => {});
            this.subscription = undefined;
        }
    }

    handleEvent(message) {
        const payload = message?.data?.payload;
        // Every subscriber receives every order's events: keep only this record's.
        if (!payload || payload.SalesOrderId__c !== this.recordId) {
            return;
        }
        this.lastEvent = {
            status: payload.Status__c,
            message: payload.Message__c,
            receivedAt: new Date().toLocaleTimeString()
        };
        // Tells Lightning Data Service the record changed, so this panel, the record
        // detail and the highlights panel reload the new values.
        notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        this.toast('Order updated by the ERP', `Status is now ${payload.Status__c}.`, 'info');
    }

    async handleSimulate() {
        await this.runAction(async () => {
            this.simulation = await simulateOrder({ salesOrderId: this.recordId });
            if (!this.simulation.success) {
                this.toast('Simulation failed', this.simulation.message, 'error');
            }
        });
    }

    async handleSubmit() {
        await this.runAction(async () => {
            const result = await submitOrder({ salesOrderId: this.recordId });
            this.toast(result.submitted ? 'Order sent to the ERP' : 'Order not sent', result.message, result.submitted ? 'success' : 'warning');
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        });
    }

    async handleRefresh() {
        await this.runAction(async () => {
            const result = await refreshStatus({ salesOrderId: this.recordId });
            if (result.failed > 0) {
                this.toast('Could not read the ERP status', result.messages.join(' '), 'error');
            } else if (result.changed === 0) {
                this.toast('No change', 'The ERP status is the same as in Salesforce.', 'info');
            }
            // A change is announced by the platform event handler above.
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        });
    }

    async runAction(action) {
        this.isBusy = true;
        try {
            await action();
        } catch (error) {
            this.toast('Error', error?.body?.message || error?.message || 'Unexpected error.', 'error');
        } finally {
            this.isBusy = false;
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
