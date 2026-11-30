import 'production_workplace_notifications.dart';
import 'production_workplace_repository.dart';
import 'production_workplace_sync_service.dart';

/// Keeps the existing save-flow contract but deliberately does not send
/// anything in the background. Every MoySklad mutation must start from an
/// explicit user action and enter ProductionWorkplaceSyncService's global
/// SQLite queue.
class ProductionEntrySyncScheduler {
  const ProductionEntrySyncScheduler({
    required ProductionWorkplaceRepository repository,
    required ProductionWorkplaceSyncService syncService,
  });

  Future<void> enqueue({
    required List<int> recordIds,
    required bool isWriteoff,
  }) async {
    // Saving a local work item is not permission to send it. Do not schedule
    // WorkManager tasks or issue foreground requests from this save callback.
    try {
      await ProductionWorkplaceNotifications.instance
          .refreshPendingNotification();
    } catch (_) {
      // Notification rendering must not affect saved local records.
    }
  }
}
