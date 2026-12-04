@IsTest
private class CreditLimitServiceTest {
    private static final Decimal CREDIT_LIMIT = 10000;

    @IsTest
    static void shouldApproveWhenUsageStaysBelowWarning() {
        TestDataFactory.configureErp();
        CreditLimitService.CreditEvaluation result = CreditLimitService.evaluate(snapshot(1000, 0), 2000, TestDataFactory.COMPANY_01);
        Assert.areEqual('APPROVED', result.decision, '30% usage should be approved');
        Assert.areEqual(30.00, result.usagePercentAfterOrder, 'Usage after order expected');
        Assert.areEqual(7000, result.availableAfterOrder, 'Available credit after order expected');
        Assert.isTrue(result.reasons.isEmpty(), 'No reasons for an approval');
    }

    @IsTest
    static void shouldWarnWhenUsageCrossesWarningThreshold() {
        TestDataFactory.configureErp();
        CreditLimitService.CreditEvaluation result = CreditLimitService.evaluate(snapshot(6000, 0), 2500, TestDataFactory.COMPANY_01);
        Assert.areEqual('WARNING', result.decision, '85% usage is above the 80% warning threshold');
    }

    @IsTest
    static void shouldBlockWhenUsageCrossesBlockThreshold() {
        TestDataFactory.configureErp();
        CreditLimitService.CreditEvaluation result = CreditLimitService.evaluate(snapshot(9000, 0), 1500, TestDataFactory.COMPANY_01);
        Assert.areEqual('BLOCKED', result.decision, '105% usage must be blocked');
        Assert.areEqual(-500, result.availableAfterOrder, 'Negative available credit expected');
    }

    @IsTest
    static void shouldBlockWhenOrderIsBelowMinimum() {
        TestDataFactory.configureErp();
        CreditLimitService.CreditEvaluation result = CreditLimitService.evaluate(snapshot(0, 0), 50, TestDataFactory.COMPANY_01);
        Assert.areEqual('BLOCKED', result.decision, 'Orders below the minimum are blocked');
        Assert.isTrue(result.reasons[0].contains('below the minimum'), 'Minimum reason expected');
    }

    @IsTest
    static void shouldBlockWhenInvoicesAreOverdueTooLong() {
        TestDataFactory.configureErp();
        CreditLimitService.CreditEvaluation result = CreditLimitService.evaluate(snapshot(0, 45), 1000, TestDataFactory.COMPANY_01);
        Assert.areEqual('BLOCKED', result.decision, '45 overdue days exceed the 30-day policy');
    }

    @IsTest
    static void shouldBlockWhenCustomerHasNoCreditLimit() {
        TestDataFactory.configureErp();
        CreditLimitService.CreditSnapshot noLimit = snapshot(0, 0);
        noLimit.creditLimit = 0;
        CreditLimitService.CreditEvaluation result = CreditLimitService.evaluate(noLimit, 1000, TestDataFactory.COMPANY_01);
        Assert.areEqual('BLOCKED', result.decision, 'No credit limit means blocked');
        Assert.isNull(result.usagePercentAfterOrder, 'Usage cannot be computed without a limit');
    }

    @IsTest
    static void shouldUseCompanyPolicyWhenOneExists() {
        TestDataFactory.configureErp();
        CreditLimitService.CreditEvaluation company02 = CreditLimitService.evaluate(snapshot(6000, 0), 1500, TestDataFactory.COMPANY_02);
        CreditLimitService.CreditEvaluation company01 = CreditLimitService.evaluate(snapshot(6000, 0), 1500, TestDataFactory.COMPANY_01);
        Assert.areEqual('WARNING', company02.decision, '75% is above the 70% warning of company 02');
        Assert.areEqual('APPROVED', company01.decision, '75% is below the 80% warning of the Default policy');
    }

    @IsTest
    static void shouldThrowWhenNoPolicyExists() {
        TestDataFactory.configureErp();
        CreditLimitService.policiesByCompany = new Map<String, CreditPolicy__mdt>();
        try {
            CreditLimitService.getPolicy('01');
            Assert.fail('Missing Default policy must raise an exception');
        } catch (AcmeErpException erpError) {
            Assert.isTrue(erpError.getMessage().contains('No credit policy'), 'Policy error expected');
        }
    }

    @IsTest
    static void shouldThrowWhenSnapshotIsNull() {
        TestDataFactory.configureErp();
        try {
            CreditLimitService.evaluate(null, 100, '01');
            Assert.fail('Null snapshot must raise an exception');
        } catch (AcmeErpException erpError) {
            Assert.isTrue(erpError.getMessage().contains('snapshot is required'), 'Snapshot error expected');
        }
    }

    @IsTest
    static void shouldLoadDeployedPoliciesWhenCacheIsEmpty() {
        CreditLimitService.policiesByCompany = null;
        Integer deployed = [SELECT COUNT() FROM CreditPolicy__mdt];
        if (deployed == 0) {
            return;
        }
        Assert.isNotNull(CreditLimitService.getPolicy(null), 'Default policy should be found');
    }

    @IsTest
    static void shouldParseSnapshotAndEncodeCodeWhenErpAnswers() {
        TestDataFactory.configureErp();
        AcmeErpMock mock = new AcmeErpMock().addRoute('GET', '/customers/', 200, AcmeErpMock.ok(AcmeErpMock.credit(CREDIT_LIMIT, 2500, 3)));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        CreditLimitService.CreditSnapshot result = CreditLimitService.fetchSnapshot(new AcmeErpClient('01'), 'C 01', null);
        Test.stopTest();

        Assert.areEqual(CREDIT_LIMIT, result.creditLimit, 'Credit limit should be parsed');
        Assert.areEqual(3, result.maxOverdueDays, 'Overdue days should be parsed');
        Assert.areEqual('callout:AcmeErpCompany01/customers/C+01/credit', mock.requests[0].getEndpoint(), 'Customer code must be URL-encoded');
    }

    @IsTest
    static void shouldThrowWhenErpReturnsNoCreditData() {
        TestDataFactory.configureErp();
        Test.setMock(HttpCalloutMock.class, new AcmeErpMock().addRoute('GET', '/customers/', 200, AcmeErpMock.ok(null)));

        Test.startTest();
        try {
            CreditLimitService.fetchSnapshot(new AcmeErpClient('01'), 'C0001', null);
            Assert.fail('Empty data must raise an exception');
        } catch (AcmeErpException erpError) {
            Assert.isTrue(erpError.getMessage().contains('no credit data'), 'Empty data error expected');
        }
        Test.stopTest();
    }

    @IsTest
    static void shouldThrowWhenCustomerCodeIsBlank() {
        TestDataFactory.configureErp();
        try {
            CreditLimitService.fetchSnapshot(new AcmeErpClient('01'), '', null);
            Assert.fail('Blank customer code must raise an exception');
        } catch (AcmeErpException erpError) {
            Assert.isTrue(erpError.getMessage().contains('customer code are required'), 'Input error expected');
        }
    }

    private static CreditLimitService.CreditSnapshot snapshot(Decimal usedAmount, Integer overdueDays) {
        CreditLimitService.CreditSnapshot result = new CreditLimitService.CreditSnapshot();
        result.creditLimit = CREDIT_LIMIT;
        result.usedAmount = usedAmount;
        result.maxOverdueDays = overdueDays;
        return result;
    }
}
