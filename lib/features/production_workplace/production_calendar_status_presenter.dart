import 'package:material_ui/material_ui.dart';

/// Shared presentation rules for production sync states.
class ProductionCalendarStatusPresenter {
  const ProductionCalendarStatusPresenter._();

  static String statusText(Map<String, dynamic> record) {
    final items = (record['items'] as List? ?? const []);
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        items.any((item) => item is Map && item['sync_status']?.toString() == 'deleted');
    if (hasDeletedOperations) return 'Не удалось завершить операцию';
    if (items.any((item) => item is Map && item['sync_status']?.toString() == 'pending_check')) {
      return 'Не отправлено';
    }
    if (items.any((item) =>
        item is Map &&
        const {'checking', 'sending'}.contains(item['sync_status']?.toString()))) {
      return 'Отправляем';
    }

    switch (record['sync_status']?.toString()) {
      case 'checking':
      case 'sending':
        return 'Отправляем';
      case 'synced':
        return 'Готово';
      case 'error':
        return 'Не отправлено';
      case 'pending':
      case 'local':
        return 'Ожидает отправки';
      case 'not_required':
        return 'Сохранено';
      default:
        return 'Сохранено';
    }
  }

  static String itemSyncText(Map<String, dynamic> item) {
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return 'Готово';
      case 'error':
        return 'Не отправлено';
      case 'deleted':
        return 'Не удалось завершить операцию. Откройте запись';
      case 'pending_check':
        return 'Не отправлено';
      case 'checking':
      case 'sending':
        return 'Отправляем';
      case 'pending':
      case 'pending_update':
      case 'local':
        return 'Ожидает отправки';
      case 'not_required':
        return 'Сохранено';
      default:
        return 'Ожидает отправки';
    }
  }

  static Color itemSyncColor(BuildContext context, Map<String, dynamic> item) {
    final colors = Theme.of(context).colorScheme;
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return colors.primary;
      case 'error':
      case 'deleted':
      case 'pending_check':
        return colors.error;
      case 'checking':
      case 'sending':
        return colors.tertiary;
      default:
        return colors.onSurfaceVariant;
    }
  }

  static Color statusColor(
    BuildContext context,
    Map<String, dynamic> record, {
    required String status,
  }) {
    final colors = Theme.of(context).colorScheme;
    final items = (record['items'] as List? ?? const []);
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        items.any((item) => item is Map && item['sync_status']?.toString() == 'deleted');
    if (hasDeletedOperations) return colors.error;
    switch (record['sync_status']?.toString()) {
      case 'error':
        return colors.error;
      case 'pending':
      case 'local':
      case 'sending':
      case 'checking':
        return colors.tertiary;
      case 'synced':
        return Colors.green;
      default:
        return colors.primary;
    }
  }
}
