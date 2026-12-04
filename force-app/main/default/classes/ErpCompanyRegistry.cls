/**
 * Resolves an ERP company (tenant) code to its ErpCompany__mdt record, which names the
 * Named Credential to call. Each company has its own OAuth client, so switching tenant
 * means switching Named Credential, never switching credentials inside Apex.
 */
public with sharing class ErpCompanyRegistry {
    @TestVisible
    private static Map<String, ErpCompany__mdt> companiesByCode;

    /**
     * Returns the active company for a code or throws a configuration error.
     * @param companyCode ERP company code, for example 01
     * @return the matching active ErpCompany__mdt record
     * @throws AcmeErpException when the code is blank, unknown or inactive
     * @example
     * ErpCompany__mdt company = ErpCompanyRegistry.getActiveCompany('01');
     */
    public static ErpCompany__mdt getActiveCompany(String companyCode) {
        if (String.isBlank(companyCode)) {
            throw new AcmeErpException('ERP company code is required.');
        }
        ErpCompany__mdt company = getCompaniesByCode().get(companyCode.trim());
        if (company == null) {
            throw new AcmeErpException('ERP company ' + companyCode + ' is not configured.');
        }
        if (!company.IsActive__c) {
            throw new AcmeErpException('ERP company ' + companyCode + ' is inactive.');
        }
        if (String.isBlank(company.NamedCredential__c)) {
            throw new AcmeErpException('ERP company ' + companyCode + ' has no Named Credential.');
        }
        return company;
    }

    /**
     * @return active companies ordered by company code
     */
    public static List<ErpCompany__mdt> getActiveCompanies() {
        List<String> codes = new List<String>(getCompaniesByCode().keySet());
        codes.sort();
        List<ErpCompany__mdt> activeCompanies = new List<ErpCompany__mdt>();
        for (String code : codes) {
            ErpCompany__mdt company = companiesByCode.get(code);
            if (company.IsActive__c) {
                activeCompanies.add(company);
            }
        }
        return activeCompanies;
    }

    private static Map<String, ErpCompany__mdt> getCompaniesByCode() {
        if (companiesByCode == null) {
            companiesByCode = new Map<String, ErpCompany__mdt>();
            for (ErpCompany__mdt company : ErpCompany__mdt.getAll().values()) {
                if (String.isNotBlank(company.CompanyCode__c)) {
                    companiesByCode.put(company.CompanyCode__c, company);
                }
            }
        }
        return companiesByCode;
    }
}
