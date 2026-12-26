import 'package:material_ui/material_ui.dart';

/// Shared presentation rules for production sync states.
class ProductionCalendarStatusPresenter {
  const ProductionCalendarStatusPresenter._();

  static String statusText(Map<String, dynamic> record) {
    final items = (record['items'] as List? ?? const []);
    final hasDeletedOperations =
        record['has_deleted_operations'] == true ||
        items.any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
    if (items.any(
      (i) =>
          i is Map &&
          const {
            'remote_edit_check',
            'remote_delete_check',
          }.contains(i['sync_status']),
    )) {
      return 'Нужна сверка с МС';
    }
    if (items.any((i) => i is Map && i['sync_status'] == 'remote_deleted')) {
      return items.every(
            (i) =>
                i is Map &&
                const {
                  'remote_deleted',
                  'not_required',
                }.contains(i['sync_status']),
          )
          ? 'Удалено из МС'
          : 'Частично удалено из МС';
    }
    if (hasDeletedOperations) return 'Не удалось завершить операцию';
    if (items.any(
      (item) =>
          item is Map && item['sync_status']?.toString() == 'pending_check',
    )) {
      return 'Не отправлено';
    }
    if (items.any(
      (item) =>
          item is Map &&
          const {
            'checking',
            'sending',
          }.contains(item['sync_status']?.toString()),
    )) {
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
      case 'remote_deleted':
        return 'Удалено из МС';
      case 'remote_edit_check':
      case 'remote_delete_check':
        return 'Нужна сверка с МС';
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

  // Avoid a green success state when individual documents still require verification.
  static Color _reviewColor(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0xFFFFD54F)
      : const Color(0xFF8A5500);

  static Color _successColor(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0xFF81C784)
      : const Color(0xFF1B5E20);

  static Color itemSyncColor(BuildContext context, Map<String, dynamic> item) {
    final colors = Theme.of(context).colorScheme;
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return _successColor(context);
      case 'remote_edit_check':
      case 'remote_delete_check':
        return _reviewColor(context);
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
    if (items.any(
      (i) =>
          i is Map &&
          const {
            'remote_edit_check',
            'remote_delete_check',
          }.contains(i['sync_status']),
    )) {
      return _reviewColor(context);
    }
    final hasDeletedOperations =
        record['has_deleted_operations'] == true ||
        items.any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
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
        return _successColor(context);
      default:
        return colors.primary;
    }
  }
}
