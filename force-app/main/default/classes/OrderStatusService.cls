/**
 * Reads order statuses from the ERP, saves the changes and publishes OrderStatusChanged__e
 * so every open record page refreshes live through lightning/empApi.
 *
 * Order of operations: all callouts, then one update, then one EventBus.publish.
 * The event is PublishAfterCommit, so subscribers only hear about committed changes.
 */
public with sharing class OrderStatusService {
    /** Salesforce allows 100 callouts per transaction; keep one order per callout. */
    public static final Integer MAX_ORDERS_PER_TRANSACTION = 100;

    private static final String OPERATION = 'GetOrderStatus';
    private static final String SOURCE = 'OrderStatusService.refreshStatuses';

    private static final Map<String, String> STATUS_BY_ERP_STATUS = new Map<String, String>{
        'RECEIVED' => 'Submitted',
        'APPROVED' => 'Approved',
        'INVOICED' => 'Invoiced',
        'SHIPPED' => 'Shipped',
        'CANCELLED' => 'Cancelled',
        'REJECTED' => 'Rejected'
    };

    /** Outcome of a refresh. */
    public class RefreshResult {
        @AuraEnabled
        public Integer checked = 0;
        @AuraEnabled
        public Integer changed = 0;
        @AuraEnabled
        public Integer failed = 0;
        @AuraEnabled
        public Integer eventsPublished = 0;
        @AuraEnabled
        public List<String> messages = new List<String>();
    }

    /** data block of GET /orders/{orderNumber}. */
    public class ErpOrderStatus {
        public String orderNumber;
        public String status;
        public String message;
        public Decimal totalAmount;
    }

    /** Envelope of GET /orders/{orderNumber}. */
    public class ErpOrderStatusEnvelope {
        public ErpOrderStatus data;
    }

    /**
     * Refreshes the status of orders already sent to the ERP.
     * @param salesOrderIds orders to refresh (orders without ERP number are ignored)
     * @return counts of checked, changed and failed orders
     * @throws AcmeErpException when more than MAX_ORDERS_PER_TRANSACTION orders are passed
     * @example
     * OrderStatusService.RefreshResult result = OrderStatusService.refreshStatuses(new Set<Id>{ orderId });
     */
    public static RefreshResult refreshStatuses(Set<Id> salesOrderIds) {
        RefreshResult result = new RefreshResult();
        List<SalesOrder__c> orders = SalesOrderSelector.getSubmittedByIds(salesOrderIds);
        if (orders.size() > MAX_ORDERS_PER_TRANSACTION) {
            throw new AcmeErpException('Refresh at most ' + MAX_ORDERS_PER_TRANSACTION + ' orders per transaction; use a Queueable for more.');
        }

        // 1. Callouts.
        List<SalesOrder__c> changedOrders = new List<SalesOrder__c>();
        List<SalesOrder__c> syncedOrders = new List<SalesOrder__c>();
        Map<String, AcmeErpClient> clientsByCompany = new Map<String, AcmeErpClient>();
        for (SalesOrder__c order : orders) {
            result.checked++;
            try {
                ErpOrderStatus erpStatus = fetchStatus(getClient(clientsByCompany, order.CompanyCode__c), order);
                SalesOrder__c orderUpdate = applyStatus(order, erpStatus);
                syncedOrders.add(orderUpdate);
                if (orderUpdate.Status__c != order.Status__c) {
                    changedOrders.add(orderUpdate);
                }
            } catch (AcmeErpException erpError) {
                result.failed++;
                result.messages.add(order.Name + ': ' + erpError.getMessage());
                IntegrationLogger.error(SOURCE, 'Status refresh failed for ' + order.Name, erpError);
            }
        }

        // 2. DML.
        if (!syncedOrders.isEmpty()) {
            Database.update(syncedOrders, AccessLevel.USER_MODE);
        }
        result.changed = changedOrders.size();

        // 3. Events, after the DML they describe.
        result.eventsPublished = publishChanges(changedOrders);
        IntegrationLogger.flush();
        return result;
    }

    /**
     * Maps an ERP status to a SalesOrder__c Status__c picklist value.
     * @param erpStatus status from the ERP, case-insensitive
     * @return picklist value, or null when the status is unknown
     */
    public static String toSalesforceStatus(String erpStatus) {
        return String.isBlank(erpStatus) ? null : STATUS_BY_ERP_STATUS.get(erpStatus.trim().toUpperCase());
    }

    private static AcmeErpClient getClient(Map<String, AcmeErpClient> clientsByCompany, String companyCode) {
        String key = companyCode ?? '';
        if (!clientsByCompany.containsKey(key)) {
            clientsByCompany.put(key, new AcmeErpClient(companyCode));
        }
        return clientsByCompany.get(key);
    }

    private static ErpOrderStatus fetchStatus(AcmeErpClient client, SalesOrder__c order) {
        String path = '/orders/' + EncodingUtil.urlEncode(order.ErpOrderNumber__c, 'UTF-8');
        AcmeErpClient.Response response = client.get(path, OPERATION, order.Id);
        ErpOrderStatusEnvelope envelope = (ErpOrderStatusEnvelope) JSON.deserialize(response.body, ErpOrderStatusEnvelope.class);
        if (envelope?.data == null) {
            throw new AcmeErpException('Acme ERP returned no status for order ' + order.ErpOrderNumber__c + '.');
        }
        if (toSalesforceStatus(envelope.data.status) == null) {
            throw new AcmeErpException('Unknown ERP status ' + envelope.data.status + ' for order ' + order.ErpOrderNumber__c + '.');
        }
        return envelope.data;
    }

    private static SalesOrder__c applyStatus(SalesOrder__c order, ErpOrderStatus erpStatus) {
        SalesOrder__c orderUpdate = new SalesOrder__c(
            Id = order.Id,
            CompanyCode__c = order.CompanyCode__c,
            ErpOrderNumber__c = order.ErpOrderNumber__c,
            Status__c = toSalesforceStatus(erpStatus.status),
            ErpStatusMessage__c = erpStatus.message?.left(255),
            LastSyncedAt__c = System.now()
        );
        if (erpStatus.totalAmount != null) {
            orderUpdate.ErpTotalAmount__c = erpStatus.totalAmount;
        }
        return orderUpdate;
    }

    private static Integer publishChanges(List<SalesOrder__c> changedOrders) {
        if (changedOrders.isEmpty()) {
            return 0;
        }
        List<OrderStatusChanged__e> events = new List<OrderStatusChanged__e>();
        for (SalesOrder__c order : changedOrders) {
            events.add(
                new OrderStatusChanged__e(
                    SalesOrderId__c = order.Id,
                    ErpOrderNumber__c = order.ErpOrderNumber__c,
                    Status__c = order.Status__c,
                    Message__c = order.ErpStatusMessage__c,
                    CompanyCode__c = order.CompanyCode__c
                )
            );
        }
        Integer published = 0;
        for (Database.SaveResult saveResult : EventBus.publish(events)) {
            if (saveResult.isSuccess()) {
                published++;
            } else {
                IntegrationLogger.warn(SOURCE, 'Event not published: ' + saveResult.getErrors()[0].getMessage());
            }
        }
        return published;
    }
}
