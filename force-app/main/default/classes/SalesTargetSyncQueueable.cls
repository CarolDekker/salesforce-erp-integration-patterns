/**
 * Imports one page of monthly sales targets per execution and re-enqueues itself for the
 * next page, carrying the running totals. Each execution gets fresh governor limits, so
 * any number of pages can be imported without hitting heap, CPU or callout limits.
 *
 * Inside every execution the callout comes first and the DML second.
 * A chain-depth guard (IntegrationSetting__mdt.MaxChainDepth__c) stops a runaway chain if
 * the ERP keeps answering hasMore = true.
 *
 * @example
 * System.enqueueJob(new SalesTargetSyncQueueable(run.Id, '01', 2026, 12));
 */
public with sharing class SalesTargetSyncQueueable implements Queueable, Database.AllowsCallouts {
    private static final String SOURCE = 'SalesTargetSyncQueueable.execute';

    /**
     * Apex tests cannot chain Queueables (only the first job runs), so tests keep the next
     * job here instead of enqueueing it.
     */
    @TestVisible
    private static Boolean chainingEnabled = !Test.isRunningTest();

    @TestVisible
    private static SalesTargetSyncQueueable nextJobForTest;

    private final Id runId;
    private final String companyCode;
    private final Integer year;
    private final Integer month;
    @TestVisible
    private final Integer page;
    private final SalesTargetSyncService.RunTotals totals;

    /**
     * Starts a run at page 1.
     * @param runId SyncRun__c that tracks the run
     * @param companyCode ERP company code
     * @param year target year
     * @param month target month
     */
    public SalesTargetSyncQueueable(Id runId, String companyCode, Integer year, Integer month) {
        this(runId, companyCode, year, month, 1, new SalesTargetSyncService.RunTotals());
    }

    private SalesTargetSyncQueueable(Id runId, String companyCode, Integer year, Integer month, Integer page, SalesTargetSyncService.RunTotals totals) {
        this.runId = runId;
        this.companyCode = companyCode;
        this.year = year;
        this.month = month;
        this.page = page;
        this.totals = totals;
    }

    /**
     * Fetches the current page, saves it, records progress and enqueues the next page.
     * @param context Queueable context (job Id)
     */
    public void execute(QueueableContext context) {
        Id jobId = context?.getJobId();

        // 1. Callout. No DML has happened in this transaction yet.
        SalesTargetSyncService.TargetPage targetPage;
        try {
            AcmeErpClient client = new AcmeErpClient(companyCode);
            targetPage = SalesTargetSyncService.fetchPage(client, year, month, page, IntegrationSettings.pageSize());
        } catch (AcmeErpException erpError) {
            fail(jobId, 'Page ' + page + ' could not be read: ' + erpError.getMessage(), erpError);
            return;
        }

        // 2. DML.
        try {
            SalesTargetSyncService.SaveOutcome outcome = SalesTargetSyncService.savePage(targetPage.rows, companyCode, year, month);
            totals.pagesProcessed++;
            totals.totalPages = targetPage.totalPages ?? totals.totalPages;
            totals.received += targetPage.rows.size();
            totals.upserted += outcome.upserted;
            totals.failed += outcome.failed;
        } catch (Exception saveError) {
            fail(jobId, 'Page ' + page + ' could not be saved: ' + saveError.getMessage(), saveError);
            return;
        }

        if (!targetPage.hasMore) {
            SalesTargetSyncService.recordProgress(runId, totals, SalesTargetSyncService.STATUS_COMPLETED, jobId, null);
            IntegrationLogger.info(SOURCE, 'Sales target sync finished: ' + totals.upserted + ' upserted, ' + totals.failed + ' failed.');
            IntegrationLogger.flush();
            return;
        }
        if (totals.pagesProcessed >= IntegrationSettings.maxChainDepth()) {
            fail(jobId, 'Stopped after ' + totals.pagesProcessed + ' pages: MaxChainDepth reached while the ERP still reports more pages.', null);
            return;
        }

        SalesTargetSyncService.recordProgress(runId, totals, SalesTargetSyncService.STATUS_RUNNING, jobId, null);
        IntegrationLogger.flush();
        enqueueNextPage();
    }

    private void enqueueNextPage() {
        SalesTargetSyncQueueable nextJob = new SalesTargetSyncQueueable(runId, companyCode, year, month, page + 1, totals);
        if (chainingEnabled) {
            System.enqueueJob(nextJob);
        } else {
            nextJobForTest = nextJob;
        }
    }

    private void fail(Id jobId, String message, Exception error) {
        if (error == null) {
            IntegrationLogger.warn(SOURCE, message);
        } else {
            IntegrationLogger.error(SOURCE, message, error);
        }
        SalesTargetSyncService.recordProgress(runId, totals, SalesTargetSyncService.STATUS_FAILED, jobId, message);
        IntegrationLogger.flush();
    }
}
