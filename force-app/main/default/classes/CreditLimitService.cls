/**
 * Credit check for a new order. Reads the customer's credit position from the ERP and
 * decides APPROVED, WARNING or BLOCKED using thresholds from CreditPolicy__mdt, so the
 * business can tune them per company without a deploy.
 */
public with sharing class CreditLimitService {
    /** Possible outcomes, in increasing order of severity. */
    public enum Decision {
        APPROVED,
        WARNING,
        BLOCKED
    }

    private static final String DEFAULT_POLICY = 'Default';
    private static final String OPERATION = 'GetCustomerCredit';

    @TestVisible
    private static Map<String, CreditPolicy__mdt> policiesByCompany;

    /** Customer credit position returned by GET /customers/{code}/credit. */
    public class CreditSnapshot {
        public String customerCode;
        public Decimal creditLimit;
        public Decimal usedAmount;
        public Decimal overdueAmount;
        public Integer maxOverdueDays;
    }

    /** Result of a credit evaluation, returned to LWC. */
    public class CreditEvaluation {
        @AuraEnabled
        public String decision;
        @AuraEnabled
        public List<String> reasons = new List<String>();
        @AuraEnabled
        public Decimal creditLimit;
        @AuraEnabled
        public Decimal availableAfterOrder;
        @AuraEnabled
        public Decimal usagePercentAfterOrder;
    }

    public class CreditEnvelope {
        public CreditSnapshot data;
    }

    /**
     * Reads the customer's credit position from the ERP.
     * @param client ERP client for the order's company
     * @param customerCode ERP customer code
     * @param relatedRecordId record to link in the log, may be null
     * @return credit snapshot
     * @throws AcmeErpException on ERP errors or when the response has no data
     */
    public static CreditSnapshot fetchSnapshot(AcmeErpClient client, String customerCode, Id relatedRecordId) {
        if (client == null || String.isBlank(customerCode)) {
            throw new AcmeErpException('ERP client and customer code are required for the credit check.');
        }
        String path = '/customers/' + EncodingUtil.urlEncode(customerCode, 'UTF-8') + '/credit';
        AcmeErpClient.Response response = client.get(path, OPERATION, relatedRecordId);
        CreditEnvelope envelope = (CreditEnvelope) JSON.deserialize(response.body, CreditEnvelope.class);
        if (envelope?.data == null) {
            throw new AcmeErpException('Acme ERP returned no credit data for customer ' + customerCode + '.');
        }
        return envelope.data;
    }

    /**
     * Applies the company's credit policy to an order total. Pure logic, no callout, no DML.
     * @param snapshot credit position from the ERP
     * @param orderTotal total of the order being evaluated
     * @param companyCode ERP company code, used to pick the policy
     * @return evaluation with decision and reasons
     * @example
     * CreditLimitService.CreditEvaluation result = CreditLimitService.evaluate(snapshot, 1500, '01');
     */
    public static CreditEvaluation evaluate(CreditSnapshot snapshot, Decimal orderTotal, String companyCode) {
        if (snapshot == null) {
            throw new AcmeErpException('Credit snapshot is required.');
        }
        CreditPolicy__mdt policy = getPolicy(companyCode);
        Decimal total = orderTotal ?? 0;
        Decimal creditLimit = snapshot.creditLimit ?? 0;
        Decimal usedAfterOrder = (snapshot.usedAmount ?? 0) + total;

        CreditEvaluation result = new CreditEvaluation();
        result.decision = Decision.APPROVED.name();
        result.creditLimit = creditLimit;
        result.availableAfterOrder = creditLimit - usedAfterOrder;

        Decimal minimumAmount = policy.MinimumOrderAmount__c ?? 0;
        if (total < minimumAmount) {
            escalate(result, Decision.BLOCKED, 'Order total ' + total + ' is below the minimum of ' + minimumAmount + '.');
        }
        Integer overdueDays = snapshot.maxOverdueDays ?? 0;
        Decimal maxOverdueDays = policy.MaxOverdueDays__c ?? 0;
        if (overdueDays > maxOverdueDays) {
            escalate(result, Decision.BLOCKED, 'Customer has invoices overdue for ' + overdueDays + ' days (limit ' + maxOverdueDays + ').');
        }
        if (creditLimit <= 0) {
            escalate(result, Decision.BLOCKED, 'Customer has no credit limit in the ERP.');
            return result;
        }

        result.usagePercentAfterOrder = (usedAfterOrder / creditLimit * 100).setScale(2, System.RoundingMode.HALF_UP);
        if (result.usagePercentAfterOrder >= (policy.BlockThresholdPercent__c ?? 100)) {
            escalate(result, Decision.BLOCKED, 'Credit usage after this order would be ' + result.usagePercentAfterOrder + '%.');
        } else if (result.usagePercentAfterOrder >= (policy.WarningThresholdPercent__c ?? 100)) {
            escalate(result, Decision.WARNING, 'Credit usage after this order would be ' + result.usagePercentAfterOrder + '%.');
        }
        return result;
    }

    /**
     * Returns the policy for a company, falling back to the Default record.
     * @param companyCode ERP company code, may be blank
     * @return the policy to apply
     * @throws AcmeErpException when neither a company policy nor the Default exists
     */
    public static CreditPolicy__mdt getPolicy(String companyCode) {
        Map<String, CreditPolicy__mdt> policies = getPolicies();
        CreditPolicy__mdt policy = String.isBlank(companyCode) ? null : policies.get(companyCode.trim());
        policy = policy ?? policies.get(DEFAULT_POLICY);
        if (policy == null) {
            throw new AcmeErpException('No credit policy found. Deploy the CreditPolicy.Default custom metadata record.');
        }
        return policy;
    }

    private static Map<String, CreditPolicy__mdt> getPolicies() {
        if (policiesByCompany == null) {
            policiesByCompany = new Map<String, CreditPolicy__mdt>();
            for (CreditPolicy__mdt policy : CreditPolicy__mdt.getAll().values()) {
                String key = String.isBlank(policy.CompanyCode__c) ? policy.DeveloperName : policy.CompanyCode__c;
                policiesByCompany.put(key, policy);
            }
        }
        return policiesByCompany;
    }

    private static void escalate(CreditEvaluation result, Decision candidate, String reason) {
        result.reasons.add(reason);
        if (candidate.ordinal() > Decision.valueOf(result.decision).ordinal()) {
            result.decision = candidate.name();
        }
    }
}
