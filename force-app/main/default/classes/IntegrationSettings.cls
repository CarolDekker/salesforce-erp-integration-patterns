/**
 * Reads the Default record of IntegrationSetting__mdt once per transaction and exposes
 * typed, range-checked values. Falls back to safe defaults when the record is missing.
 */
public with sharing class IntegrationSettings {
    private static final String DEFAULT_RECORD = 'Default';
    private static final Integer MAX_CALLOUT_TIMEOUT_MS = 120000;
    private static final Integer DEFAULT_TIMEOUT_MS = 30000;
    private static final Integer DEFAULT_PAGE_SIZE = 200;
    private static final Integer DEFAULT_MAX_CHAIN_DEPTH = 50;
    private static final Integer DEFAULT_RETENTION_DAYS = 30;
    private static final String DEFAULT_LOG_LEVEL = 'INFO';

    @TestVisible
    private static IntegrationSetting__mdt cached;

    /**
     * @return the active settings record (custom metadata or built-in defaults)
     */
    public static IntegrationSetting__mdt get() {
        if (cached == null) {
            cached = IntegrationSetting__mdt.getInstance(DEFAULT_RECORD);
        }
        if (cached == null) {
            cached = new IntegrationSetting__mdt(
                TimeoutMs__c = DEFAULT_TIMEOUT_MS,
                PageSize__c = DEFAULT_PAGE_SIZE,
                MaxChainDepth__c = DEFAULT_MAX_CHAIN_DEPTH,
                LogRetentionDays__c = DEFAULT_RETENTION_DAYS,
                MinimumLogLevel__c = DEFAULT_LOG_LEVEL
            );
        }
        return cached;
    }

    /**
     * @return callout timeout in milliseconds, between 1 and 120000
     */
    public static Integer timeoutMs() {
        return clamp(get().TimeoutMs__c, DEFAULT_TIMEOUT_MS, 1, MAX_CALLOUT_TIMEOUT_MS);
    }

    /**
     * @return rows requested per page by paged imports, between 1 and 2000
     */
    public static Integer pageSize() {
        return clamp(get().PageSize__c, DEFAULT_PAGE_SIZE, 1, 2000);
    }

    /**
     * @return maximum number of times a paged Queueable may re-enqueue itself
     */
    public static Integer maxChainDepth() {
        return clamp(get().MaxChainDepth__c, DEFAULT_MAX_CHAIN_DEPTH, 1, 1000);
    }

    /**
     * @return number of days Integration Logs are kept
     */
    public static Integer logRetentionDays() {
        return clamp(get().LogRetentionDays__c, DEFAULT_RETENTION_DAYS, 1, 3650);
    }

    /**
     * @return minimum log level name (DEBUG, INFO, WARN or ERROR)
     */
    public static String minimumLogLevel() {
        String level = get().MinimumLogLevel__c;
        return String.isBlank(level) ? DEFAULT_LOG_LEVEL : level.trim().toUpperCase();
    }

    private static Integer clamp(Decimal value, Integer fallback, Integer minValue, Integer maxValue) {
        if (value == null) {
            return fallback;
        }
        Integer result = value.intValue();
        return Math.min(Math.max(result, minValue), maxValue);
    }
}
