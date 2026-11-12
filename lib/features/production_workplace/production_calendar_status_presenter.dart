import 'package:flutter/material.dart';

import 'production_calendar_quantity_reconciliation.dart';

/// Shared presentation rules for production sync and reconciliation states.
class ProductionCalendarStatusPresenter {
  const ProductionCalendarStatusPresenter._();

  static String statusText(
    Map<String, dynamic> record, {
    required bool Function(int itemId) isQuantityChecking,
    required Map<String, List<Map<String, dynamic>>> currentProducts,
  }) {
    final items = (record['items'] as List? ?? const []);
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        items.any((item) => item is Map && item['sync_status']?.toString() == 'deleted');
    if (hasDeletedOperations) return 'Не удалось завершить операцию';
    if (items.any((item) => item is Map && item['sync_status']?.toString() == 'pending_check')) return 'Проверяем отправку';
    if (items.any((item) => item is Map && item['sync_status']?.toString() == 'checking')) return 'Проверяем отправку';
    if (items.any((item) => item is Map && item['sync_status']?.toString() == 'sending')) return 'Отправляем';
    if (items.any((item) =>
        item is Map &&
        item['id'] is int &&
        isQuantityChecking(item['id'] as int))) {
      return 'Проверяем отправку';
    }
    if (items.any((rawItem) {
      if (rawItem is! Map || rawItem['sync_status']?.toString() != 'synced') {
        return false;
      }
      final documentId = rawItem['moysklad_document_id']?.toString().trim() ?? '';
      if (documentId.isEmpty || !currentProducts.containsKey(documentId)) {
        return false;
      }
      final item = Map<String, dynamic>.from(rawItem);
      final remoteProducts = currentProducts[documentId]!;
      if (remoteProducts.isEmpty) return true;
      final config = ProductionCalendarQuantityReconciliation.decodeConfig(item['config_json']);
      final expectedOutputs = (config['outputs'] as List? ?? const []);
      if (item['item_type']?.toString() == 'processing' &&
          expectedOutputs.length != remoteProducts.length) {
        return true;
      }
      return remoteProducts.any(
        (product) => ProductionCalendarQuantityReconciliation.quantityDiffers(item, product),
      );
    })) {
      return 'Нужно проверить количество';
    }

    switch (record['sync_status']?.toString()) {
      case 'checking':
        return 'Проверяем отправку';
      case 'sending':
        return 'Отправляем';
      case 'synced':
        return 'Готово';
      case 'error':
        return 'Не удалось отправить';
      case 'pending':
      case 'local':
        return 'Отправим автоматически';
      case 'not_required':
        return 'Сохранено';
      default:
        return 'Сохранено';
    }
  }

  static String itemSyncText(
    Map<String, dynamic> item, {
    required bool Function(int itemId) isQuantityChecking,
  }) {
    final itemId = item['id'] as int?;
    if (itemId != null && isQuantityChecking(itemId)) return 'Проверяем отправку';
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return 'Готово';
      case 'error':
        return 'Не удалось отправить';
      case 'deleted':
        return 'Не удалось завершить операцию. Откройте запись';
      case 'pending_check':
      case 'checking':
        return 'Проверяем отправку';
      case 'sending':
        return 'Отправляем';
      case 'pending':
      case 'pending_update':
      case 'local':
        return 'Отправим автоматически';
      case 'not_required':
        return 'Сохранено';
      default:
        return 'Отправим автоматически';
    }
  }

  static Color itemSyncColor(BuildContext context, Map<String, dynamic> item) {
    final colors = Theme.of(context).colorScheme;
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return colors.primary;
      case 'error':
      case 'deleted':
        return colors.error;
      case 'pending_check':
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
    if (status == 'Нужно проверить количество') return colors.error;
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
