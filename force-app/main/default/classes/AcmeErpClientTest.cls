@IsTest
private class AcmeErpClientTest {
    @IsTest
    static void shouldCallNamedCredentialWithTenantHeadersWhenGetSucceeds() {
        TestDataFactory.configureErp();
        AcmeErpMock mock = new AcmeErpMock().addRoute('GET', '/ping', 200, AcmeErpMock.ok(new Map<String, Object>{ 'pong' => true }));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        AcmeErpClient.Response response = new AcmeErpClient(TestDataFactory.COMPANY_02).get('/ping', 'Ping', null);
        Test.stopTest();

        HttpRequest sent = mock.requests[0];
        Assert.areEqual(200, response.statusCode, 'Status code should be returned');
        Assert.areEqual('callout:AcmeErpCompany02/ping', sent.getEndpoint(), 'Endpoint must use the company Named Credential');
        Assert.areEqual('02', sent.getHeader('X-Company-Code'), 'Company header must be sent');
        Assert.areEqual(IntegrationLogger.getCorrelationId(), sent.getHeader('X-Correlation-Id'), 'Correlation id must be sent');
        Assert.areEqual('INFO', IntegrationLogger.getBuffer()[0].Level__c, 'A successful call is logged at INFO');
    }

    @IsTest
    static void shouldSendJsonBodyAndExtraHeadersWhenPosting() {
        TestDataFactory.configureErp();
        AcmeErpMock mock = new AcmeErpMock().addRoute('POST', '/things', 201, AcmeErpMock.ok(null));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        new AcmeErpClient(TestDataFactory.COMPANY_01).post('/things', new Map<String, Object>{ 'name' => 'A' }, 'CreateThing', null, new Map<String, String>{ 'Idempotency-Key' => 'abc' });
        Test.stopTest();

        HttpRequest sent = mock.requests[0];
        Assert.areEqual('application/json', sent.getHeader('Content-Type'), 'JSON content type expected');
        Assert.areEqual('abc', sent.getHeader('Idempotency-Key'), 'Extra header expected');
        Assert.areEqual('{"name":"A"}', sent.getBody(), 'Payload should be serialized');
    }

    @IsTest
    static void shouldThrowWithErpCodeWhenHttp200CarriesBusinessError() {
        TestDataFactory.configureErp();
        Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', '/ping', 200, AcmeErpMock.failure('CUSTOMER_BLOCKED', 'Customer is blocked')));

        Test.startTest();
        try {
            new AcmeErpClient(TestDataFactory.COMPANY_01).get('/ping', 'Ping', null);
            Assert.fail('A success=false body must raise an exception even with HTTP 200');
        } catch (AcmeErpException erpError) {
            Assert.areEqual(200, erpError.statusCode, 'HTTP status should be kept');
            Assert.areEqual('CUSTOMER_BLOCKED', erpError.erpErrorCode, 'ERP code should be kept');
            Assert.isTrue(erpError.getMessage().contains('Customer is blocked'), 'ERP message should be surfaced');
        }
        Test.stopTest();
        Assert.areEqual('ERROR', IntegrationLogger.getBuffer()[0].Level__c, 'A business error is logged at ERROR');
    }

    @IsTest
    static void shouldThrowHttpCodeWhenServerFailsWithoutBody() {
        TestDataFactory.configureErp();
        Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', '/ping', 500, ''));

        Test.startTest();
        try {
            new AcmeErpClient(TestDataFactory.COMPANY_01).get('/ping', 'Ping', null);
            Assert.fail('HTTP 500 must raise an exception');
        } catch (AcmeErpException erpError) {
            Assert.areEqual('HTTP_500', erpError.erpErrorCode, 'HTTP status becomes the error code when there is no body');
        }
        Test.stopTest();
    }

    @IsTest
    static void shouldThrowInvalidJsonWhenBodyIsNotJson() {
        TestDataFactory.configureErp();
        Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', '/ping', 200, '<html>maintenance</html>'));

        Test.startTest();
        try {
            new AcmeErpClient(TestDataFactory.COMPANY_01).get('/ping', 'Ping', null);
            Assert.fail('A non-JSON body must raise an exception');
        } catch (AcmeErpException erpError) {
            Assert.areEqual('INVALID_JSON', erpError.erpErrorCode, 'Invalid JSON error code expected');
        }
        Test.stopTest();
    }

    @IsTest
    static void shouldThrowUnreachableWhenCalloutTimesOut() {
        TestDataFactory.configureErp();
        Test.setMock(HttpCalloutMock.class, new AcmeErpMock().simulateTimeout());

        Test.startTest();
        try {
            new AcmeErpClient(TestDataFactory.COMPANY_01).get('/ping', 'Ping', null);
            Assert.fail('A timeout must raise an exception');
        } catch (AcmeErpException erpError) {
            Assert.isNull(erpError.statusCode, 'No status code without a response');
            Assert.isTrue(erpError.getMessage().contains('unreachable'), 'Message should say the ERP is unreachable');
        }
        Test.stopTest();
    }

    @IsTest
    static void shouldAddLeadingSlashAndExposeMetaWhenPathHasNoSlash() {
        TestDataFactory.configureErp();
        AcmeErpMock mock = new AcmeErpMock().addRoute('GET', '/items', 200, AcmeErpMock.page(new List<Object>(), 1, 4));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        AcmeErpClient.Response response = new AcmeErpClient(TestDataFactory.COMPANY_01).get('items', 'ListItems', null);
        Test.stopTest();

        Assert.areEqual('callout:AcmeErpCompany01/items', mock.requests[0].getEndpoint(), 'Leading slash should be added');
        Assert.areEqual(4, response.getMeta().get('totalPages'), 'Meta block should be exposed');
    }

    @IsTest
    static void shouldReturnEmptyMetaWhenBodyHasNone() {
        TestDataFactory.configureErp();
        Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', '/list', 200, '[1,2]'));

        Test.startTest();
        AcmeErpClient.Response response = new AcmeErpClient(TestDataFactory.COMPANY_01).get('/list', 'List', null);
        Test.stopTest();

        Assert.isTrue(response.getMeta().isEmpty(), 'Meta should be empty when absent');
        Assert.areEqual(2, ((List<Object>) response.envelope.get('data')).size(), 'A bare array is wrapped as data');
    }

    @IsTest
    static void shouldThrowWhenPathIsBlank() {
        TestDataFactory.configureErp();
        try {
            new AcmeErpClient(TestDataFactory.COMPANY_01).get(' ', 'Ping', null);
            Assert.fail('A blank path must raise an exception');
        } catch (AcmeErpException erpError) {
            Assert.isTrue(erpError.getMessage().contains('path is required'), 'Path error expected');
        }
    }

    @IsTest
    static void shouldExposeCompanyCodeWhenCreated() {
        TestDataFactory.configureErp();
        Assert.areEqual('01', new AcmeErpClient(TestDataFactory.COMPANY_01).getCompanyCode(), 'Company code should be exposed');
    }
}
