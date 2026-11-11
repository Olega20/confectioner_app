import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../moysklad/moysklad_api_client.dart';
import 'package:url_launcher/url_launcher.dart';

import 'production_quantity_rules.dart';
import 'production_workplace_notifications.dart';
import 'production_workplace_repository.dart';
import 'production_workplace_sync_service.dart';

class ProductionCalendarPage extends StatefulWidget {
  const ProductionCalendarPage({
    super.key,
    this.initialDate,
    this.initialRecordId,
  });

  final DateTime? initialDate;
  final int? initialRecordId;

  @override
  State<ProductionCalendarPage> createState() => _ProductionCalendarPageState();
}

class _ProductionCalendarPageState extends State<ProductionCalendarPage> {
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final ProductionWorkplaceSyncService _syncService =
      ProductionWorkplaceSyncService();
  DateTime _selectedDate = DateTime.now();
  bool _loading = true;
  bool _calendarExpanded = false;
  bool _listMode = false;
  final Set<int> _expandedRecordIds = <int>{};
  int? _highlightedRecordId;
  String? _error;
  List<Map<String, dynamic>> _records = [];
  final Map<String, List<Map<String, dynamic>>> _currentProcessingProducts = {};
  final Map<int, String> _processingQuantityErrors = {};
  final Map<String, DateTime> _quantityLastCheckedAt = {};
  final Set<int> _quantityCheckingItemIds = <int>{};
  final Set<int> _notifiedMismatchItemIds = <int>{};
  final Set<int> _syncingRecordIds = <int>{};
  final Set<String> _resumeAttemptedQueueKeys = <String>{};
  final Map<String, DateTime> _resumeRetryAfter = <String, DateTime>{};
  bool _sendingDayReport = false;
  bool _initialRecordOpened = false;
  Timer? _statusRefreshTimer;
  bool _statusRefreshInProgress = false;
  DateTime? _quantityApiUnavailableUntil;

  @override
  void initState() {
    super.initState();
    _selectedDate = widget.initialDate ?? DateTime.now();
    _load();
    _statusRefreshTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _refreshSyncStatuses(),
    );
  }

  @override
  void dispose() {
    _statusRefreshTimer?.cancel();
    super.dispose();
  }

  bool _hasActiveSync(Map<String, dynamic> record) {
    const activeStatuses = {
      'local',
      'pending',
      'pending_update',
      'pending_check',
      'sending',
      'checking',
      'error',
    };
    if (activeStatuses.contains(record['sync_status']?.toString())) {
      return true;
    }
    return (record['items'] as List? ?? const []).any(
      (item) =>
          item is Map &&
          activeStatuses.contains(item['sync_status']?.toString()),
    );
  }

  Future<void> _refreshSyncStatuses() async {
    if (!mounted || _loading || _statusRefreshInProgress) return;
    if (!_records.any(_hasActiveSync)) {
      // No queue state can have changed; keep the cached list and only
      // continue the throttled quantity reconciliation in the background.
      unawaited(_checkSyncedQuantities(_records));
      return;
    }
    _statusRefreshInProgress = true;
    try {
      final activeRecordIds = _records
          .where(_hasActiveSync)
          .map((record) => record['id'])
          .whereType<int>()
          .toList();
      final latest = _listMode
          ? await _repository.getRecordsByIds(activeRecordIds)
          : await _repository.getRecordsForDate(_dateKey(_selectedDate));
      final visibleLatest = _listMode
          ? _records.map((record) {
              final refreshed = latest.where(
                (candidate) => candidate['id'] == record['id'],
              );
              return refreshed.isEmpty ? record : refreshed.first;
            }).toList()
          : latest;
      var changed = visibleLatest.length != _records.length;
      if (!changed) {
        for (var i = 0; i < visibleLatest.length; i++) {
          if (visibleLatest[i]['updated_at'] != _records[i]['updated_at'] ||
              visibleLatest[i]['sync_status'] != _records[i]['sync_status']) {
            changed = true;
            break;
          }
          final oldItems = (_records[i]['items'] as List? ?? const []);
          final newItems = (visibleLatest[i]['items'] as List? ?? const []);
          if (oldItems.length != newItems.length) {
            changed = true;
            break;
          }
          for (var j = 0; j < newItems.length; j++) {
            if (oldItems[j] is Map &&
                newItems[j] is Map &&
                (oldItems[j] as Map)['sync_status'] !=
                    (newItems[j] as Map)['sync_status']) {
              changed = true;
              break;
            }
          }
          if (changed) break;
        }
      }
      if (changed && mounted) setState(() => _records = visibleLatest);
      _resumeInterruptedSyncs(latest);
      unawaited(_checkSyncedQuantities(visibleLatest));
    } catch (_) {
      // Keep the current calendar if a local refresh fails.
    } finally {
      _statusRefreshInProgress = false;
    }
  }

  void _resumeInterruptedSyncs(
    List<Map<String, dynamic>> records,
  ) {
    for (final record in records) {
      final recordId = record['id'] as int?;
      if (recordId == null) continue;
      final items = (record['items'] as List? ?? const []);
      for (final scope in const ['production', 'writeoff']) {
        final queueItems = items.where((item) {
          if (item is! Map) return false;
          return scope == 'writeoff'
              ? item['item_type']?.toString() == 'writeoff'
              : item['item_type']?.toString() != 'writeoff';
        });
        final needsResume = queueItems.any((item) =>
            item is Map &&
            ['pending_check', 'sending', 'checking']
                .contains(item['sync_status']?.toString()));
        if (!needsResume) continue;
        final queueKey = '$recordId:$scope';
        final retryAfter = _resumeRetryAfter[queueKey];
        if (_resumeAttemptedQueueKeys.contains(queueKey) ||
            (retryAfter != null && DateTime.now().isBefore(retryAfter)) ||
            ProductionWorkplaceSyncService.isRecordSyncing(
              recordId,
              syncScope: scope,
            )) {
          continue;
        }
        _resumeAttemptedQueueKeys.add(queueKey);
        unawaited(_resumeInterruptedQueue(recordId, scope));
      }
    }
  }

  Future<void> _resumeInterruptedQueue(int recordId, String scope) async {
    var retryNeeded = false;
    final queueKey = '$recordId:$scope';
    try {
      final result = scope == 'writeoff'
          ? await _syncService.syncWriteoffRecord(recordId)
          : await _syncService.syncProductionRecord(recordId);
      retryNeeded = !result.success;
    } catch (_) {
      retryNeeded = true;
    } finally {
      _resumeAttemptedQueueKeys.remove(queueKey);
      if (retryNeeded) {
        _resumeRetryAfter[queueKey] =
            DateTime.now().add(const Duration(minutes: 1));
      } else {
        _resumeRetryAfter.remove(queueKey);
      }
    }
    await _refreshSyncStatuses();
  }

  Future<void> _checkSyncedQuantities(
    List<Map<String, dynamic>> records,
  ) async {
    final unavailableUntil = _quantityApiUnavailableUntil;
    if (unavailableUntil != null && DateTime.now().isBefore(unavailableUntil)) {
      return;
    }
    var checkedThisPass = 0;
    for (final record in records) {
      if (!_usesProcessingDocument(record)) continue;
      for (final rawItem in (record['items'] as List? ?? const [])) {
        if (rawItem is! Map) continue;
        final itemStatus = rawItem['sync_status']?.toString();
        final documentId =
            rawItem['moysklad_document_id']?.toString().trim() ?? '';
        if (itemStatus == 'sending' || itemStatus == 'checking') {
          if (documentId.isNotEmpty) {
            _currentProcessingProducts.remove(documentId);
            _quantityLastCheckedAt.remove(documentId);
          }
          continue;
        }
        if (itemStatus != 'synced') continue;
        final item = Map<String, dynamic>.from(rawItem);
        final itemId = item['id'] as int?;
        final lastChecked = _quantityLastCheckedAt[documentId];
        if (checkedThisPass >= 5) return;
        if (itemId == null ||
            documentId.isEmpty ||
            (lastChecked != null &&
                DateTime.now().difference(lastChecked) <
                    const Duration(minutes: 5)) ||
            !_quantityCheckingItemIds.add(itemId)) {
          continue;
        }
        checkedThisPass++;
        try {
          final remoteProducts =
              await _syncService.getCurrentProcessingProducts(item);
          _currentProcessingProducts[documentId] = remoteProducts;
          _processingQuantityErrors.remove(itemId);
          final differs = _processingProductsMismatch(item, remoteProducts);
          if (differs && _notifiedMismatchItemIds.add(itemId)) {
            final config = _decodeConfig(item['config_json']);
            final multiplier =
                (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
            final expected = item['item_type']?.toString() == 'processing'
                ? (config['outputs'] as List? ?? const [])
                    .whereType<Map>()
                    .map((output) => '${output['productName'] ?? 'Продукция'} — '
                        '${_formatQuantity(output['quantity'], output['unit'])}')
                    .join(', ')
                : _formatQuantity(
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
                    final unit = ((assortment as Map?)?['uom'] as Map?)?['name'];
                    return '$name — ${_formatQuantity(product['quantity'], unit)}';
                  }).join(', ');
            unawaited(
              ProductionWorkplaceNotifications.instance.showMismatchNotification(
                itemName: item['item_name']?.toString() ?? 'Работа',
                expected: expected,
                actual: actual,
                workDate: record['work_date']?.toString() ??
                    record['original_work_date']?.toString() ??
                    _dateKey(_selectedDate),
                recordId: record['id'] as int? ?? 0,
                notificationId: 7102 + itemId,
              ),
            );
          } else if (!differs && _notifiedMismatchItemIds.remove(itemId)) {
            unawaited(
              ProductionWorkplaceNotifications.instance.clearMismatchNotification(
                itemId,
              ),
            );
          }
        } catch (error) {
          final message = error.toString();
          _processingQuantityErrors[itemId] = message;
          final isTransientApiFailure = error is TimeoutException ||
              (error is MoySkladApiException &&
                  (error.statusCode == null ||
                      error.statusCode == 401 ||
                      error.statusCode == 403 ||
                      error.statusCode == 429 ||
                      error.statusCode! >= 500));
          if (isTransientApiFailure) {
            _quantityApiUnavailableUntil =
                DateTime.now().add(const Duration(minutes: 2));
            return;
          }
        } finally {
          _quantityLastCheckedAt[documentId] = DateTime.now();
          _quantityCheckingItemIds.remove(itemId);
          if (mounted) setState(() {});
        }
      }
    }
  }

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  bool _usesProcessingDocument(Map<String, dynamic> record) =>
      record['record_type'] == 'processing' ||
      record['record_type'] == 'production';

  String _displayDate(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}.'
      '${date.month.toString().padLeft(2, '0')}.${date.year}';

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // The repository reads records and all child rows in batched SQLite
      // queries. No MoySklad request is awaited before the calendar is shown.
      _records = _listMode
          ? await _repository.getAllRecords()
          : await _repository.getRecordsForDate(_dateKey(_selectedDate));
      _resumeInterruptedSyncs(_records);
    } catch (error) {
      _error = error.toString();
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        final targetId = widget.initialRecordId;
        if (!_initialRecordOpened && targetId != null) {
          Map<String, dynamic>? targetRecord;
          for (final record in _records) {
            if (record['id'] == targetId) {
              targetRecord = record;
              break;
            }
          }
          targetRecord ??= await _repository.getRecordById(targetId);
          if (targetRecord != null) {
            _initialRecordOpened = true;
            _expandedRecordIds.add(targetId);
            _records.removeWhere((record) => record['id'] == targetId);
            _records.insert(0, targetRecord);
            if (mounted) setState(() => _highlightedRecordId = targetId);
          }
        }
        // Quantity reconciliation starts only after cached records are on
        // screen. It is deliberately independent from the initial load.
        unawaited(_checkSyncedQuantities(_records));
      }
    }
  }

  Future<void> _deleteRecordLocally(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    if (recordId == null || _syncingRecordIds.contains(recordId)) return;
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final hasLinkedDocuments = items.any(
      (item) => (item['moysklad_document_id']?.toString().trim() ?? '').isNotEmpty,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить запись?'),
        content: Text(
          hasLinkedDocuments
              ? 'Запись, локальные отчёты и связанные документы МойСклад будут удалены. '
                  'Проведённые документы сначала будут отменены в МойСклад.'
              : 'Запись и её локальные отчёты будут удалены из приложения.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _syncingRecordIds.add(recordId));
    try {
      await ProductionWorkplaceSyncService().deleteRecordDocuments(recordId);
      await _repository.deleteRecordLocally(recordId);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Запись и связанные документы удалены.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Не удалось полностью удалить запись. Локальная запись сохранена: $error',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _syncingRecordIds.remove(recordId));
    }
  }

  String _formatQuantity(Object? quantity, Object? unit) {
    final value = quantity is num ? quantity.toDouble() : double.tryParse('$quantity') ?? 0;
    final formatted = (value - value.roundToDouble()).abs() < 0.000001
        ? value.round().toString()
        : value.toStringAsFixed(3).replaceFirst(RegExp(r'\.0+$'), '');
    return '$formatted ${unit?.toString() ?? ''}'.trim();
  }

  bool _processingProductsMismatch(
    Map<String, dynamic> item,
    List<Map<String, dynamic>> remoteProducts,
  ) {
    if (remoteProducts.isEmpty) return true;
    final config = _decodeConfig(item['config_json']);
    if (item['item_type']?.toString() == 'processing') {
      final expectedOutputs = (config['outputs'] as List? ?? const []);
      if (expectedOutputs.length != remoteProducts.length) return true;
    }
    return remoteProducts.any(
      (product) => _processingQuantityDiffers(item, product),
    );
  }

  bool _processingQuantityDiffers(
    Map<String, dynamic> item,
    Map<String, dynamic> remoteProduct,
  ) {
    final config = _decodeConfig(item['config_json']);
    var expectedQuantity =
        ((item['quantity'] as num?)?.toDouble() ?? 0) *
            ((config['piecesPerWhole'] as num?)?.toDouble() ?? 1);
    if (item['item_type']?.toString() == 'processing') {
      final assortment = remoteProduct['assortment'];
      final meta = assortment is Map ? assortment['meta'] : null;
      final href = meta is Map ? meta['href']?.toString() ?? '' : '';
      final productIdParts =
          href.split('/').where((part) => part.isNotEmpty).toList();
      final remoteProductId =
          productIdParts.isEmpty ? '' : productIdParts.last;
      final outputs = (config['outputs'] as List? ?? const [])
          .whereType<Map>()
          .map((output) => Map<String, dynamic>.from(output))
          .toList();
      final matchingOutput = outputs.cast<Map<String, dynamic>?>().firstWhere(
            (output) =>
                output != null &&
                output['productId']?.toString() == remoteProductId,
            orElse: () => null,
          );
      if (matchingOutput == null) return true;
      expectedQuantity =
          (matchingOutput['quantity'] as num?)?.toDouble() ?? 0;
    }
    final remoteQuantity =
        (remoteProduct['quantity'] as num?)?.toDouble() ??
            double.tryParse(remoteProduct['quantity']?.toString() ?? '') ??
            0;
    return (expectedQuantity - remoteQuantity).abs() > 0.000001;
  }

  String _statusText(Map<String, dynamic> record) {
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        (record['items'] as List? ?? const []).any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
    if (hasDeletedOperations) return 'Ошибка синхронизации';
    final hasPendingCheck = (record['items'] as List? ?? const []).any(
      (item) => item is Map && item['sync_status']?.toString() == 'pending_check',
    );
    if (hasPendingCheck) return 'Сверяем';
    final items = (record['items'] as List? ?? const []);
    if (items.any((item) => item is Map && item['sync_status']?.toString() == 'checking')) return 'Сверяем';
    if (items.any((item) => item is Map && item['sync_status']?.toString() == 'sending')) return 'Отправляем';
    if (items.any((item) => item is Map && item['id'] is int && _quantityCheckingItemIds.contains(item['id'] as int))) return 'Сверяем';
    if (items.any((rawItem) {
      if (rawItem is! Map || rawItem['sync_status']?.toString() != 'synced') {
        return false;
      }
      final documentId = rawItem['moysklad_document_id']?.toString().trim() ?? '';
      if (documentId.isEmpty ||
          !_currentProcessingProducts.containsKey(documentId)) {
        return false;
      }
      final item = Map<String, dynamic>.from(rawItem);
      final remoteProducts = _currentProcessingProducts[documentId]!;
      if (remoteProducts.isEmpty) return true;
      final config = _decodeConfig(item['config_json']);
      final expectedOutputs = (config['outputs'] as List? ?? const []);
      if (item['item_type']?.toString() == 'processing' &&
          expectedOutputs.length != remoteProducts.length) {
        return true;
      }
      return remoteProducts.any(
        (product) => _processingQuantityDiffers(item, product),
      );
    })) {
      return 'Не совпадает';
    }

    if (record['sync_status']?.toString() == 'checking') return 'Сверяем';
    if (record['sync_status']?.toString() == 'sending') return 'Отправляем';
    switch (record['sync_status']?.toString()) {
      case 'synced':
        return 'Синхронизировано';
      case 'error':
        return 'Ошибка синхронизации';
      case 'pending':
      case 'local':
        return 'Не синхронизировано';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Локальная запись';
    }
  }

  String _itemSyncText(Map<String, dynamic> item) {
    final itemId = item['id'] as int?;
    if (itemId != null && _quantityCheckingItemIds.contains(itemId)) {
      return 'Сверяем';
    }
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return 'Проведено в МойСклад';
      case 'error':
        return 'Ошибка отправки';
      case 'deleted':
        return 'Ошибка синхронизации: документ удалён в МойСклад';
      case 'pending_check':
      case 'checking':
        return 'Сверяем';
      case 'sending':
        return 'Отправляем';
      case 'pending':
      case 'pending_update':
      case 'local':
        return 'Ожидает отправки';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Ещё не отправлено';
    }
  }

  Color _itemSyncColor(BuildContext context, Map<String, dynamic> item) {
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

  Color _statusColor(BuildContext context, Map<String, dynamic> record) {
    final colors = Theme.of(context).colorScheme;
    if (_statusText(record) == 'Не совпадает') return colors.error;
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        (record['items'] as List? ?? const []).any(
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
        return Colors.green;
      default:
        return colors.primary;
    }
  }

  String _reportText(Map<String, dynamic> record) {
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final lines = <String>[
      '${record['employeeRole'] ?? record['employee_role'] ?? 'Сотрудник'} '
          '${record['employeeName'] ?? record['employee_name'] ?? ''}'.trim(),
      'Дата: ${_displayDate(_selectedDate)}',
      '',
    ];
    if (record['record_type'] == 'processing' && items.isNotEmpty) {
      final config = _decodeConfig(items.first['config_json']);
      final sourceQuantity = (config['sourceQuantity'] as num?)?.toDouble() ?? 0;      lines.add(        'Исходный продукт: ${config['sourceProductName'] ?? 'Не указан'} — '
        '${_formatQuantity(sourceQuantity, config['sourceUnit'] ?? '')}',
      );
      lines.add('');
    }
    lines.add('Выполнено:');
    for (final item in items) {
      lines.add(
        '• ${item['item_name'] ?? item['moysklad_plan_name'] ?? 'Работа'} — '
        '${_formatQuantity(item['quantity'], item['quantity_unit'])}',
      );
      final config = _decodeConfig(item['config_json']);
      final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
      if ((multiplier - 1).abs() > 0.000001) {
        final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
        lines.add(
          '  В МойСклад: ${_formatQuantity(quantity * multiplier, config['outputUnit'] ?? '')}',
        );
      }
    }
    return lines.join('\n');
  }

  Map<String, dynamic> _decodeConfig(Object? value) {
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<String> _dayReportText(List<Map<String, dynamic>> records) async {
    final first = records.first;
    final profile = await _repository.loadProfile();
    final role = (profile['role'] ?? first['employee_role'] ?? '')
        .toString()
        .trim();
    final profileName = [
      profile['firstName']?.toString().trim() ?? '',
      profile['lastName']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    var name = profileName.isNotEmpty
        ? profileName
        : (first['employee_name']?.toString().trim() ?? '');
    if (role.isNotEmpty) {
      final prefix = RegExp('^${RegExp.escape(role)}(?:\\s*[:：]?\\s*)',
          caseSensitive: false);
      name = name.replaceFirst(prefix, '').trim();
    }
    final employee = role.isEmpty ? name : '$role: $name';
    final rawDate = first['work_date']?.toString().trim() ?? '';
    final parsedDate = DateTime.tryParse(rawDate);
    final date = parsedDate == null ? rawDate : _displayDate(parsedDate);
    final lines = <String>[
      employee.isEmpty ? 'Не указан' : employee,
      'Дата: $date',
      '',
      'Выполнено:',
    ];
    for (final record in records) {
      final items = (record['items'] as List? ?? const [])
          .whereType<Map>();
      for (final raw in items) {
        final item = Map<String, dynamic>.from(raw);
        final name = item['item_name']?.toString().trim().isNotEmpty == true
            ? item['item_name'].toString()
            : item['moysklad_plan_name']?.toString() ?? record['title']?.toString() ?? 'Работа';
        lines.add('• $name — ${_formatQuantity(item['quantity'], item['quantity_unit'])}');
        final config = _decodeConfig(item['config_json']);
        final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
        if ((multiplier - 1).abs() > 0.000001) {
          final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
          lines.add('  В МойСклад: ${_formatQuantity(quantity * multiplier, config['outputUnit'] ?? '')}');
        }
      }
    }
    return lines.join('\n');
  }

  Future<void> _sendDayReport() async {
    final records = _records
        .where((record) => record['record_type'] != 'writeoff')
        .map((record) => {
              ...record,
              'items': (record['items'] as List? ?? const [])
                  .whereType<Map>()
                  .toList(),
            })
        .where((record) => (record['items'] as List).isNotEmpty)
        .toList();
    if (records.isEmpty || _sendingDayReport) return;

    final message = await _dayReportText(records);
    if (!mounted) return;
    final preview = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт за день'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.ios_share),
            label: const Text('Передать'),
          ),
        ],
      ),
    );
    if (preview != true || !mounted) return;

    setState(() => _sendingDayReport = true);
    try {
      final phone = (await _repository.loadSetting(
                'production_workplace_report_phone',
              ) ??
              '')
          .trim();
      final channel = (await _repository.loadSetting(
                'production_workplace_report_channel',
              ) ??
              'share')
          .trim();
      final reportIds = <({int reportId, int recordId})>[];
      for (final record in records) {
        final recordId = record['id'] as int;
        final reportId = await _repository.saveReport(
          recordId: recordId,
          channel: channel,
          recipient: phone,
          messageText: message,
        );
        reportIds.add((reportId: reportId, recordId: recordId));
      }

      var opened = false;
      try {
        if (channel == 'sms' && phone.isNotEmpty) {
          final uri = Uri(
            scheme: 'sms',
            path: phone,
            queryParameters: {'body': message},
          );
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        } else if (channel == 'telegram' && phone.isNotEmpty) {
          final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
          final uri = Uri.parse(
            'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
            '&text=${Uri.encodeQueryComponent(message)}',
          );
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
          if (!opened) {
            final fallback = Uri.https('t.me', '/share/url', {'text': message});
            opened = await launchUrl(
              fallback,
              mode: LaunchMode.externalApplication,
            );
          }
        }
      } catch (_) {
        opened = false;
      }

      if (!opened) {
        await SharePlus.instance.share(ShareParams(text: message));
      }
      for (final entry in reportIds) {
        await _repository.updateReportStatus(
          reportId: entry.reportId,
          recordId: entry.recordId,
          status: 'handoff_requested',
          handedOff: true,
        );
      }
      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Отчёт за день передан в приложение'),
          content: const Text(
            'Приложение не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь его отправленным.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Пока не отправлен'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Отметить отправленным'),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        for (final entry in reportIds) {
          await _repository.updateReportStatus(
            reportId: entry.reportId,
            recordId: entry.recordId,
            status: 'confirmed_sent',
            confirmedSent: true,
          );
        }
      }
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось подготовить отчёт за день: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingDayReport = false);
    }
  }

  Future<void> _sendReport(Map<String, dynamic> record) async {
    final message = _reportText(record);
    final preview = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Предпросмотр отчёта'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.ios_share),
            label: const Text('Передать'),
          ),
        ],
      ),
    );
    if (preview != true || !mounted) return;

    final recordId = record['id'] as int;
    final phone = (await _repository.loadSetting(
              'production_workplace_report_phone',
            ) ??
            '')
        .trim();
    final channel = (await _repository.loadSetting(
              'production_workplace_report_channel',
            ) ??
            'share')
        .trim();
    final reportId = await _repository.saveReport(
      recordId: recordId,      channel: channel,
      recipient: phone,      messageText: message,
    );

    var opened = false;
    try {
      if (channel == 'sms' && phone.isNotEmpty) {
        final uri = Uri(
          scheme: 'sms',
          path: phone,
          queryParameters: {'body': message},
        );
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else if (channel == 'telegram' && phone.isNotEmpty) {
        final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
        final uri = Uri.parse(
          'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
          '&text=${Uri.encodeQueryComponent(message)}',
        );
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!opened) {
          final fallback = Uri.https('t.me', '/share/url', {'text': message});
          opened = await launchUrl(
            fallback,
            mode: LaunchMode.externalApplication,
          );
        }
      }
    } catch (_) {
      opened = false;
    }

    if (!opened) {
      await SharePlus.instance.share(ShareParams(text: message));
    }
    await _repository.updateReportStatus(
      reportId: reportId,
      recordId: recordId,
      status: 'handoff_requested',
      handedOff: true,
    );
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт передан в приложение'),
        content: const Text(
          'Приложение не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь это здесь.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Пока не отправлен'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отметить отправленным'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _repository.updateReportStatus(
        reportId: reportId,
        recordId: recordId,
        status: 'confirmed_sent',
        confirmedSent: true,
      );
    }
    await _load();
  }

  Future<void> _syncAllPending() async {
    if (_syncingRecordIds.isNotEmpty) return;
    final records = await _repository.getPendingRecords();
    final recordIds = records
        .map((record) => record['id'] as int?)
        .whereType<int>()
        .toList();
    if (recordIds.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Нет ожидающих операций для синхронизации.')),
        );
      }
      return;
    }
    if (!mounted) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Синхронизировать всё?'),
        content: Text(
          'Будет обработано записей: ${recordIds.length}. '
          'Новые документы и изменения будут отправлены в МойСклад и проведены. '
          'Позиции с неподтверждённым результатом сначала проверяются по externalCode.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Начать синхронизацию'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;

    // Keep a persistent Android recovery task in case the app process is
    // stopped while the foreground queue is working.
    try {
      await ProductionWorkplaceNotifications.instance.initializeBackgroundTasks();
      await ProductionWorkplaceNotifications.instance.enqueueSyncAll();
    } catch (_) {
      // The foreground queue below still works without WorkManager.
    }

    setState(() => _syncingRecordIds.addAll(recordIds));
    var sent = 0;
    var failed = 0;
    var remaining = 0;
    for (final recordId in recordIds) {
      try {
        final result = await _syncService.syncRecord(recordId);
        sent += result.sentCount;
        if (!result.success) failed++;
      } catch (_) {
        failed++;
      } finally {
        if (mounted) {
          setState(() => _syncingRecordIds.remove(recordId));
        }
      }
    }

    try {
      await ProductionWorkplaceNotifications.instance
          .refreshPendingNotification();
    } catch (_) {
      // Notification rendering must not change the sync result.
    }
    try {
      remaining = (await _repository.getStatusCounts())['pending_sync'] ?? 0;
    } catch (_) {}

    if (mounted) {
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Синхронизация завершена. Отправлено документов: $sent. '
            'Записей с ошибками: $failed. Осталось позиций: $remaining.',
          ),
          duration: const Duration(seconds: 6),
        ),
      );
    }
  }

  Future<void> _syncRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    if (recordId == null || _syncingRecordIds.contains(recordId)) return;
    final recordItems = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .toList();
    final hasUnresolvedCreate = recordItems.any(
      (item) => item['sync_status']?.toString() == 'pending_check',
    );
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          hasUnresolvedCreate
              ? 'Проверить и повторить отправку?'
              : 'Синхронизировать запись?',
        ),
        content: Text(
          hasUnresolvedCreate
              ? 'У некоторых позиций результат прошлой отправки не подтверждён. '
                  'Сначала проверь в МойСклад, не появились ли эти документы. '
                  'Продолжая, ты разрешаешь повторную попытку: приложение сначала '
                  'поищет документ по externalCode и только при отсутствии создаст новый. '
                  'Если документ уже создан, но ещё не находится поиском API, возможен дубль.'
              : 'Списание будет отправлено одним документом, остальные операции — отдельными документами. После отправки документы будут автоматически проведены в МойСклад.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              hasUnresolvedCreate ? 'Проверить и повторить' : 'Начать отправку',
            ),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;

    if (hasUnresolvedCreate) {
      // Explicit user confirmation is required before resetting an ambiguous
      // create. The sync service still searches MoySklad by externalCode first.
      for (final item in recordItems) {
        if (item['sync_status']?.toString() != 'pending_check') continue;
        final itemId = item['id'] as int?;
        if (itemId == null) continue;
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: 'local',
        );
      }
      await _repository.updateRecordSyncStatus(
        recordId: recordId,
        status: 'pending',
        error: null,
      );
    }

    if (!mounted) return;
    setState(() => _syncingRecordIds.add(recordId));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Отправка запущена последовательно. Можно вернуться в календарь позже.'),
      ),
    );
    // Intentionally not awaited: navigation away from this page does not cancel
    // the sequential Dart task while the app process remains alive.
    _runSyncInBackground(recordId);
  }

  Future<void> _runSyncInBackground(int recordId) async {
    try {
      final result = await ProductionWorkplaceSyncService().syncRecord(recordId);
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      await ProductionWorkplaceNotifications.instance.refreshPendingNotification();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.message +
                (result.errors.isEmpty ? '' : ' ${result.errors.length} поз. требуют внимания.'),
          ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      await ProductionWorkplaceNotifications.instance.refreshPendingNotification();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Синхронизация прервана: $error')),
      );
    }
  }

  String _reportStatusText(Map<String, dynamic> record) {
    switch (record['report_status']?.toString()) {
      case 'prepared':
        return 'Отчёт подготовлен, не передан';
      case 'handoff_requested':
        return 'Отчёт передан в приложение, отправка не подтверждена';
      case 'confirmed_sent':
        return 'Отчёт отмечен отправленным';
      case 'not_sent':
      case 'error':
        return 'Отчёт требует отправки';
      default:
        return 'Отчёт ещё не создавался';
    }
  }

  Future<void> _showRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    final reports = recordId == null
        ? <Map<String, dynamic>>[]
        : await _repository.getReportsForRecord(recordId);
    if (!mounted) return;
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final currentProcessingProducts = <int, List<Map<String, dynamic>>>{};
    final processingQuantityErrors = <int, String>{};
    if (_usesProcessingDocument(record)) {
      for (final item in items) {
        final itemId = item['id'] as int?;
        if (itemId == null) continue;
        final documentId = item['moysklad_document_id']?.toString().trim() ?? '';
        if (documentId.isNotEmpty &&
            _currentProcessingProducts.containsKey(documentId)) {
          currentProcessingProducts[itemId] =
              _currentProcessingProducts[documentId]!;
        }
        final error = _processingQuantityErrors[itemId];
        if (error != null) processingQuantityErrors[itemId] = error;
      }
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(record['title']?.toString() ?? 'Запись'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${record['employee_role']} ${record['employee_name']}'),
                const SizedBox(height: 8),
                Text('Синхронизация: ${_statusText(record)}'),
                const SizedBox(height: 4),
                Text(_reportStatusText(record)),
                if (reports.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('История отчётов', style: Theme.of(context).textTheme.titleSmall),
                  for (final report in reports)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(report['channel']?.toString() ?? 'Отчёт'),
                      subtitle: Text(
                        '${report['status'] ?? 'без статуса'} • ${report['created_at'] ?? ''}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Удалить отчёт',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          final confirmed = await showDialog<bool>(
                            context: this.context,
                            builder: (dialogContext) => AlertDialog(
                              title: const Text('Удалить отчёт?'),
                              content: const Text('Отчёт будет удалён из локальной истории независимо от того, был ли он уже передан во внешнее приложение.'),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(dialogContext, false),
                                  child: const Text('Отмена'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(dialogContext, true),
                                  child: const Text('Удалить'),
                                ),
                              ],
                            ),
                          );
                          if (confirmed != true || recordId == null || !mounted) return;
                          await _repository.deleteReport(report['id'] as int, recordId);
                          if (mounted) {
                            Navigator.of(this.context).pop();
                            await _load();
                          }
                        },
                      ),
                    ),
                ],
                const Divider(height: 24),
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.check_circle_outline, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,                            children: [
                              Text(
                                item['item_name']?.toString() ??                                    item['moysklad_plan_name']?.toString() ??
                                    'Работа',
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              if (_usesProcessingDocument(record) &&
                                  item['sync_status']?.toString() == 'synced' &&
                                  currentProcessingProducts[item['id']]?.isNotEmpty == true)
                                for (final remoteProduct in currentProcessingProducts[item['id']]!)
                                  Text(
                                    'Количество: ${_formatQuantity(
                                      remoteProduct['quantity'],
                                      ((remoteProduct['assortment'] as Map?)?['uom'] as Map?)?['name'] ??
                                          _decodeConfig(item['config_json'])['outputUnit'] ??
                                          item['quantity_unit'],
                                    )}',
                                    style: const TextStyle(fontWeight: FontWeight.w600),
                                  )
                              else
                                Text(
                                  'В приложении: ${_formatQuantity(
                                    (item['quantity'] as num? ?? 0) *
                                        ((_decodeConfig(item['config_json'])['piecesPerWhole'] as num?)?.toDouble() ?? 1),
                                    ((_decodeConfig(item['config_json'])['piecesPerWhole'] as num?)?.toDouble() ?? 1) == 1
                                        ? item['quantity_unit']
                                        : _decodeConfig(item['config_json'])['outputUnit'] ?? item['quantity_unit'],
                                  )}',
                                ),
                              if (item['id'] is int &&
                                  processingQuantityErrors.containsKey(item['id']))
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    'Не удалось проверить количество в МойСклад: '
                                    '${processingQuantityErrors[item['id']]}',
                                    style: TextStyle(
                                      color: Theme.of(context).colorScheme.error,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 3),
                              if (_usesProcessingDocument(record) &&
                                  item['sync_status']?.toString() == 'synced' &&
                                  currentProcessingProducts[item['id']]?.isNotEmpty == true) ...[
                                for (final remoteProduct
                                    in currentProcessingProducts[item['id']]!)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Text(
                                       '${_processingQuantityDiffers(item, remoteProduct) ? 'Не совпадает • ' : ''}В МойСклад: ${_formatQuantity(
                                        remoteProduct['quantity'],
                                        ((remoteProduct['assortment'] as Map?)?['uom'] as Map?)?['name'] ??
                                            _decodeConfig(item['config_json'])['outputUnit'] ??
                                            item['quantity_unit'],
                                      )}',
                                      style: TextStyle(
                                        color: _processingQuantityDiffers(item, remoteProduct)
                                            ? Theme.of(context).colorScheme.error
                                            : Theme.of(context).colorScheme.tertiary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ] else if (_usesProcessingDocument(record) &&
                                  item['sync_status']?.toString() == 'synced')
                                Text(
                                  currentProcessingProducts[item['id']]?.isEmpty == true
                                      ? 'В МойСклад: позиции не найдены'
                                      : _quantityCheckingItemIds.contains(item['id'])
                                          ? 'Сверяем'
                                          : 'Количество из МойСклад пока не загружено.',
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                    fontWeight: FontWeight.w600,
                                  ),
                                )
                              else
                                Text(
                                  _itemSyncText(item),
                                  style: TextStyle(
                                    color: _itemSyncColor(context, item),
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              Navigator.pop(context);
              if (!mounted) return;
              final changed = await Navigator.of(this.context).push<bool>(
                MaterialPageRoute<bool>(
                  builder: (_) => ProductionRecordEditPage(record: record),
                ),
              );
              if (changed == true && mounted) await _load();
            },
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Изменить'),
          ),
        ],
      ),
    );
  }


  Widget _buildCompactWeek(ColorScheme colors) {
    final monday = _selectedDate.subtract(
      Duration(days: _selectedDate.weekday - DateTime.monday),
    );
    const weekdays = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
    return Material(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        child: Row(
          children: [
            for (var index = 0; index < 7; index++)
              Expanded(
                child: Builder(
                  builder: (context) {
                    final day = monday.add(Duration(days: index));
                    final selected = _dateKey(day) == _dateKey(_selectedDate);
                    final today = _dateKey(day) == _dateKey(DateTime.now());
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        setState(() => _selectedDate = day);
                        await _load();
                      },
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        decoration: BoxDecoration(
                          color: selected ? colors.primaryContainer : null,
                          borderRadius: BorderRadius.circular(12),
                          border: today && !selected
                              ? Border.all(color: colors.primary)
                              : null,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(weekdays[index], style: Theme.of(context).textTheme.labelSmall),
                            const SizedBox(height: 3),
                            Text(
                              '${day.day}',
                              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                                color: selected ? colors.onPrimaryContainer : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryList(List<Map<String, dynamic>> records) {
    if (records.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(28),
          child: Text('История работ пока пуста.', textAlign: TextAlign.center),
        ),
      );
    }

    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final record in records) {
      final key = record['work_date']?.toString() ?? '';
      grouped.putIfAbsent(key, () => <Map<String, dynamic>>[]).add(record);
    }
    final dates = grouped.keys.toList()..sort((a, b) => b.compareTo(a));

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        children: [
          for (final dateKey in dates) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 10),
              child: Row(
                children: [
                  Icon(
                    Icons.calendar_today_outlined,
                    size: 18,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    DateTime.tryParse(dateKey) == null
                        ? dateKey
                        : _displayDate(DateTime.parse(dateKey)),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.w800,
                        ),
                  ),
                ],
              ),
            ),
            for (final record in grouped[dateKey]!)
              Card(
                clipBehavior: Clip.antiAlias,
                child: _buildHistoryRecord(context, record),
              ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildHistoryRecord(
    BuildContext context,
    Map<String, dynamic> record,
  ) {
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => _showRecord(record),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              record['title']?.toString() ?? 'Работа',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 3),
            Text(
              '${record['employee_role'] ?? ''} ${record['employee_name'] ?? ''} • '
              '${items.length} поз. • ${_statusText(record)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            for (final item in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.check_circle_outline, size: 17),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${item['item_name'] ?? item['moysklad_plan_name'] ?? 'Работа'} — '
                        '${_formatQuantity(item['quantity'], item['quantity_unit'])}',
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _toggleListMode() async {
    setState(() => _listMode = !_listMode);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final activeRecords = <Map<String, dynamic>>[];
    final deletedItems = <Map<String, dynamic>>[];
    for (final sourceRecord in _records) {
      final activeItems = <Map<String, dynamic>>[];
      var hasDeletedOperations = false;
      for (final rawItem in (sourceRecord['items'] as List? ?? const [])) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        if (item['sync_status']?.toString() == 'deleted') {
          hasDeletedOperations = true;
        }
        activeItems.add(item);
      }
      if (activeItems.isNotEmpty) {
        activeRecords.add({
          ...sourceRecord,
          'items': activeItems,
          'has_deleted_operations': hasDeletedOperations,
        });
      }
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(_listMode ? 'История работ' : 'Календарь цеха'),
        actions: [
          IconButton(
            tooltip: 'Синхронизировать все ожидающие операции',
            onPressed: _loading || _syncingRecordIds.isNotEmpty
                ? null
                : _syncAllPending,
            icon: const Icon(Icons.cloud_sync_outlined),
          ),
          IconButton(
            tooltip: _listMode ? 'Показать календарь' : 'Показать список',
            onPressed: _toggleListMode,
            icon: Icon(_listMode ? Icons.calendar_month_outlined : Icons.view_list_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          if (!_listMode) ...[
            AnimatedSize(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeInOut,
              alignment: Alignment.topCenter,
              child: _calendarExpanded
                  ? Card(
                      margin: EdgeInsets.zero,
                      child: CalendarDatePicker(
                        initialDate: _selectedDate,
                        firstDate: DateTime(DateTime.now().year - 3),
                        lastDate: DateTime(DateTime.now().year + 3),
                        onDateChanged: (date) async {
                          setState(() => _selectedDate = date);
                          await _load();
                        },
                      ),
                    )
                  : _buildCompactWeek(colors),
            ),
            Align(
              alignment: Alignment.center,
              child: IconButton(
                tooltip: _calendarExpanded ? 'Свернуть календарь' : 'Развернуть календарь',
                onPressed: () => setState(() => _calendarExpanded = !_calendarExpanded),
                icon: Icon(_calendarExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down),
              ),
            ),
            if (!_loading &&
                _records.any((record) => record['record_type'] != 'writeoff'))
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _sendingDayReport ? null : _sendDayReport,
                    icon: _sendingDayReport
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send_outlined),
                    label: const Text('Отправить работы за день'),
                  ),
                ),
              ),
          ],
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!, textAlign: TextAlign.center))
                    : _listMode
                        ? _buildHistoryList(activeRecords)
                        : activeRecords.isEmpty && deletedItems.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(28),
                              child: Text(
                                'На эту дату записей пока нет.\n'
                                'Можно добавить ручную работу или заполнить сохранённый список.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          )
                        : RefreshIndicator(                            onRefresh: _load,
                            child: ListView.separated(
                              padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                              itemCount: activeRecords.length +                                  (deletedItems.isEmpty ? 0 : deletedItems.length + 1),
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, index) {
                                if (index >= activeRecords.length) {
                                  if (index == activeRecords.length) {
                                    return Padding(
                                      padding: const EdgeInsets.fromLTRB(4, 18, 4, 4),
                                      child: Text(
                                        'Удалённые',
                                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    );
                                  }
                                  final entry = deletedItems[index - activeRecords.length - 1];
                                  final record = Map<String, dynamic>.from(entry['record'] as Map);
                                  final item = Map<String, dynamic>.from(entry['item'] as Map);
                                  return Card(
                                    child: ListTile(
                                      leading: Icon(Icons.delete_outline, color: colors.error),
                                      title: Text(
                                        item['item_name']?.toString() ??
                                            item['moysklad_plan_name']?.toString() ??
                                            'Техоперация',
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                      subtitle: Text(
                                        '${_formatQuantity(item['quantity'], item['quantity_unit'])} • '
                                        '${record['employee_role'] ?? ''} ${record['employee_name'] ?? ''}',
                                      ),
                                      trailing: Text(
                                        'В корзине',
                                        style: TextStyle(
                                          color: colors.error,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                final record = activeRecords[index];
                                final recordId = record['id'] as int?;
                                final items = (record['items'] as List? ?? const [])
                                    .whereType<Map>()
                                    .map((item) => Map<String, dynamic>.from(item))
                                    .toList();
                                return Card(
                                  color: recordId == _highlightedRecordId
                                      ? Theme.of(context).colorScheme.primaryContainer
                                      : null,
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                                    child: Column(
                                      children: [
                                        ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          leading: CircleAvatar(
                                            child: Icon(
                                              record['record_type'] == 'writeoff'
                                                  ? Icons.remove_circle_outline
                                                  : record['record_type'] == 'manual'
                                                      ? Icons.edit_note
                                                      : Icons.precision_manufacturing_outlined,
                                            ),
                                          ),
                                          title: Text(
                                            record['title']?.toString() ?? 'Работа',
                                            style: const TextStyle(fontWeight: FontWeight.w700),
                                          ),
                                          subtitle: Text(
                                            '${record['employee_role']} ${record['employee_name']}\n'
                                            '${items.length} поз. • ${_statusText(record)}',
                                          ),
                                          isThreeLine: true,
                                          onTap: () => _showRecord(record),
                                        ),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: Wrap(
                                            spacing: 8,
                                            children: [
                                              for (final item in (_expandedRecordIds.contains(record['id']) ? items : items.take(3)))
                                                Builder(
                                                  builder: (context) {
                                                    final documentId =
                                                        item['moysklad_document_id']?.toString().trim() ?? '';
                                                    final remoteProducts = documentId.isNotEmpty
                                                        ? (_currentProcessingProducts[documentId] ??
                                                            const <Map<String, dynamic>>[])
                                                        : const <Map<String, dynamic>>[];
                                                    final config = _decodeConfig(item['config_json']);
                                                    final appQuantity = _usesProcessingDocument(record)
                                                        ? (item['quantity'] as num? ?? 0) *
                                                            ((config['piecesPerWhole'] as num?) ?? 1)
                                                        : item['quantity'];
                                                    final appUnit = _usesProcessingDocument(record)
                                                        ? config['outputUnit'] ?? item['quantity_unit']
                                                        : item['quantity_unit'];
                                                    return ActionChip(
                                                      label: Column(
                                                        mainAxisSize: MainAxisSize.min,
                                                        crossAxisAlignment: CrossAxisAlignment.start,
                                                        children: [
                                                          Text(
                                                            '${item['item_name'] ?? 'Работа'}: ${_usesProcessingDocument(record) && item['sync_status']?.toString() == 'synced'
                                                                ? (remoteProducts.isNotEmpty
                                                                    ? _formatQuantity(
                                                                        remoteProducts.first['quantity'],
                                                                        ((remoteProducts.first['assortment'] as Map?)?['uom'] as Map?)?['name'] ?? item['quantity_unit'],
                                                                      )
                                                                    : 'количество МС недоступно')
                                                                : '${_formatQuantity(appQuantity, appUnit)} • ${_itemSyncText(item)}'}',
                                                          ),
                                                          if (_usesProcessingDocument(record) &&
                                                              item['sync_status']?.toString() == 'synced' &&
                                                              _processingQuantityErrors.containsKey(item['id']))
                                                            Text(
                                                              'Ошибка МойСклад: ${_processingQuantityErrors[item['id']]}',
                                                              style: TextStyle(
                                                                color: Theme.of(context).colorScheme.error,
                                                                fontSize: 11,
                                                                fontWeight: FontWeight.w600,
                                                              ),
                                                            )
                                                          else if (_usesProcessingDocument(record) &&
                                                              item['sync_status']?.toString() == 'synced' &&
                                                              remoteProducts.isEmpty)
                                                            Text(
                                                              'В МойСклад: позиции не найдены',
                                                              style: TextStyle(
                                                                color: Theme.of(context).colorScheme.error,
                                                                fontSize: 11,
                                                                fontWeight: FontWeight.w600,
                                                              ),
                                                            ),

                                                        ],
                                                      ),
                                                      onPressed: () => _showRecord(record),
                                                    );
                                                  },
                                                ),
                                              if (items.length > 3)
                                                TextButton(
                                                  onPressed: () => setState(() {
                                                    final id = record['id'] as int;
                                                    if (_expandedRecordIds.contains(id)) {
                                                      _expandedRecordIds.remove(id);
                                                    } else {
                                                      _expandedRecordIds.add(id);
                                                    }
                                                  }),
                                                  child: Text(
                                                    _expandedRecordIds.contains(record['id'])
                                                        ? 'Свернуть'
                                                        : 'Показать все (+${items.length - 3})',
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                _statusText(record),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: _statusColor(context, record),
                                                  fontWeight: FontWeight.w600,
                                                  fontSize: 12,
                                                ),
                                              ),
                                            ),
                                            if (_syncingRecordIds.contains(record['id']))
                                              const Padding(
                                                padding: EdgeInsets.symmetric(horizontal: 8),
                                                child: SizedBox(
                                                  width: 18,
                                                  height: 18,
                                                  child: CircularProgressIndicator(strokeWidth: 2),
                                                ),
                                              )
                                            else if (items.any((item) => const {
                                              'local',
                                              'pending',
                                              'pending_update',
                                              'pending_check',
                                              'sending',
                                              'checking',
                                              'error',
                                            }.contains(item['sync_status']?.toString())))
                                              IconButton(
                                                visualDensity: VisualDensity.compact,
                                                constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                                tooltip: 'Синхронизировать',
                                                onPressed: () => _syncRecord(record),
                                                icon: const Icon(Icons.cloud_upload_outlined, size: 19),
                                              ),
                                            if (record['record_type'] != 'writeoff')
                                              TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                                  minimumSize: const Size(0, 36),
                                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                  visualDensity: VisualDensity.compact,
                                                ),
                                                onPressed: () => _sendReport(record),
                                                icon: const Icon(Icons.send_outlined, size: 17),
                                                label: const Text('Отчёт', style: TextStyle(fontSize: 12)),
                                              ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                              tooltip: 'Редактировать запись и документы МойСклад',
                                              onPressed: _syncingRecordIds.contains(record['id'])
                                                  ? null
                                                  : () async {
                                                      final changed = await Navigator.of(context).push<bool>(
                                                        MaterialPageRoute<bool>(
                                                          builder: (_) => ProductionRecordEditPage(record: record),
                                                        ),
                                                      );
                                                      if (changed == true && mounted) await _load();
                                                    },
                                              icon: const Icon(Icons.edit_outlined),
                                            ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                              tooltip: 'Удалить запись и связанные документы',
                                              onPressed: _syncingRecordIds.contains(record['id'])
                                                  ? null
                                                  : () => _deleteRecordLocally(record),
                                              icon: const Icon(Icons.delete_outline),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                              ),
                            ),
                          ),
        ],
      ),
    );
  }
}


class ProductionRecordEditPage extends StatefulWidget {
  const ProductionRecordEditPage({super.key, required this.record});

  final Map<String, dynamic> record;

  @override
  State<ProductionRecordEditPage> createState() =>
      _ProductionRecordEditPageState();
}

class _ProductionRecordEditPageState extends State<ProductionRecordEditPage> {
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final ProductionWorkplaceSyncService _syncService =
      ProductionWorkplaceSyncService();
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _sourceQuantityController = TextEditingController();  final List<TextEditingController> _quantityControllers = [];
  final List<Map<String, dynamic>> _items = [];
  DateTime _workDate = DateTime.now();
  bool _saving = false;

  @override
  void initState() {    super.initState();
    _titleController.text = widget.record['title']?.toString() ?? '';
    _workDate = DateTime.tryParse(
          widget.record['work_date']?.toString() ?? '',
        ) ??
        DateTime.now();
    for (final raw in (widget.record['items'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);
      _items.add(item);
      final quantity = item['quantity'] is num
          ? (item['quantity'] as num).toString()
          : item['quantity']?.toString() ?? '';
      _quantityControllers.add(TextEditingController(text: quantity));
    }
    if (widget.record['record_type'] == 'processing' && _items.isNotEmpty) {
      final config = _decodeConfig(_items.first['config_json']);
      _sourceQuantityController.text = config['sourceQuantity']?.toString() ?? '';
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _sourceQuantityController.dispose();
    for (final controller in _quantityControllers) {
      controller.dispose();
    }
    super.dispose();
  }

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  Future<void> _chooseDate() async {
    final now = DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: _workDate,
      firstDate: DateTime(now.year - 3),
      lastDate: DateTime(now.year + 3),
      helpText: 'Дата работ',
    );
    if (selected != null && mounted) setState(() => _workDate = selected);
  }

  Map<String, dynamic> _decodeConfig(Object? value) {
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> _deleteItem(int index) async {
    if (_saving || index < 0 || index >= _items.length) return;
    final item = _items[index];
    final name = item['item_name']?.toString() ??
        item['moysklad_plan_name']?.toString() ?? 'позицию';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить позицию?'),
        content: Text(
          'Будет удалена только «$name». Остальные позиции записи сохранятся. '
          'Если позиция уже отправлена в МойСклад, соответствующая позиция документа также будет удалена.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      await _syncService.deleteRecordItemDocument(recordId: recordId, item: item);
      await _repository.deleteRecordItemLocally(
        item['id'] as int,
        recordId,
      );
      _quantityControllers[index].dispose();
      if (!mounted) return;
      setState(() {
        _items.removeAt(index);
        _quantityControllers.removeAt(index);
      });
      if (_items.isEmpty) {
        Navigator.pop(context, true);
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Позиция удалена.')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить позицию: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _syncSavedRecord(int recordId) async {
    try {
      await _syncService.syncRecord(recordId);
    } catch (_) {
      // The record remains queued and can be retried from the calendar.
    }
    try {
      await ProductionWorkplaceNotifications.instance.refreshPendingNotification();
    } catch (_) {}
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('В записи должна остаться хотя бы одна позиция.')),
      );
      return;
    }
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Укажи название записи.')),
      );
      return;
    }
    final quantities = <double>[];
    for (var index = 0; index < _items.length; index++) {
      final quantity = double.tryParse(
            _quantityControllers[index].text.trim().replaceAll(',', '.'),
          ) ??
          0;
      if (!quantity.isFinite || quantity <= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Количество в позиции «${_items[index]['item_name']}» должно быть больше нуля.',
            ),
          ),
        );
        return;
      }
      quantities.add(quantity);
    }

    final isProcessing = widget.record['record_type'] == 'processing';
    final sourceQuantity = isProcessing
        ? (double.tryParse(_sourceQuantityController.text.trim().replaceAll(',', '.')) ?? 0)
        : 0.0;
    final firstConfig = _items.isEmpty
        ? <String, dynamic>{}
        : _decodeConfig(_items.first['config_json']);
    if (isProcessing) {
      final validation = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: sourceQuantity,
        inputUnit: firstConfig['sourceUnit']?.toString() ?? 'кг',
        maxTotalOutputPerInput:
            (firstConfig['maxTotalOutputPerInput'] as num?)?.toDouble(),
        outputs: [
          for (var index = 0; index < _items.length; index++)
            ProcessingOutputQuantity(
              name: _items[index]['item_name']?.toString() ?? 'Выход',
              quantity: quantities[index] *
                  (((_decodeConfig(_items[index]['config_json'])['piecesPerWhole']) as num?)?.toDouble() ?? 1),
              unit: _decodeConfig(_items[index]['config_json'])['outputUnit']?.toString() ??
                  _items[index]['quantity_unit']?.toString() ??
                  '',
            ),
        ],
      );
      if (!validation.isValid) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(validation.message)),
        );
        return;
      }
    }

    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      await _repository.updateRecord(
        recordId: recordId,
        workDate: _dateKey(_workDate),
        title: title,
      );
      var hasMoySkladItems = false;
      for (var index = 0; index < _items.length; index++) {
        final item = _items[index];
        final config = _decodeConfig(item['config_json']);
        if (isProcessing) config['sourceQuantity'] = sourceQuantity;
        final needsMoySklad = config['needsMoySklad'] != false &&
            item['item_type'] != 'manual';
        final hasLinkedDocument =
            (item['moysklad_document_id']?.toString() ?? '').isNotEmpty;
        final status = !needsMoySklad
            ? 'not_required'
            : hasLinkedDocument
                ? 'pending_update'
                : 'local';
        if (needsMoySklad) hasMoySkladItems = true;
        await _repository.updateRecordItem(
          itemId: item['id'] as int,
          quantity: quantities[index],
          quantityUnit: item['quantity_unit']?.toString() ?? '',
          config: config,
          syncStatus: status,
        );
      }
      await _repository.updateRecordSyncStatus(
        recordId: recordId,
        status: hasMoySkladItems ? 'pending' : 'not_required',
      );

      if (!mounted) return;
      if (hasMoySkladItems) {
        final send = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('Обновить МойСклад?'),
            content: const Text(
              'Изменения сохранены в календаре. После подтверждения приложение обновит связанные документы, а для позиций без документа создаст новые проведённые документы. Повторных документов для уже связанных позиций создавать не будет.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Позже'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Обновить документы'),
              ),
            ],
          ),
        );
        if (send == true && mounted) {
          // Save first, return to the calendar immediately, and perform the
          // network operation independently from the editor route lifecycle.
          try {
            await ProductionWorkplaceNotifications.instance
                .initializeBackgroundTasks();
            await ProductionWorkplaceNotifications.instance.enqueueSyncAll();
          } catch (_) {
            // Foreground sync below remains available without WorkManager.
          }
          unawaited(_syncSavedRecord(recordId));
        }
      }
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось изменить запись: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Редактирование записи')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _titleController,
            decoration: const InputDecoration(
              labelText: 'Название записи',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          Card(
            child: ListTile(
              leading: const Icon(Icons.calendar_month_outlined),
              title: Text(_dateKey(_workDate)),
              subtitle: const Text('Дата работ'),
              trailing: const Icon(Icons.edit_calendar_outlined),
              onTap: _chooseDate,
            ),
          ),
          if (widget.record['record_type'] == 'processing') ...[
            const SizedBox(height: 12),
            TextField(
              controller: _sourceQuantityController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => FocusScope.of(context).nextFocus(),
              decoration: InputDecoration(
                labelText: 'Количество исходного продукта',
                suffixText: _items.isEmpty
                    ? ''
                    : _decodeConfig(_items.first['config_json'])['sourceUnit']?.toString() ?? 'кг',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            'Позиции',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          for (var index = 0; index < _items.length; index++)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            _items[index]['item_name']?.toString() ??
                                _items[index]['moysklad_plan_name']?.toString() ??
                                'Работа',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Удалить эту позицию',
                          visualDensity: VisualDensity.compact,
                          onPressed: _saving ? null : () => _deleteItem(index),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _quantityControllers[index],
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                      decoration: InputDecoration(
                        labelText: 'Количество',
                        suffixText:
                            _items[index]['quantity_unit']?.toString() ?? '',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    if ((_items[index]['moysklad_document_id']?.toString() ?? '')
                        .isNotEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          'Связанный документ МойСклад будет обновлён после подтверждения.',
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_outlined),
            label: Text(_saving ? 'Сохранение…' : 'Сохранить изменения'),
          ),
        ],
      ),
    );
  }
}