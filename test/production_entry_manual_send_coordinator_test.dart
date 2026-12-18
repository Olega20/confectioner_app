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
    test('starts one grouped calendar operation exactly once', () async {
      final coordinator = ProductionEntryManualSendCoordinator();
      final calls = <int>[];

      final summary = await coordinator.send(
        recordId: 42,
        sendRecord: (recordId) async {
          calls.add(recordId);
          return _result(sentCount: 7);
        },
      );

      expect(calls, [42]);
      expect(summary.sentCount, 7);
      expect(summary.failures, isEmpty);
      expect(summary.success, isTrue);
    });

    test('preserves an unsuccessful batch result without retrying', () async {
      final coordinator = ProductionEntryManualSendCoordinator();
      var calls = 0;

      final summary = await coordinator.send(
        recordId: 42,
        sendRecord: (recordId) async {
          calls++;
          return _result(
            success: false,
            message: 'Предыдущая отправка не окончена',
            sentCount: 0,
          );
        },
      );

      expect(calls, 1);
      expect(summary.sentCount, 0);
      expect(summary.failures, ['Предыдущая отправка не окончена']);
      expect(summary.success, isFalse);
    });

    test('captures an uncertain transport error without another send', () async {
      final coordinator = ProductionEntryManualSendCoordinator();
      var calls = 0;

      final summary = await coordinator.send(
        recordId: 42,
        sendRecord: (recordId) async {
          calls++;
          throw StateError('transport result is unknown');
        },
      );

      expect(calls, 1);
      expect(summary.failures, ['Bad state: transport result is unknown']);
      expect(summary.success, isFalse);
    });
  });
}
