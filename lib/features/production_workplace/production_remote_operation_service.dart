import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_item_sync_status.dart';
import 'production_workplace_repository.dart';

/// Executes destructive MoySklad operations with a durable local journal.
///
/// Every mutation is preceded by a persisted intent. On restart the service
/// reloads the local item and reconciles the live remote document before
/// deciding which mutation, if any, remains necessary.
class ProductionRemoteOperationService {
  ProductionRemoteOperationService({
    required ProductionWorkplaceRepository repository,
    required MoySkladApiClient api,
  }) : this._(repository, api);

  ProductionRemoteOperationService._(this._repository, this._api);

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

  bool _isDeletedDocument(Map<String, dynamic> document) =>
      document['isDeleted'] == true || document['deleted'] == true;

  Set<String> _expectedExternalCodes({
    required int recordId,
    required Map<String, dynamic> record,
    required Map<String, dynamic> item,
  }) {
    final itemId = item['id'];
    if (itemId is! int) {
      throw const FormatException(
        'Не удалось подтвердить принадлежность документа: отсутствует ID локальной позиции.',
      );
    }
    final recordSyncUuid = _text(record['sync_uuid']);
    final recordCorrelationKey = recordSyncUuid.isNotEmpty
        ? 'record-$recordSyncUuid'
        : recordId.toString();
    final itemSyncUuid = _text(item['sync_uuid']);
    final itemCode = itemSyncUuid.isNotEmpty
        ? 'lzakup-workplace-item-$itemSyncUuid'
        : 'lzakup-workplace-$recordId-$itemId';
    if (_text(item['item_type']) == 'writeoff') {
      final config = _decodeMap(item['config_json']);
      final snapshot = config['_writeoffSnapshot'];
      final codes = <String>{
        itemCode,
        'lzakup-workplace-$recordCorrelationKey-writeoff',
      };
      if (snapshot is Map) {
        final storeId = _text(config['productsStoreId']);
        final organizationHref = _text(snapshot['organizationHref']);
        final organizationParts = organizationHref
            .split('/')
            .where((part) => part.isNotEmpty)
            .toList();
        final organizationId =
            organizationParts.isEmpty ? '' : organizationParts.last;
        if (storeId.isNotEmpty) {
          codes.add(
            'lzakup-workplace-$recordCorrelationKey-writeoff-store-$storeId-org-$organizationId',
          );
        }
      }
      return codes;
    }
    return {itemCode};
  }

  void _assertDocumentOwnership(
    Map<String, dynamic> document, {
    required Set<String> expectedExternalCodes,
  }) {
    final actual = _text(document['externalCode']);
    if (actual.isEmpty || !expectedExternalCodes.contains(actual)) {
      throw const FormatException(
        'Удаление заблокировано: документ МойСклад не подтверждён как документ этой работы. '
        'Чужой документ не изменён.',
      );
    }
  }

  Future<void> _markRemoteOperationComplete({
    required int recordId,
    required int itemId,
    required String documentId,
    required String itemType,
  }) =>
      _repository.saveRemoteOperationJournal(
        recordId: recordId,
        itemId: itemId,
        operation: {
          'operation': 'delete_item_document',
          'document_id': documentId,
          'item_type': itemType,
          'phase': 'remote_complete',
        },
      );

  Future<T> _withSyncLocks<T>(
    int recordId,
    Future<T> Function(void Function() ensureLease, String recordOwnerToken) action,
  ) async {
    final suffix =
        '${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(this)}';
    final globalOwner = 'remote-global-$suffix';
    final recordOwner = 'remote-record-$recordId-$suffix';
    final acquired = await _repository.tryAcquireSyncOperationLocks(
      recordId: recordId,
      globalOwnerToken: globalOwner,
      recordOwnerToken: recordOwner,
    );
    if (!acquired) {
      throw StateError(
        'Нельзя изменить документ: другая операция синхронизации ещё выполняется.',
      );
    }
    var leaseLost = false;
    var heartbeatRunning = false;
    final heartbeat = Timer.periodic(const Duration(seconds: 30), (_) {
      if (heartbeatRunning) return;
      heartbeatRunning = true;
      unawaited(() async {
        try {
          final renewed = await _repository.renewSyncOperationLocks(
            recordId: recordId,
            globalOwnerToken: globalOwner,
            recordOwnerToken: recordOwner,
          );
          if (!renewed) {
            leaseLost = true;
            debugPrint('Remote operation lost its sync lease.');
          }
        } catch (error) {
          leaseLost = true;
          debugPrint('Remote operation lease heartbeat failed: $error');
        } finally {
          heartbeatRunning = false;
        }
      }());
    });
    void ensureLease() {
      if (leaseLost) {
        throw StateError(
          'Блокировка операции потеряна. Дальнейшие изменения в МойСклад остановлены.',
        );
      }
    }

    try {
      ensureLease();
      return await action(ensureLease, recordOwner);
    } finally {
      heartbeat.cancel();
      try {
        await _repository.releaseSyncLock(recordId, recordOwner);
      } catch (error) {
        debugPrint('Could not release remote record lease: $error');
      }
      try {
        await _repository.releaseGlobalSyncLock(globalOwner);
      } catch (error) {
        debugPrint('Could not release remote global lease: $error');
      }
    }
  }

  static final Set<String> _activeOperationKeys = <String>{};
  static final Set<int> _activeRecordDeletionIds = <int>{};

  /// Serializes duplicate attempts for the same local item in this process.
  Future<void> deleteRecordItemDocument({
    required int recordId,
    required Map<String, dynamic> item,
  }) async {
    final key = '$recordId:${item['id']}';
    if (!_activeOperationKeys.add(key)) return;
    try {
      await _withSyncLocks(recordId, (ensureLease, _) {
        return _deleteRecordItemDocument(
          recordId: recordId,
          item: item,
          ensureLease: ensureLease,
        );
      });
    } finally {
      _activeOperationKeys.remove(key);
    }
  }

  /// Removes one item and its MoySklad document position without touching
  /// the other positions in a grouped write-off document.
  Future<void> _deleteRecordItemDocument({
    required int recordId,
    required Map<String, dynamic> item,
    required void Function() ensureLease,
  }) async {
    ensureLease();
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
    final record = await _repository.getRecordById(recordId);
    if (record == null) {
      throw const FormatException('Локальная запись не найдена.');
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
        final existing = await _api.getProcessing(documentId);
        if (!_isDeletedDocument(existing)) {
          _assertDocumentOwnership(
            existing,
            expectedExternalCodes: _expectedExternalCodes(
              recordId: recordId,
              record: record,
              item: item,
            ),
          );
          ensureLease();
          await _api.deleteProcessing(documentId);
        }
      } on MoySkladApiException catch (error) {
        if (error.statusCode != 404) rethrow;
      }
      await _markRemoteOperationComplete(
        recordId: recordId,
        itemId: itemId,
        documentId: documentId,
        itemType: itemType,
      );
      return;
    }

    late final Map<String, dynamic> document;
    try {
      document = await _api.getLoss(documentId);
    } on MoySkladApiException catch (error) {
      if (error.statusCode == 404) {
        await _markRemoteOperationComplete(
          recordId: recordId,
          itemId: itemId,
          documentId: documentId,
          itemType: itemType,
        );
        return;
      }
      rethrow;
    }
    if (_isDeletedDocument(document)) {
      await _markRemoteOperationComplete(
        recordId: recordId,
        itemId: itemId,
        documentId: documentId,
        itemType: itemType,
      );
      return;
    }
    _assertDocumentOwnership(
      document,
      expectedExternalCodes: _expectedExternalCodes(
        recordId: recordId,
        record: record,
        item: item,
      ),
    );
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
        ensureLease();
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
        ensureLease();
        await _api.deleteLoss(documentId);
        await _markRemoteOperationComplete(
          recordId: recordId,
          itemId: itemId,
          documentId: documentId,
          itemType: itemType,
        );
        return;
      }
      ensureLease();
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
      ensureLease();
      await _api.deleteLoss(documentId);
      await _markRemoteOperationComplete(
        recordId: recordId,
        itemId: itemId,
        documentId: documentId,
        itemType: itemType,
      );
      return;
    }

    // If an earlier attempt successfully removed the position but failed
    // before posting, the next attempt sees no matching position and an
    // unposted document. Posting it completes the interrupted operation.
    if (!documentIsPosted) {
      ensureLease();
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
    await _markRemoteOperationComplete(
      recordId: recordId,
      itemId: itemId,
      documentId: documentId,
      itemType: itemType,
    );
  }

  /// Replays unfinished remote mutations after application startup. Each
  /// retry re-reads the authoritative MoySklad document before mutating it.
  Future<int> resumePendingRemoteOperations() async {
    var resumed = 0;

    // Record deletion has its own durable state marker. Recover it before
    // individual item journals so a partially deleted record is completed as
    // one operation and cannot leave orphan journal entries behind.
    final pendingRecordIds = await _repository.getPendingRecordDeletions();
    for (final recordId in pendingRecordIds) {
      final record = await _repository.getRecordById(recordId);
      if (record == null) continue;
      final items = (record['items'] as List? ?? const [])
          .whereType<Map>()
          .map((value) => Map<String, dynamic>.from(value))
          .toList();
      try {
        await deleteRecordDocuments(recordId);
        for (final item in items) {
          final itemId = item['id'];
          if (itemId is int) {
            await _repository.clearRemoteOperationJournal(
              recordId: recordId,
              itemId: itemId,
            );
          }
        }
        await _repository.deleteRecordLocally(recordId);
        resumed++;
      } catch (_) {
        // Keep deletion_state=pending; the next retry re-reads MoySklad.
      }
    }

    final pending = await _repository.getPendingRemoteOperationJournals();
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
        if (_text(operation['phase']) != 'remote_complete') {
          await deleteRecordItemDocument(recordId: recordId, item: item);
        }
        // The local item and journal are removed atomically. A crash after
        // the remote delete but before this transaction is replayed here.
        await _repository.deleteRecordItemLocally(itemId, recordId);
        resumed++;
      } catch (_) {
        // Preserve this entry and continue recovering independent operations.
      }
    }
    return resumed;
  }

  Future<void> deleteRecordDocuments(int recordId) async {
    if (!_activeRecordDeletionIds.add(recordId)) return;
    try {
      await _withSyncLocks(recordId, (ensureLease, recordOwnerToken) {
        return _deleteRecordDocuments(
          recordId,
          ensureLease: ensureLease,
          syncLockOwnerToken: recordOwnerToken,
        );
      });
    } finally {
      _activeRecordDeletionIds.remove(recordId);
    }
  }

  Future<void> _deleteRecordDocuments(
    int recordId, {
    required void Function() ensureLease,
    required String syncLockOwnerToken,
  }) async {
    ensureLease();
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
    await _repository.beginRecordDeletion(
      recordId,
      allowedSyncLockOwnerToken: syncLockOwnerToken,
    );
    final deletedDocumentIds = <String>{};
    for (final item in items) {
      final documentId = _text(item['moysklad_document_id']);
      if (documentId.isEmpty || !deletedDocumentIds.add(documentId)) continue;
      try {
        final itemType = _text(item['item_type']);
        if (itemType == 'manual') continue;
        final existing = itemType == 'writeoff'
            ? await _api.getLoss(documentId)
            : await _api.getProcessing(documentId);
        if (_isDeletedDocument(existing)) continue;
        _assertDocumentOwnership(
          existing,
          expectedExternalCodes: _expectedExternalCodes(
            recordId: recordId,
            record: record,
            item: item,
          ),
        );
        ensureLease();
        if (itemType == 'writeoff') {
          await _api.deleteLoss(documentId);
        } else {
          await _api.deleteProcessing(documentId);
        }
      } on MoySkladApiException catch (error) {
        // A previous partial deletion may already have removed this document.
        if (error.statusCode != 404) rethrow;
      }
    }
    await _repository.completeRecordDeletion(recordId);
  }

}
