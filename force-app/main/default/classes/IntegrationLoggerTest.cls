@IsTest
private class IntegrationLoggerTest {
    @IsTest
    static void shouldMaskSecretValuesWhenBodyContainsCredentials() {
        String masked = IntegrationLogger.mask('{"user":"api","password":"p4ss","access_token":"abc.def","Client_Secret":"xyz"}');
        Assert.areEqual('{"user":"api","password":"***","access_token":"***","Client_Secret":"***"}', masked, 'Secret values must be masked');
    }

    @IsTest
    static void shouldKeepBlankBodyWhenMasking() {
        Assert.isNull(IntegrationLogger.mask(null), 'Null stays null');
    }

    @IsTest
    static void shouldSkipEntriesWhenBelowMinimumLevel() {
        TestDataFactory.configureErp();
        IntegrationSettings.cached.MinimumLogLevel__c = 'WARN';
        IntegrationLogger.info('Test.method', 'ignored');
        IntegrationLogger.warn('Test.method', 'kept');
        Assert.areEqual(1, IntegrationLogger.pendingCount(), 'Only WARN and above should be buffered');
        Assert.areEqual('WARN', IntegrationLogger.getBuffer()[0].Level__c, 'WARN entry expected');
    }

    @IsTest
    static void shouldLogEverythingWhenMinimumLevelIsUnknown() {
        TestDataFactory.configureErp();
        IntegrationSettings.cached.MinimumLogLevel__c = 'VERBOSE';
        IntegrationLogger.info('Test.method', 'kept');
        Assert.areEqual(1, IntegrationLogger.pendingCount(), 'Unknown minimum level should not drop entries');
    }

    @IsTest
    static void shouldCaptureTypeAndStackTraceWhenErrorHasException() {
        TestDataFactory.configureErp();
        IntegrationLogger.error('Test.method', 'Order failed', new AcmeErpException('ERP down'));
        IntegrationLog__c entry = IntegrationLogger.getBuffer()[0];
        Assert.areEqual('ERROR', entry.Level__c, 'ERROR level expected');
        Assert.areEqual('Order failed | AcmeErpException: ERP down', entry.Message__c, 'Message should include type and cause');
    }

    @IsTest
    static void shouldTruncateAndMaskBodiesWhenLoggingCallout() {
        TestDataFactory.configureErp();
        IntegrationLogger.CalloutEntry callout = new IntegrationLogger.CalloutEntry();
        callout.source = 'Test.method';
        callout.httpMethod = 'POST';
        callout.requestBody = '{"token":"abc"}';
        callout.responseBody = 'x'.repeat(140000);
        callout.statusCode = 201;
        callout.durationMs = 15;
        IntegrationLogger.logCallout(callout);
        IntegrationLogger.logCallout(null);

        IntegrationLog__c entry = IntegrationLogger.getBuffer()[0];
        Assert.areEqual(1, IntegrationLogger.pendingCount(), 'Null callout must be ignored');
        Assert.areEqual('{"token":"***"}', entry.RequestBody__c, 'Request body must be masked');
        Assert.areEqual(131072, entry.ResponseBody__c.length(), 'Response body must be truncated to the field size');
        Assert.areEqual(201, entry.StatusCode__c, 'Status code expected');
    }

    @IsTest
    static void shouldInsertAndClearBufferWhenFlushed() {
        TestDataFactory.configureErp();
        IntegrationLogger.info('Test.first', 'one');
        IntegrationLogger.info('Test.second', 'two');

        Test.startTest();
        IntegrationLogger.flush();
        Test.stopTest();

        List<IntegrationLog__c> saved = [SELECT CorrelationId__c FROM IntegrationLog__c];
        Assert.areEqual(2, saved.size(), 'Both entries should be saved');
        Assert.areEqual(saved[0].CorrelationId__c, saved[1].CorrelationId__c, 'Entries of one transaction share the correlation id');
        Assert.areEqual(0, IntegrationLogger.pendingCount(), 'Buffer should be empty after flush');
    }

    @IsTest
    static void shouldNotUseDmlWhenBufferIsEmpty() {
        Test.startTest();
        IntegrationLogger.flush();
        Integer dmlStatements = Limits.getDmlStatements();
        Test.stopTest();
        Assert.areEqual(0, dmlStatements, 'Empty flush must not spend a DML statement');
    }
}
