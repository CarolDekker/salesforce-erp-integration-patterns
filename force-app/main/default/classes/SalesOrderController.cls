/**
 * LWC entry points for the Sales Order record page (orderStatusLivePanel).
 * Expected ERP problems come back inside the result objects, so the services can commit
 * their logs. Anything unexpected is rethrown as AuraHandledException with a generic
 * message: an uncaught exception rolls the whole transaction back, logs included, and
 * internal details must not reach the browser.
 */
public with sharing class SalesOrderController {
    private static final String GENERIC_ERROR = 'Something went wrong while talking to the ERP. Check the Integration Logs.';

    /**
     * @param salesOrderId order to simulate
     * @return simulation with credit evaluation
     */
    @AuraEnabled
    public static OrderSimulationService.SimulationResult simulateOrder(Id salesOrderId) {
        try {
            return OrderSimulationService.simulate(salesOrderId);
        } catch (Exception error) {
            throw toAuraException(error);
        }
    }

    /**
     * @param salesOrderId Draft order to submit
     * @return submission result
     */
    @AuraEnabled
    public static OrderSubmissionService.SubmissionResult submitOrder(Id salesOrderId) {
        try {
            return OrderSubmissionService.submit(salesOrderId);
        } catch (Exception error) {
            throw toAuraException(error);
        }
    }

    /**
     * @param salesOrderId order already sent to the ERP
     * @return refresh counts; a changed status also publishes OrderStatusChanged__e
     */
    @AuraEnabled
    public static OrderStatusService.RefreshResult refreshStatus(Id salesOrderId) {
        try {
            return OrderStatusService.refreshStatuses(new Set<Id>{ salesOrderId });
        } catch (Exception error) {
            throw toAuraException(error);
        }
    }

    /**
     * Expected ERP and validation errors keep their message; anything else gets a generic one.
     * @param error caught exception
     * @return exception safe to show in the browser
     */
    @TestVisible
    private static AuraHandledException toAuraException(Exception error) {
        String message = error instanceof AcmeErpException ? error.getMessage() : GENERIC_ERROR;
        AuraHandledException auraError = new AuraHandledException(message);
        auraError.setMessage(message);
        return auraError;
    }
}
