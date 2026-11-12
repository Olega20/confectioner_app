import 'dart:async';

import 'production_workplace_notifications.dart';
import 'production_workplace_repository.dart';
import 'production_workplace_sync_service.dart';

/// Coordinates immediate and deferred synchronization after an entry is saved.
class ProductionEntrySyncScheduler {
  const ProductionEntrySyncScheduler({
    required ProductionWorkplaceRepository repository,
    required ProductionWorkplaceSyncService syncService,
  }) : this._(repository, syncService);

  const ProductionEntrySyncScheduler._(this._repository, this._syncService);

  final ProductionWorkplaceRepository _repository;
  final ProductionWorkplaceSyncService _syncService;

  Future<void> enqueue({
    required List<int> recordIds,
    required bool isWriteoff,
  }) async {
    // Persist the background task first so Android can resume the queue if
    // the process is killed. Foreground sync below is an optimization.
    unawaited(() async {
      try {
        await ProductionWorkplaceNotifications.instance
            .initializeBackgroundTasks();
        await ProductionWorkplaceNotifications.instance.enqueueSyncAll();
      } catch (_) {
        // Continue with foreground synchronization if WorkManager is unavailable.
      }
    }());

    // Avoid making the user wait through connection timeouts when the API is
    // known to be offline or its last health check is stale.
    final apiStatus =
        await _repository.loadSetting('production_moysklad_api_status');
    final lastCheckedRaw =
        await _repository.loadSetting('production_moysklad_api_checked_at');
    final lastChecked = DateTime.tryParse(lastCheckedRaw ?? '');
    final apiWasRecentlyReachable = apiStatus == 'online' &&
        lastChecked != null &&
        DateTime.now().toUtc().difference(lastChecked.toUtc()) <=
            const Duration(minutes: 1);

    if (apiWasRecentlyReachable) {
      for (final recordId in recordIds) {
        try {
          if (isWriteoff) {
            await _syncService.syncWriteoffRecord(recordId);
          } else {
            await _syncService.syncProductionRecord(recordId);
          }
        } catch (_) {
          // The service persists item-level errors for the calendar to display.
        }
      }
    }

    try {
      await ProductionWorkplaceNotifications.instance
          .refreshPendingNotification();
    } catch (_) {
      // Notification rendering must not affect saved records or the sync queue.
    }
  }
}
