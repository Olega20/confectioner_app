import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, debugPrintStack;

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_workplace_repository.dart';
import 'production_item_sync_status.dart';
import 'production_workplace_sync_payload_builder.dart';
import 'production_remote_operation_service.dart';
import 'production_calendar_documents.dart';
import 'production_sync_error_catalog.dart';

enum ProductionSyncScope {
  all,
  production,
  writeoff;

  String get storageKey => name;

  bool includesItemType(Object? rawType) {
    final isWriteoff = rawType?.toString().trim() == 'writeoff';
    return switch (this) {
      ProductionSyncScope.all => true,
      ProductionSyncScope.production => !isWriteoff,
      ProductionSyncScope.writeoff => isWriteoff,
    };
  }
}

/// Sends locally saved work only after an explicit user action.
/// New production and write-off documents are created in collection requests
/// per record and document type. All mutations share one durable SQLite lock;
/// write requests are never automatically replayed and no post-create GET
/// verification is performed.
class ProductionWorkplaceSyncService {
  static const Duration defaultCreationVisibilityDelay = Duration(seconds: 5);

  ProductionWorkplaceSyncService({
    ProductionWorkplaceRepository? repository,
    MoySkladApiClient? api,
    this._creationVisibilityDelay = defaultCreationVisibilityDelay,
    Future<void> Function(Duration delay)? wait,
  }) : _repository = repository ?? ProductionWorkplaceRepository(),
       _api = api ?? MoySkladApiClient(),
       _wait = wait ?? Future<void>.delayed;

  final ProductionWorkplaceRepository _repository;
  final MoySkladApiClient _api;
  final Duration _creationVisibilityDelay;
  final Future<void> Function(Duration delay) _wait;

  String _text(Object? value) => value?.toString().trim() ?? '';

  String _writeoffOrganizationId(
    Map<String, dynamic> config,
    String defaultOrganizationId,
  ) {
    final configured = _text(config['organizationId']);
    if (configured.isNotEmpty) return configured;
    final snapshot = config['_writeoffSnapshot'];
    if (snapshot is Map) {
      final href = _text(snapshot['organizationHref']);
      final parts = href.split('/').where((part) => part.isNotEmpty).toList();
      return parts.isNotEmpty ? parts.last : '';
    }
    return defaultOrganizationId;
  }

  Map<String, dynamic> _decodeMap(Object? value) {
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  String _documentId(Map<String, dynamic> document) {
    final id = _text(document['id']);
    if (id.isNotEmpty) return id;
    final meta = document['meta'];
    if (meta is Map) {
      final href = _text(meta['href']);
      final parts = href.split('/').where((part) => part.isNotEmpty).toList();
      if (parts.isNotEmpty) return parts.last;
    }
    return '';
  }

  String? _documentHref(Map<String, dynamic> document) {
    final meta = document['meta'];
    if (meta is Map) {
      final href = _text(meta['href']);
      if (href.isNotEmpty) return href;
    }
    return null;
  }

  String _positionAssortmentHref(Map<String, dynamic> position) {
    final assortment = position['assortment'];
    if (assortment is! Map) return '';
    final meta = assortment['meta'];
    if (meta is! Map) return '';
    return _text(meta['href']);
  }

  bool _lossPositionsMatch(
    List<Map<String, dynamic>> actual,
    List<Map<String, dynamic>> expected,
  ) {
    if (actual.length != expected.length) return false;
    final remaining = List<Map<String, dynamic>>.from(actual);
    for (final expectedPosition in expected) {
      final expectedHref = _positionAssortmentHref(expectedPosition);
      final expectedQuantity = (expectedPosition['quantity'] as num?)
          ?.toDouble();
      if (expectedHref.isEmpty || expectedQuantity == null) return false;
      final matchIndex = remaining.indexWhere((actualPosition) {
        final actualQuantity = (actualPosition['quantity'] as num?)?.toDouble();
        return _positionAssortmentHref(actualPosition) == expectedHref &&
            actualQuantity != null &&
            (actualQuantity - expectedQuantity).abs() < 0.000001;
      });
      if (matchIndex < 0) return false;
      remaining.removeAt(matchIndex);
    }
    return remaining.isEmpty;
  }

  /// Checks linked documents against MoySklad's explicit trash filter.
  /// A local item is marked deleted only when both document ID and immutable
  /// externalCode match the trashed row returned by MoySklad.
  /// Confirmed documents are intentionally detached from local work.
  /// Retained as a compatibility no-op for callers from older UI code.
  Future<int> reconcileTrashedDocuments(
    List<Map<String, dynamic>> records,
  ) async => 0;


  /// Durable remote deletion and crash-recovery operations.
  late final ProductionRemoteOperationService _remoteOperationService =
      ProductionRemoteOperationService(repository: _repository, api: _api);

  /// Compatibility entry point: item deletion is local-only.
  Future<void> deleteRecordItemDocument({
    required int recordId,
    required Map<String, dynamic> item,
  }) async {
    final itemId = item['id'];
    if (itemId is! int) {
      throw const FormatException('Не удалось определить локальную позицию.');
    }
    await _repository.deleteRecordItemLocally(itemId, recordId);
  }

  Future<int> resumePendingRemoteOperations() async {
    if (await _repository.isSyncEmergencyStopped()) return 0;
    return _remoteOperationService.resumePendingRemoteOperations();
  }

  /// Compatibility entry point: deleting a calendar record never calls MoySklad.
  Future<void> deleteRecordDocuments(int recordId) =>
      _repository.deleteRecordLocally(recordId);

  bool _isDeletedDocument(Map<String, dynamic> document) =>
      document['isDeleted'] == true || document['deleted'] == true ||
      DateTime.tryParse(_text(document['deleted'])) != null;

  bool _isAmbiguousCreateFailure(Object error) {
    if (error is FormatException) return true;
    if (error is! MoySkladApiException) return false;
    final statusCode = error.statusCode;
    return statusCode == null ||
        statusCode >= 500 ||
        (statusCode >= 200 && statusCode < 300);
  }

  Future<Map<String, dynamic>?> _recoverAmbiguousDocument({
    required String itemType,
    required String externalCode,
  }) async {
    await _wait(_creationVisibilityDelay);
    return itemType == 'writeoff'
        ? _api.findLossByExternalCode(externalCode)
        : _api.findProcessingByExternalCode(externalCode);
  }

  // The order of a collection response is not a document identity.
  List<Map<String, dynamic>> _matchBatch(
    List<Map<String, dynamic>> entries,
    List<Map<String, dynamic>> rows,
  ) {
    final byCode = <String, Map<String, dynamic>>{};
    final ambiguous = <String>{};
    final ids = <String>{};
    final repeatedIds = <String>{};
    final requested = <String>{};
    for (final entry in entries) {
      final code = _text(entry['externalCode']);
      if (code.isEmpty || !requested.add(code)) ambiguous.add(code);
    }
    for (final row in rows) {
      final code = _text(row['externalCode']);
      final id = _documentId(row);
      if (id.isNotEmpty && !ids.add(id)) repeatedIds.add(id);
      if (byCode.containsKey(code)) ambiguous.add(code);
      byCode[code] = row;
    }
    final matched = <Map<String, dynamic>>[];
    for (final entry in entries) {
      final code = _text(entry['externalCode']);
      final row = byCode[code];
      final payload = entry['payload'] as Map;
      if (row == null || ambiguous.contains(code) ||
          repeatedIds.contains(_documentId(row)) ||
          _isDeletedDocument(row) || !_consistentDocument(row, payload)) {
        matched.add(<String, dynamic>{});
      } else {
        matched.add(row);
      }
    }
    // A single anonymous rejection is attributable only by elimination.
    // Unknown results retain their journals so a retry cannot issue a blind POST.
    final missing = matched.indexWhere((row) => row.isEmpty);
    final rejection = byCode[''];
    if (missing >= 0 && rows.length == entries.length &&
        matched.where((row) => row.isEmpty).length == 1 &&
        rejection != null && _documentId(rejection).isEmpty &&
        rejection['errors'] is List && (rejection['errors'] as List).isNotEmpty &&
        (rejection['errors'] as List).every((e) => e is Map &&
            _text(e['error']).isNotEmpty &&
            e['error'] != 'Некорректный элемент ответа МойСклад.')) {
      matched[missing] = rejection;
    }
    return matched;
  }

  bool _consistentDocument(Map<String, dynamic> row, Map payload) {
    final type = payload.containsKey('processingPlan') ? 'processing' : 'loss';
    final meta = row['meta'];
    if (meta is Map && meta['type'] != null && meta['type'] != type) return false;
    final href = _documentHref(row)?.split('?').first;
    if (href != null && !href.endsWith('/$type/${_documentId(row)}')) return false;
    for (final key in ['processingPlan', 'organization', 'productsStore', 'materialsStore', 'store']) {
      if (!row.containsKey(key) || !payload.containsKey(key)) continue;
      final ref = row[key];
      if (ref is! Map || ref['meta'] is! Map ||
          _text(ref['meta']['href']).split('?').first != payload[key]['meta']['href']) {
        return false;
      }
    }
    if (payload.containsKey('quantity') && row.containsKey('quantity')) {
      final quantity = row['quantity'];
      if (quantity is! num || !quantity.isFinite ||
          (quantity - (payload['quantity'] as num)).abs() > 0.000001) return false;
    }
    return true;
  }

  bool _hasPendingCreateJournal({
    required List<Map<String, dynamic>> journals,
    required int recordId,
    required Iterable<int> itemIds,
    required String itemType,
    required String externalCode,
  }) {
    final ids = itemIds.toSet();
    if (ids.isEmpty) return false;
    return journals.any(
      (operation) =>
          operation['invalid'] != true &&
          operation['record_id'] == recordId &&
          ids.contains(operation['item_id']) &&
          operation['operation'] == 'sync_document' &&
          operation['action'] == 'create' &&
          operation['phase'] == 'request_sent' &&
          operation['item_type'] == itemType &&
          operation['external_code'] == externalCode,
    );
  }

  bool _mayHaveInterruptedCreate(ProductionItemSyncStatus status) =>
      status == ProductionItemSyncStatus.sending ||
      status == ProductionItemSyncStatus.checking ||
      status == ProductionItemSyncStatus.pendingCheck;

  Future<Map<String, dynamic>?> _recoverPendingCreateIfNeeded({
    required List<Map<String, dynamic>> journals,
    required int recordId,
    required Iterable<int> itemIds,
    required String itemType,
    required String externalCode,
    required Map<String, dynamic> payload,
    required Iterable<ProductionItemSyncStatus> previousStatuses,
  }) async {
    final ids = itemIds.toList(growable: false);
    final hasJournal = _hasPendingCreateJournal(
      journals: journals,
      recordId: recordId,
      itemIds: ids,
      itemType: itemType,
      externalCode: externalCode,
    );
    if (!hasJournal && !previousStatuses.any(_mayHaveInterruptedCreate)) {
      return null;
    }
    final document = await _recoverAmbiguousDocument(
      itemType: itemType,
      externalCode: externalCode,
    );
    if (document == null || _text(document['externalCode']) != externalCode ||
        _isDeletedDocument(document) || !_consistentDocument(document, payload)) {
      throw const FormatException(
        'Результат предыдущего запроса ещё не подтверждён. Повторное создание заблокировано.',
      );
    }
    final documentId = _documentId(document);
    if (documentId.isEmpty) {
      throw const FormatException(
        'Найденный документ не содержит ID. Повторное создание заблокировано.',
      );
    }
    if (itemType == 'writeoff') {
      final expectedPositions = (payload['positions'] as List? ?? const [])
          .whereType<Map>()
          .map((position) => Map<String, dynamic>.from(position))
          .toList();
      if (!_lossPositionsMatch(
        await _api.getLossPositions(documentId),
        expectedPositions,
      )) {
        throw const FormatException(
          'Найденное списание не совпадает с сохранённым составом. Автоматическая привязка заблокирована.',
        );
      }
    }
    for (final itemId in ids) {
      await _repository.updateRecordItemSyncStatus(
        itemId: itemId,
        status: 'sending',
        documentId: documentId,
        documentHref: _documentHref(document),
      );
    }
    return document;
  }

  Future<void> _saveSyncOperationJournal({
    required int recordId,
    required Iterable<int> itemIds,
    required String itemType,
    required String action,
    required String externalCode,
    required Map<String, dynamic> payload,
    String? documentId,
  }) async {
    final operation = <String, dynamic>{
      'operation': 'sync_document',
      'action': action,
      'phase': 'request_sent',
      'item_type': itemType,
      'external_code': externalCode,
      'payload_snapshot': payload,
    };
    if (documentId != null) {
      operation['document_id'] = documentId;
    }
    for (final itemId in itemIds) {
      await _repository.saveRemoteOperationJournal(
        recordId: recordId,
        itemId: itemId,
        operation: operation,
      );
    }
  }

  Future<void> _clearSyncOperationJournal(
    int recordId,
    Iterable<int> itemIds,
  ) async {
    for (final itemId in itemIds) {
      await _repository.clearRemoteOperationJournal(
        recordId: recordId,
        itemId: itemId,
      );
    }
  }

  Future<Map<String, dynamic>> _ensureDocumentPosted({
    required String itemType,
    required String documentId,
    required Map<String, dynamic> document,
    required void Function() ensureLeaseOwnership,
  }) async {
    if (document['applicable'] == true) return document;
    ensureLeaseOwnership();
    // The successful action response is the completion signal. Do not issue
    // a follow-up GET or an automatic verification request.
    if (itemType == 'writeoff') {
      await _api.postLoss(documentId);
    } else {
      await _api.postProcessing(documentId);
    }
    return <String, dynamic>{...document, 'applicable': true};
  }

  static final Set<String> _activeQueueKeys = <String>{};
  static bool _globalSyncInProgress = false;
  static bool _cancelRequested = false;
  static Completer<void>? _activeSyncCompletion;

  static bool get isAnySyncInProgress => _globalSyncInProgress;

  /// Stops the active send at the next safe boundary and waits until its
  /// current HTTP request has returned and both SQLite leases are released.
  /// An in-flight MoySklad request cannot be rolled back remotely.
  static Future<void> cancelActiveSyncAndWait() async {
    if (!_globalSyncInProgress) return;
    _cancelRequested = true;
    final completion = _activeSyncCompletion?.future;
    if (completion != null) await completion;
  }

  static bool isRecordSyncing(int recordId, {String? syncScope}) {
    if (syncScope != null) {
      return _activeQueueKeys.contains('$recordId:$syncScope') ||
          _activeQueueKeys.contains('$recordId:all');
    }
    return _activeQueueKeys.any((key) => key.startsWith('$recordId:'));
  }

  Future<ProductionSyncResult> syncRecord(
    int recordId, {
    bool automatic = false,
  }) => _syncRecord(recordId, ProductionSyncScope.all, automatic: automatic);

  Future<ProductionSyncResult> syncProductionRecord(
    int recordId, {
    bool automatic = false,
  }) => _syncRecord(
    recordId,
    ProductionSyncScope.production,
    automatic: automatic,
  );

  Future<ProductionSyncResult> syncWriteoffRecord(
    int recordId, {
    bool automatic = false,
  }) =>
      _syncRecord(recordId, ProductionSyncScope.writeoff, automatic: automatic);

  /// Retries one explicitly selected calendar row without resending its siblings.
  Future<ProductionSyncResult> syncRecordItem(
    int recordId,
    int itemId,
  ) => _syncRecord(
    recordId,
    ProductionSyncScope.all,
    automatic: false,
    selectedItemIds: {itemId},
  );

  CalendarDocuments get calendarDocuments => CalendarDocuments(_repository, _api);

  Future<String> changeCalendarDocuments(CalendarReview review, {required bool delete}) async {
    if (_globalSyncInProgress) throw StateError('Дождитесь окончания отправки.');
    _globalSyncInProgress = true;
    _cancelRequested = false;
    final completion = Completer<void>();
    _activeSyncCompletion = completion;
    final key = '${review.recordId}:all';
    _activeQueueKeys.add(key);
    try {
      return await calendarDocuments.apply(review, delete: delete,
          cancelled: () => _cancelRequested);
    } finally {
      _activeQueueKeys.remove(key);
      _globalSyncInProgress = false;
      _cancelRequested = false;
      completion.complete();
      _activeSyncCompletion = null;
    }
  }

  Future<ProductionSyncResult> _syncRecord(
    int recordId,
    ProductionSyncScope syncScope, {
    required bool automatic,
    Set<int>? selectedItemIds,
  }) {
    if (automatic) {
      return Future<ProductionSyncResult>.value(
        const ProductionSyncResult(
          success: false,
          message: 'Автоматическая отправка отключена. Отправь работу вручную.',
          sentCount: 0,
          skippedCount: 1,
          failedCount: 0,
          retryable: false,
        ),
      );
    }

    // Manual sends are never queued. Reject a second tap immediately instead
    // of silently scheduling it behind the currently running document.
    if (_globalSyncInProgress) {
      return Future<ProductionSyncResult>.value(
        const ProductionSyncResult(
          success: false,
          message: 'Предыдущий документ ещё не отправлен. Дождитесь завершения отправки.',
          sentCount: 0,
          skippedCount: 1,
          failedCount: 0,
          retryable: false,
        ),
      );
    }

    final queueKey = '$recordId:${syncScope.storageKey}';
    _globalSyncInProgress = true;
    _cancelRequested = false;
    final completion = Completer<void>();
    _activeSyncCompletion = completion;
    _activeQueueKeys.add(queueKey);
    return _syncRecordNow(
      recordId,
      syncScope,
      automatic: false,
      selectedItemIds: selectedItemIds,
    ).whenComplete(() {
      _activeQueueKeys.remove(queueKey);
      _globalSyncInProgress = false;
      _cancelRequested = false;
      if (!completion.isCompleted) completion.complete();
      if (identical(_activeSyncCompletion, completion)) {
        _activeSyncCompletion = null;
      }
    });
  }

  Future<ProductionSyncResult> _syncRecordNow(
    int recordId,
    ProductionSyncScope syncScope, {
    required bool automatic,
    Set<int>? selectedItemIds,
  }) async {
    if (automatic) {
      return const ProductionSyncResult(
        success: false,
        message: 'Автоматическая отправка отключена. Отправь работу вручную.',
        sentCount: 0,
        skippedCount: 1,
        failedCount: 0,
        retryable: false,
      );
    }
    if (await _repository.isSyncEmergencyStopped()) {
      return const ProductionSyncResult(
        success: false,
        message:
            'Все отправки остановлены. Возобнови синхронизацию после проверки.',
        sentCount: 0,
        skippedCount: 1,
        failedCount: 0,
        emergencyStopped: true,
      );
    }
    var globalLockAcquired = false;
    var lockAcquired = false;
    var lockLeaseLost = false;
    final lockOwner =
        '$recordId-${syncScope.storageKey}-${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(this)}';
    final globalLockOwner =
        'global-${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(this)}';
    Timer? lockHeartbeat;
    var heartbeatRunning = false;

    void ensureLeaseOwnership() {
      if (_cancelRequested) {
        throw StateError('Отправка остановлена по запросу пользователя.');
      }
      if (lockLeaseLost) {
        throw StateError(
          'Блокировка синхронизации потеряна. Новые изменения в МойСклад остановлены.',
        );
      }
    }

    try {
      // Acquire both leases in one SQLite transaction. This closes the gap
      // where a global lock could be held while the record lock was not.
      final acquired = await _repository.tryAcquireSyncOperationLocks(
        recordId: recordId,
        globalOwnerToken: globalLockOwner,
        recordOwnerToken: lockOwner,
        syncScope: syncScope.storageKey,
      );
      globalLockAcquired = acquired;
      lockAcquired = acquired;
      if (!acquired) {
        return const ProductionSyncResult(
          success: false,
          message: 'Предыдущий документ ещё не отправлен. Дождитесь завершения отправки.',
          sentCount: 0,
          skippedCount: 1,
          failedCount: 0,
          retryable: false,
        );
      }
      // A failed renewal means ownership is no longer proven. Never swallow
      // it: the operation checks this flag before each remote mutation.
      lockHeartbeat = Timer.periodic(const Duration(seconds: 30), (_) {
        if (heartbeatRunning) return;
        heartbeatRunning = true;
        unawaited(() async {
          try {
            final renewed = await _repository.renewSyncOperationLocks(
              recordId: recordId,
              globalOwnerToken: globalLockOwner,
              recordOwnerToken: lockOwner,
              syncScope: syncScope.storageKey,
            );
            if (!renewed) lockLeaseLost = true;
          } catch (error, stackTrace) {
            lockLeaseLost = true;
            debugPrint('Sync lease heartbeat failed: $error');
            debugPrintStack(stackTrace: stackTrace);
          } finally {
            heartbeatRunning = false;
          }
        }());
      });
      try {
        return await _syncRecordInternal(
          recordId,
          syncScope,
          selectedItemIds: selectedItemIds,
          ensureLease: () {
            if (_cancelRequested) {
              throw StateError('Отправка остановлена по запросу пользователя.');
            }
            ensureLeaseOwnership();
          },
          ensureLeaseOwnership: ensureLeaseOwnership,
        );
      } on StateError catch (error) {
        if (!lockLeaseLost && !_cancelRequested) rethrow;
        return ProductionSyncResult(
          success: false,
          message: _cancelRequested
              ? 'Отправка остановлена. Уже завершённые операции сохранены; результат текущего запроса обработан.'
              : error.toString(),
          sentCount: 0,
          skippedCount: 0,
          failedCount: 1,
          errors: [error.toString()],
          retryable: true,
          queueStopped: true,
        );
      }
    } finally {
      lockHeartbeat?.cancel();
      if (lockAcquired) {
        try {
          await _repository.releaseSyncLock(
            recordId,
            lockOwner,
            syncScope: syncScope.storageKey,
          );
        } catch (_) {}
      }
      if (globalLockAcquired) {
        try {
          await _repository.releaseGlobalSyncLock(globalLockOwner);
        } catch (_) {}
      }
    }
  }

  Future<ProductionSyncResult> _syncRecordInternal(
    int recordId,
    ProductionSyncScope syncScope, {
    Set<int>? selectedItemIds,
    required void Function() ensureLease,
    required void Function() ensureLeaseOwnership,
  }) async {
    ensureLease();
    final pendingOperations = await _repository
        .getPendingRemoteOperationJournals();
    final hasUnresolvedOutsideSelection = pendingOperations.any((operation) {
      // A valid journal belongs to one local record/item. It must not freeze
      // unrelated records: the global SQLite lease already serializes writes.
      // Malformed journals remain a global safety stop because their owner
      // and remote outcome cannot be established.
      if (operation['invalid'] == true) return true;
      if (operation['record_id'] != recordId || selectedItemIds == null) {
        return false;
      }
      final journalItemId = operation['item_id'];
      return journalItemId is! int || !selectedItemIds.contains(journalItemId);
    });
    if (hasUnresolvedOutsideSelection) {
      return const ProductionSyncResult(
        success: false,
        message: 'Предыдущая отправка другой работы ещё не подтверждена. Сначала разберитесь с ней в календаре.',
        sentCount: 0,
        skippedCount: 1,
        failedCount: 0,
        retryable: false,
        queueStopped: true,
      );
    }
    final hasPendingDeletion = pendingOperations.any(
      (operation) =>
          operation['invalid'] != true &&
          operation['record_id'] == recordId &&
          operation['operation'] == 'delete_item_document',
    );
    if (hasPendingDeletion) {
      return const ProductionSyncResult(
        success: false,
        message: 'Для этой работы ещё не завершено удаление документа. Сначала восстановите или завершите удаление.',
        sentCount: 0,
        skippedCount: 1,
        failedCount: 0,
        retryable: true,
        queueStopped: true,
      );
    }
    // Keep confirmed MoySklad document links. They are required to safely
    // edit or delete the exact remote document instead of creating a duplicate.
    await _repository.ensureSyncUuidsForUnsentRecord(recordId);
    final record = await _repository.getRecordById(recordId);
    if (record == null) {
      return const ProductionSyncResult(
        success: false,
        message: 'Локальная запись не найдена.',
        sentCount: 0,
        skippedCount: 0,
        failedCount: 1,
      );
    }
    final deletionState = _text(record['deletion_state']);
    if (deletionState.isNotEmpty && deletionState != 'active') {
      return const ProductionSyncResult(
        success: true,
        message: 'Синхронизация пропущена: для записи уже начато удаление.',
        sentCount: 0,
        skippedCount: 1,
        failedCount: 0,
      );
    }

    final employeeName = _text(record['employee_name']);
    final employeeRole = _text(record['employee_role']);
    // original_work_date is immutable; edits must sync the current work_date.
    final currentWorkDate = _text(record['work_date']);
    final workDate = currentWorkDate.isNotEmpty
        ? currentWorkDate
        : _text(record['original_work_date']);
    final allItems = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final items = allItems.where((item) {
      if (CalendarDocuments.protectedStatus(item['sync_status']) ||
          item['sync_status'] == 'synced') {
        return false;
      }
      final itemId = item['id'] as int?;
      return syncScope.includesItemType(item['item_type']) &&
          (selectedItemIds == null ||
              (itemId != null && selectedItemIds.contains(itemId)));
    }).toList();
    final selectedIds = items.map((item) => item['id']).toSet();
    final selectedLossIds = items
        .where((item) => item['item_type'] == 'writeoff')
        .map((item) => _text(item['moysklad_document_id']))
        .where((id) => id.isNotEmpty)
        .toSet();
    if (allItems.any((item) => !selectedIds.contains(item['id']) &&
        selectedLossIds.contains(_text(item['moysklad_document_id'])))) {
      return const ProductionSyncResult(
        success: false, message: 'Нельзя перезаписать списание частью позиций.',
        sentCount: 0, skippedCount: 0, failedCount: 1,
      );
    }
    if (items.any((item) => item['sync_status'] == 'pending_update' &&
        _text(item['moysklad_document_id']).isEmpty)) {
      return const ProductionSyncResult(
        success: false, message: 'Не указан ID изменяемого документа. Создание запрещено.',
        sentCount: 0, skippedCount: 0, failedCount: 1,
      );
    }
    if (items.isEmpty) {
      return const ProductionSyncResult(
        success: true,
        message: 'В этой очереди нет позиций для синхронизации.',
        sentCount: 0,
        skippedCount: 0,
        failedCount: 0,
      );
    }
    // Parent status is an aggregate of every item in both queues. Do not set
    // it to `sending` for one scope: that would temporarily erase an error
    // from the other queue while production and write-off workers run in
    // parallel. Item statuses are updated by the scoped handlers below.
    await _repository.refreshRecordSyncStatus(recordId);
    final defaultOrganizationId = _text(
      await _repository.loadSetting(
        'production_workplace_default_organization_id',
      ),
    );

    var sentCount = 0;
    var verifiedWriteoffPositionCount = 0;
    var skippedCount = 0;
    var failedCount = 0;
    var retryableFailure = false;
    var emergencyStopped = false;
    var queueStopped = false;
    final errors = <String>[];
    final groupedWriteoffItemIds = <int>{};

    // New write-off entries are immutable snapshots. Group them by both
    // warehouse and organization: a MoySklad loss document can reference only
    // one of each. Legacy entries without snapshots retain their old grouping
    // and correlation key so already-created documents are not orphaned.
    final writeoffItems = items.where((item) {
      final config = _decodeMap(item['config_json']);
      return _text(item['item_type']) == 'writeoff' &&
          config['needsMoySklad'] != false &&
          item['id'] is int;
    }).toList();

    // Upgrade legacy, not-yet-sent mixed-warehouse rows before their first
    // split POST. Single-warehouse legacy rows and linked/in-flight documents
    // retain their existing correlation key and recovery path.
    final legacyUnlinkedGroupKeys = writeoffItems
        .where((item) {
          final config = _decodeMap(item['config_json']);
          final status = ProductionItemSyncStatus.fromStorage(
            item['sync_status'],
          );
          return config['_writeoffSnapshot'] is! Map &&
              _text(item['moysklad_document_id']).isEmpty &&
              !status.isInFlight &&
              status != ProductionItemSyncStatus.deleted;
        })
        .map((item) {
          final config = _decodeMap(item['config_json']);
          return jsonEncode([
            _text(config['productsStoreId']),
            _writeoffOrganizationId(config, defaultOrganizationId),
          ]);
        })
        .toSet();
    if (legacyUnlinkedGroupKeys.length > 1) {
      for (final item in writeoffItems) {
        final config = _decodeMap(item['config_json']);
        final status = ProductionItemSyncStatus.fromStorage(
          item['sync_status'],
        );
        if (config['_writeoffSnapshot'] is Map ||
            _text(item['moysklad_document_id']).isNotEmpty ||
            status.isInFlight ||
            status == ProductionItemSyncStatus.deleted) {
          continue;
        }
        config['_writeoffSnapshot'] =
            ProductionWorkplaceSyncPayloadBuilder.buildWriteoffSnapshot(
              item: item,
              config: config,
              defaultOrganizationId: defaultOrganizationId,
            );
        await _repository.updateRecordItemConfig(
          itemId: item['id'] as int,
          config: config,
        );
        item['config_json'] = jsonEncode(config);
      }
    }

    final writeoffGroups = <String, List<Map<String, dynamic>>>{};
    for (final item in writeoffItems) {
      final config = _decodeMap(item['config_json']);
      final storeId = _text(config['productsStoreId']);
      final organizationId = _writeoffOrganizationId(
        config,
        defaultOrganizationId,
      );
      final key = jsonEncode([storeId, organizationId]);
      (writeoffGroups[key] ??= <Map<String, dynamic>>[]).add(item);
    }

    // New production documents in this work are created with one collection
    // POST. Per-document posting actions then run serially in the same global
    // SQLite queue. Existing linked documents keep their guarded update path.
    final batchProcessedProductionIds = <int>{};
    final productionBatchEntries = <Map<String, dynamic>>[];
    final recoveredProductionEntries = <Map<String, dynamic>>[];
    for (final item in items) {
      final itemId = item['id'] as int?;
      if (itemId == null) continue;
      final itemType = _text(item['item_type']);
      final config = _decodeMap(item['config_json']);
      final status = ProductionItemSyncStatus.fromStorage(item['sync_status']);
      if (itemType == 'writeoff' ||
          itemType == 'manual' ||
          config['needsMoySklad'] == false ||
          _text(item['moysklad_document_id']).isNotEmpty ||
          !status.needsSync ||
          status == ProductionItemSyncStatus.deleted) {
        continue;
      }
      batchProcessedProductionIds.add(itemId);
      try {
        final itemSyncUuid = _text(item['sync_uuid']);
        final externalCode = itemSyncUuid.isNotEmpty
            ? 'lzakup-workplace-item-$itemSyncUuid'
            : 'lzakup-workplace-$recordId-$itemId';
        final payload = ProductionWorkplaceSyncPayloadBuilder.build(
          item: item,
          config: config,
          defaultOrganizationId: defaultOrganizationId,
          itemType: itemType,
          externalCode: externalCode,
          employeeName: employeeName,
          employeeRole: employeeRole,
          workDate: workDate,
        );
        productionBatchEntries.add({
          'item': item,
          'itemId': itemId,
          'payload': payload,
          'externalCode': externalCode,
        });
      } catch (error) {
        failedCount++;
        final message = error.toString();
        errors.add('${_text(item['item_name'])}: $message');
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: 'error',
          error: message,
        );
        queueStopped = true;
        break;
      }
    }

    if (productionBatchEntries.isNotEmpty && !queueStopped) {
      for (final entry in List<Map<String, dynamic>>.from(
        productionBatchEntries,
      )) {
        final item = entry['item'] as Map<String, dynamic>;
        final itemId = entry['itemId'] as int;
        try {
          final recovered = await _recoverPendingCreateIfNeeded(
            journals: pendingOperations,
            recordId: recordId,
            itemIds: [itemId],
            itemType: _text(item['item_type']),
            externalCode: entry['externalCode'] as String,
            payload: Map<String, dynamic>.from(entry['payload'] as Map),
            previousStatuses: [
              ProductionItemSyncStatus.fromStorage(item['sync_status']),
            ],
          );
          if (recovered != null) {
            recoveredProductionEntries.add({
              ...entry,
              'document': recovered,
              'documentId': _documentId(recovered),
            });
            productionBatchEntries.remove(entry);
          }
        } catch (error) {
          queueStopped = true;
          failedCount++;
          final message = error.toString();
          errors.add('${_text(item['item_name'])}: $message');
          await _repository.updateRecordItemSyncStatus(
            itemId: itemId,
            status: 'error',
            error: message,
          );
          productionBatchEntries.clear();
          break;
        }
      }
      for (final entry in productionBatchEntries) {
        final itemId = entry['itemId'] as int;
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: 'sending',
        );
        await _saveSyncOperationJournal(
          recordId: recordId,
          itemIds: [itemId],
          itemType: _text((entry['item'] as Map)['item_type']),
          action: 'create',
          externalCode: entry['externalCode'] as String,
          payload: Map<String, dynamic>.from(entry['payload'] as Map),
        );
      }
      List<Map<String, dynamic>> batchRows = <Map<String, dynamic>>[];
      try {
        if (productionBatchEntries.isNotEmpty) {
          ensureLease();
          batchRows = await _api.createProcessingsBatch(
            productionBatchEntries
                .map(
                  (entry) => Map<String, dynamic>.from(entry['payload'] as Map),
                )
                .toList(),
          );
        }
      } catch (error) {
        failedCount += productionBatchEntries.length;
        queueStopped = true;
        final definitiveRejection =
            error is MoySkladApiException &&
            error.statusCode != null &&
            error.statusCode! >= 400 &&
            error.statusCode! < 500 &&
            error.statusCode != 429;
        for (final entry in productionBatchEntries) {
          final item = entry['item'] as Map<String, dynamic>;
          final itemId = entry['itemId'] as int;
          final message = error.toString();
          errors.add('${_text(item['item_name'])}: $message');
          if (definitiveRejection) {
            await _clearSyncOperationJournal(recordId, [itemId]);
          }
          await _repository.updateRecordItemSyncStatus(
            itemId: entry['itemId'] as int,
            status: 'error',
            error: message,
          );
        }
      }

      if (!queueStopped) {
        final createdEntries = <Map<String, dynamic>>[
          ...recoveredProductionEntries,
        ];
        final matched = _matchBatch(productionBatchEntries, batchRows);
        var batchHadCreateFailure =
            batchRows.length != productionBatchEntries.length;
        for (var index = 0; index < productionBatchEntries.length; index++) {
          final entry = productionBatchEntries[index];
          final item = entry['item'] as Map<String, dynamic>;
          final itemId = entry['itemId'] as int;
          final row = matched[index];
          final rowErrors = row['errors'];
          if (rowErrors is List && rowErrors.isNotEmpty) {
            batchHadCreateFailure = true;
            failedCount++;
            final message = rowErrors
                .whereType<Map>()
                .map((value) => _text(value['error']))
                .where((value) => value.isNotEmpty)
                .join('; ');
            final errorText = message.isEmpty
                ? 'МойСклад отклонил документ в пакетном запросе.'
                : message;
            errors.add('${_text(item['item_name'])}: $errorText');
            await _clearSyncOperationJournal(recordId, [itemId]);
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'error',
              error: errorText,
            );
            continue;
          }
          final documentId = _documentId(row);
          if (documentId.isEmpty) {
            batchHadCreateFailure = true;
            failedCount++;
            const errorText = 'Не удалось однозначно связать ответ МойСклад с работой. Нужна сверка.';
            errors.add('${_text(item['item_name'])}: $errorText');
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'error',
              error: errorText,
            );
            continue;
          }
          try {
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'sending',
              documentId: documentId,
              documentHref: _documentHref(row),
            );
            createdEntries.add({
              ...entry,
              'document': row,
              'documentId': documentId,
            });
          } catch (error) {
            batchHadCreateFailure = true;
            failedCount++;
            final errorText =
                'МойСклад создал документ, но приложение не смогло сохранить его ID: $error';
            errors.add('${_text(item['item_name'])}: $errorText');
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'error',
              error: errorText,              clearDocumentLink: true,
            );
          }
        }

        for (var index = 0; index < createdEntries.length; index++) {
          final entry = createdEntries[index];
          final item = entry['item'] as Map<String, dynamic>;
          final itemId = entry['itemId'] as int;
          final documentId = entry['documentId'] as String;
          try {
            await _ensureDocumentPosted(
              itemType: _text(item['item_type']),
              documentId: documentId,
              document: Map<String, dynamic>.from(entry['document'] as Map),
              ensureLeaseOwnership: ensureLeaseOwnership,
            );
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'synced',
            );
            await _clearSyncOperationJournal(recordId, [itemId]);
            sentCount++;
          } catch (error) {
            failedCount++;
            queueStopped = true;
            final message = error.toString();
            errors.add('${_text(item['item_name'])}: $message');
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'error',
              error: message,
              documentId: documentId,
              documentHref: _documentHref(
                entry['document'] as Map<String, dynamic>,
              ),
            );
            for (final remaining in createdEntries.skip(index + 1)) {
              final remainingItem = remaining['item'] as Map<String, dynamic>;
              final remainingId = remaining['itemId'] as int;
              const remainingError =
                  'Документ создан, но очередь остановлена после ошибки предыдущего документа. Нажми «Отправить» ещё раз.';
              failedCount++;
              errors.add(
                '${_text(remainingItem['item_name'])}: $remainingError',
              );
              await _repository.updateRecordItemSyncStatus(
                itemId: remainingId,
                status: 'error',
                error: remainingError,
                documentId: remaining['documentId'] as String,
                documentHref: _documentHref(
                  remaining['document'] as Map<String, dynamic>,
                ),
              );
            }
            break;
          }
        }
        if (batchHadCreateFailure) queueStopped = true;
      }
    }

    // New write-off documents for different warehouses are also sent as
    // one collection POST. Each document still contains positions for exactly
    // one warehouse and organization.
    if (!queueStopped && writeoffGroups.isNotEmpty) {
      final writeoffBatchEntries = <Map<String, dynamic>>[];
      final recoveredWriteoffEntries = <Map<String, dynamic>>[];
      for (final groupItems in writeoffGroups.values) {
        final linkedIds = groupItems
            .map((item) => _text(item['moysklad_document_id']))
            .where((id) => id.isNotEmpty)
            .toSet();
        final allNeedSync = groupItems.every(
          (item) =>
              ProductionItemSyncStatus.fromStorage(item['sync_status'])
                  .needsSync,
        );
        final anyDeleted = groupItems.any(
          (item) =>
              ProductionItemSyncStatus.fromStorage(item['sync_status']) ==
              ProductionItemSyncStatus.deleted,
        );
        if (linkedIds.isNotEmpty || !allNeedSync || anyDeleted) continue;

        final groupIds = groupItems.map((item) => item['id'] as int).toSet();
        groupedWriteoffItemIds.addAll(groupIds);
        final firstConfig = _decodeMap(groupItems.first['config_json']);
        final groupStoreId = _text(firstConfig['productsStoreId']);
        final groupOrganizationId = _writeoffOrganizationId(
          firstConfig,
          defaultOrganizationId,
        );
        final recordSyncUuid = _text(record['sync_uuid']);
        final recordCorrelationKey = recordSyncUuid.isNotEmpty
            ? 'record-$recordSyncUuid'
            : recordId.toString();
        final groupExternalCode =
            'lzakup-workplace-$recordCorrelationKey-writeoff-store-$groupStoreId-org-$groupOrganizationId';
        final existingCreateJournal = pendingOperations.firstWhere(
          (operation) =>
              operation['invalid'] != true &&
              operation['record_id'] == recordId &&
              groupIds.contains(operation['item_id']) &&
              operation['operation'] == 'sync_document' &&
              operation['action'] == 'create' &&
              operation['item_type'] == 'writeoff',
          orElse: () => const <String, dynamic>{},
        );
        final journalExternalCode =
            _text(existingCreateJournal['external_code']);
        final selectedItemUuid = groupItems.length == 1
            ? _text(groupItems.single['sync_uuid'])
            : '';
        final externalCode = journalExternalCode.isNotEmpty
            ? journalExternalCode
            : selectedItemIds != null && groupItems.length == 1
            ? selectedItemUuid.isNotEmpty
                  ? 'lzakup-workplace-item-$selectedItemUuid'
                  : 'lzakup-workplace-$recordId-${groupItems.single['id']}'
            : groupExternalCode;
        final positionPayloads = <Map<String, dynamic>>[];
        Map<String, dynamic>? groupedPayload;
        try {
          for (final item in groupItems) {
            final config = _decodeMap(item['config_json']);
            final itemPayload = ProductionWorkplaceSyncPayloadBuilder.build(
              item: item,
              config: config,
              defaultOrganizationId: _writeoffOrganizationId(
                config,
                defaultOrganizationId,
              ),
              itemType: 'writeoff',
              externalCode: externalCode,
              employeeName: employeeName,
              employeeRole: employeeRole,
              workDate: workDate,
            );
            final snapshot = config['_writeoffSnapshot'];
            if (snapshot is Map) {
              final position = (itemPayload['positions'] as List).single as Map;
              final storeHref =
                  (((itemPayload['store'] as Map)['meta']) as Map)['href']
                      ?.toString() ??
                  '';
              final organizationHref =
                  ((((itemPayload['organization'] as Map?)?['meta'])
                          as Map?)?['href'])
                      ?.toString() ??
                  '';
              final assortmentHref =
                  ((((position['assortment'] as Map)['meta']) as Map)['href'])
                      ?.toString() ??
                  '';
              final quantity = (position['quantity'] as num?)?.toDouble();
              final snapshotQuantity = (snapshot['quantity'] as num?)
                  ?.toDouble();
              if (snapshot['storeHref'] != storeHref ||
                  snapshot['organizationHref'] != organizationHref ||
                  snapshot['assortmentHref'] != assortmentHref ||
                  quantity == null ||
                  snapshotQuantity == null ||
                  (quantity - snapshotQuantity).abs() >= 0.000001) {
                throw const FormatException(
                  'Состав списания изменился после подтверждения. Отправка заблокирована.',
                );
              }
            }
            groupedPayload ??= itemPayload;
            positionPayloads.addAll(
              (itemPayload['positions'] as List).whereType<Map>().map(
                (position) => Map<String, dynamic>.from(position),
              ),
            );
          }
          if (groupedPayload == null) {
            throw const FormatException(
              'Не удалось сформировать пакет списания.',
            );
          }
          groupedPayload
            ..['externalCode'] = externalCode
            ..['positions'] = positionPayloads;
          writeoffBatchEntries.add({
            'items': groupItems,
            'itemIds': groupIds,
            'payload': groupedPayload,
            'externalCode': externalCode,
          });
        } catch (error) {
          queueStopped = true;
          failedCount++;
          final message = error.toString();
          errors.add('Списание: $message');
          for (final itemId in groupIds) {
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'error',
              error: message,
            );
          }
          break;
        }
      }

      if (writeoffBatchEntries.isNotEmpty && !queueStopped) {
        for (final entry in List<Map<String, dynamic>>.from(
          writeoffBatchEntries,
        )) {
          final itemIds = entry['itemIds'] as Set<int>;
          final entryItems = (entry['items'] as List)
              .cast<Map<String, dynamic>>();
          try {
            final recovered = await _recoverPendingCreateIfNeeded(
                journals: pendingOperations,
              recordId: recordId,
              itemIds: itemIds,
              itemType: 'writeoff',
              externalCode: entry['externalCode'] as String,
              payload: Map<String, dynamic>.from(entry['payload'] as Map),
              previousStatuses: entryItems.map(
                (item) =>
                    ProductionItemSyncStatus.fromStorage(item['sync_status']),
              ),
            );
            if (recovered != null) {
              recoveredWriteoffEntries.add({
                ...entry,
                'document': recovered,
                'documentId': _documentId(recovered),
              });
              writeoffBatchEntries.remove(entry);
            }
          } catch (error) {
            queueStopped = true;
            failedCount += itemIds.length;
            final message = error.toString();
            errors.add('Списание: $message');
            for (final itemId in itemIds) {
              await _repository.updateRecordItemSyncStatus(
                itemId: itemId,
                status: 'error',
                error: message,
              );
            }
            writeoffBatchEntries.clear();
            break;
          }
        }
        for (final entry in writeoffBatchEntries) {
          final itemIds = entry['itemIds'] as Set<int>;
          for (final itemId in itemIds) {
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'sending',
            );
          }
          await _saveSyncOperationJournal(
            recordId: recordId,
            itemIds: itemIds,
            itemType: 'writeoff',
            action: 'create',
            externalCode: entry['externalCode'] as String,
            payload: Map<String, dynamic>.from(entry['payload'] as Map),
          );
        }
        List<Map<String, dynamic>> batchRows = <Map<String, dynamic>>[];
        try {
          if (writeoffBatchEntries.isNotEmpty) {
            ensureLease();
            batchRows = await _api.createLossesBatch(
              writeoffBatchEntries
                  .map(
                    (entry) =>
                        Map<String, dynamic>.from(entry['payload'] as Map),
                  )
                  .toList(),
            );
          }
        } catch (error) {
          queueStopped = true;
          failedCount += writeoffBatchEntries.fold<int>(
            0,
            (total, entry) => total + (entry['itemIds'] as Set<int>).length,
          );
          final definitiveRejection =
              error is MoySkladApiException &&
              error.statusCode != null &&
              error.statusCode! >= 400 &&
              error.statusCode! < 500 &&
              error.statusCode != 429;
          for (final entry in writeoffBatchEntries) {
            final itemIds = entry['itemIds'] as Set<int>;
            final message = error.toString();
            errors.add('Списание: $message');
            if (definitiveRejection) {
              await _clearSyncOperationJournal(recordId, itemIds);
            }
            for (final itemId in itemIds) {
              await _repository.updateRecordItemSyncStatus(
                itemId: itemId,
                status: 'error',
                error: message,
              );
            }
          }
        }

        if (!queueStopped) {
          final createdEntries = <Map<String, dynamic>>[
            ...recoveredWriteoffEntries,
          ];
          final matched = _matchBatch(writeoffBatchEntries, batchRows);
          var batchHadCreateFailure =
              batchRows.length != writeoffBatchEntries.length;
          for (var index = 0; index < writeoffBatchEntries.length; index++) {
            final entry = writeoffBatchEntries[index];
            final itemIds = entry['itemIds'] as Set<int>;
            final row = matched[index];
            final rowErrors = row['errors'];
            if (rowErrors is List && rowErrors.isNotEmpty) {
              batchHadCreateFailure = true;
              failedCount++;
              final message = rowErrors
                  .whereType<Map>()
                  .map((value) => _text(value['error']))
                  .where((value) => value.isNotEmpty)
                  .join('; ');
              final errorText = message.isEmpty
                  ? 'МойСклад отклонил документ списания в пакетном запросе.'
                  : message;
              errors.add('Списание: $errorText');
              await _clearSyncOperationJournal(recordId, itemIds);
              for (final itemId in itemIds) {
                await _repository.updateRecordItemSyncStatus(
                  itemId: itemId,
                  status: 'error',
                  error: errorText,
                );
              }
              continue;
            }
            final documentId = _documentId(row);
            if (documentId.isEmpty) {
              batchHadCreateFailure = true;
              failedCount++;
              const errorText = 'Не удалось однозначно связать ответ МойСклад со списанием. Нужна сверка.';
              errors.add('Списание: $errorText');
              for (final itemId in itemIds) {
                await _repository.updateRecordItemSyncStatus(
                  itemId: itemId,
                  status: 'error',
                  error: errorText,
                );
              }
              continue;
            }
            for (final itemId in itemIds) {
              await _repository.updateRecordItemSyncStatus(
                itemId: itemId,
                status: 'sending',
                documentId: documentId,
                documentHref: _documentHref(row),
              );
            }
            createdEntries.add({
              ...entry,
              'document': row,
              'documentId': documentId,
            });
          }

          for (var index = 0; index < createdEntries.length; index++) {
            final entry = createdEntries[index];
            final itemIds = entry['itemIds'] as Set<int>;
            final documentId = entry['documentId'] as String;
            try {
              await _ensureDocumentPosted(
                itemType: 'writeoff',
                documentId: documentId,
                document: Map<String, dynamic>.from(entry['document'] as Map),
                ensureLeaseOwnership: ensureLeaseOwnership,
              );
              for (final itemId in itemIds) {
                await _repository.updateRecordItemSyncStatus(
                  itemId: itemId,
                  status: 'synced',
                );
              }
              await _clearSyncOperationJournal(recordId, itemIds);
              sentCount++;
              verifiedWriteoffPositionCount += itemIds.length;
            } catch (error) {
              queueStopped = true;
              failedCount += itemIds.length;
              final message = error.toString();
              errors.add('Списание: $message');
              for (final itemId in itemIds) {
                await _repository.updateRecordItemSyncStatus(
                  itemId: itemId,
                  status: 'error',
                  error: message,
                  documentId: documentId,
                  documentHref: _documentHref(
                    entry['document'] as Map<String, dynamic>,
                  ),
                );
              }
              for (final remaining in createdEntries.skip(index + 1)) {
                const remainingError =
                    'Документ списания создан, но очередь остановлена после ошибки предыдущего документа. Нажми «Отправить» ещё раз.';
                final remainingIds = remaining['itemIds'] as Set<int>;
                failedCount += remainingIds.length;
                for (final itemId in remainingIds) {
                  await _repository.updateRecordItemSyncStatus(
                    itemId: itemId,
                    status: 'error',
                    error: remainingError,
                    documentId: remaining['documentId'] as String,
                    documentHref: _documentHref(
                      remaining['document'] as Map<String, dynamic>,
                    ),
                  );
                }
              }
              break;
            }
          }
          if (batchHadCreateFailure) queueStopped = true;
        }
      }
    }

    for (final allWriteoffItems in writeoffGroups.values) {
      if (queueStopped || await _repository.isSyncEmergencyStopped()) {
        emergencyStopped = await _repository.isSyncEmergencyStopped();
        queueStopped = !emergencyStopped;
        break;
      }
      final currentWriteoffIds = allWriteoffItems
          .map((item) => item['id'] as int)
          .toSet();
      if (currentWriteoffIds.every(groupedWriteoffItemIds.contains)) continue;
      final isSnapshotGroup = allWriteoffItems.every((item) {
        final config = _decodeMap(item['config_json']);
        return config['_writeoffSnapshot'] is Map;
      });
      final writeoffIds = allWriteoffItems
          .map((item) => item['id'] as int)
          .toSet();
      if (isSnapshotGroup) groupedWriteoffItemIds.addAll(writeoffIds);
      final linkedWriteoffIds = allWriteoffItems
          .map((item) => _text(item['moysklad_document_id']))
          .where((id) => id.isNotEmpty)
          .toSet();
      final hasWriteoffChanges = allWriteoffItems.any((item) {
        final status = ProductionItemSyncStatus.fromStorage(
          item['sync_status'],
        );
        return _text(item['moysklad_document_id']).isEmpty || status.needsSync;
      });
      if (linkedWriteoffIds.isEmpty &&
          allWriteoffItems.every((item) {
            final status = ProductionItemSyncStatus.fromStorage(
              item['sync_status'],
            );
            return status == ProductionItemSyncStatus.synced ||
                status == ProductionItemSyncStatus.notRequired;
          })) {
        skippedCount += allWriteoffItems.length;
        continue;
      }
      if (isSnapshotGroup && linkedWriteoffIds.length > 1) {
        failedCount++;
        const message =
            'Позиции одного склада привязаны к разным документам МойСклад. Автоматическое объединение заблокировано.';
        errors.add('Списание: $message');
        for (final itemId in writeoffIds) {
          await _repository.updateRecordItemSyncStatus(
            itemId: itemId,
            status: 'error',
            error: message,
          );
        }
        queueStopped = true;
        break;
      }
      final canGroupWriteoffs =
          allWriteoffItems.isNotEmpty &&
          linkedWriteoffIds.length <= 1 &&
          hasWriteoffChanges;

      if (canGroupWriteoffs) {
        groupedWriteoffItemIds.addAll(writeoffIds);
        var groupedCreateAttempted = false;
        var groupedDocumentMutationAttempted = false;
        String? groupedResolvedDocumentId;
        try {
          final allItemsHaveSnapshots = isSnapshotGroup;
          final firstConfig = _decodeMap(allWriteoffItems.first['config_json']);
          final groupStoreId = _text(firstConfig['productsStoreId']);
          final groupOrganizationId = _writeoffOrganizationId(
            firstConfig,
            defaultOrganizationId,
          );
          final recordSyncUuid = _text(record['sync_uuid']);
          final recordCorrelationKey = recordSyncUuid.isNotEmpty
              ? 'record-$recordSyncUuid'
              : recordId.toString();
          final groupedExternalCode = allItemsHaveSnapshots
              ? 'lzakup-workplace-$recordCorrelationKey-writeoff-store-$groupStoreId-org-$groupOrganizationId'
              : 'lzakup-workplace-$recordCorrelationKey-writeoff';
          final positionPayloads = <Map<String, dynamic>>[];
          Map<String, dynamic>? payload;
          String? storeKey;
          String? organizationKey;
          for (final item in allWriteoffItems) {
            final config = _decodeMap(item['config_json']);
            final itemPayload = ProductionWorkplaceSyncPayloadBuilder.build(
              item: item,
              config: config,
              defaultOrganizationId: _writeoffOrganizationId(
                config,
                defaultOrganizationId,
              ),
              itemType: 'writeoff',
              externalCode: groupedExternalCode,
              employeeName: employeeName,
              employeeRole: employeeRole,
              workDate: workDate,
            );
            final snapshot = config['_writeoffSnapshot'];
            if (snapshot is Map) {
              final position = (itemPayload['positions'] as List).single as Map;
              final currentStoreHref =
                  (((itemPayload['store'] as Map)['meta']) as Map)['href']
                      ?.toString() ??
                  '';
              final currentOrganizationHref =
                  ((((itemPayload['organization'] as Map?)?['meta'])
                          as Map?)?['href'])
                      ?.toString() ??
                  '';
              final currentAssortmentHref =
                  ((((position['assortment'] as Map)['meta']) as Map)['href'])
                      ?.toString() ??
                  '';
              final currentQuantity = (position['quantity'] as num?)
                  ?.toDouble();
              final snapshotQuantity = (snapshot['quantity'] as num?)
                  ?.toDouble();
              if (snapshot['storeHref'] != currentStoreHref ||
                  snapshot['organizationHref'] != currentOrganizationHref ||
                  snapshot['assortmentHref'] != currentAssortmentHref ||
                  currentQuantity == null ||
                  snapshotQuantity == null ||
                  (currentQuantity - snapshotQuantity).abs() >= 0.000001) {
                throw const FormatException(
                  'Состав списания изменился после подтверждения. Отправка заблокирована; проверь сохранённые позиции.',
                );
              }
            } else if (allItemsHaveSnapshots) {
              throw const FormatException(
                'Не найден исходный снимок позиции списания. Отправка заблокирована.',
              );
            }
            final currentStoreKey = jsonEncode(itemPayload['store']);
            final currentOrganizationKey = jsonEncode(
              itemPayload['organization'],
            );
            if (storeKey != null && storeKey != currentStoreKey) {
              throw const FormatException(
                'Чтобы отправить списание одним документом, все позиции должны быть настроены на один склад.',
              );
            }
            if (organizationKey != null &&
                organizationKey != currentOrganizationKey) {
              throw const FormatException(
                'Чтобы отправить списание одним документом, у всех позиций должна быть одна организация.',
              );
            }
            storeKey = currentStoreKey;
            organizationKey = currentOrganizationKey;
            payload ??= itemPayload;
            positionPayloads.addAll(
              (itemPayload['positions'] as List? ?? const [])
                  .whereType<Map>()
                  .map((position) => Map<String, dynamic>.from(position)),
            );
          }
          final groupedPayload = payload;
          if (groupedPayload == null) {
            throw const FormatException(
              'Не удалось сформировать позиции списания.',
            );
          }
          groupedPayload
            ..['externalCode'] = groupedExternalCode
            ..['positions'] = positionPayloads;
          Map<String, dynamic>? document;
          final previousStatuses = allWriteoffItems
              .map(
                (item) =>
                    ProductionItemSyncStatus.fromStorage(item['sync_status']),
              )
              .toList();
          final linkedId = linkedWriteoffIds.isEmpty
              ? ''
              : linkedWriteoffIds.single;
          if (linkedId.isNotEmpty) {
            final pendingOperationJournals = await _repository
                .getPendingRemoteOperationJournals();
            final hasUnresolvedUpdate = pendingOperationJournals.any(
              (operation) =>
                  operation['invalid'] != true &&
                  operation['record_id'] == recordId &&
                  writeoffIds.contains(operation['item_id']) &&
                  operation['operation'] == 'sync_document' &&
                  operation['action'] == 'update' &&
                  operation['phase'] == 'request_sent',
            );
            final recoveringUncertainOperation =
                hasUnresolvedUpdate ||
                previousStatuses.any((status) => status.isInFlight);
            for (final itemId in writeoffIds) {
              await _repository.updateRecordItemSyncStatus(
                itemId: itemId,
                status: 'sending',
              );
            }
            if (recoveringUncertainOperation) {
              // The previous POST/PUT may already have succeeded. Never repeat
              // a mutation until the exact linked document and its positions
              // have been verified.
              await _wait(_creationVisibilityDelay);
            }
            final existing = await _api.getLoss(linkedId);
            if (_isDeletedDocument(existing)) {
              throw const MoySkladApiException(
                'Документ находится в корзине МойСклад.',
                statusCode: 404,
              );
            }
            if (_documentId(existing) != linkedId ||
                _text(existing['externalCode']) != groupedExternalCode ||
                !_consistentDocument(existing, groupedPayload)) {
              throw const FormatException(
                'Связанный документ списания не подтверждает принадлежность этой работе. '
                'Изменение и проведение заблокированы.',
              );
            }
            final existingPositions = await _api.getLossPositions(linkedId);
            final positionsMatch = _lossPositionsMatch(
              existingPositions,
              positionPayloads,
            );
            if (recoveringUncertainOperation && !positionsMatch) {
              throw const FormatException(
                'Результат предыдущей отправки/изменения не подтверждён: позиции документа не совпадают. '
                'Повторное изменение заблокировано во избежание дублирования.',
              );
            }
            if (positionsMatch) {
              document = existing;
            } else {
              await _saveSyncOperationJournal(
                recordId: recordId,
                itemIds: writeoffIds,
                itemType: 'writeoff',
                action: 'update',
                externalCode: groupedExternalCode,
                documentId: linkedId,
                payload: groupedPayload,
              );
              if (existing['applicable'] == true) {
                groupedDocumentMutationAttempted = true;
                ensureLease();
                await _api.unpostLoss(linkedId);
              }
              final existingName = _text(existing['name']);
              if (existingName.isNotEmpty) {
                groupedPayload['name'] = existingName;
              }
              groupedDocumentMutationAttempted = true;
              if (existing['applicable'] == true) {
                ensureLeaseOwnership();
              } else {
                ensureLease();
              }
              document = await _api.updateLoss(
                documentId: linkedId,
                payload: groupedPayload,
              );
              if (_documentId(document).isEmpty) {
                document = await _api.getLoss(linkedId);
              }
              await _wait(_creationVisibilityDelay);
              document = await _api.getLoss(linkedId);
              if (_text(document['externalCode']) != groupedExternalCode ||
                  !_lossPositionsMatch(
                    await _api.getLossPositions(linkedId),
                    positionPayloads,
                  )) {
                throw const FormatException(
                  'МойСклад не подтвердил точный состав обновлённого списания. '
                  'Повторное изменение заблокировано.',
                );
              }
            }
          } else {
            if (previousStatuses.any(
              (status) => status == ProductionItemSyncStatus.deleted,
            )) {
              throw const FormatException(
                'Работа ранее отмечена как удалённая в МойСклад. Новый документ автоматически не создаётся.',
              );
            }
            final pendingCreateJournal = _hasPendingCreateJournal(
              journals: pendingOperations,
              recordId: recordId,
              itemIds: writeoffIds,
              itemType: 'writeoff',
              externalCode: groupedExternalCode,
            );
            final interruptedCreate =
                pendingCreateJournal ||
                previousStatuses.any(_mayHaveInterruptedCreate);
            if (interruptedCreate) {
              document = await _recoverAmbiguousDocument(
                itemType: 'writeoff',
                externalCode: groupedExternalCode,
              );
              if (document == null) {
                throw const FormatException(
                  'Результат предыдущего запроса ещё не подтверждён. Повторное создание заблокировано.',
                );
              }
              final recoveredId = _documentId(document);
              if (recoveredId.isEmpty || _isDeletedDocument(document) ||
                  _text(document['externalCode']) != groupedExternalCode ||
                  !_consistentDocument(document, groupedPayload)) {
                throw const FormatException(
                  'Найденное списание не содержит ID. Повторное создание заблокировано.',
                );
              }
              if (!_lossPositionsMatch(
                await _api.getLossPositions(recoveredId),
                positionPayloads,
              )) {
                throw const FormatException(
                  'Найденный документ не совпадает с отправленным списком позиций. '
                  'Повторное создание заблокировано.',
                );
              }
            } else {
              // POST first. Do not run broad/list searches before creating a new document.
              for (final itemId in writeoffIds) {
                await _repository.updateRecordItemSyncStatus(
                  itemId: itemId,
                  status: 'sending',
                );
              }
              await _saveSyncOperationJournal(
                recordId: recordId,
                itemIds: writeoffIds,
                itemType: 'writeoff',
                action: 'create',
                externalCode: groupedExternalCode,
                payload: groupedPayload,
              );
              groupedCreateAttempted = true;
              ensureLease();
              final created = await _api.createLoss(groupedPayload);
              document = created;
            }
          }
          if (_isDeletedDocument(document) ||
              _text(document['externalCode']) != groupedExternalCode ||
              !_consistentDocument(document, groupedPayload) ||
              (linkedId.isNotEmpty && _documentId(document) != linkedId)) {
            throw const FormatException('Ответ МойСклад не соответствует списанию. Нужна сверка.');
          }
          var documentId = _documentId(document);
          if (documentId.isEmpty) {
            throw const FormatException(
              'МойСклад ответил без ID документа. Проверь документ перед повторной отправкой.',
            );
          }
          groupedResolvedDocumentId = documentId;
          for (final itemId in writeoffIds) {
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'sending',
              documentId: documentId,
              documentHref: _documentHref(document),
            );
          }
          document = await _ensureDocumentPosted(
            itemType: 'writeoff',
            documentId: documentId,
            document: document,
            ensureLeaseOwnership: ensureLeaseOwnership,
          );
          for (final itemId in writeoffIds) {
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'synced',
            );
          }
          await _clearSyncOperationJournal(recordId, writeoffIds);
          sentCount++;
          verifiedWriteoffPositionCount += allWriteoffItems.length;
        } catch (error) {
          failedCount++;
          final message = error.toString();
          final diagnostic = ProductionSyncError.classify(
            error,
            stage: 'writeoff',
          );
          final definitiveCreateRejection =
              groupedCreateAttempted &&
              groupedResolvedDocumentId == null &&
              error is MoySkladApiException &&
              error.statusCode != null &&
              error.statusCode! >= 400 &&
              error.statusCode! < 500 &&
              error.statusCode != 429;
          final needsResultCheck =
              !definitiveCreateRejection &&
              (groupedCreateAttempted ||
                  groupedDocumentMutationAttempted ||
                  allWriteoffItems.any(
                    (item) => ProductionItemSyncStatus.fromStorage(
                      item['sync_status'],
                    ).isInFlight,
                  ) ||
                  ((groupedResolvedDocumentId != null ||
                          linkedWriteoffIds.isNotEmpty) &&
                      error is MoySkladApiException &&
                      (error.statusCode == null ||
                          error.statusCode == 404 ||
                          error.statusCode == 429 ||
                          error.statusCode! >= 500)));
          retryableFailure =
              retryableFailure ||
              (diagnostic.canRetryAutomatically && !needsResultCheck);
          final storedErrorCode = needsResultCheck
              ? 'SYNC_RESULT_REVIEW_REQUIRED'
              : diagnostic.code;
          final storedError = '[$storedErrorCode] $message';
          if (definitiveCreateRejection) {
            await _clearSyncOperationJournal(recordId, writeoffIds);
          }
          errors.add('Списание: $message');
          for (final itemId in writeoffIds) {
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              // Every rejected or unanswered manual send is shown as
              // not sent. We no longer persist an ambiguous "check later" state.
              status: 'error',
              error: storedError,
            );
          }
          queueStopped = true;
          break;
        }
      }
    }

    for (final item in items) {
      if (queueStopped ||
          emergencyStopped ||
          await _repository.isSyncEmergencyStopped()) {
        emergencyStopped =
            emergencyStopped || await _repository.isSyncEmergencyStopped();
        queueStopped = queueStopped || !emergencyStopped;
        break;
      }
      final itemId = item['id'] as int?;
      if (itemId == null ||
          groupedWriteoffItemIds.contains(itemId) ||
          batchProcessedProductionIds.contains(itemId)) {
        continue;
      }

      final config = _decodeMap(item['config_json']);
      final needsMoySklad = config['needsMoySklad'] != false;
      final itemType = _text(item['item_type']);
      if (!needsMoySklad || itemType == 'manual') {
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: 'not_required',
        );
        skippedCount++;
        continue;
      }

      final linkedDocumentId = _text(item['moysklad_document_id']);
      final itemStatus = ProductionItemSyncStatus.fromStorage(
        item['sync_status'],
      );
      if (linkedDocumentId.isEmpty &&
          (itemStatus == ProductionItemSyncStatus.synced ||
              itemStatus == ProductionItemSyncStatus.notRequired)) {
        skippedCount++;
        continue;
      }
      final itemSyncUuid = _text(item['sync_uuid']);
      final externalCode = itemSyncUuid.isNotEmpty
          ? 'lzakup-workplace-item-$itemSyncUuid'
          : 'lzakup-workplace-$recordId-$itemId';
      var createAttempted = false;
      var documentMutationAttempted = false;
      String? resolvedDocumentId;
      try {
        // A previously stored document ID is not proof of ownership. Validate
        // its immutable correlation key before either skipping or mutating it.
        Map<String, dynamic>? linkedDocument;
        if (linkedDocumentId.isNotEmpty) {
          linkedDocument = itemType == 'writeoff'
              ? await _api.getLoss(linkedDocumentId)
              : await _api.getProcessing(linkedDocumentId);
          if (_isDeletedDocument(linkedDocument)) {
            throw const MoySkladApiException(
              'Документ находится в корзине МойСклад.',
              statusCode: 404,
            );
          }
          final linkedExternalCode = _text(linkedDocument['externalCode']);
          if (_documentId(linkedDocument) != linkedDocumentId ||
              (linkedExternalCode.isNotEmpty && linkedExternalCode != externalCode)) {
            throw const FormatException(
              'Документ принадлежит другой работе. Изменение и создание запрещены.',
            );
          } else if (linkedExternalCode.isEmpty) {
            throw const FormatException(
              'Нельзя подтвердить принадлежность связанного документа: в МойСклад отсутствует externalCode. '
              'Изменение и проведение заблокированы до ручной проверки.',
            );
          }
        }
        final shouldUpdate =
            linkedDocumentId.isNotEmpty && itemStatus.needsSync;
        if (linkedDocumentId.isNotEmpty && !shouldUpdate) {
          skippedCount++;
          continue;
        }

        final payload = ProductionWorkplaceSyncPayloadBuilder.build(
          item: item,
          config: config,
          defaultOrganizationId: defaultOrganizationId,
          itemType: itemType,
          externalCode: externalCode,
          employeeName: employeeName,
          employeeRole: employeeRole,
          workDate: workDate,
        );

        Map<String, dynamic>? document;
        if (linkedDocumentId.isNotEmpty) {
          await _repository.updateRecordItemSyncStatus(
            itemId: itemId,
            status: 'sending',
          );
          final existing = linkedDocument!;
          if (!_consistentDocument(existing, {
            if (payload.containsKey('processingPlan')) 'processingPlan': payload['processingPlan'],
          })) {
            throw const FormatException('Техкарта или тип документа не совпадает. Изменение запрещено.');
          }
          if (itemStatus == ProductionItemSyncStatus.pending &&
              existing['applicable'] == true) {
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'synced',
            );
            await _clearSyncOperationJournal(recordId, [itemId]);
            sentCount++;
            continue;
          }
          await _saveSyncOperationJournal(
            recordId: recordId,
            itemIds: [itemId],
            itemType: itemType,
            action: 'update',
            externalCode: externalCode,
            documentId: linkedDocumentId,
            payload: payload,
          );
          if (existing['applicable'] == true) {
            documentMutationAttempted = true;
            if (itemType == 'writeoff') {
              ensureLease();              await _api.unpostLoss(linkedDocumentId);
            } else {
              ensureLease();
              await _api.unpostProcessing(linkedDocumentId);
            }
          }
          final existingName = _text(existing['name']);
          if (existingName.isNotEmpty) payload['name'] = existingName;
          documentMutationAttempted = true;
          if (existing['applicable'] == true) {
            ensureLeaseOwnership();
          } else {
            ensureLease();
          }
          document = itemType == 'writeoff'
              ? await _api.updateLoss(
                  documentId: linkedDocumentId,
                  payload: payload,
                )
              : await _api.updateProcessing(
                  documentId: linkedDocumentId,
                  payload: payload,
                );
          // The response can be non-null but omit its ID; in that case fetch the persisted document.
          // ignore: prefer_conditional_assignment
          if (_documentId(document).isEmpty) {
            document = itemType == 'writeoff'
                ? await _api.getLoss(linkedDocumentId)
                : await _api.getProcessing(linkedDocumentId);
          }
        } else {
          if (itemStatus == ProductionItemSyncStatus.deleted) {
            throw const FormatException(
              'Работа ранее отмечена как удалённая в МойСклад. Новый документ автоматически не создаётся.',
            );
          }
          final pendingCreateJournal = _hasPendingCreateJournal(
            journals: pendingOperations,
            recordId: recordId,
            itemIds: [itemId],
            itemType: itemType,
            externalCode: externalCode,
          );
          if (pendingCreateJournal || _mayHaveInterruptedCreate(itemStatus)) {
            document = await _recoverAmbiguousDocument(
              itemType: itemType,
              externalCode: externalCode,
            );
            if (document == null) {
              throw const FormatException(
                'Результат предыдущего запроса ещё не подтверждён. Повторное создание заблокировано.',
              );
            }
          } else {
            // New operation: send POST immediately; no preliminary list/search request.
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'sending',
            );
            await _saveSyncOperationJournal(
              recordId: recordId,
              itemIds: [itemId],
              itemType: itemType,
              action: 'create',
              externalCode: externalCode,
              payload: payload,
            );
            createAttempted = true;
            ensureLease();
            final created = itemType == 'writeoff'
                ? await _api.createLoss(payload)
                : await _api.createProcessing(payload);
            document = created;
          }
        }

        if ((linkedDocumentId.isNotEmpty && _documentId(document) != linkedDocumentId) ||
            _text(document['externalCode']) != externalCode ||
            _isDeletedDocument(document) || !_consistentDocument(document, payload)) {
          throw const FormatException('Ответ МойСклад не соответствует работе. Нужна сверка.');
        }
        var documentId = _documentId(document);
        if (documentId.isEmpty) {
          throw const FormatException(
            'МойСклад ответил без ID документа. Проверь документ в МойСклад перед повторной отправкой.',
          );
        }
        resolvedDocumentId = documentId;
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: 'sending',
          documentId: documentId,
          documentHref: _documentHref(document),
        );
        document = await _ensureDocumentPosted(
          itemType: itemType,
          documentId: documentId,
          document: document,
          ensureLeaseOwnership: ensureLeaseOwnership,
        );
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: 'synced',
        );
        await _clearSyncOperationJournal(recordId, [itemId]);
        sentCount++;
      } catch (error) {
        failedCount++;
        final message = error.toString();
        final diagnostic = ProductionSyncError.classify(error, stage: itemType);
        final isAmbiguousCreate =
            createAttempted &&
            resolvedDocumentId == null &&
            _isAmbiguousCreateFailure(error);
        final needsResultCheck =
            (createAttempted &&
                (resolvedDocumentId != null || isAmbiguousCreate)) ||
            documentMutationAttempted ||
            (resolvedDocumentId == null && itemStatus.isInFlight) ||
            ((resolvedDocumentId != null || linkedDocumentId.isNotEmpty) &&
                error is MoySkladApiException &&
                (error.statusCode == null ||
                    error.statusCode == 404 ||
                    error.statusCode == 429 ||
                    error.statusCode! >= 500));
        retryableFailure =
            retryableFailure ||
            (diagnostic.canRetryAutomatically && !needsResultCheck);
        final storedErrorCode = needsResultCheck
            ? 'SYNC_RESULT_REVIEW_REQUIRED'
            : diagnostic.code;
        final storedError = '[$storedErrorCode] $message';
        if (createAttempted &&
            !needsResultCheck &&
            resolvedDocumentId == null) {
          await _clearSyncOperationJournal(recordId, [itemId]);
        }
        // A 404 can be a temporary visibility delay
        // from one failed read; retain the link and retry the same document.
        errors.add('${_text(item['item_name'])}: $message');
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          // No automatic result recovery: a failed or unanswered
          // manual request is surfaced as not sent.
          status: 'error',
          error: storedError,
        );
        queueStopped = true;
        break;
      }
    }

    final refreshed = await _repository.getRecordById(recordId);
    final refreshedItems = (refreshed?['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final scopedItems = refreshedItems.where((item) {
      final itemId = item['id'] as int?;
      return syncScope.includesItemType(item['item_type']) &&
          (selectedItemIds == null ||
              (itemId != null && selectedItemIds.contains(itemId)));
    }).toList();
    final statuses = scopedItems
        .map(
          (item) => ProductionItemSyncStatus.fromStorage(item['sync_status']),
        )
        .toList();
    final hasErrors = statuses.contains(ProductionItemSyncStatus.error);
    final hasDeleted = statuses.contains(ProductionItemSyncStatus.deleted);
    final hasPending = statuses.any((status) => status.isIncomplete);
    final incompleteCount = statuses
        .where((status) => status.isIncomplete)
        .length;
    await _repository.refreshRecordSyncStatus(recordId);

    return ProductionSyncResult(
      success:
          !emergencyStopped &&
          failedCount == 0 &&
          !hasErrors &&
          !hasDeleted &&
          !hasPending,
      message: emergencyStopped || queueStopped
          ? 'Очередь остановлена после ошибки или аварийной команды. Успешно отправленные документы сохранены; оставшиеся не отправлялись.'
          : failedCount == 0 && !hasErrors && !hasDeleted && !hasPending
          ? (sentCount == 0
                ? 'Нет новых документов для отправки.'
                : verifiedWriteoffPositionCount > 0
                ? 'Отправка подтверждена ответом МойСклад: позиций — $verifiedWriteoffPositionCount. Документов создано или обновлено: $sentCount.'
                : 'Создано или обновлено документов: $sentCount.')
          : 'Обработано: $sentCount. Пропущено: $skippedCount. Ошибок этой попытки: $failedCount. Незавершённых позиций: $incompleteCount.',
      sentCount: sentCount,
      verifiedWriteoffPositionCount: verifiedWriteoffPositionCount,
      skippedCount: skippedCount,
      failedCount: failedCount,
      errors: errors,
      retryable: retryableFailure,
      emergencyStopped: emergencyStopped,
      queueStopped: queueStopped,
    );
  }
}

class ProductionSyncResult {
  const ProductionSyncResult({
    required this.success,
    required this.message,
    required this.sentCount,
    required this.skippedCount,
    required this.failedCount,
    this.errors = const [],
    this.retryable = false,
    this.verifiedWriteoffPositionCount = 0,
    this.emergencyStopped = false,
    this.queueStopped = false,
  });

  final bool success;
  final String message;
  final int sentCount;
  final int verifiedWriteoffPositionCount;
  final bool emergencyStopped;
  final bool queueStopped;
  final int skippedCount;
  final int failedCount;
  final List<String> errors;
  final bool retryable;
}
