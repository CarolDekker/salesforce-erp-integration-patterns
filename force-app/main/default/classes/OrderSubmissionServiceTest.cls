@IsTest
private class OrderSubmissionServiceTest {
    private static final String CREDIT_PATH = '/customers/' + TestDataFactory.CUSTOMER_CODE + '/credit';

    @TestSetup
    static void setupData() {
        TestDataFactory.createIntegrationUser();
        Account customer = TestDataFactory.createCustomer(TestDataFactory.CUSTOMER_CODE, TestDataFactory.COMPANY_01, true);
        TestDataFactory.createDraftOrder(customer.Id, TestDataFactory.COMPANY_01, 2);
    }

    @IsTest
    static void shouldCreateInErpThenSaveWhenCreditIsApproved() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            AcmeErpMock mock = baseMock(1000).addRoute('POST', '/orders', 201, AcmeErpMock.ok(AcmeErpMock.erpOrder('ERP-5001', 'RECEIVED', 260)));
            Test.setMock(HttpCalloutMock.class, mock);
            Id orderId = orderId();

            Test.startTest();
            OrderSubmissionService.SubmissionResult result = OrderSubmissionService.submit(orderId);
            Test.stopTest();

            SalesOrder__c saved = [SELECT Status__c, ErpOrderNumber__c, ErpTotalAmount__c, CreditDecision__c, LastSyncedAt__c FROM SalesOrder__c WHERE Id = :orderId];
            Assert.isTrue(result.submitted, 'Order should be submitted: ' + result.message);
            Assert.areEqual('Submitted', saved.Status__c, 'ERP RECEIVED maps to Submitted');
            Assert.areEqual('ERP-5001', saved.ErpOrderNumber__c, 'ERP number should be saved');
            Assert.areEqual(260, saved.ErpTotalAmount__c, 'ERP total should be saved');
            Assert.areEqual('APPROVED', saved.CreditDecision__c, 'Credit decision should be saved');
            Assert.isNotNull(saved.LastSyncedAt__c, 'Sync time should be saved');
            Assert.areEqual(String.valueOf(orderId), mock.lastRequest('POST', '/orders').getHeader('Idempotency-Key'), 'Order Id is the idempotency key');
        }
    }

    @IsTest
    static void shouldStillSubmitWhenCreditIsWarning() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, baseMock(7900).addRoute('POST', '/orders', 201, AcmeErpMock.ok(AcmeErpMock.erpOrder('ERP-5002', 'APPROVED', null))));

            Test.startTest();
            OrderSubmissionService.SubmissionResult result = OrderSubmissionService.submit(orderId());
            Test.stopTest();

            Assert.isTrue(result.submitted, 'A warning does not stop the order');
            Assert.areEqual('WARNING', result.credit.decision, 'Warning decision expected');
            Assert.areEqual('Approved', result.status, 'ERP APPROVED maps to Approved');
        }
    }

    @IsTest
    static void shouldNotCallCreateWhenCreditIsBlocked() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            AcmeErpMock mock = baseMock(9900);
            Test.setMock(HttpCalloutMock.class, mock);
            Id orderId = orderId();

            Test.startTest();
            OrderSubmissionService.SubmissionResult result = OrderSubmissionService.submit(orderId);
            Test.stopTest();

            SalesOrder__c saved = [SELECT Status__c, CreditDecision__c, ErpStatusMessage__c FROM SalesOrder__c WHERE Id = :orderId];
            Assert.isFalse(result.submitted, 'Blocked order must not be submitted');
            Assert.areEqual(1, mock.countRequests('POST', '/orders/simulate'), 'Simulation is called exactly once');
            Assert.isNull(findCreate(mock), 'POST /orders must not be called');
            Assert.areEqual('Draft', saved.Status__c, 'Order stays Draft');
            Assert.areEqual('BLOCKED', saved.CreditDecision__c, 'Blocked decision is saved');
            Assert.isTrue(saved.ErpStatusMessage__c.startsWith('Blocked by credit policy'), 'Reason is saved on the order');
        }
    }

    @IsTest
    static void shouldSaveErpMessageWhenCreateFails() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, baseMock(1000).addRoute('POST', '/orders', 200, AcmeErpMock.failure('CUSTOMER_BLOCKED', 'Customer blocked by finance')));
            Id orderId = orderId();

            Test.startTest();
            OrderSubmissionService.SubmissionResult result = OrderSubmissionService.submit(orderId);
            Test.stopTest();

            SalesOrder__c saved = [SELECT Status__c, ErpStatusMessage__c FROM SalesOrder__c WHERE Id = :orderId];
            Assert.isFalse(result.submitted, 'Failed create must not mark the order submitted');
            Assert.areEqual('Draft', saved.Status__c, 'Order stays Draft');
            Assert.isTrue(saved.ErpStatusMessage__c.contains('CUSTOMER_BLOCKED'), 'ERP error is saved on the order');
        }
    }

    @IsTest
    static void shouldFailWhenErpReturnsNoOrderNumber() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, baseMock(1000).addRoute('POST', '/orders', 201, AcmeErpMock.ok(new Map<String, Object>{ 'status' => 'RECEIVED' })));

            Test.startTest();
            OrderSubmissionService.SubmissionResult result = OrderSubmissionService.submit(orderId());
            Test.stopTest();

            Assert.isFalse(result.submitted, 'Missing number must not mark the order submitted');
            Assert.isTrue(result.message.contains('no order number'), 'Missing number error expected');
        }
    }

    @IsTest
    static void shouldThrowWhenOrderIsNotDraft() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            SalesOrder__c order = [SELECT Id FROM SalesOrder__c LIMIT 1];
            order.Status__c = 'Shipped';
            update order;

            try {
                OrderSubmissionService.submit(order.Id);
                Assert.fail('Only Draft orders can be submitted');
            } catch (AcmeErpException erpError) {
                Assert.isTrue(erpError.getMessage().contains('Only Draft orders'), 'Draft error expected');
            }
        }
    }

    private static Id orderId() {
        return [SELECT Id FROM SalesOrder__c LIMIT 1].Id;
    }

    private static AcmeErpMock baseMock(Decimal usedCredit) {
        return new AcmeErpMock()
            .addRoute('POST', '/orders/simulate', 200, AcmeErpMock.ok(AcmeErpMock.simulation(200, 26, 0)))
            .addRoute('GET', CREDIT_PATH, 200, AcmeErpMock.ok(AcmeErpMock.credit(10000, usedCredit, 0)));
    }

    private static HttpRequest findCreate(AcmeErpMock mock) {
        for (HttpRequest request : mock.requests) {
            if (request.getMethod() == 'POST' && request.getEndpoint().endsWith('/orders')) {
                return request;
            }
        }
        return null;
    }
}
