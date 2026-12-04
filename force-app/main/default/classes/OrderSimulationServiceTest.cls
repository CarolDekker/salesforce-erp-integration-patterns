@IsTest
private class OrderSimulationServiceTest {
    @TestSetup
    static void setupData() {
        TestDataFactory.createIntegrationUser();
        Account customer = TestDataFactory.createCustomer(TestDataFactory.CUSTOMER_CODE, TestDataFactory.COMPANY_01, true);
        TestDataFactory.createDraftOrder(customer.Id, TestDataFactory.COMPANY_01, 3);
    }

    @IsTest
    static void shouldReturnTotalsAndCreditWhenErpAnswers() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            AcmeErpMock mock = happyMock();
            Test.setMock(HttpCalloutMock.class, mock);

            Test.startTest();
            OrderSimulationService.SimulationResult result = OrderSimulationService.simulate(orderId());
            Test.stopTest();

            Assert.isTrue(result.success, 'Simulation should succeed: ' + result.message);
            Assert.areEqual(354, result.grandTotal, 'Grand total = 300 items + 39 tax + 15 freight');
            Assert.areEqual('APPROVED', result.credit.decision, 'Low usage should be approved');
            Assert.areEqual(1, result.lines.size(), 'Lines from the ERP should be returned');
            Map<String, Object> payload = (Map<String, Object>) JSON.deserializeUntyped(mock.lastRequest('POST', '/orders/simulate').getBody());
            Assert.areEqual(TestDataFactory.CUSTOMER_CODE, payload.get('customerCode'), 'Customer code must be sent');
            Assert.areEqual(3, ((List<Object>) payload.get('items')).size(), 'All items must be sent');
        }
    }

    @IsTest
    static void shouldReturnFailureAndKeepLogsWhenErpRejects() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('POST', '/orders/simulate', 422, AcmeErpMock.failure('INVALID_PRODUCT', 'Unknown product P-1')));

            Test.startTest();
            OrderSimulationService.SimulationResult result = OrderSimulationService.simulate(orderId());
            Test.stopTest();

            Assert.isFalse(result.success, 'Simulation should fail');
            Assert.isTrue(result.message.contains('INVALID_PRODUCT'), 'ERP code should be returned');
            Assert.areEqual(2, [SELECT COUNT() FROM IntegrationLog__c WHERE Level__c = 'ERROR'], 'Callout log and service log must be committed');
        }
    }

    @IsTest
    static void shouldFailWhenErpReturnsEmptySimulation() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('POST', '/orders/simulate', 200, AcmeErpMock.ok(new Map<String, Object>())));

            Test.startTest();
            OrderSimulationService.SimulationResult result = OrderSimulationService.simulate(orderId());
            Test.stopTest();

            Assert.isTrue(result.message.contains('empty simulation'), 'Empty simulation error expected');
        }
    }

    @IsTest
    static void shouldFailWhenAccountHasNoCustomerCode() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Account customer = [SELECT Id FROM Account LIMIT 1];
            customer.ErpCustomerCode__c = null;
            update customer;

            OrderSimulationService.SimulationResult result = OrderSimulationService.simulate(orderId());

            Assert.isTrue(result.message.contains('no ERP Customer Code'), 'Customer code error expected');
        }
    }

    @IsTest
    static void shouldFailWhenOrderHasNoItems() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            delete [SELECT Id FROM SalesOrderItem__c];

            OrderSimulationService.SimulationResult result = OrderSimulationService.simulate(orderId());

            Assert.isTrue(result.message.contains('has no items'), 'No items error expected');
        }
    }

    @IsTest
    static void shouldFailWhenCompanyCodeIsBlank() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            SalesOrder__c order = [SELECT Id FROM SalesOrder__c LIMIT 1];
            order.CompanyCode__c = null;
            update order;

            OrderSimulationService.SimulationResult result = OrderSimulationService.simulate(order.Id);

            Assert.isTrue(result.message.contains('Company Code'), 'Company code error expected');
        }
    }

    @IsTest
    static void shouldThrowWhenOrderIsNull() {
        System.runAs(TestDataFactory.integrationUser()) {
            try {
                OrderSimulationService.validateForErp(null);
                Assert.fail('Null order must raise an exception');
            } catch (AcmeErpException erpError) {
                Assert.areEqual('Sales order is required.', erpError.getMessage(), 'Null order error expected');
            }
        }
    }

    private static Id orderId() {
        return [SELECT Id FROM SalesOrder__c LIMIT 1].Id;
    }

    private static AcmeErpMock happyMock() {
        return new AcmeErpMock()
            .addRoute('POST', '/orders/simulate', 200, AcmeErpMock.ok(AcmeErpMock.simulation(300, 39, 15)))
            .addRoute('GET', '/customers/' + TestDataFactory.CUSTOMER_CODE + '/credit', 200, AcmeErpMock.ok(AcmeErpMock.credit(10000, 1000, 0)));
    }
}
