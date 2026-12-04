/**
 * LWC entry points for salesTargetSyncPanel: list companies, start a run, poll its progress.
 */
public with sharing class SalesTargetSyncController {
    /** Company option for a lightning-combobox. */
    public class CompanyOption {
        @AuraEnabled
        public String label;
        @AuraEnabled
        public String value;
    }

    /**
     * @return active ERP companies as combobox options
     */
    @AuraEnabled(cacheable=true)
    public static List<CompanyOption> getCompanies() {
        List<CompanyOption> options = new List<CompanyOption>();
        for (ErpCompany__mdt company : ErpCompanyRegistry.getActiveCompanies()) {
            CompanyOption option = new CompanyOption();
            option.label = company.CompanyCode__c + ' - ' + company.MasterLabel;
            option.value = company.CompanyCode__c;
            options.add(option);
        }
        return options;
    }

    /**
     * Creates a SyncRun__c and enqueues the first page.
     * @param companyCode ERP company code
     * @param year target year
     * @param month target month
     * @return Id of the SyncRun__c to poll
     */
    @AuraEnabled
    public static Id startSync(String companyCode, Integer year, Integer month) {
        try {
            SyncRun__c run = SalesTargetSyncService.createRun(companyCode, year, month);
            Id jobId = System.enqueueJob(new SalesTargetSyncQueueable(run.Id, companyCode, year, month));
            Database.update(new SyncRun__c(Id = run.Id, LastJobId__c = jobId), AccessLevel.USER_MODE);
            return run.Id;
        } catch (AcmeErpException erpError) {
            throw toAuraException(erpError.getMessage());
        } catch (Exception unexpected) {
            throw toAuraException('The sync could not be started. Check that you have the Acme ERP Integration permission set.');
        }
    }

    /**
     * Not cacheable on purpose: the panel polls it and must always get fresh numbers.
     * @param runId SyncRun__c Id
     * @return the run, or null when it is not visible to the user
     */
    @AuraEnabled
    public static SyncRun__c getRun(Id runId) {
        List<SyncRun__c> runs = [
            SELECT
                Id,
                Name,
                CompanyCode__c,
                Period__c,
                Status__c,
                PagesProcessed__c,
                TotalPages__c,
                RecordsReceived__c,
                RecordsUpserted__c,
                RecordsFailed__c,
                ErrorMessage__c,
                StartedAt__c,
                FinishedAt__c
            FROM SyncRun__c
            WHERE Id = :runId
            WITH USER_MODE
            LIMIT 1
        ];
        return runs.isEmpty() ? null : runs[0];
    }

    private static AuraHandledException toAuraException(String message) {
        AuraHandledException auraError = new AuraHandledException(message);
        auraError.setMessage(message);
        return auraError;
    }
}
