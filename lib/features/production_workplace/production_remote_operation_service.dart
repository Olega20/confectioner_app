import 'package:flutter/foundation.dart' show debugPrint;

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_workplace_repository.dart';

/// Recovers local deletion intents and unresolved creates from older versions.
///
/// Local record deletion never mutates MoySklad. The only remote requests kept
/// here are read-only lookups needed to confirm a create whose response was
/// lost while the user deleted its local source record.
class ProductionRemoteOperationService {
  ProductionRemoteOperationService({
    required ProductionWorkplaceRepository repository,
    required MoySkladApiClient api,
  }) : _repository = repository,
       _api = api;

  final ProductionWorkplaceRepository _repository;
  final MoySkladApiClient _api;

  String _text(Object? value) => value?.toString().trim() ?? '';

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

  String _metaHref(Object? value) {
    if (value is! Map) return '';
    final meta = value['meta'];
    if (meta is! Map) return '';
    return _text(meta['href']);
  }

  bool _matchesPayloadHeader(
    Map<String, dynamic> document,
    Map<String, dynamic> payload,
  ) {
    for (final field in const [
      'organization',
      'processingPlan',
      'productsStore',
      'materialsStore',
      'store',
    ]) {
      if (!payload.containsKey(field)) continue;
      final expectedHref = _metaHref(payload[field]);
      final actualHref = _metaHref(document[field]);
      if (expectedHref.isEmpty || actualHref != expectedHref) return false;
    }
    if (payload.containsKey('quantity')) {
      final expected = (payload['quantity'] as num?)?.toDouble();
      final actual = (document['quantity'] as num?)?.toDouble();
      if (expected == null || actual == null ||
          (actual - expected).abs() >= 0.000001) {
        return false;
      }
    }
    return true;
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
      final expectedQuantity = (expectedPosition['quantity'] as num?)?.toDouble();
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

  /// Completes legacy pending deletions locally and retires old remote-delete
  /// journals without replaying their destructive requests.
  Future<int> resumePendingRemoteOperations() async {
    var completed = 0;
    final pendingRecordIds = await _repository.getPendingRecordDeletions();
    for (final recordId in pendingRecordIds) {
      try {
        await _repository.deleteRecordLocally(recordId);
        completed++;
      } catch (error) {
        debugPrint('Could not finish legacy local record deletion: $error');
      }
    }

    final journals = await _repository.getPendingRemoteOperationJournals();
    for (final operation in journals) {
      if (operation['invalid'] == true) continue;
      final recordId = operation['record_id'];
      final itemId = operation['item_id'];
      if (recordId is! int || itemId is! int) continue;

      if (operation['operation'] == 'delete_item_document') {
        await _repository.clearRemoteOperationJournal(
          recordId: recordId,
          itemId: itemId,
        );
        continue;
      }

      if (operation['operation'] != 'sync_document') continue;
      final record = await _repository.getRecordById(recordId);
      final localItems = (record?['items'] as List? ?? const [])
          .whereType<Map>()
          .toList();
      final localItemStillExists = localItems.any(
        (item) => item['id'] == itemId,
      );
      if (localItemStillExists) continue;

      // A row can be deleted while its parent calendar record remains. Recover
      // orphaned journals by item identity, not only by parent-record absence.
      // Never replay a remote mutation from this recovery path.
      final action = _text(operation['action']);
      if (action != 'create' && action != 'update') continue;

      final externalCode = _text(operation['external_code']);
      final itemType = _text(operation['item_type']);
      if (externalCode.isEmpty || itemType.isEmpty) continue;
      try {
        final documentId = _text(operation['document_id']);
        final document = documentId.isNotEmpty
            ? (itemType == 'writeoff'
                  ? await _api.getLoss(documentId)
                  : await _api.getProcessing(documentId))
            : itemType == 'writeoff'
            ? await _api.findLossByExternalCode(externalCode)
            : await _api.findProcessingByExternalCode(externalCode);
        if (document == null ||
            _text(document['externalCode']) != externalCode ||
            _documentId(document).isEmpty) {
          continue;
        }

        // externalCode proves correlation, while the payload snapshot proves
        // that the remote document still represents the same business action.
        final payloadSnapshot = operation['payload_snapshot'];
        if (payloadSnapshot is Map) {
          final payload = Map<String, dynamic>.from(payloadSnapshot);
          if (!_matchesPayloadHeader(document, payload)) continue;
          if (itemType == 'writeoff') {
            final expectedPositions = (payload['positions'] as List? ?? const [])
                .whereType<Map>()
                .map((position) => Map<String, dynamic>.from(position))
                .toList();
            if (expectedPositions.isEmpty ||
                !_lossPositionsMatch(
                  await _api.getLossPositions(_documentId(document)),
                  expectedPositions,
                )) {
              continue;
            }
          }
        } else if (itemType == 'writeoff') {
          // Legacy write-off journals without a payload snapshot cannot prove
          // the remote assortment/quantity mapping. Keep them for manual review.
          continue;
        }

        await _repository.clearRemoteOperationJournal(
          recordId: recordId,
          itemId: itemId,
        );
      } catch (error) {
        debugPrint('Orphaned remote operation confirmation is still pending: $error');
      }
    }
    return completed;
  }
}
