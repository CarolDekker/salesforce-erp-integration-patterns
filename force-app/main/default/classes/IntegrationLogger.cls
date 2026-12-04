/**
 * Structured logger for integrations. Entries are buffered in memory and written by
 * flush(), because inserting a log is DML and Apex forbids callouts after uncommitted
 * DML in the same transaction. Call flush() once, after the last callout.
 *
 * Every entry of a transaction shares one correlation id, which is also sent to the
 * ERP as the X-Correlation-Id header so both sides can trace the same request.
 */
public with sharing class IntegrationLogger {
    /** Severity of a log entry, in increasing order. */
    public enum Level {
        DEBUG,
        INFO,
        WARN,
        ERROR
    }

    private static final Integer BODY_LIMIT = 131072;
    private static final Integer MESSAGE_LIMIT = 32768;
    private static final Integer SOURCE_LIMIT = 255;
    private static final Integer ENDPOINT_LIMIT = 255;
    private static final String MASK = '***';
    private static final Pattern SECRET_JSON_VALUE = Pattern.compile(
        '(?i)("(?:password|secret|client_secret|token|access_token|refresh_token|authorization)"\\s*:\\s*")[^"]*(")'
    );

    private static final List<IntegrationLog__c> BUFFER = new List<IntegrationLog__c>();
    private static String correlationId;

    /** Data describing one HTTP callout, filled by AcmeErpClient. */
    public class CalloutEntry {
        public String source;
        public String operation;
        public String companyCode;
        public String httpMethod;
        public String endpoint;
        public String requestBody;
        public String responseBody;
        public Integer statusCode;
        public Long durationMs;
        public String message;
        public Boolean isError = false;
        public Id relatedRecordId;
    }

    /**
     * @return the correlation id shared by every entry of the current transaction
     */
    public static String getCorrelationId() {
        if (correlationId == null) {
            correlationId = UUID.randomUUID().toString();
        }
        return correlationId;
    }

    /**
     * Buffers an INFO entry.
     * @param source class and method, for example OrderStatusService.refreshStatuses
     * @param message what happened
     */
    public static void info(String source, String message) {
        add(Level.INFO, source, message, null);
    }

    /**
     * Buffers a WARN entry.
     * @param source class and method
     * @param message what happened
     */
    public static void warn(String source, String message) {
        add(Level.WARN, source, message, null);
    }

    /**
     * Buffers an ERROR entry with the exception type, message and stack trace.
     * @param source class and method
     * @param message business context of the failure
     * @param error the exception that was caught, may be null
     */
    public static void error(String source, String message, Exception error) {
        IntegrationLog__c entry = add(Level.ERROR, source, message, null);
        if (entry != null && error != null) {
            entry.Message__c = truncate(message + ' | ' + error.getTypeName() + ': ' + error.getMessage(), MESSAGE_LIMIT);
            entry.StackTrace__c = truncate(error.getStackTraceString(), MESSAGE_LIMIT);
        }
    }

    /**
     * Buffers one entry per HTTP callout. Request and response bodies are masked first.
     * @param callout callout details
     */
    public static void logCallout(CalloutEntry callout) {
        if (callout == null) {
            return;
        }
        Level entryLevel = callout.isError ? Level.ERROR : Level.INFO;
        IntegrationLog__c entry = add(entryLevel, callout.source, callout.message, callout.relatedRecordId);
        if (entry == null) {
            return;
        }
        entry.Operation__c = truncate(callout.operation, 80);
        entry.CompanyCode__c = truncate(callout.companyCode, 10);
        entry.HttpMethod__c = callout.httpMethod;
        entry.Endpoint__c = truncate(callout.endpoint, ENDPOINT_LIMIT);
        entry.StatusCode__c = callout.statusCode;
        entry.DurationMs__c = callout.durationMs;
        entry.RequestBody__c = truncate(mask(callout.requestBody), BODY_LIMIT);
        entry.ResponseBody__c = truncate(mask(callout.responseBody), BODY_LIMIT);
    }

    /**
     * @return number of entries waiting to be written
     */
    public static Integer pendingCount() {
        return BUFFER.size();
    }

    /**
     * Writes buffered entries and clears the buffer. This is DML: call it only after the
     * last callout of the transaction. Uses partial success so one bad entry never blocks
     * the others, and system mode so logs are written even for users who cannot see the
     * log object (they are an audit trail, not user data).
     */
    public static void flush() {
        if (BUFFER.isEmpty()) {
            return;
        }
        List<IntegrationLog__c> entries = new List<IntegrationLog__c>(BUFFER);
        BUFFER.clear();
        Database.insert(entries, false, AccessLevel.SYSTEM_MODE);
    }

    /**
     * Replaces the values of secret-looking JSON keys with ***.
     * @param body raw JSON or text
     * @return masked text, or null when body is null
     */
    @TestVisible
    private static String mask(String body) {
        if (String.isBlank(body)) {
            return body;
        }
        return SECRET_JSON_VALUE.matcher(body).replaceAll('$1' + MASK + '$2');
    }

    @TestVisible
    private static List<IntegrationLog__c> getBuffer() {
        return BUFFER;
    }

    private static IntegrationLog__c add(Level entryLevel, String source, String message, Id relatedRecordId) {
        if (!isEnabled(entryLevel)) {
            return null;
        }
        IntegrationLog__c entry = new IntegrationLog__c(
            Level__c = entryLevel.name(),
            Source__c = truncate(source, SOURCE_LIMIT),
            Message__c = truncate(message, MESSAGE_LIMIT),
            CorrelationId__c = getCorrelationId(),
            RelatedRecordId__c = relatedRecordId
        );
        BUFFER.add(entry);
        return entry;
    }

    private static Boolean isEnabled(Level entryLevel) {
        String minimum = IntegrationSettings.minimumLogLevel();
        for (Level candidate : Level.values()) {
            if (candidate.name() == minimum) {
                return entryLevel.ordinal() >= candidate.ordinal();
            }
        }
        return true;
    }

    private static String truncate(String value, Integer maxLength) {
        return value != null && value.length() > maxLength ? value.left(maxLength) : value;
    }
}
