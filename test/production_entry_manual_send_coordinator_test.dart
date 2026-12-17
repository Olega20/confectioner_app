import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_entry_manual_send_coordinator.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_sync_service.dart';

ProductionSyncResult _result({
  bool success = true,
  String message = 'ok',
  int sentCount = 1,
}) {
  return ProductionSyncResult(
    success: success,
    message: message,
    sentCount: sentCount,
    skippedCount: 0,
    failedCount: success ? 0 : 1,
  );
}

void main() {
  group('ProductionEntryManualSendCoordinator', () {
    test('sends each distinct record once and preserves order', () async {
      final coordinator = ProductionEntryManualSendCoordinator();
      final calls = <int>[];

      final summary = await coordinator.send(
        recordIds: [4, 4, 7, 9, 7],
        sendRecord: (recordId) async {
          calls.add(recordId);
          return _result(sentCount: recordId);
        },
      );

      expect(calls, [4, 7, 9]);
      expect(summary.sentCount, 20);
      expect(summary.failures, isEmpty);
      expect(summary.success, isTrue);
    });

    test('continues with later records after a failed result', () async {
      final coordinator = ProductionEntryManualSendCoordinator();
      final calls = <int>[];

      final summary = await coordinator.send(
        recordIds: [1, 2, 3],
        sendRecord: (recordId) async {
          calls.add(recordId);
          if (recordId == 2) {
            return _result(success: false, message: 'uncertain result', sentCount: 0);
          }
          return _result();
        },
      );

      expect(calls, [1, 2, 3]);
      expect(summary.sentCount, 2);
      expect(summary.failures, ['uncertain result']);
      expect(summary.success, isFalse);
    });

    test('captures thrown errors and continues sending', () async {
      final coordinator = ProductionEntryManualSendCoordinator();
      final calls = <int>[];

      final summary = await coordinator.send(
        recordIds: [1, 2],
        sendRecord: (recordId) async {
          calls.add(recordId);
          if (recordId == 1) throw StateError('transport failed');
          return _result(sentCount: 2);
        },
      );

      expect(calls, [1, 2]);
      expect(summary.sentCount, 2);
      expect(summary.failures, ['Bad state: transport failed']);
    });
  });
}
