/**
 * Imports monthly sales targets from the ERP, one page at a time. Each page is fetched
 * (callout) and only then saved (DML), and the run progress is kept on SyncRun__c so an
 * LWC panel can follow the chained Queueables.
 */
public with sharing class SalesTargetSyncService {
    /** Value stored in SyncRun__c.JobType__c. */
    public static final String JOB_TYPE = 'SalesTargets';
    public static final String STATUS_QUEUED = 'Queued';
    public static final String STATUS_RUNNING = 'Running';
    public static final String STATUS_COMPLETED = 'Completed';
    public static final String STATUS_FAILED = 'Failed';

    private static final String OPERATION = 'GetSalesTargets';
    private static final String SOURCE = 'SalesTargetSyncService.savePage';
    private static final Integer MAX_ROW_ERRORS_LOGGED = 10;

    /** One row of GET /sales-targets. */
    public class TargetRow {
        public String key;
        public String salesRepCode;
        public String productLine;
        public Decimal targetAmount;
        public Decimal achievedAmount;
    }

    /** One page of GET /sales-targets. */
    public class TargetPage {
        public List<TargetRow> rows = new List<TargetRow>();
        public Integer page;
        public Integer totalPages;
        public Boolean hasMore = false;
    }

    /** Counts of one saved page. */
    public class SaveOutcome {
        public Integer upserted = 0;
        public Integer failed = 0;
    }

    /** Running totals carried from one Queueable to the next. */
    public class RunTotals {
        public Integer pagesProcessed = 0;
        public Integer totalPages;
        public Integer received = 0;
        public Integer upserted = 0;
        public Integer failed = 0;
    }

    /** Envelope of GET /sales-targets. */
    public class TargetPageEnvelope {
        public List<TargetRow> data;
        public PageMeta meta;
    }

    /** meta block of a paged response. */
    public class PageMeta {
        public Integer page;
        public Integer totalPages;
        public Boolean hasMore;
    }

    /**
     * Validates the request and creates the SyncRun__c that tracks it.
     * @param companyCode ERP company code (must be active)
     * @param year four-digit year
     * @param month 1 to 12
     * @return the inserted run, Status Queued
     * @throws AcmeErpException on invalid input
     */
    public static SyncRun__c createRun(String companyCode, Integer year, Integer month) {
        ErpCompanyRegistry.getActiveCompany(companyCode);
        if (year == null || year < 2000 || year > 2100) {
            throw new AcmeErpException('Year must be between 2000 and 2100.');
        }
        if (month == null || month < 1 || month > 12) {
            throw new AcmeErpException('Month must be between 1 and 12.');
        }
        SyncRun__c run = new SyncRun__c(
            JobType__c = JOB_TYPE,
            CompanyCode__c = companyCode,
            Period__c = year + '-' + String.valueOf(month).leftPad(2, '0'),
            Status__c = STATUS_QUEUED,
            StartedAt__c = System.now()
        );
        Database.insert(run, AccessLevel.USER_MODE);
        return run;
    }

    /**
     * Reads one page from the ERP. Callout only.
     * @param client ERP client for the company
     * @param year target year
     * @param month target month
     * @param page 1-based page number
     * @param pageSize rows per page
     * @return the page
     * @throws AcmeErpException on ERP errors
     */
    public static TargetPage fetchPage(AcmeErpClient client, Integer year, Integer month, Integer page, Integer pageSize) {
        String path = '/sales-targets?year=' + year + '&month=' + month + '&page=' + page + '&pageSize=' + pageSize;
        AcmeErpClient.Response response = client.get(path, OPERATION, null);
        TargetPageEnvelope envelope = (TargetPageEnvelope) JSON.deserialize(response.body, TargetPageEnvelope.class);

        TargetPage result = new TargetPage();
        result.rows = envelope?.data ?? new List<TargetRow>();
        result.page = envelope?.meta?.page ?? page;
        result.totalPages = envelope?.meta?.totalPages;
        result.hasMore = envelope?.meta?.hasMore == true;
        return result;
    }

    /**
     * Upserts a page of targets by ERP key with partial success. DML only.
     * @param rows rows from the ERP
     * @param companyCode ERP company code
     * @param year target year
     * @param month target month
     * @return counts of upserted and failed rows
     */
    public static SaveOutcome savePage(List<TargetRow> rows, String companyCode, Integer year, Integer month) {
        SaveOutcome outcome = new SaveOutcome();
        if (rows == null || rows.isEmpty()) {
            return outcome;
        }
        List<SalesTarget__c> targets = new List<SalesTarget__c>();
        for (TargetRow row : rows) {
            if (String.isBlank(row?.key)) {
                outcome.failed++;
                continue;
            }
            targets.add(toRecord(row, companyCode, year, month));
        }
        if (outcome.failed > 0) {
            IntegrationLogger.warn(SOURCE, outcome.failed + ' target rows had no ERP key and were skipped.');
        }
        if (targets.isEmpty()) {
            return outcome;
        }
        List<Database.UpsertResult> results = Database.upsert(targets, SalesTarget__c.ErpTargetKey__c, false, AccessLevel.USER_MODE);
        for (Integer index = 0; index < results.size(); index++) {
            if (results[index].isSuccess()) {
                outcome.upserted++;
                continue;
            }
            outcome.failed++;
            if (outcome.failed <= MAX_ROW_ERRORS_LOGGED) {
                IntegrationLogger.warn(SOURCE, 'Target ' + targets[index].ErpTargetKey__c + ' rejected: ' + results[index].getErrors()[0].getMessage());
            }
        }
        return outcome;
    }

    /**
     * Writes the current totals to the run.
     * @param runId SyncRun__c Id
     * @param totals running totals
     * @param status new status
     * @param jobId current AsyncApexJob Id, may be null
     * @param errorMessage error to store, may be null
     */
    public static void recordProgress(Id runId, RunTotals totals, String status, Id jobId, String errorMessage) {
        SyncRun__c run = new SyncRun__c(
            Id = runId,
            Status__c = status,
            PagesProcessed__c = totals.pagesProcessed,
            TotalPages__c = totals.totalPages,
            RecordsReceived__c = totals.received,
            RecordsUpserted__c = totals.upserted,
            RecordsFailed__c = totals.failed,
            LastJobId__c = jobId,
            ErrorMessage__c = errorMessage?.left(32768)
        );
        if (status == STATUS_COMPLETED || status == STATUS_FAILED) {
            run.FinishedAt__c = System.now();
        }
        Database.update(run, AccessLevel.USER_MODE);
    }

    private static SalesTarget__c toRecord(TargetRow row, String companyCode, Integer year, Integer month) {
        String name = (row.salesRepCode ?? '?') + ' ' + (row.productLine ?? '') + ' ' + year + '-' + String.valueOf(month).leftPad(2, '0');
        return new SalesTarget__c(
            Name = name.normalizeSpace().left(80),
            ErpTargetKey__c = row.key,
            CompanyCode__c = companyCode,
            SalesRepCode__c = row.salesRepCode,
            ProductLine__c = row.productLine,
            Year__c = year,
            Month__c = month,
            TargetAmount__c = row.targetAmount,
            AchievedAmount__c = row.achievedAmount,
            LastSyncedAt__c = System.now()
        );
    }
}
