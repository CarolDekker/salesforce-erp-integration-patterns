/**
 * Test data and configuration for the ERP integration tests.
 * Custom metadata cannot be inserted in tests, so configureErp() injects in-memory records
 * into the @TestVisible caches. Call it at the start of every test method: static state
 * is reset between @TestSetup and each test.
 */
@IsTest
public class TestDataFactory {
    public static final String COMPANY_01 = '01';
    public static final String COMPANY_02 = '02';
    public static final String INACTIVE_COMPANY = '99';
    public static final String CUSTOMER_CODE = 'C0001';
    public static final Decimal UNIT_PRICE = 100;

    /**
     * Two active companies, one inactive, a Default and a company 02 credit policy, and
     * settings with a small page size and chain depth.
     */
    public static void configureErp() {
        ErpCompanyRegistry.companiesByCode = new Map<String, ErpCompany__mdt>{
            COMPANY_01 => company('Company01', 'Company 01', COMPANY_01, 'AcmeErpCompany01', true),
            COMPANY_02 => company('Company02', 'Company 02', COMPANY_02, 'AcmeErpCompany02', true),
            INACTIVE_COMPANY => company('Company99', 'Company 99', INACTIVE_COMPANY, 'AcmeErpCompany99', false)
        };
        CreditLimitService.policiesByCompany = new Map<String, CreditPolicy__mdt>{
            'Default' => policy(80, 100, 100, 30),
            COMPANY_02 => policy(70, 95, 500, 15)
        };
        IntegrationSettings.cached = new IntegrationSetting__mdt(
            TimeoutMs__c = 10000,
            PageSize__c = 2,
            MaxChainDepth__c = 3,
            LogRetentionDays__c = 30,
            MinimumLogLevel__c = 'DEBUG'
        );
    }

    /**
     * Builds an in-memory ERP company. MasterLabel and DeveloperName are read-only on
     * custom metadata, so the record is built through JSON.
     */
    public static ErpCompany__mdt company(String developerName, String label, String code, String namedCredential, Boolean isActive) {
        Map<String, Object> fields = new Map<String, Object>{
            'DeveloperName' => developerName,
            'MasterLabel' => label,
            'CompanyCode__c' => code,
            'NamedCredential__c' => namedCredential,
            'IsActive__c' => isActive
        };
        return (ErpCompany__mdt) JSON.deserialize(JSON.serialize(fields), ErpCompany__mdt.class);
    }

    /**
     * Builds an in-memory credit policy.
     */
    public static CreditPolicy__mdt policy(Decimal warningPercent, Decimal blockPercent, Decimal minimumAmount, Decimal maxOverdueDays) {
        return new CreditPolicy__mdt(
            WarningThresholdPercent__c = warningPercent,
            BlockThresholdPercent__c = blockPercent,
            MinimumOrderAmount__c = minimumAmount,
            MaxOverdueDays__c = maxOverdueDays
        );
    }

    /**
     * Creates a customer account.
     */
    public static Account createCustomer(String customerCode, String companyCode, Boolean doInsert) {
        Account customer = new Account(Name = 'Test Customer ' + (customerCode ?? 'none'), ErpCustomerCode__c = customerCode, CompanyCode__c = companyCode);
        if (doInsert) {
            insert customer;
        }
        return customer;
    }

    /**
     * Creates a Draft order with itemCount lines of quantity 1 at UNIT_PRICE.
     */
    public static SalesOrder__c createDraftOrder(Id accountId, String companyCode, Integer itemCount) {
        SalesOrder__c order = new SalesOrder__c(Account__c = accountId, CompanyCode__c = companyCode, Status__c = 'Draft');
        insert order;
        List<SalesOrderItem__c> items = new List<SalesOrderItem__c>();
        for (Integer index = 0; index < itemCount; index++) {
            items.add(new SalesOrderItem__c(SalesOrder__c = order.Id, ProductCode__c = 'P-' + index, Quantity__c = 1, UnitPrice__c = UNIT_PRICE));
        }
        insert items;
        return order;
    }

    /**
     * Creates orders that were already sent to the ERP.
     */
    public static List<SalesOrder__c> createSubmittedOrders(Id accountId, String companyCode, Integer count, String status) {
        List<SalesOrder__c> orders = new List<SalesOrder__c>();
        for (Integer index = 0; index < count; index++) {
            orders.add(new SalesOrder__c(Account__c = accountId, CompanyCode__c = companyCode, Status__c = status, ErpOrderNumber__c = 'ERP-' + (1000 + index)));
        }
        insert orders;
        return orders;
    }

    /**
     * Creates a Queued sales target run for company 01, December 2026.
     */
    public static SyncRun__c createRun() {
        SyncRun__c run = new SyncRun__c(JobType__c = SalesTargetSyncService.JOB_TYPE, CompanyCode__c = COMPANY_01, Period__c = '2026-12', Status__c = 'Queued', StartedAt__c = System.now());
        insert run;
        return run;
    }

    /**
     * Creates logs and backdates them.
     */
    public static List<IntegrationLog__c> createLogs(Integer count, Integer daysAgo) {
        List<IntegrationLog__c> logs = new List<IntegrationLog__c>();
        for (Integer index = 0; index < count; index++) {
            logs.add(new IntegrationLog__c(Level__c = 'INFO', Source__c = 'TestDataFactory', Message__c = 'Log ' + index));
        }
        insert logs;
        Datetime createdDate = System.now().addDays(-daysAgo);
        for (IntegrationLog__c log : logs) {
            Test.setCreatedDate(log.Id, createdDate);
        }
        return logs;
    }

    /** Last name that identifies the integration test user. */
    public static final String INTEGRATION_USER_LAST_NAME = 'ErpIntegrationTestUser';

    /**
     * Creates a user with the AcmeErpIntegration and AcmeErpLogAdmin permission sets.
     * The services query and write in user mode, so field-level security must come from
     * the permission sets, exactly as in production. Runs inside System.runAs to keep the
     * setup-object DML (User, PermissionSetAssignment) apart from the test records.
     */
    public static User createIntegrationUser() {
        User integrationUser;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            String uniqueKey = String.valueOf(Math.abs(Crypto.getRandomInteger()));
            integrationUser = new User(
                Alias = 'erpint',
                Email = UserInfo.getUserEmail(),
                Username = 'erpint' + uniqueKey + '.' + UserInfo.getUserName(),
                LastName = INTEGRATION_USER_LAST_NAME,
                ProfileId = UserInfo.getProfileId(),
                TimeZoneSidKey = 'America/Sao_Paulo',
                LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'en_US'
            );
            insert integrationUser;
            List<PermissionSetAssignment> assignments = new List<PermissionSetAssignment>();
            for (PermissionSet permissionSet : [SELECT Id FROM PermissionSet WHERE Name IN ('AcmeErpIntegration', 'AcmeErpLogAdmin')]) {
                assignments.add(new PermissionSetAssignment(AssigneeId = integrationUser.Id, PermissionSetId = permissionSet.Id));
            }
            insert assignments;
        }
        return integrationUser;
    }

    /**
     * @return the user created by createIntegrationUser()
     */
    public static User integrationUser() {
        return [SELECT Id FROM User WHERE LastName = :INTEGRATION_USER_LAST_NAME LIMIT 1];
    }
}
