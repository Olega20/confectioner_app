import 'dart:async';

import '../moysklad/moysklad_api_client.dart';
import 'production_calendar_quantity_reconciliation.dart';
import 'production_workplace_notifications.dart';
import 'production_workplace_sync_service.dart';

/// Owns throttling, deduplication, retry backoff and mismatch notifications
/// for the calendar's background MoySklad quantity reconciliation.
class ProductionCalendarQuantityReconciliationService {
  ProductionCalendarQuantityReconciliationService({
    required ProductionWorkplaceSyncService syncService,
    required ProductionWorkplaceNotifications notifications,
    required void Function() onChanged,
  })  : _syncService = syncService,
        _notifications = notifications,
        _onChanged = onChanged;

  final ProductionWorkplaceSyncService _syncService;
  final ProductionWorkplaceNotifications _notifications;
  final void Function() _onChanged;

  static const int maxRequestsPerPass = 5;
  static const Duration checkInterval = Duration(minutes: 5);
  static const Duration transientFailureBackoff = Duration(minutes: 2);

  final Map<String, List<Map<String, dynamic>>> currentProducts = {};
  final Map<int, String> errors = {};
  final Map<String, DateTime> _lastCheckedAt = {};
  final Set<int> _checkingItemIds = <int>{};
  final Set<int> _notifiedMismatchItemIds = <int>{};
  DateTime? _apiUnavailableUntil;

  Set<int> get checkingItemIds => _checkingItemIds;

  bool isChecking(int? itemId) =>
      itemId != null && _checkingItemIds.contains(itemId);

  bool _usesProcessingDocument(Map<String, dynamic> record) =>
      record['record_type'] == 'processing' ||
      record['record_type'] == 'production';

  Future<void> check(
    List<Map<String, dynamic>> records, {
    required String fallbackWorkDate,
  }) async {
    final unavailableUntil = _apiUnavailableUntil;
    if (unavailableUntil != null && DateTime.now().isBefore(unavailableUntil)) {
      return;
    }
    var checkedThisPass = 0;
    for (final record in records) {
      if (!_usesProcessingDocument(record)) continue;
      for (final rawItem in (record['items'] as List? ?? const [])) {
        if (rawItem is! Map) continue;
        final status = rawItem['sync_status']?.toString();
        final documentId =
            rawItem['moysklad_document_id']?.toString().trim() ?? '';
        if (status == 'sending' || status == 'checking') {
          if (documentId.isNotEmpty) {
            currentProducts.remove(documentId);
            _lastCheckedAt.remove(documentId);
          }
          continue;
        }
        if (status != 'synced') continue;
        final item = Map<String, dynamic>.from(rawItem);
        final itemId = item['id'] as int?;
        final lastChecked = _lastCheckedAt[documentId];
        if (checkedThisPass >= maxRequestsPerPass) return;
        if (itemId == null ||
            documentId.isEmpty ||
            (lastChecked != null &&
                DateTime.now().difference(lastChecked) < checkInterval) ||
            !_checkingItemIds.add(itemId)) {
          continue;
        }
        checkedThisPass++;
        var transientFailure = false;
        try {
          final remoteProducts =
              await _syncService.getCurrentProcessingProducts(item);
          currentProducts[documentId] = remoteProducts;
          errors.remove(itemId);
          final differs =
              ProductionCalendarQuantityReconciliation.productsMismatch(
            item,
            remoteProducts,
          );
          if (differs && _notifiedMismatchItemIds.add(itemId)) {
            final config =
                ProductionCalendarQuantityReconciliation.decodeConfig(
              item['config_json'],
            );
            final multiplier =
                (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
            final expected = item['item_type']?.toString() == 'processing'
                ? (config['outputs'] as List? ?? const [])
                    .whereType<Map>()
                    .map((output) =>
                        '${output['productName'] ?? 'Продукция'} — '
                        '${ProductionCalendarQuantityReconciliation.formatQuantity(output['quantity'], output['unit'])}')
                    .join(', ')
                : ProductionCalendarQuantityReconciliation.formatQuantity(
                    (item['quantity'] as num? ?? 0) * multiplier,
                    multiplier == 1
                        ? item['quantity_unit']
                        : config['outputUnit'] ?? item['quantity_unit'],
                  );
            final actual = remoteProducts.isEmpty
                ? 'позиции не найдены'
                : remoteProducts.map((product) {
                    final assortment = product['assortment'];
                    final name = assortment is Map
                        ? assortment['name']?.toString() ?? 'Продукция'
                        : 'Продукция';
                    final unit =
                        ((assortment as Map?)?['uom'] as Map?)?['name'];
                    return '$name — ${ProductionCalendarQuantityReconciliation.formatQuantity(product['quantity'], unit)}';
                  }).join(', ');
            unawaited(_notifications.showMismatchNotification(
              itemName: item['item_name']?.toString() ?? 'Работа',
              expected: expected,
              actual: actual,
              workDate: record['work_date']?.toString() ??
                  record['original_work_date']?.toString() ??
                  fallbackWorkDate,
              recordId: record['id'] as int? ?? 0,
              notificationId: 7102 + itemId,
            ));
          } else if (!differs && _notifiedMismatchItemIds.remove(itemId)) {
            unawaited(_notifications.clearMismatchNotification(itemId));
          }
        } catch (error) {
          errors[itemId] = error.toString();
          final transient = error is TimeoutException ||
              (error is MoySkladApiException &&
                  (error.statusCode == null ||
                      error.statusCode == 401 ||
                      error.statusCode == 403 ||
                      error.statusCode == 429 ||
                      error.statusCode! >= 500));
          if (transient) {
            transientFailure = true;
            _apiUnavailableUntil =
                DateTime.now().add(transientFailureBackoff);
            _onChanged();
            return;
          }
        } finally {
          if (transientFailure) {
            _lastCheckedAt.remove(documentId);
          } else {
            _lastCheckedAt[documentId] = DateTime.now();
          }
          _checkingItemIds.remove(itemId);
          _onChanged();
        }
      }
    }
  }

  void invalidateDocument(String documentId) {
    if (documentId.isEmpty) return;
    currentProducts.remove(documentId);
    _lastCheckedAt.remove(documentId);
  }

  void resetBackoff() {
    _apiUnavailableUntil = null;
  }
}
