@IsTest
private class OrderStatusServiceTest {
    @TestSetup
    static void setupData() {
        TestDataFactory.createIntegrationUser();
        Account customer = TestDataFactory.createCustomer(TestDataFactory.CUSTOMER_CODE, TestDataFactory.COMPANY_01, true);
        TestDataFactory.createSubmittedOrders(customer.Id, TestDataFactory.COMPANY_01, 1, 'Submitted');
    }

    @IsTest
    static void shouldUpdateAndPublishEventWhenErpStatusChanged() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', '/orders/ERP-1000', 200, AcmeErpMock.ok(AcmeErpMock.erpOrder('ERP-1000', 'SHIPPED', 480))));
            SalesOrder__c order = [SELECT Id FROM SalesOrder__c LIMIT 1];

            Test.startTest();
            OrderStatusService.RefreshResult result = OrderStatusService.refreshStatuses(new Set<Id>{ order.Id });
            Test.stopTest();

            SalesOrder__c saved = [SELECT Status__c, ErpStatusMessage__c, ErpTotalAmount__c, LastSyncedAt__c FROM SalesOrder__c WHERE Id = :order.Id];
            Assert.areEqual(1, result.checked, 'One order checked');
            Assert.areEqual(1, result.changed, 'One order changed');
            Assert.areEqual(1, result.eventsPublished, 'One event published');
            Assert.areEqual('Shipped', saved.Status__c, 'ERP SHIPPED maps to Shipped');
            Assert.areEqual('Status SHIPPED', saved.ErpStatusMessage__c, 'ERP message saved');
            Assert.areEqual(480, saved.ErpTotalAmount__c, 'ERP total saved');
            Assert.isNotNull(saved.LastSyncedAt__c, 'Sync time saved');
        }
    }

    @IsTest
    static void shouldOnlyTouchSyncTimeWhenStatusIsUnchanged() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', '/orders/ERP-1000', 200, AcmeErpMock.ok(AcmeErpMock.erpOrder('ERP-1000', 'RECEIVED', null))));
            SalesOrder__c order = [SELECT Id FROM SalesOrder__c LIMIT 1];

            Test.startTest();
            OrderStatusService.RefreshResult result = OrderStatusService.refreshStatuses(new Set<Id>{ order.Id });
            Test.stopTest();

            Assert.areEqual(0, result.changed, 'Nothing changed');
            Assert.areEqual(0, result.eventsPublished, 'No event for an unchanged status');
            Assert.isNotNull([SELECT LastSyncedAt__c FROM SalesOrder__c WHERE Id = :order.Id].LastSyncedAt__c, 'Sync time is still updated');
        }
    }

    @IsTest
    static void shouldCountFailureWhenErpDoesNotKnowTheOrder() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock());
            SalesOrder__c order = [SELECT Id FROM SalesOrder__c LIMIT 1];

            Test.startTest();
            OrderStatusService.RefreshResult result = OrderStatusService.refreshStatuses(new Set<Id>{ order.Id });
            Test.stopTest();

            Assert.areEqual(1, result.failed, 'One failure expected');
            Assert.isTrue(result.messages[0].contains('NOT_FOUND'), 'ERP error should be reported');
            Assert.areEqual('Submitted', [SELECT Status__c FROM SalesOrder__c WHERE Id = :order.Id].Status__c, 'Status unchanged on failure');
        }
    }

    @IsTest
    static void shouldCountFailureWhenErpStatusIsUnknown() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', '/orders/ERP-1000', 200, AcmeErpMock.ok(AcmeErpMock.erpOrder('ERP-1000', 'ON_HOLD', null))));
            SalesOrder__c order = [SELECT Id FROM SalesOrder__c LIMIT 1];

            Test.startTest();
            OrderStatusService.RefreshResult result = OrderStatusService.refreshStatuses(new Set<Id>{ order.Id });
            Test.stopTest();

            Assert.areEqual(1, result.failed, 'Unknown status is a failure');
            Assert.isTrue(result.messages[0].contains('Unknown ERP status ON_HOLD'), 'Unknown status reported');
        }
    }

    @IsTest
    static void shouldCountFailureWhenErpReturnsNoData() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', '/orders/ERP-1000', 200, AcmeErpMock.ok(null)));
            SalesOrder__c order = [SELECT Id FROM SalesOrder__c LIMIT 1];

            Test.startTest();
            OrderStatusService.RefreshResult result = OrderStatusService.refreshStatuses(new Set<Id>{ order.Id });
            Test.stopTest();

            Assert.isTrue(result.messages[0].contains('no status'), 'Empty data reported');
        }
    }

    @IsTest
    static void shouldIgnoreOrdersWhenTheyHaveNoErpNumber() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Account customer = [SELECT Id FROM Account LIMIT 1];
            SalesOrder__c draft = TestDataFactory.createDraftOrder(customer.Id, TestDataFactory.COMPANY_01, 1);

            OrderStatusService.RefreshResult result = OrderStatusService.refreshStatuses(new Set<Id>{ draft.Id });

            Assert.areEqual(0, result.checked, 'Draft orders are not sent to the ERP');
        }
    }

    @IsTest
    static void shouldReturnEmptyResultWhenNoIdsArePassed() {
        System.runAs(TestDataFactory.integrationUser()) {
            OrderStatusService.RefreshResult result = OrderStatusService.refreshStatuses(new Set<Id>());
            Assert.areEqual(0, result.checked, 'Nothing to check');
        }
    }

    @IsTest
    static void shouldThrowWhenMoreOrdersThanCalloutLimit() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Account customer = [SELECT Id FROM Account LIMIT 1];
            List<SalesOrder__c> orders = new List<SalesOrder__c>();
            for (Integer index = 0; index < OrderStatusService.MAX_ORDERS_PER_TRANSACTION; index++) {
                orders.add(new SalesOrder__c(Account__c = customer.Id, CompanyCode__c = '01', Status__c = 'Submitted', ErpOrderNumber__c = 'BULK-' + index));
            }
            insert orders;
            Set<Id> orderIds = new Map<Id, SalesOrder__c>([SELECT Id FROM SalesOrder__c]).keySet();

            try {
                OrderStatusService.refreshStatuses(orderIds);
                Assert.fail('More than the callout limit must raise an exception');
            } catch (AcmeErpException erpError) {
                Assert.isTrue(erpError.getMessage().contains('at most 100'), 'Limit error expected');
            }
        }
    }

    @IsTest
    static void shouldMapErpStatusesIgnoringCase() {
        System.runAs(TestDataFactory.integrationUser()) {
            Assert.areEqual('Invoiced', OrderStatusService.toSalesforceStatus(' invoiced '), 'Case and spaces are ignored');
            Assert.areEqual('Cancelled', OrderStatusService.toSalesforceStatus('CANCELLED'), 'CANCELLED maps to Cancelled');
            Assert.isNull(OrderStatusService.toSalesforceStatus(''), 'Blank status maps to null');
        }
    }
}
