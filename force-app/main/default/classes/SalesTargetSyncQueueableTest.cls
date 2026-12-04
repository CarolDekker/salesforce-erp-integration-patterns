@IsTest
private class SalesTargetSyncQueueableTest {
    private static final Integer YEAR = 2026;
    private static final Integer MONTH = 12;
    private static final String TARGETS_PATH = '/sales-targets';

    @TestSetup
    static void setupData() {
        TestDataFactory.createIntegrationUser();
        TestDataFactory.createRun();
        insert new SalesTarget__c(Name = 'Existing', ErpTargetKey__c = 'K1', TargetAmount__c = 1);
    }

    @IsTest
    static void shouldCompleteRunWhenErpHasOnePage() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            List<Object> rows = new List<Object>{ AcmeErpMock.targetRow('K1', 5000), AcmeErpMock.targetRow('K2', 7000) };
            AcmeErpMock mock = new AcmeErpMock().addRoute('GET', TARGETS_PATH, 200, AcmeErpMock.page(rows, 1, 1));
            Test.setMock(HttpCalloutMock.class, mock);

            Test.startTest();
            new SalesTargetSyncQueueable(runId(), '01', YEAR, MONTH).execute(null);
            Test.stopTest();

            SyncRun__c run = loadRun();
            Assert.areEqual('Completed', run.Status__c, 'Run should complete');
            Assert.areEqual(1, run.PagesProcessed__c, 'One page processed');
            Assert.areEqual(2, run.RecordsUpserted__c, 'Two rows upserted');
            Assert.isNotNull(run.FinishedAt__c, 'Finish time set');
            Assert.areEqual(2, [SELECT COUNT() FROM SalesTarget__c], 'K1 is updated, not duplicated');
            Assert.areEqual(5000, [SELECT TargetAmount__c FROM SalesTarget__c WHERE ErpTargetKey__c = 'K1'].TargetAmount__c, 'Existing target updated');
            Assert.areEqual('/sales-targets?year=2026&month=12&page=1&pageSize=2', mock.requests[0].getEndpoint().substringAfter('AcmeErpCompany01'), 'Paging parameters sent');
        }
    }

    @IsTest
    static void shouldPrepareNextPageWhenErpHasMorePages() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', TARGETS_PATH, 200, AcmeErpMock.page(new List<Object>{ AcmeErpMock.targetRow('K2', 10) }, 1, 3)));

            Test.startTest();
            new SalesTargetSyncQueueable(runId(), '01', YEAR, MONTH).execute(null);
            Test.stopTest();

            SyncRun__c run = loadRun();
            Assert.areEqual('Running', run.Status__c, 'Run continues');
            Assert.areEqual(3, run.TotalPages__c, 'Total pages recorded');
            Assert.isNotNull(SalesTargetSyncQueueable.nextJobForTest, 'Next page job should be built');
            Assert.areEqual(2, SalesTargetSyncQueueable.nextJobForTest.page, 'Next job reads page 2');
        }
    }

    @IsTest
    static void shouldFailRunWhenChainDepthIsReached() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            IntegrationSettings.cached.MaxChainDepth__c = 1;
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', TARGETS_PATH, 200, AcmeErpMock.page(new List<Object>(), 1, 99)));

            Test.startTest();
            new SalesTargetSyncQueueable(runId(), '01', YEAR, MONTH).execute(null);
            Test.stopTest();

            SyncRun__c run = loadRun();
            Assert.areEqual('Failed', run.Status__c, 'Runaway chain must stop');
            Assert.isTrue(run.ErrorMessage__c.contains('MaxChainDepth'), 'Reason recorded');
            Assert.isNull(SalesTargetSyncQueueable.nextJobForTest, 'No next job after the guard');
        }
    }

    @IsTest
    static void shouldFailRunWhenErpIsDown() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', TARGETS_PATH, 503, AcmeErpMock.failure('MAINTENANCE', 'Back soon')));

            Test.startTest();
            new SalesTargetSyncQueueable(runId(), '01', YEAR, MONTH).execute(null);
            Test.stopTest();

            SyncRun__c run = loadRun();
            Assert.areEqual('Failed', run.Status__c, 'Run fails');
            Assert.isTrue(run.ErrorMessage__c.startsWith('Page 1 could not be read'), 'Read error recorded');
            Assert.areEqual(2, [SELECT COUNT() FROM IntegrationLog__c WHERE Level__c = 'ERROR'], 'Callout and job errors are logged');
        }
    }

    @IsTest
    static void shouldCountRowsWithoutKeyAsFailed() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            List<Object> rows = new List<Object>{ AcmeErpMock.targetRow(null, 10), AcmeErpMock.targetRow('K3', 20) };
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', TARGETS_PATH, 200, AcmeErpMock.page(rows, 1, 1)));

            Test.startTest();
            new SalesTargetSyncQueueable(runId(), '01', YEAR, MONTH).execute(null);
            Test.stopTest();

            SyncRun__c run = loadRun();
            Assert.areEqual(2, run.RecordsReceived__c, 'Both rows received');
            Assert.areEqual(1, run.RecordsUpserted__c, 'One row saved');
            Assert.areEqual(1, run.RecordsFailed__c, 'Row without key failed');
        }
    }

    @IsTest
    static void shouldCountRejectedRowsWhenUpsertFails() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Map<String, Object> tooLong = AcmeErpMock.targetRow('K4', 10);
            tooLong.put('salesRepCode', 'R'.repeat(30));
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', TARGETS_PATH, 200, AcmeErpMock.page(new List<Object>{ tooLong }, 1, 1)));

            Test.startTest();
            new SalesTargetSyncQueueable(runId(), '01', YEAR, MONTH).execute(null);
            Test.stopTest();

            Assert.areEqual(1, loadRun().RecordsFailed__c, 'Row rejected by field length is counted');
        }
    }

    private static Id runId() {
        return [SELECT Id FROM SyncRun__c LIMIT 1].Id;
    }

    private static SyncRun__c loadRun() {
        return [
            SELECT Status__c, PagesProcessed__c, TotalPages__c, RecordsReceived__c, RecordsUpserted__c, RecordsFailed__c, ErrorMessage__c, FinishedAt__c
            FROM SyncRun__c
            LIMIT 1
        ];
    }
}
