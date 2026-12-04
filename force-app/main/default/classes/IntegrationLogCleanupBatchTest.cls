@IsTest
private class IntegrationLogCleanupBatchTest {
    private static final Integer OLD_LOGS = 5;
    private static final Integer RECENT_LOGS = 3;

    @TestSetup
    static void setupData() {
        TestDataFactory.createIntegrationUser();
        TestDataFactory.createLogs(OLD_LOGS, 40);
        TestDataFactory.createLogs(RECENT_LOGS, 1);
    }

    @IsTest
    static void shouldDeleteOnlyExpiredLogsWhenBatchRuns() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();

            Test.startTest();
            Database.executeBatch(new IntegrationLogCleanupBatch(30), IntegrationLogCleanupBatch.BATCH_SIZE);
            Test.stopTest();

            Assert.areEqual(RECENT_LOGS, [SELECT COUNT() FROM IntegrationLog__c WHERE Source__c = 'TestDataFactory'], 'Only recent logs remain');
            IntegrationLog__c summary = [SELECT Level__c, Message__c FROM IntegrationLog__c WHERE Source__c = 'IntegrationLogCleanupBatch.finish'];
            Assert.areEqual('INFO', summary.Level__c, 'Clean run logs at INFO');
            Assert.isTrue(summary.Message__c.startsWith('Deleted ' + OLD_LOGS + ' logs older than 30 days'), 'Summary message expected');
        }
    }

    @IsTest
    static void shouldUseConfiguredRetentionWhenNoArgumentGiven() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            IntegrationSettings.cached.LogRetentionDays__c = 60;

            Test.startTest();
            Database.executeBatch(new IntegrationLogCleanupBatch(), IntegrationLogCleanupBatch.BATCH_SIZE);
            Test.stopTest();

            Assert.areEqual(OLD_LOGS + RECENT_LOGS, [SELECT COUNT() FROM IntegrationLog__c WHERE Source__c = 'TestDataFactory'], 'Nothing is older than 60 days');
        }
    }

    @IsTest
    static void shouldWarnWhenSomeDeletesFail() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();
            IntegrationLogCleanupBatch batch = new IntegrationLogCleanupBatch(0);
            batch.failedCount = 1;

            Test.startTest();
            batch.finish(null);
            Test.stopTest();

            IntegrationLog__c summary = [SELECT Level__c, Message__c FROM IntegrationLog__c WHERE Source__c = 'IntegrationLogCleanupBatch.finish'];
            Assert.areEqual('WARN', summary.Level__c, 'Failures log at WARN');
            Assert.isTrue(summary.Message__c.contains('older than 1 days'), 'Retention is at least one day');
        }
    }

    @IsTest
    static void shouldScheduleDailyJobWhenAsked() {
        System.runAs(TestDataFactory.integrationUser()) {
            Test.startTest();
            Id cronId = IntegrationLogCleanupBatch.scheduleDaily('Integration log cleanup test');
            Test.stopTest();

            CronTrigger scheduledJob = [SELECT CronExpression FROM CronTrigger WHERE Id = :cronId];
            Assert.areEqual(IntegrationLogCleanupBatch.DAILY_CRON, scheduledJob.CronExpression, 'Daily cron expected');
        }
    }

    @IsTest
    static void shouldStartBatchWhenScheduleFires() {
        System.runAs(TestDataFactory.integrationUser()) {
            TestDataFactory.configureErp();

            Test.startTest();
            new IntegrationLogCleanupBatch().execute((SchedulableContext) null);
            Test.stopTest();

            Assert.areEqual(1, [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'BatchApex' AND ApexClass.Name = 'IntegrationLogCleanupBatch'], 'Batch started by the scheduler');
        }
    }
}
