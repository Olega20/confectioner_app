import 'production_workplace_sync_service.dart';

class ProductionCalendarSyncSummary {
  const ProductionCalendarSyncSummary({
    required this.sentCount,
    required this.failedRecordCount,
    required this.stoppedEarly,
  });

  final int sentCount;
  final int failedRecordCount;
  final bool stoppedEarly;
}

/// Runs the foreground queue sequentially and stops at the first failed
/// record. Documents confirmed before the failure remain untouched.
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
    var stoppedEarly = false;
    for (final recordId in recordIds) {
      onRecordStarted?.call(recordId);
      try {
        final result = await syncRecord(recordId);
        sent += result.sentCount;
        if (!result.success) {
          failed++;
          stoppedEarly = true;
          break;
        }
      } catch (_) {
        failed++;
        stoppedEarly = true;
        break;
      } finally {
        onRecordFinished?.call(recordId);
      }
    }
    return ProductionCalendarSyncSummary(
      sentCount: sent,
      failedRecordCount: failed,
      stoppedEarly: stoppedEarly,
    );
  }
}
