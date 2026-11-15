import 'dart:async';
import '../moysklad/moysklad_api_client.dart';
import 'production_calendar_quantity_reconciliation.dart';
import 'production_workplace_notifications.dart';
import 'production_workplace_sync_service.dart';

abstract interface class ProductionCalendarReconciliationGateway {
  Future<List<Map<String, dynamic>>> getCurrentProcessingProducts(
    Map<String, dynamic> item, {
    required String expectedExternalCode,
  });
  Future<void> showMismatchNotification({required String itemName, required String expected, required String actual, required String workDate, required int recordId, required int notificationId});
  Future<void> clearMismatchNotification(int itemId);
}

class ProductionWorkplaceReconciliationGateway implements ProductionCalendarReconciliationGateway {
  ProductionWorkplaceReconciliationGateway({required this._syncService, required this._notifications});
  final ProductionWorkplaceSyncService _syncService;
  final ProductionWorkplaceNotifications _notifications;
  @override
  Future<List<Map<String, dynamic>>> getCurrentProcessingProducts(
    Map<String, dynamic> item, {
    required String expectedExternalCode,
  }) =>
      _syncService.getCurrentProcessingProducts(
        item,
        expectedExternalCode: expectedExternalCode,
      );
  @override
  Future<void> showMismatchNotification({required String itemName, required String expected, required String actual, required String workDate, required int recordId, required int notificationId}) =>
      _notifications.showMismatchNotification(itemName: itemName, expected: expected, actual: actual, workDate: workDate, recordId: recordId, notificationId: notificationId);
  @override
  Future<void> clearMismatchNotification(int itemId) => _notifications.clearMismatchNotification(itemId);
}

class ProductionCalendarQuantityReconciliationService {
  ProductionCalendarQuantityReconciliationService({required this._gateway, required this._onChanged, DateTime Function()? clock, this.maxRequestsPerPass = 5, this.checkInterval = const Duration(minutes: 5), this.transientFailureBackoff = const Duration(minutes: 2)})
      : _clock = clock ?? DateTime.now;
  final ProductionCalendarReconciliationGateway _gateway;
  final void Function() _onChanged;
  final DateTime Function() _clock;
  final int maxRequestsPerPass;
  final Duration checkInterval;
  final Duration transientFailureBackoff;
  final Map<String, List<Map<String, dynamic>>> currentProducts = {};
  final Map<int, String> errors = {};
  final Map<String, DateTime> _lastCheckedAt = {};
  final Set<int> _checkingItemIds = <int>{};
  final Set<int> _notifiedMismatchItemIds = <int>{};
  DateTime? _apiUnavailableUntil;
  Set<int> get checkingItemIds => _checkingItemIds;
  bool isChecking(int? itemId) => itemId != null && _checkingItemIds.contains(itemId);
  bool _usesProcessingDocument(Map<String, dynamic> record) => record['record_type'] == 'processing' || record['record_type'] == 'production';

  Future<void> check(List<Map<String, dynamic>> records, {required String fallbackWorkDate}) async {
    final unavailableUntil = _apiUnavailableUntil;
    if (unavailableUntil != null && _clock().isBefore(unavailableUntil)) return;
    var checkedThisPass = 0;
    for (final record in records) {
      if (!_usesProcessingDocument(record)) continue;
      for (final rawItem in (record['items'] as List? ?? const [])) {
        if (rawItem is! Map) continue;
        final itemType = rawItem['item_type']?.toString();
        if (itemType != 'production' && itemType != 'processing') continue;
        final status = rawItem['sync_status']?.toString();
        final documentId = rawItem['moysklad_document_id']?.toString().trim() ?? '';
        if (status == 'sending' || status == 'checking') {
          if (documentId.isNotEmpty) invalidateDocument(documentId);
          continue;
        }
        if (status != 'synced') continue;
        final item = Map<String, dynamic>.from(rawItem);
        final itemId = item['id'] as int?;
        final lastChecked = _lastCheckedAt[documentId];
        if (checkedThisPass >= maxRequestsPerPass) return;
        if (itemId == null || documentId.isEmpty || (lastChecked != null && _clock().difference(lastChecked) < checkInterval) || !_checkingItemIds.add(itemId)) continue;
        checkedThisPass++;
        var transientFailure = false;
        try {
          final recordId = record['id'] as int?;
          if (recordId == null) {
            throw const FormatException(
              'Не удалось определить запись для проверки техоперации.',
            );
          }
          final itemSyncUuid = rawItem['sync_uuid']?.toString().trim() ?? '';
          final expectedExternalCode = itemSyncUuid.isNotEmpty
              ? 'lzakup-workplace-item-$itemSyncUuid'
              : 'lzakup-workplace-$recordId-$itemId';
          final remoteProducts = await _gateway.getCurrentProcessingProducts(
            item,
            expectedExternalCode: expectedExternalCode,
          );
          currentProducts[documentId] = remoteProducts;
          errors.remove(itemId);
          final differs = ProductionCalendarQuantityReconciliation.productsMismatch(item, remoteProducts);
          if (differs && _notifiedMismatchItemIds.add(itemId)) {
            final config = ProductionCalendarQuantityReconciliation.decodeConfig(item['config_json']);
            final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
            final expected = item['item_type']?.toString() == 'processing'
                ? (config['outputs'] as List? ?? const []).whereType<Map>().map((o) => '${o['productName'] ?? 'Продукция'} — ${ProductionCalendarQuantityReconciliation.formatQuantity(o['quantity'], o['unit'])}').join(', ')
                : ProductionCalendarQuantityReconciliation.formatQuantity((item['quantity'] as num? ?? 0) * multiplier, multiplier == 1 ? item['quantity_unit'] : config['outputUnit'] ?? item['quantity_unit']);
            final actual = remoteProducts.isEmpty ? 'позиции не найдены' : remoteProducts.map((p) {
              final a = p['assortment'];
              final name = a is Map ? a['name']?.toString() ?? 'Продукция' : 'Продукция';
              final unit = ((a as Map?)?['uom'] as Map?)?['name'];
              return '$name — ${ProductionCalendarQuantityReconciliation.formatQuantity(p['quantity'], unit)}';
            }).join(', ');
            try {
              await _gateway.showMismatchNotification(itemName: item['item_name']?.toString() ?? 'Работа', expected: expected, actual: actual, workDate: record['work_date']?.toString() ?? record['original_work_date']?.toString() ?? fallbackWorkDate, recordId: record['id'] as int? ?? 0, notificationId: 7102 + itemId);
            } catch (_) {}
          } else if (!differs) {
            _notifiedMismatchItemIds.remove(itemId);
            try { await _gateway.clearMismatchNotification(itemId); } catch (_) {}
          }
        } catch (error) {
          errors[itemId] = error.toString();
          // Never keep displaying cached quantities from a document whose
          // ownership or availability could not be confirmed.
          currentProducts.remove(documentId);
          if (error is FormatException &&
              _notifiedMismatchItemIds.remove(itemId)) {
            try {
              await _gateway.clearMismatchNotification(itemId);
            } catch (_) {}
          }
          final transient = error is TimeoutException || (error is MoySkladApiException && (error.statusCode == null || error.statusCode == 401 || error.statusCode == 403 || error.statusCode == 429 || error.statusCode! >= 500));
          if (transient) {
            transientFailure = true;
            _apiUnavailableUntil = _clock().add(transientFailureBackoff);
            _onChanged();
            return;
          }
        } finally {
          if (transientFailure) { _lastCheckedAt.remove(documentId); } else { _lastCheckedAt[documentId] = _clock(); }
          _checkingItemIds.remove(itemId);
          _onChanged();
        }
      }
    }
  }
  void invalidateDocument(String documentId) { if (documentId.isEmpty) return; currentProducts.remove(documentId); _lastCheckedAt.remove(documentId); }
  void resetBackoff() { _apiUnavailableUntil = null; }
}