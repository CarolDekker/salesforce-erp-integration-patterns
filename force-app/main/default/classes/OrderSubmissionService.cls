/**
 * Sends a Draft order to the ERP. Shows the "callout before DML" rule:
 *
 *   1. SOQL (allowed before callouts)
 *   2. every callout: simulate, credit check, create order
 *   3. only then DML: update the order, write the logs
 *
 * Apex throws "You have uncommitted work pending" if a callout happens after any DML in
 * the same transaction, and a callout cannot be rolled back anyway, so the ERP must be
 * called first and Salesforce updated with what the ERP answered.
 */
public with sharing class OrderSubmissionService {
    private static final String OPERATION = 'CreateOrder';
    private static final String SOURCE = 'OrderSubmissionService.submit';
    private static final String DRAFT = 'Draft';
    private static final String IDEMPOTENCY_HEADER = 'Idempotency-Key';

    /** Result of a submission, returned to LWC. */
    public class SubmissionResult {
        @AuraEnabled
        public Boolean submitted = false;
        @AuraEnabled
        public String erpOrderNumber;
        @AuraEnabled
        public String status;
        @AuraEnabled
        public String message;
        @AuraEnabled
        public CreditLimitService.CreditEvaluation credit;
    }

    /** data block of POST /orders. */
    public class CreatedOrder {
        public String orderNumber;
        public String status;
        public Decimal totalAmount;
        public String message;
    }

    /** Envelope of POST /orders. */
    public class CreatedOrderEnvelope {
        public CreatedOrder data;
    }

    /**
     * Simulates, checks credit and creates the order in the ERP, then saves the outcome.
     * ERP errors are saved on the order and returned, not thrown, so the order update and
     * the logs are committed.
     * @param salesOrderId Draft order to submit
     * @return submission result
     * @throws AcmeErpException when the order is not Draft or not accessible
     * @example
     * OrderSubmissionService.SubmissionResult result = OrderSubmissionService.submit(orderId);
     */
    public static SubmissionResult submit(Id salesOrderId) {
        SalesOrder__c order = SalesOrderSelector.getWithItems(salesOrderId);
        if (order.Status__c != DRAFT) {
            throw new AcmeErpException(order.Name + ' is ' + order.Status__c + '. Only Draft orders can be submitted.');
        }

        // Step 2: callouts only. Nothing below writes to the database until they are done.
        SubmissionResult result = new SubmissionResult();
        SalesOrder__c orderUpdate = new SalesOrder__c(Id = order.Id, LastSyncedAt__c = System.now());
        try {
            OrderSimulationService.validateForErp(order);
            AcmeErpClient client = new AcmeErpClient(order.CompanyCode__c);
            OrderSimulationService.SimulationResult simulation = OrderSimulationService.simulate(client, order);
            result.credit = simulation.credit;
            orderUpdate.CreditDecision__c = simulation.credit.decision;

            if (simulation.credit.decision == CreditLimitService.Decision.BLOCKED.name()) {
                result.message = 'Blocked by credit policy: ' + String.join(simulation.credit.reasons, ' ');
            } else {
                CreatedOrder created = createInErp(client, order);
                result.submitted = true;
                result.erpOrderNumber = created.orderNumber;
                result.status = OrderStatusService.toSalesforceStatus(created.status) ?? 'Submitted';
                result.message = 'Created in Acme ERP as ' + created.orderNumber + '.';
                orderUpdate.ErpOrderNumber__c = created.orderNumber;
                orderUpdate.Status__c = result.status;
                orderUpdate.ErpTotalAmount__c = created.totalAmount ?? simulation.grandTotal;
            }
        } catch (AcmeErpException erpError) {
            IntegrationLogger.error(SOURCE, 'Submission failed for ' + order.Name, erpError);
            result.message = erpError.getMessage();
        }
        orderUpdate.ErpStatusMessage__c = result.message?.left(255);

        // Step 3: DML, after the last callout.
        Database.update(orderUpdate, AccessLevel.USER_MODE);
        IntegrationLogger.flush();
        return result;
    }

    /**
     * Calls POST /orders. The Salesforce Id is sent as Idempotency-Key, so a retry after a
     * timeout returns the order the ERP already created instead of creating a duplicate.
     */
    private static CreatedOrder createInErp(AcmeErpClient client, SalesOrder__c order) {
        Map<String, String> headers = new Map<String, String>{ IDEMPOTENCY_HEADER => order.Id };
        AcmeErpClient.Response response = client.post('/orders', OrderSimulationService.buildPayload(order), OPERATION, order.Id, headers);
        CreatedOrderEnvelope envelope = (CreatedOrderEnvelope) JSON.deserialize(response.body, CreatedOrderEnvelope.class);
        if (String.isBlank(envelope?.data?.orderNumber)) {
            throw new AcmeErpException('Acme ERP accepted the order but returned no order number.');
        }
        return envelope.data;
    }
}
