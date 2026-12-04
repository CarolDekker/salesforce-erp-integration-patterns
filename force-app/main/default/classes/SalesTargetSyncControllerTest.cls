@IsTest
private class SalesTargetSyncControllerTest {
    @TestSetup
    static void setupData() {
        TestDataFactory.createIntegrationUser();
    }

    @IsTest
    static void shouldListActiveCompaniesWhenAsked() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            List<SalesTargetSyncController.CompanyOption> options = SalesTargetSyncController.getCompanies();
            Assert.areEqual(2, options.size(), 'Inactive company excluded');
            Assert.areEqual('01 - Company 01', options[0].label, 'Label combines code and name');
            Assert.areEqual('01', options[0].value, 'Value is the company code');
        }
    }

    @IsTest
    static void shouldCreateRunAndEnqueueJobWhenInputIsValid() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', '/sales-targets', 200, AcmeErpMock.page(new List<Object>{ AcmeErpMock.targetRow('K1', 10) }, 1, 1)));

            Test.startTest();
            Id runId = SalesTargetSyncController.startSync('01', 2026, 12);
            Test.stopTest();

            SyncRun__c run = SalesTargetSyncController.getRun(runId);
            Assert.areEqual('2026-12', run.Period__c, 'Period stored as YYYY-MM');
            Assert.areEqual('Completed', run.Status__c, 'Queued job ran at stopTest');
            Assert.areEqual(1, [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'SalesTargetSyncQueueable'], 'One Queueable enqueued');
            Assert.isNotNull([SELECT LastJobId__c FROM SyncRun__c WHERE Id = :runId].LastJobId__c, 'Job Id stored on the run');
        }
    }

    @IsTest
    static void shouldThrowAuraExceptionWhenMonthIsInvalid() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Assert.areEqual('Month must be between 1 and 12.', startErrorFor('01', 2026, 13), 'Validation message should reach the user');
        }
    }

    @IsTest
    static void shouldThrowAuraExceptionWhenYearIsMissing() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Assert.areEqual('Year must be between 2000 and 2100.', startErrorFor('01', null, 5), 'Validation message should reach the user');
        }
    }

    @IsTest
    static void shouldThrowAuraExceptionWhenCompanyIsInactive() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            Assert.areEqual('ERP company 99 is inactive.', startErrorFor(TestDataFactory.INACTIVE_COMPANY, 2026, 5), 'Validation message should reach the user');
        }
    }

    @IsTest
    static void shouldReturnNullWhenRunDoesNotExist() {
        System.runAs(TestDataFactory.integrationUser()) {
            SyncRun__c run = TestDataFactory.createRun();
            Id deletedId = run.Id;
            delete run;
            Assert.isNull(SalesTargetSyncController.getRun(deletedId), 'Deleted run is not returned');
        }
    }

    private static String startErrorFor(String companyCode, Integer year, Integer month) {
        try {
            SalesTargetSyncController.startSync(companyCode, year, month);
        } catch (AuraHandledException auraError) {
            Assert.areEqual(0, [SELECT COUNT() FROM SyncRun__c], 'No run is created for invalid input');
            return auraError.getMessage();
        }
        return 'no exception';
    }
}
