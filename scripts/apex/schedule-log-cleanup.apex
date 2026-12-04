// Schedules IntegrationLogCleanupBatch every day at 02:00 (org time zone).
// Run as a user with the Acme ERP Log Admin permission set:
//   sf apex run --file scripts/apex/schedule-log-cleanup.apex --target-org <alias>
Id cronId = IntegrationLogCleanupBatch.scheduleDaily('Integration log cleanup');
System.debug(LoggingLevel.INFO, 'Scheduled job: ' + cronId);
