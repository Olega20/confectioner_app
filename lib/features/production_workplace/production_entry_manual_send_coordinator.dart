import 'production_workplace_sync_service.dart';

typedef ProductionEntryRecordSender = Future<ProductionSyncResult> Function(
  int recordId,
);

class ProductionEntryManualSendSummary {
  const ProductionEntryManualSendSummary({
    required this.sentCount,
    required this.failures,
  });

  final int sentCount;
  final List<String> failures;

  bool get success => failures.isEmpty;
}

/// Starts exactly one saved calendar operation.
///
/// A production list is represented by one record containing all positions;
/// its sync service submits the compatible documents in a collection request.
/// This coordinator intentionally has no per-record loop or send queue.
class ProductionEntryManualSendCoordinator {
  Future<ProductionEntryManualSendSummary> send({
    required int recordId,
    required ProductionEntryRecordSender sendRecord,
  }) async {
    try {
      final result = await sendRecord(recordId);
      return ProductionEntryManualSendSummary(
        sentCount: result.sentCount,
        failures: result.success ? const [] : [result.message],
      );
    } catch (error) {
      return ProductionEntryManualSendSummary(
        sentCount: 0,
        failures: [error.toString()],
      );
    }
  }
}
