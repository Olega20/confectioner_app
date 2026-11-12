import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_item_sync_status.dart';

void main() {
  group('ProductionItemSyncStatus', () {
    test('known persisted values round-trip without schema changes', () {
      for (final status in ProductionItemSyncStatus.values) {
        if (status == ProductionItemSyncStatus.unknown) continue;
        expect(
          ProductionItemSyncStatus.fromStorage(status.storageValue),
          status,
        );
      }
      expect(ProductionItemSyncStatus.fromStorage('future_status'),
          ProductionItemSyncStatus.unknown);
    });

    test('successful retry clears an item error without reopening synced work', () {
      expect(
        ProductionItemSyncStatus.error.canTransitionTo(
          ProductionItemSyncStatus.synced,
        ),
        isTrue,
      );
      expect(
        ProductionItemSyncStatus.synced.canTransitionTo(
          ProductionItemSyncStatus.sending,
        ),
        isFalse,
      );
    });

    test('synced document may return to pending verification after temporary invisibility', () {
      expect(
        ProductionItemSyncStatus.synced.canTransitionTo(
          ProductionItemSyncStatus.pendingCheck,
        ),
        isTrue,
      );
      expect(
        ProductionItemSyncStatus.checking.canTransitionTo(
          ProductionItemSyncStatus.pendingCheck,
        ),
        isTrue,
      );
    });

    test('editing synced work invalidates its remote snapshot explicitly', () {
      expect(
        ProductionItemSyncStatus.synced.canTransitionTo(
          ProductionItemSyncStatus.pendingUpdate,
        ),
        isTrue,
      );
      expect(
        ProductionItemSyncStatus.synced.canTransitionTo(
          ProductionItemSyncStatus.local,
        ),
        isTrue,
      );
    });

    test('deleted remote work cannot silently become synced', () {
      expect(
        ProductionItemSyncStatus.deleted.canTransitionTo(
          ProductionItemSyncStatus.synced,
        ),
        isFalse,
      );
      expect(
        ProductionItemSyncStatus.deleted.canTransitionTo(
          ProductionItemSyncStatus.pending,
        ),
        isTrue,
      );
    });

    test('in-flight states are recoverable after interruption', () {
      for (final status in [
        ProductionItemSyncStatus.sending,
        ProductionItemSyncStatus.checking,
        ProductionItemSyncStatus.pendingCheck,
      ]) {
        expect(status.isInFlight, isTrue);
        expect(status.canTransitionTo(ProductionItemSyncStatus.pending), isTrue);
        expect(status.canTransitionTo(ProductionItemSyncStatus.error), isTrue);
      }
    });
  });
}
