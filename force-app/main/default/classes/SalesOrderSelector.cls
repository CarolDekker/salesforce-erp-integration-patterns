/**
 * Queries for SalesOrder__c and its items. Runs in user mode so the running user's
 * object, field and sharing access is enforced.
 */
public inherited sharing class SalesOrderSelector {
    /**
     * Returns one order with its items and the account's ERP customer code.
     * @param salesOrderId order Id
     * @return the order
     * @throws AcmeErpException when the Id is null or the user cannot see the order
     */
    public static SalesOrder__c getWithItems(Id salesOrderId) {
        if (salesOrderId == null) {
            throw new AcmeErpException('Sales order Id is required.');
        }
        List<SalesOrder__c> orders = [
            SELECT
                Id,
                Name,
                CompanyCode__c,
                Status__c,
                ErpOrderNumber__c,
                ErpStatusMessage__c,
                ErpTotalAmount__c,
                CreditDecision__c,
                LastSyncedAt__c,
                Account__c,
                Account__r.ErpCustomerCode__c,
                (SELECT Id, ProductCode__c, Quantity__c, UnitPrice__c, LineTotal__c FROM Items__r ORDER BY Name)
            FROM SalesOrder__c
            WHERE Id = :salesOrderId
            WITH USER_MODE
            LIMIT 1
        ];
        if (orders.isEmpty()) {
            throw new AcmeErpException('Sales order not found or not accessible.');
        }
        return orders[0];
    }

    /**
     * Returns orders that already have an ERP order number.
     * @param salesOrderIds order Ids
     * @return orders sent to the ERP, ordered by Name; empty list for empty input
     */
    public static List<SalesOrder__c> getSubmittedByIds(Set<Id> salesOrderIds) {
        if (salesOrderIds == null || salesOrderIds.isEmpty()) {
            return new List<SalesOrder__c>();
        }
        return [
            SELECT Id, Name, CompanyCode__c, Status__c, ErpOrderNumber__c, ErpStatusMessage__c, ErpTotalAmount__c, LastSyncedAt__c
            FROM SalesOrder__c
            WHERE Id IN :salesOrderIds AND ErpOrderNumber__c != NULL
            WITH USER_MODE
            ORDER BY Name
        ];
    }
}
