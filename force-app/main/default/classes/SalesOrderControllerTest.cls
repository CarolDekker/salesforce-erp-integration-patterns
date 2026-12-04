@IsTest
private class SalesOrderControllerTest {
    @TestSetup
    static void setupData() {
        TestDataFactory.createIntegrationUser();
        Account customer = TestDataFactory.createCustomer(TestDataFactory.CUSTOMER_CODE, TestDataFactory.COMPANY_01, true);
        TestDataFactory.createDraftOrder(customer.Id, TestDataFactory.COMPANY_01, 1);
        TestDataFactory.createSubmittedOrders(customer.Id, TestDataFactory.COMPANY_01, 1, 'Submitted');
    }

    @IsTest
    static void shouldReturnSimulationWhenOrderIsValid() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, flowMock());

            Test.startTest();
            OrderSimulationService.SimulationResult result = SalesOrderController.simulateOrder(draftId());
            Test.stopTest();

            Assert.isTrue(result.success, 'Simulation should succeed: ' + result.message);
        }
    }

    @IsTest
    static void shouldReturnSubmissionWhenOrderIsDraft() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, flowMock());

            Test.startTest();
            OrderSubmissionService.SubmissionResult result = SalesOrderController.submitOrder(draftId());
            Test.stopTest();

            Assert.isTrue(result.submitted, 'Order should be submitted: ' + result.message);
        }
    }

    @IsTest
    static void shouldReturnRefreshWhenOrderWasSubmitted() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, flowMock());
            Id submittedId = [SELECT Id FROM SalesOrder__c WHERE ErpOrderNumber__c != NULL LIMIT 1].Id;

            Test.startTest();
            OrderStatusService.RefreshResult result = SalesOrderController.refreshStatus(submittedId);
            Test.stopTest();

            Assert.areEqual(1, result.changed, 'Status should change to Invoiced');
        }
    }

    @IsTest
    static void shouldThrowAuraExceptionWhenSubmittingNonDraftOrder() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Id submittedId = [SELECT Id FROM SalesOrder__c WHERE ErpOrderNumber__c != NULL LIMIT 1].Id;
            try {
                SalesOrderController.submitOrder(submittedId);
                Assert.fail('AuraHandledException expected');
            } catch (AuraHandledException auraError) {
                Assert.isTrue(auraError.getMessage().contains('Only Draft orders'), 'Business message should reach the user');
            }
        }
    }

    @IsTest
    static void shouldThrowAuraExceptionWhenSimulatingWithoutId() {
        System.runAs(TestDataFactory.integrationUser()) {
            try {
                SalesOrderController.simulateOrder(null);
                Assert.fail('AuraHandledException expected');
            } catch (AuraHandledException auraError) {
                Assert.areEqual('Sales order Id is required.', auraError.getMessage(), 'Selector message should reach the user');
            }
        }
    }

    @IsTest
    static void shouldReturnEmptyRefreshWhenIdIsNull() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            OrderStatusService.RefreshResult result = SalesOrderController.refreshStatus(null);
            Assert.areEqual(0, result.checked, 'A null Id is ignored, not an error');
            Assert.areEqual(0, Limits.getCallouts(), 'No callout for a null Id');
        }
    }

    @IsTest
    static void shouldHideInternalDetailsWhenErrorIsUnexpected() {
        AuraHandledException auraError = SalesOrderController.toAuraException(new DmlException('FIELD_CUSTOM_VALIDATION_EXCEPTION on record 1'));
        Assert.isFalse(auraError.getMessage().contains('FIELD_CUSTOM_VALIDATION_EXCEPTION'), 'Internal details must not reach the browser');
        Assert.isTrue(auraError.getMessage().startsWith('Something went wrong'), 'Generic message expected');
    }

    private static Id draftId() {
        return [SELECT Id FROM SalesOrder__c WHERE Status__c = 'Draft' LIMIT 1].Id;
    }

    private static AcmeErpMock flowMock() {
        return new AcmeErpMock()
            .addRoute('POST', '/orders/simulate', 200, AcmeErpMock.ok(AcmeErpMock.simulation(100, 13, 0)))
            .addRoute('GET', '/customers/', 200, AcmeErpMock.ok(AcmeErpMock.credit(10000, 0, 0)))
            .addRoute('POST', '/orders', 201, AcmeErpMock.ok(AcmeErpMock.erpOrder('ERP-7001', 'RECEIVED', 113)))
            .addRoute('GET', '/orders/', 200, AcmeErpMock.ok(AcmeErpMock.erpOrder('ERP-1000', 'INVOICED', 113)));
    }
}
