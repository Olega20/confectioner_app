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

/// Sends saved records only when explicitly invoked by the user.
///
/// Duplicate IDs are collapsed in insertion order so an accidental duplicate
/// from the save coordinator cannot create a second remote document.
class ProductionEntryManualSendCoordinator {
  Future<ProductionEntryManualSendSummary> send({
    required Iterable<int> recordIds,
    required ProductionEntryRecordSender sendRecord,
  }) async {
    var sentCount = 0;
    final failures = <String>[];

    for (final recordId in recordIds.toSet()) {
      try {
        final result = await sendRecord(recordId);
        sentCount += result.sentCount;
        if (!result.success) failures.add(result.message);
      } catch (error) {
        failures.add(error.toString());
      }
    }

    return ProductionEntryManualSendSummary(
      sentCount: sentCount,
      failures: List.unmodifiable(failures),
    );
  }
}
