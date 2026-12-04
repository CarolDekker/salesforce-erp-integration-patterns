@IsTest
private class ErpCompanyRegistryTest {
    @IsTest
    static void shouldReturnCompanyWhenCodeIsActive() {
        TestDataFactory.configureErp();
        ErpCompany__mdt company = ErpCompanyRegistry.getActiveCompany(' 01 ');
        Assert.areEqual('AcmeErpCompany01', company.NamedCredential__c, 'Named Credential of company 01 expected');
    }

    @IsTest
    static void shouldThrowWhenCodeIsBlank() {
        TestDataFactory.configureErp();
        Assert.isTrue(errorFor('').contains('is required'), 'Expected: is required');
    }

    @IsTest
    static void shouldThrowWhenCodeIsUnknown() {
        TestDataFactory.configureErp();
        Assert.isTrue(errorFor('42').contains('is not configured'), 'Expected: is not configured');
    }

    @IsTest
    static void shouldThrowWhenCompanyIsInactive() {
        TestDataFactory.configureErp();
        Assert.isTrue(errorFor(TestDataFactory.INACTIVE_COMPANY).contains('is inactive'), 'Expected: is inactive');
    }

    @IsTest
    static void shouldThrowWhenNamedCredentialIsMissing() {
        TestDataFactory.configureErp();
        ErpCompanyRegistry.companiesByCode.put('77', TestDataFactory.company('Company77', 'Company 77', '77', null, true));
        Assert.isTrue(errorFor('77').contains('has no Named Credential'), 'Expected: has no Named Credential');
    }

    @IsTest
    static void shouldListOnlyActiveCompaniesInCodeOrderWhenAsked() {
        TestDataFactory.configureErp();
        List<ErpCompany__mdt> companies = ErpCompanyRegistry.getActiveCompanies();
        Assert.areEqual(2, companies.size(), 'Inactive company must be excluded');
        Assert.areEqual('01', companies[0].CompanyCode__c, 'Companies should be sorted by code');
        Assert.areEqual('02', companies[1].CompanyCode__c, 'Companies should be sorted by code');
    }

    @IsTest
    static void shouldLoadDeployedRecordsWhenCacheIsEmpty() {
        ErpCompanyRegistry.companiesByCode = null;
        List<ErpCompany__mdt> companies = ErpCompanyRegistry.getActiveCompanies();
        Assert.areEqual(companies.size(), [SELECT COUNT() FROM ErpCompany__mdt WHERE IsActive__c = TRUE AND CompanyCode__c != NULL], 'Every active deployed company should be listed');
    }

    private static String errorFor(String companyCode) {
        try {
            ErpCompanyRegistry.getActiveCompany(companyCode);
        } catch (AcmeErpException erpError) {
            return erpError.getMessage();
        }
        return 'no exception';
    }
}
