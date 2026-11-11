import 'dart:async';
import 'dart:convert';

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_workplace_repository.dart';
import 'production_item_sync_status.dart';
import 'production_workplace_sync_payload_builder.dart';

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

/// Sends locally saved production and write-off records to MoySklad when
/// the API is reachable. Automatic retries never blindly recreate a document.
///
/// Every record item gets a stable externalCode. Before creating a document,
/// the service checks MoySklad for that code so a retry after a timeout does
/// not blindly create a duplicate.
class ProductionWorkplaceSyncService {
  ProductionWorkplaceSyncService({
    ProductionWorkplaceRepository? repository,
    MoySkladApiClient? api,
  })  : _repository = repository ?? ProductionWorkplaceRepository(),
        _api = api ?? MoySkladApiClient();

  final ProductionWorkplaceRepository _repository;
  final MoySkladApiClient _api;

  String _text(Object? value) => value?.toString().trim() ?? '';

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

  /// Reads the live finished-product quantities for one linked workplace item.
  Future<List<Map<String, dynamic>>> getCurrentProcessingProducts(
    Map<String, dynamic> item,
  ) async {
    final documentId = _text(item['moysklad_document_id']);
    if (documentId.isEmpty) return <Map<String, dynamic>>[];
    final document = await _api.getProcessing(documentId);
    if (_isDeletedDocument(document)) {
      throw const MoySkladApiException(
        'Документ находится в корзине МойСклад.',
        statusCode: 404,
      );
    }
    return _api.getProcessingProducts(documentId);
  }

  /// Removes one item and its MoySklad document position without touching
  /// the other positions in a grouped write-off document.
  Future<void> deleteRecordItemDocument({
    required int recordId,
    required Map<String, dynamic> item,
  }) async {
    final documentId = _text(item['moysklad_document_id']);
    if (documentId.isEmpty) return;

    final itemType = _text(item['item_type']);
    if (itemType == 'manual') return;
    final itemId = item['id'];
    if (itemId is! int) {
      throw const FormatException(
        'Не удалось определить локальную позицию для журнала восстановления.',
      );
    }
    await _repository.saveRemoteOperationJournal(
      recordId: recordId,
      itemId: itemId,
      operation: {
        'operation': 'delete_item_document',
        'document_id': documentId,
        'item_type': itemType,
        'phase': 'requested',
      },
    );
    if (itemType != 'writeoff') {
      try {
        await _api.deleteProcessing(documentId);
      } on MoySkladApiException catch (error) {
        if (error.statusCode != 404) rethrow;
      }
      await _repository.clearRemoteOperationJournal(
        recordId: recordId,
        itemId: itemId,
      );
      return;
    }

    final record = await _repository.getRecordById(recordId);
    if (record == null) {
      throw const FormatException('Локальная запись не найдена.');
    }
    late final Map<String, dynamic> document;
    try {
      document = await _api.getLoss(documentId);
    } on MoySkladApiException catch (error) {
      if (error.statusCode == 404) {
        await _repository.clearRemoteOperationJournal(
          recordId: recordId,
          itemId: itemId,
        );
        return;
      }
      rethrow;
    }
    if (_isDeletedDocument(document)) {
      await _repository.clearRemoteOperationJournal(
        recordId: recordId,
        itemId: itemId,
      );
      return;
    }
    final positions = (document['positions'] as List? ?? const [])
        .whereType<Map>()
        .map((position) => Map<String, dynamic>.from(position))
        .toList();
    var documentIsPosted = document['applicable'] == true;
    final config = _decodeMap(item['config_json']);
    final rawMeta = config['sourceMeta'];
    final productId = _text(item['moysklad_plan_id']);
    final sourceHref = rawMeta is Map ? _text(rawMeta['href']) : '';
    final sourceParts = sourceHref.split('/').where((part) => part.isNotEmpty).toList();
    final targetId = sourceParts.isEmpty ? productId : sourceParts.last;
    if (targetId.isEmpty) {
      throw const FormatException(
        'Не удалось определить товар удаляемой позиции в документе МойСклад. Документ не изменён.',
      );
    }
    final matchingIndexes = <int>[];
    for (var index = 0; index < positions.length; index++) {
      final assortment = positions[index]['assortment'];
      if (assortment is! Map) continue;
      final meta = assortment['meta'];
      if (meta is! Map) continue;
      final href = _text(meta['href']);
      final hrefParts = href.split('/').where((part) => part.isNotEmpty).toList();
      final id = hrefParts.isEmpty ? '' : hrefParts.last;
      if (id == targetId) matchingIndexes.add(index);
    }
    if (matchingIndexes.length > 1) {
      throw const FormatException(
        'В документе несколько позиций одного товара. Без уникального идентификатора нельзя безопасно удалить одну из них; документ не изменён.',
      );
    }
    final matchingIndex = matchingIndexes.isEmpty ? -1 : matchingIndexes.single;
    final positionWasPresent = matchingIndex >= 0;
    if (positionWasPresent) {
      positions.removeAt(matchingIndex);
      if (documentIsPosted) {
        await _api.unpostLoss(documentId);
        documentIsPosted = false;
        await _repository.saveRemoteOperationJournal(
          recordId: recordId,
          itemId: itemId,
          operation: {
            'operation': 'delete_item_document',
            'document_id': documentId,
            'item_type': itemType,
            'phase': 'unposted',
          },
        );
      }
      if (positions.isEmpty) {
        await _api.deleteLoss(documentId);
        await _repository.clearRemoteOperationJournal(
          recordId: recordId,
          itemId: itemId,
        );
        return;
      }
      await _api.updateLoss(
        documentId: documentId,
        payload: {'positions': positions},
      );
      await _repository.saveRemoteOperationJournal(
        recordId: recordId,
        itemId: itemId,
        operation: {
          'operation': 'delete_item_document',
          'document_id': documentId,
          'item_type': itemType,
          'phase': 'positions_updated',
        },
      );
    } else if (positions.isEmpty) {
      // A previous attempt may have removed the final position but lost the
      // response. Treat the already-empty document as an interrupted delete.
      await _api.deleteLoss(documentId);
      await _repository.clearRemoteOperationJournal(
        recordId: recordId,
        itemId: itemId,
      );
      return;
    }

    // If an earlier attempt successfully removed the position but failed
    // before posting, the next attempt sees no matching position and an
    // unposted document. Posting it completes the interrupted operation.
    if (!documentIsPosted) {
      await _api.postLoss(documentId);
      await _repository.saveRemoteOperationJournal(
        recordId: recordId,
        itemId: itemId,
        operation: {
          'operation': 'delete_item_document',
          'document_id': documentId,
          'item_type': itemType,
          'phase': 'reposted',
        },
      );
    }
    await _repository.clearRemoteOperationJournal(
      recordId: recordId,
      itemId: itemId,
    );
  }

  /// Replays unfinished remote mutations after application startup. Each
  /// retry re-reads the authoritative MoySklad document before mutating it.
  Future<int> resumePendingRemoteOperations() async {
    final pending = await _repository.getPendingRemoteOperationJournals();
    var resumed = 0;
    for (final operation in pending) {
      if (operation['invalid'] == true ||
          operation['operation'] != 'delete_item_document') {
        continue;
      }
      final recordId = operation['record_id'];
      final itemId = operation['item_id'];
      if (recordId is! int || itemId is! int) continue;
      final record = await _repository.getRecordById(recordId);
      if (record == null) continue;
      final items = (record['items'] as List? ?? const [])
          .whereType<Map>()
          .map((value) => Map<String, dynamic>.from(value));
      final matches = items.where((value) => value['id'] == itemId);
      if (matches.length != 1) continue;
      final item = matches.single;
      if (_text(item['moysklad_document_id']) !=
          _text(operation['document_id'])) {
        continue;
      }
      try {
        await deleteRecordItemDocument(recordId: recordId, item: item);
        resumed++;
      } catch (_) {
        // Preserve this entry and continue recovering independent operations.
      }
    }
    return resumed;
  }

  Future<void> deleteRecordDocuments(int recordId) async {
    final record = await _repository.getRecordById(recordId);
    if (record == null) {
      throw const FormatException('Локальная запись не найдена.');
    }
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    // A create request may have reached MoySklad even when the local
    // document ID was never persisted. Do not mark the whole record deleted
    // while such an operation is unresolved: doing so would discard the only
    // local recovery state and could leave an orphaned remote document.
    final unresolvedItems = items.where((item) {
      final documentId = _text(item['moysklad_document_id']);
      final status = ProductionItemSyncStatus.fromStorage(item['sync_status']);
      return documentId.isEmpty && status.isInFlight;
    }).toList();
    if (unresolvedItems.isNotEmpty) {
      final names = unresolvedItems
          .map((item) => _text(item['item_name']))
          .where((name) => name.isNotEmpty)
          .toSet()
          .join(', ');
      throw StateError(
        'Нельзя завершить удаление: результат отправки ещё не подтверждён'
        '${names.isEmpty ? '.' : ' для позиций: $names.'}',
      );
    }

    // Persist intent before touching remote state. If the app stops after
    // deleting only some documents, retry resumes safely: 404 means the
    // remote document is already absent and is treated as completed.
    await _repository.beginRecordDeletion(recordId);
    final deletedDocumentIds = <String>{};
    for (final item in items) {
      final documentId = _text(item['moysklad_document_id']);
      if (documentId.isEmpty || !deletedDocumentIds.add(documentId)) continue;
      try {
        if (_text(item['item_type']) == 'writeoff') {
          await _api.deleteLoss(documentId);
        } else if (_text(item['item_type']) != 'manual') {
          await _api.deleteProcessing(documentId);
        }
      } on MoySkladApiException catch (error) {
        // A previous partial deletion may already have removed this document.
        if (error.statusCode != 404) rethrow;
      }
    }
    await _repository.completeRecordDeletion(recordId);
  }

  bool _isDeletedDocument(Map<String, dynamic> document) =>
      document['isDeleted'] == true || document['deleted'] == true;

  bool _isAmbiguousCreateFailure(Object error) {
    if (error is FormatException) return true;
    if (error is! MoySkladApiException) return false;
    final statusCode = error.statusCode;
    return statusCode == null ||
        statusCode >= 500 ||
        (statusCode >= 200 && statusCode < 300);
  }

  bool _isRetryableSyncError(Object error) {
    if (error is! MoySkladApiException) return false;
    if (error.message.contains('Сначала укажи токен')) return false;
    final statusCode = error.statusCode;
    return statusCode == null ||
        statusCode == 429 ||
        statusCode >= 500 ||
        (statusCode >= 200 && statusCode < 300);
  }

  Future<Map<String, dynamic>> _ensureDocumentPosted({
    required String itemType,
    required String documentId,
    required Map<String, dynamic> document,
  }) async {
    if (_isDeletedDocument(document)) {
      throw const MoySkladApiException(
        'Документ находится в корзине МойСклад.',
        statusCode: 404,
      );
    }
    if (document['applicable'] == true) return document;
    if (itemType == 'writeoff') {
      await _api.postLoss(documentId);
      final verified = await _api.getLoss(documentId);
      if (verified['applicable'] != true) {
        throw const FormatException(
          'Документ списания создан, но МойСклад не подтвердил проведение.',
        );
      }
      return verified;
    }
    await _api.postProcessing(documentId);
    final verified = await _api.getProcessing(documentId);
    if (verified['applicable'] != true) {
      throw const FormatException(
        'Документ производства создан, но МойСклад не подтвердил проведение.',
      );
    }
    return verified;
  }

  static final Set<String> _activeQueueKeys = <String>{};

  static bool isRecordSyncing(int recordId, {String? syncScope}) {
    if (syncScope != null) {
      return _activeQueueKeys.contains('$recordId:$syncScope') ||
          _activeQueueKeys.contains('$recordId:all');
    }
    return _activeQueueKeys.any((key) => key.startsWith('$recordId:'));
  }

  Future<ProductionSyncResult> syncRecord(int recordId) =>
      _syncRecord(recordId, ProductionSyncScope.all);

  Future<ProductionSyncResult> syncProductionRecord(int recordId) =>
      _syncRecord(recordId, ProductionSyncScope.production);

  Future<ProductionSyncResult> syncWriteoffRecord(int recordId) =>
      _syncRecord(recordId, ProductionSyncScope.writeoff);

  Future<ProductionSyncResult> _syncRecord(
    int recordId,
    ProductionSyncScope syncScope,
  ) async {
    final queueKey = '$recordId:${syncScope.storageKey}';
    if (!_activeQueueKeys.add(queueKey)) {
      return const ProductionSyncResult(
        success: true,
        message: 'Синхронизация этой записи уже выполняется.',
        sentCount: 0,
        skippedCount: 1,
        failedCount: 0,
      );
    }
    var lockAcquired = false;
    final lockOwner =
        '$recordId-${syncScope.storageKey}-${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(this)}';
    Timer? lockHeartbeat;
    try {
      lockAcquired = await _repository.tryAcquireSyncLock(
        recordId,
        ownerToken: lockOwner,
        syncScope: syncScope.storageKey,
      );
      if (!lockAcquired) {
        return const ProductionSyncResult(
          success: true,
          message: 'Эта работа уже обрабатывается другим процессом. Повторный запуск пропущен.',
          sentCount: 0,
          skippedCount: 1,
          failedCount: 0,
        );
      }
      // Renew the two-minute lease while this process is alive. If Android
      // kills the worker, the lease expires quickly instead of blocking sync
      // recovery for fifteen minutes.
      lockHeartbeat = Timer.periodic(
        const Duration(seconds: 30),
        (_) {
          unawaited(() async {
            try {
              await _repository.renewSyncLock(
                recordId,
                lockOwner,
                syncScope: syncScope.storageKey,
              );
            } catch (_) {
              // A missed heartbeat is recovered by the lease timeout.
            }
          }());
        },
      );
      return await _syncRecordInternal(recordId, syncScope);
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
      _activeQueueKeys.remove(queueKey);
    }
  }

  Future<ProductionSyncResult> _syncRecordInternal(
    int recordId,
    ProductionSyncScope syncScope,
  ) async {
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
    final originalWorkDate = _text(record['original_work_date']);
    final workDate = originalWorkDate.isNotEmpty
        ? originalWorkDate
        : _text(record['work_date']);
    final allItems = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final items = allItems
        .where((item) => syncScope.includesItemType(item['item_type']))
        .toList();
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
      await _repository.loadSetting('production_workplace_default_organization_id'),
    );

    var sentCount = 0;
    var skippedCount = 0;
    var failedCount = 0;
    var retryableFailure = false;
    final errors = <String>[];
    final groupedWriteoffItemIds = <int>{};

    // A write-off record is represented by one MoySklad loss document with
    // multiple positions. Keep legacy records with several linked documents
    // on the old path to avoid orphaning already-created documents.
    final allWriteoffItems = items.where((item) {
      final config = _decodeMap(item['config_json']);
      return _text(item['item_type']) == 'writeoff' &&
          config['needsMoySklad'] != false &&
          item['id'] is int;
    }).toList();
    final linkedWriteoffIds = allWriteoffItems
        .map((item) => _text(item['moysklad_document_id']))
        .where((id) => id.isNotEmpty)
        .toSet();
    final hasWriteoffChanges = allWriteoffItems.any((item) {
      final status = ProductionItemSyncStatus.fromStorage(item['sync_status']);
      return _text(item['moysklad_document_id']).isEmpty || status.needsSync;
    });
    final canGroupWriteoffs = allWriteoffItems.isNotEmpty &&
        linkedWriteoffIds.length <= 1 &&
        hasWriteoffChanges;

    if (canGroupWriteoffs) {
      final writeoffIds = allWriteoffItems
          .map((item) => item['id'] as int)
          .toSet();
      groupedWriteoffItemIds.addAll(writeoffIds);
      var groupedCreateAttempted = false;
      String? groupedResolvedDocumentId;
      try {
        final groupedExternalCode = 'lzakup-workplace-$recordId-writeoff';
        final positionPayloads = <Map<String, dynamic>>[];
        Map<String, dynamic>? payload;
        String? storeKey;
        String? organizationKey;
        for (final item in allWriteoffItems) {
          final config = _decodeMap(item['config_json']);
          final itemPayload = ProductionWorkplaceSyncPayloadBuilder.build(
            item: item,
            config: config,
            defaultOrganizationId: defaultOrganizationId,
            itemType: 'writeoff',
            externalCode: groupedExternalCode,
            employeeName: employeeName,
            employeeRole: employeeRole,
            workDate: workDate,
          );
          final currentStoreKey = jsonEncode(itemPayload['store']);
          final currentOrganizationKey = jsonEncode(itemPayload['organization']);
          if (storeKey != null && storeKey != currentStoreKey) {
            throw const FormatException(
              'Чтобы отправить списание одним документом, все позиции должны быть настроены на один склад.',
            );
          }
          if (organizationKey != null && organizationKey != currentOrganizationKey) {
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
          throw const FormatException('Не удалось сформировать позиции списания.');
        }
        groupedPayload
          ..['externalCode'] = groupedExternalCode
          ..['positions'] = positionPayloads;
        Map<String, dynamic>? document;
        final linkedId = linkedWriteoffIds.isEmpty
            ? ''
            : linkedWriteoffIds.single;
        if (linkedId.isNotEmpty) {
          for (final itemId in writeoffIds) {
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'sending',
            );
          }
          final existing = await _api.getLoss(linkedId);
          if (_isDeletedDocument(existing)) {
            throw const MoySkladApiException(
              'Документ находится в корзине МойСклад.',
              statusCode: 404,
            );
          }
          if (existing['applicable'] == true) {
            await _api.unpostLoss(linkedId);
          }
          final existingName = _text(existing['name']);
          if (existingName.isNotEmpty) groupedPayload['name'] = existingName;
          document = await _api.updateLoss(
            documentId: linkedId,
            payload: groupedPayload,
          );
          if (_documentId(document).isEmpty) {
            document = await _api.getLoss(linkedId);
          }
        } else {
          document = await _api.findLossByExternalCode(groupedExternalCode);
          if (document == null && allWriteoffItems.any((item) => ProductionItemSyncStatus.fromStorage(item['sync_status']).isInFlight)) {
            throw const FormatException(
              'Результат предыдущей отправки пока не подтверждён. Повторное создание документа заблокировано.',
            );
          }
          if (document == null &&
              allWriteoffItems.any((item) => ProductionItemSyncStatus.fromStorage(item['sync_status']) == ProductionItemSyncStatus.deleted)) {
            throw const FormatException(
              'Работа ранее отмечена как удалённая в МойСклад. Новый документ автоматически не создаётся.',
            );
          }
          if (document == null) {
            // Persist 'sending' only immediately before the create request.
            // Failures while building/validating the payload remain safely retryable.
            for (final itemId in writeoffIds) {
              await _repository.updateRecordItemSyncStatus(
                itemId: itemId,
                status: 'sending',
              );
            }
            groupedCreateAttempted = true;
            document = await _api.createLoss(groupedPayload);
          }
        }
        var documentId = _documentId(document);
        if (documentId.isEmpty) {
          final recovered = await _api.findLossByExternalCode(groupedExternalCode);
          if (recovered != null) {
            document = recovered;
            documentId = _documentId(recovered);
          }
        }
        if (documentId.isEmpty) {
          throw const FormatException(
            'МойСклад ответил без ID документа. Проверь документ перед повторной отправкой.',
          );
        }
        groupedResolvedDocumentId = documentId;
        for (final itemId in writeoffIds) {
          await _repository.updateRecordItemSyncStatus(
            itemId: itemId,
            status: 'pending',
            documentId: documentId,
            documentHref: _documentHref(document),
          );
        }
        for (final itemId in writeoffIds) {
          await _repository.updateRecordItemSyncStatus(
            itemId: itemId,
            status: 'checking',
            documentId: documentId,
            documentHref: _documentHref(document),
          );
        }
        document = await _ensureDocumentPosted(
          itemType: 'writeoff',
          documentId: documentId,
          document: document,
        );
        for (final itemId in writeoffIds) {
          await _repository.updateRecordItemSyncStatus(
            itemId: itemId,
            status: 'synced',
            documentId: documentId,
            documentHref: _documentHref(document),
          );
        }
        sentCount++;
      } catch (error) {
        failedCount++;
        final message = error.toString();
        retryableFailure = retryableFailure || _isRetryableSyncError(error);
        final isAmbiguousCreate = groupedCreateAttempted &&
            groupedResolvedDocumentId == null &&
            _isAmbiguousCreateFailure(error);
        final needsResultCheck = groupedResolvedDocumentId == null &&
            (isAmbiguousCreate ||
                allWriteoffItems.any(
                  (item) => ProductionItemSyncStatus.fromStorage(item['sync_status']).isInFlight,
                ));
        if (needsResultCheck) retryableFailure = true;
        final remoteWriteoffWasDeleted =
            allWriteoffItems.any((item) => ProductionItemSyncStatus.fromStorage(item['sync_status']) == ProductionItemSyncStatus.deleted) ||
                (linkedWriteoffIds.isNotEmpty &&
                    error is MoySkladApiException &&
                    error.statusCode == 404);
        errors.add('Списание: $message');
        for (final itemId in writeoffIds) {
          await _repository.updateRecordItemSyncStatus(
            itemId: itemId,
            status: remoteWriteoffWasDeleted
                ? 'deleted'
                : needsResultCheck
                    ? 'pending_check'
                    : 'error',
            error: message,
          );
        }
      }
    }

    for (final item in items) {
      final itemId = item['id'] as int?;
      if (itemId == null || groupedWriteoffItemIds.contains(itemId)) continue;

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
      final itemStatus = ProductionItemSyncStatus.fromStorage(item['sync_status']);
      final shouldUpdate = linkedDocumentId.isNotEmpty && itemStatus.needsSync;
      if (linkedDocumentId.isNotEmpty && !shouldUpdate) {
        skippedCount++;
        continue;
      }

      final externalCode = 'lzakup-workplace-$recordId-$itemId';
      var createAttempted = false;
      String? resolvedDocumentId;
      try {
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
          final existing = itemType == 'writeoff'
              ? await _api.getLoss(linkedDocumentId)
              : await _api.getProcessing(linkedDocumentId);
          if (_isDeletedDocument(existing)) {
            throw const MoySkladApiException(
              'Документ находится в корзине МойСклад.',
              statusCode: 404,
            );
          }
          if (itemStatus == ProductionItemSyncStatus.pending && existing['applicable'] == true) {
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'synced',
              documentId: linkedDocumentId,
              documentHref: _documentHref(existing),
            );
            sentCount++;
            continue;
          }
          if (existing['applicable'] == true) {
            if (itemType == 'writeoff') {
              await _api.unpostLoss(linkedDocumentId);
            } else {
              await _api.unpostProcessing(linkedDocumentId);
            }
          }
          final existingName = _text(existing['name']);
          if (existingName.isNotEmpty) payload['name'] = existingName;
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
          document = itemType == 'writeoff'
              ? await _api.findLossByExternalCode(externalCode)
              : await _api.findProcessingByExternalCode(externalCode);
          if (document == null &&
              itemStatus.isInFlight) {
            throw const FormatException(
              'Результат предыдущей отправки пока не подтверждён. Повторное создание документа заблокировано.',
            );
          }
          if (document == null && itemStatus == ProductionItemSyncStatus.pendingCheck) {
            throw const FormatException(
              'Результат предыдущей отправки пока не подтверждён. Повторное создание документа заблокировано.',
            );
          }
          if (document == null && itemStatus == ProductionItemSyncStatus.deleted) {
            throw const FormatException(
              'Работа ранее отмечена как удалённая в МойСклад. Новый документ автоматически не создаётся.',
            );
          }
          if (document == null) {
            // Only mark the operation ambiguous once the create request is
            // about to be issued. Earlier validation/read failures can retry.
            await _repository.updateRecordItemSyncStatus(
              itemId: itemId,
              status: 'sending',
            );
            createAttempted = true;
            document = itemType == 'writeoff'
                ? await _api.createLoss(payload)
                : await _api.createProcessing(payload);
          }
        }

        var documentId = _documentId(document);
        if (documentId.isEmpty) {
          final recovered = itemType == 'writeoff'
              ? await _api.findLossByExternalCode(externalCode)
              : await _api.findProcessingByExternalCode(externalCode);
          if (recovered != null) {
            document = recovered;
            documentId = _documentId(recovered);
          }
        }
        if (documentId.isEmpty) {
          throw const FormatException(
            'МойСклад ответил без ID документа. Проверь документ в МойСклад перед повторной отправкой.',
          );
        }
        resolvedDocumentId = documentId;
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: 'pending',
          documentId: documentId,
          documentHref: _documentHref(document),
        );
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: 'checking',
          documentId: documentId,
          documentHref: _documentHref(document),
        );
        document = await _ensureDocumentPosted(
          itemType: itemType,
          documentId: documentId,
          document: document,
        );
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: 'synced',
          documentId: documentId,
          documentHref: _documentHref(document),
        );
        sentCount++;
      } catch (error) {
        failedCount++;
        final message = error.toString();
        retryableFailure = retryableFailure || _isRetryableSyncError(error);
        final isAmbiguousCreate = createAttempted &&
            resolvedDocumentId == null &&
            _isAmbiguousCreateFailure(error);
        final needsResultCheck = resolvedDocumentId == null &&
            (isAmbiguousCreate ||
                itemStatus.isInFlight);
        if (needsResultCheck) retryableFailure = true;
        final remoteDocumentWasDeleted =
            itemStatus == ProductionItemSyncStatus.deleted ||
                (linkedDocumentId.isNotEmpty &&
                    error is MoySkladApiException &&
                    error.statusCode == 404);
        errors.add('${_text(item['item_name'])}: $message');
        await _repository.updateRecordItemSyncStatus(
          itemId: itemId,
          status: remoteDocumentWasDeleted
              ? 'deleted'
              : needsResultCheck
                  ? 'pending_check'
                  : 'error',
          error: message,
        );
      }
    }

    final refreshed = await _repository.getRecordById(recordId);
    final refreshedItems = (refreshed?['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final scopedItems = refreshedItems
        .where((item) => syncScope.includesItemType(item['item_type']))
        .toList();
    final statuses = scopedItems
        .map((item) => ProductionItemSyncStatus.fromStorage(item['sync_status']))
        .toList();
    final hasErrors = statuses.contains(ProductionItemSyncStatus.error);
    final hasDeleted = statuses.contains(ProductionItemSyncStatus.deleted);
    final hasPending = statuses.any((status) => status.isIncomplete);
    final incompleteCount = statuses.where((status) => status.isIncomplete).length;
    await _repository.refreshRecordSyncStatus(recordId);

    return ProductionSyncResult(
      success: failedCount == 0 && !hasErrors && !hasDeleted && !hasPending,
      message: failedCount == 0 && !hasErrors && !hasDeleted && !hasPending
          ? (sentCount == 0
              ? 'Нет новых документов для отправки.'
              : 'Создано или обновлено документов: $sentCount.')
          : 'Обработано: $sentCount. Пропущено: $skippedCount. Ошибок этой попытки: $failedCount. Незавершённых позиций: $incompleteCount.',
      sentCount: sentCount,
      skippedCount: skippedCount,
      failedCount: failedCount,
      errors: errors,
      retryable: retryableFailure,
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
  });

  final bool success;
  final String message;
  final int sentCount;
  final int skippedCount;
  final int failedCount;
  final List<String> errors;
  final bool retryable;
}
