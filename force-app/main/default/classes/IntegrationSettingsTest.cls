@IsTest
private class IntegrationSettingsTest {
    @IsTest
    static void shouldUseDefaultsWhenFieldsAreBlank() {
        IntegrationSettings.cached = new IntegrationSetting__mdt();
        Assert.areEqual(30000, IntegrationSettings.timeoutMs(), 'Default timeout expected');
        Assert.areEqual(200, IntegrationSettings.pageSize(), 'Default page size expected');
        Assert.areEqual(50, IntegrationSettings.maxChainDepth(), 'Default chain depth expected');
        Assert.areEqual(30, IntegrationSettings.logRetentionDays(), 'Default retention expected');
        Assert.areEqual('INFO', IntegrationSettings.minimumLogLevel(), 'Default log level expected');
    }

    @IsTest
    static void shouldClampValuesWhenOutOfRange() {
        IntegrationSettings.cached = new IntegrationSetting__mdt(TimeoutMs__c = 999999, PageSize__c = 0, MaxChainDepth__c = -5, LogRetentionDays__c = 99999, MinimumLogLevel__c = ' warn ');
        Assert.areEqual(120000, IntegrationSettings.timeoutMs(), 'Timeout is capped at the platform maximum');
        Assert.areEqual(1, IntegrationSettings.pageSize(), 'Page size is at least 1');
        Assert.areEqual(1, IntegrationSettings.maxChainDepth(), 'Chain depth is at least 1');
        Assert.areEqual(3650, IntegrationSettings.logRetentionDays(), 'Retention is capped');
        Assert.areEqual('WARN', IntegrationSettings.minimumLogLevel(), 'Level is trimmed and upper-cased');
    }

    @IsTest
    static void shouldReturnRecordWhenCacheIsEmpty() {
        IntegrationSettings.cached = null;
        Assert.isNotNull(IntegrationSettings.get(), 'Deployed record or built-in defaults expected');
        Assert.isTrue(IntegrationSettings.timeoutMs() > 0, 'Timeout must be positive');
    }
}
