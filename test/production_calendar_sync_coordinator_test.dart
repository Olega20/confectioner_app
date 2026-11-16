import 'package:flutter_test/flutter_test.dart';

import 'package:confectioner_app/features/production_workplace/production_calendar_sync_coordinator.dart';
import 'package:confectioner_app/features/production_workplace/production_workplace_sync_service.dart';

void main() {
  test('stops the batch after the first failed record and preserves prior successes',
      () async {
    final events = <String>[];
    final summary = await const ProductionCalendarSyncCoordinator().syncRecords(
      recordIds: [1, 2, 3],
      onRecordStarted: (id) => events.add('start-$id'),
      onRecordFinished: (id) => events.add('finish-$id'),
      syncRecord: (id) async {
        events.add('sync-$id');
        if (id == 2) throw StateError('network unavailable');
        return ProductionSyncResult(
          success: true,
          message: 'ok',
          sentCount: id == 1 ? 2 : 1,
          skippedCount: 0,
          failedCount: 0,
        );
      },
    );

    expect(summary.sentCount, 2);
    expect(summary.failedRecordCount, 1);
    expect(summary.stoppedEarly, isTrue);
    expect(events, [
      'start-1', 'sync-1', 'finish-1',
      'start-2', 'sync-2', 'finish-2',
    ]);
  });
}
