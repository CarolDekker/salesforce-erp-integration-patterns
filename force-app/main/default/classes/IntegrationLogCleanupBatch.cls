/**
 * Deletes Integration Logs older than IntegrationSetting__mdt.LogRetentionDays__c.
 * Also schedulable, so one class covers "what to delete" and "when to run".
 * Run it as a user with Modify All on Integration Log (see the AcmeErpLogAdmin permission
 * set), because logs are Private and sharing is enforced.
 *
 * @example
 * IntegrationLogCleanupBatch.scheduleDaily('Integration log cleanup');
 * Database.executeBatch(new IntegrationLogCleanupBatch(), 2000);
 */
public with sharing class IntegrationLogCleanupBatch implements Database.Batchable<SObject>, Database.Stateful, Schedulable {
    /** Every day at 02:00. */
    public static final String DAILY_CRON = '0 0 2 * * ?';
    /** Records per execute() call. */
    public static final Integer BATCH_SIZE = 2000;

    private static final String SOURCE = 'IntegrationLogCleanupBatch.finish';

    private final Integer retentionDays;
    @TestVisible
    private Integer deletedCount = 0;
    @TestVisible
    private Integer failedCount = 0;

    /** Uses the retention configured in IntegrationSetting__mdt. */
    public IntegrationLogCleanupBatch() {
        this(IntegrationSettings.logRetentionDays());
    }

    /**
     * @param retentionDays logs created more than this many days ago are deleted (minimum 1)
     */
    public IntegrationLogCleanupBatch(Integer retentionDays) {
        this.retentionDays = Math.max(retentionDays ?? 1, 1);
    }

    /**
     * @param context batch context
     * @return logs older than the retention period
     */
    public Database.QueryLocator start(Database.BatchableContext context) {
        Map<String, Object> binds = new Map<String, Object>{ 'cutoff' => System.now().addDays(-retentionDays) };
        return Database.getQueryLocatorWithBinds(
            'SELECT Id FROM IntegrationLog__c WHERE CreatedDate < :cutoff ORDER BY CreatedDate',
            binds,
            AccessLevel.USER_MODE
        );
    }

    /**
     * Deletes one chunk with partial success.
     * @param context batch context
     * @param scope logs to delete
     */
    public void execute(Database.BatchableContext context, List<IntegrationLog__c> scope) {
        for (Database.DeleteResult result : Database.delete(scope, false, AccessLevel.USER_MODE)) {
            if (result.isSuccess()) {
                deletedCount++;
            } else {
                failedCount++;
            }
        }
    }

    /**
     * Writes one summary log entry.
     * @param context batch context
     */
    public void finish(Database.BatchableContext context) {
        String message = 'Deleted ' + deletedCount + ' logs older than ' + retentionDays + ' days; ' + failedCount + ' could not be deleted.';
        if (failedCount > 0) {
            IntegrationLogger.warn(SOURCE, message);
        } else {
            IntegrationLogger.info(SOURCE, message);
        }
        IntegrationLogger.flush();
    }

    /**
     * Scheduler entry point: starts the batch.
     * @param context schedulable context
     */
    public void execute(SchedulableContext context) {
        Database.executeBatch(new IntegrationLogCleanupBatch(), BATCH_SIZE);
    }

    /**
     * Schedules the cleanup every day at 02:00.
     * @param jobName unique name for the scheduled job
     * @return CronTrigger Id
     */
    public static Id scheduleDaily(String jobName) {
        return System.schedule(jobName, DAILY_CRON, new IntegrationLogCleanupBatch());
    }
}
