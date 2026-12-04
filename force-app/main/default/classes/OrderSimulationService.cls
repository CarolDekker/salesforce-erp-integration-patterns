/**
 * Asks the ERP to price an order (taxes, freight, final unit prices) and runs the credit
 * check on the simulated total. Makes callouts only: no DML, so it can run before a
 * submission in the same transaction.
 */
public with sharing class OrderSimulationService {
    private static final String OPERATION = 'SimulateOrder';
    private static final String SOURCE = 'OrderSimulationService.simulate';

    /** One priced line. */
    public class SimulationLine {
        @AuraEnabled
        public String productCode;
        @AuraEnabled
        public Decimal quantity;
        @AuraEnabled
        public Decimal unitPrice;
        @AuraEnabled
        public Decimal taxAmount;
        @AuraEnabled
        public Decimal lineTotal;
    }

    /** Simulation result, returned to LWC. */
    public class SimulationResult {
        @AuraEnabled
        public Boolean success = false;
        @AuraEnabled
        public String message;
        @AuraEnabled
        public Decimal itemsTotal;
        @AuraEnabled
        public Decimal taxTotal;
        @AuraEnabled
        public Decimal freightAmount;
        @AuraEnabled
        public Decimal grandTotal;
        @AuraEnabled
        public List<SimulationLine> lines = new List<SimulationLine>();
        @AuraEnabled
        public CreditLimitService.CreditEvaluation credit;
    }

    public class SimulationEnvelope {
        public SimulationResult data;
    }

    /**
     * Loads the order, simulates it and returns the result. ERP errors are returned in the
     * result (success = false) instead of thrown, so the logs survive the transaction.
     * @param salesOrderId order to simulate
     * @return simulation result
     * @example
     * OrderSimulationService.SimulationResult result = OrderSimulationService.simulate(orderId);
     */
    public static SimulationResult simulate(Id salesOrderId) {
        SalesOrder__c order = SalesOrderSelector.getWithItems(salesOrderId);
        SimulationResult result;
        try {
            validateForErp(order);
            result = simulate(new AcmeErpClient(order.CompanyCode__c), order);
        } catch (AcmeErpException erpError) {
            IntegrationLogger.error(SOURCE, 'Simulation failed for ' + order.Name, erpError);
            result = new SimulationResult();
            result.message = erpError.getMessage();
        }
        IntegrationLogger.flush();
        return result;
    }

    /**
     * Simulates an already loaded order with a given client. Callouts only.
     * @param client ERP client for the order's company
     * @param order order with items and Account__r.ErpCustomerCode__c
     * @return simulation result including the credit evaluation
     * @throws AcmeErpException on ERP errors
     */
    public static SimulationResult simulate(AcmeErpClient client, SalesOrder__c order) {
        validateForErp(order);
        AcmeErpClient.Response response = client.post('/orders/simulate', buildPayload(order), OPERATION, order.Id, null);
        SimulationEnvelope envelope = (SimulationEnvelope) JSON.deserialize(response.body, SimulationEnvelope.class);
        if (envelope?.data == null || envelope.data.grandTotal == null) {
            throw new AcmeErpException('Acme ERP returned an empty simulation.');
        }
        SimulationResult result = envelope.data;
        CreditLimitService.CreditSnapshot snapshot = CreditLimitService.fetchSnapshot(client, order.Account__r.ErpCustomerCode__c, order.Id);
        result.credit = CreditLimitService.evaluate(snapshot, result.grandTotal, order.CompanyCode__c);
        result.success = true;
        result.message = 'Simulated total ' + result.grandTotal + ', credit ' + result.credit.decision + '.';
        return result;
    }

    /**
     * Checks that an order has what the ERP needs.
     * @param order order with items and account
     * @throws AcmeErpException describing the first missing piece
     */
    public static void validateForErp(SalesOrder__c order) {
        if (order == null) {
            throw new AcmeErpException('Sales order is required.');
        }
        if (String.isBlank(order.CompanyCode__c)) {
            throw new AcmeErpException('Set the Company Code on ' + order.Name + ' first.');
        }
        if (String.isBlank(order.Account__r?.ErpCustomerCode__c)) {
            throw new AcmeErpException('The account of ' + order.Name + ' has no ERP Customer Code.');
        }
        if (order.Items__r == null || order.Items__r.isEmpty()) {
            throw new AcmeErpException(order.Name + ' has no items.');
        }
    }

    /**
     * Builds the JSON body shared by POST /orders/simulate and POST /orders.
     * @param order order with items
     * @return payload map
     */
    public static Map<String, Object> buildPayload(SalesOrder__c order) {
        List<Object> items = new List<Object>();
        for (SalesOrderItem__c item : order.Items__r) {
            items.add(new Map<String, Object>{ 'productCode' => item.ProductCode__c, 'quantity' => item.Quantity__c, 'unitPrice' => item.UnitPrice__c });
        }
        return new Map<String, Object>{
            'externalReference' => order.Name,
            'customerCode' => order.Account__r.ErpCustomerCode__c,
            'companyCode' => order.CompanyCode__c,
            'items' => items
        };
    }
}
