import 'production_workplace_sync_service.dart';

class ProductionCalendarSyncSummary {
  const ProductionCalendarSyncSummary({
    required this.sentCount,
    required this.failedRecordCount,
  });

  final int sentCount;
  final int failedRecordCount;
}

/// Runs the calendar's foreground queue sequentially and isolates failures
/// per record so one transient error does not stop the remaining records.
class ProductionCalendarSyncCoordinator {
  const ProductionCalendarSyncCoordinator();

  Future<ProductionCalendarSyncSummary> syncRecords({
    required List<int> recordIds,
    required Future<ProductionSyncResult> Function(int recordId) syncRecord,
    void Function(int recordId)? onRecordStarted,
    void Function(int recordId)? onRecordFinished,
  }) async {
    var sent = 0;
    var failed = 0;
    for (final recordId in recordIds) {
      onRecordStarted?.call(recordId);
      try {
        final result = await syncRecord(recordId);
        sent += result.sentCount;
        if (!result.success) failed++;
      } catch (_) {
        failed++;
      } finally {
        onRecordFinished?.call(recordId);
      }
    }
    return ProductionCalendarSyncSummary(
      sentCount: sent,
      failedRecordCount: failed,
    );
  }
}
