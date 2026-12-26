part of 'moysklad_api_client.dart';

mixin MoySkladProductionDocumentsMixin on MoySkladApiClientAccessMixin {
  Future<Map<String, dynamic>?> findProcessingByExternalCode(
    String externalCode,
  ) async {
    final encoded = Uri.encodeQueryComponent(externalCode);
    final rows =
        (await _getRows(
              '/entity/processing?filter=externalCode=$encoded',
              pageSize: 100,
            ))
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            // MoySklad may return a broader result set than requested by filter.
            // Never bind a local record to the first arbitrary row.
            .where((row) => row['externalCode']?.toString() == externalCode)
            .toList();
    if (rows.isEmpty) return null;
    if (rows.length != 1) {
      throw FormatException(
        'Найдено несколько документов производства с externalCode=$externalCode. '
        'Автоматическая привязка заблокирована.',
      );
    }
    return rows.single;
  }

  Future<Map<String, dynamic>?> findLossByExternalCode(
    String externalCode,
  ) async {
    final encoded = Uri.encodeQueryComponent(externalCode);
    final rows =
        (await _getRows(
              '/entity/loss?filter=externalCode=$encoded',
              pageSize: 100,
            ))
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            // Apply the same exact-match rule to write-offs.
            .where((row) => row['externalCode']?.toString() == externalCode)
            .toList();
    if (rows.isEmpty) return null;
    if (rows.length != 1) {
      throw FormatException(
        'Найдено несколько документов списания с externalCode=$externalCode. '
        'Автоматическая привязка заблокирована.',
      );
    }
    return rows.single;
  }

  /// Returns only documents explicitly listed by MoySklad as being in trash.
  /// The caller must still match both the remote ID and externalCode.
  Future<List<Map<String, dynamic>>> findTrashedProcessingByExternalCode(
    String externalCode,
  ) => _findTrashedDocuments('processing', externalCode);

  Future<List<Map<String, dynamic>>> findTrashedLossByExternalCode(
    String externalCode,
  ) => _findTrashedDocuments('loss', externalCode);

  Future<List<Map<String, dynamic>>> _findTrashedDocuments(
    String entity,
    String externalCode,
  ) async {
    final encoded = Uri.encodeQueryComponent(externalCode);
    final response = await _request(
      '/entity/$entity?filter=isDeleted=true;externalCode=$encoded&limit=100',
    );
    return (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .where(
          (row) =>
              row['externalCode']?.toString() == externalCode &&
              row['id']?.toString().trim().isNotEmpty == true,
        )
        .toList();
  }

  Future<Map<String, dynamic>> readCalendarDocument(String id, {required bool loss}) {
    final path = loss ? 'loss' : 'processing';
    // Remap supports expand chains up to depth 3. Units live on the
    // referenced assortment; fetch them in the same single-document GET.
    final expand = loss
        ? 'positions.assortment.uom'
        : 'products.assortment.uom,materials.assortment.uom';
    return _request('/entity/$path/$id?expand=$expand');
  }

  // Never unpost as a separate step. A refused DELETE must leave the
  // document's stock effects intact.
  Future<void> deleteCalendarDocument(String id, {required bool loss}) async {
    final path = loss ? 'loss' : 'processing';
    await _request('/entity/$path/$id', method: 'DELETE');
  }

  Future<Map<String, dynamic>> getProcessing(String documentId) =>
      _request('/entity/processing/$documentId');

  /// Returns the current finished-product positions from a processing document.
  Future<List<Map<String, dynamic>>> getProcessingProducts(
    String documentId,
  ) async {
    final normalizedId = documentId.trim();
    if (normalizedId.isEmpty) {
      throw const MoySkladApiException(
        'Не указан ID документа производства МойСклад.',
      );
    }
    final response = await _request(
      '/entity/processing/$normalizedId/products?limit=100&expand=assortment,assortment.uom',
    );
    final rawRows = response['rows'];
    if (rawRows is! List) {
      throw MoySkladApiException(
        'МойСклад вернул неожиданный формат списка продукции документа '
        '$normalizedId: поле rows отсутствует или не является списком. '        'Получены поля: ${response.keys.join(', ')}.',
      );
    }
    final rows = <Map<String, dynamic>>[];
    for (var index = 0; index < rawRows.length; index++) {
      final row = rawRows[index];
      if (row is! Map) {
        throw MoySkladApiException(
          'МойСклад вернул некорректную позицию №${index + 1} '
          'в документе $normalizedId.',
        );
      }
      rows.add(Map<String, dynamic>.from(row));
    }
    return rows;
  }

  Future<List<Map<String, dynamic>>> createProcessingsBatch(
    List<Map<String, dynamic>> payloads,
  ) async {
    if (payloads.isEmpty) return <Map<String, dynamic>>[];
    if (payloads.length > 1000) {
      throw ArgumentError.value(
        payloads.length,
        'payloads',
        'MoySklad accepts at most 1000 entities per collection request.',
      );
    }
    final response = await _request(
      '/entity/processing',
      method: 'POST',
      requestBody: payloads,
    );
    return (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  Future<Map<String, dynamic>> createProcessing(
    Map<String, dynamic> payload,
  ) async {
    final response = await _request(
      '/entity/processing',
      method: 'POST',
      requestBody: payload,
    );
    final rows = response['rows'] as List?;
    if (rows != null && rows.isNotEmpty && rows.first is Map) {
      return Map<String, dynamic>.from(rows.first as Map);
    }
    return response;
  }

  Future<Map<String, dynamic>> updateProcessing({
    required String documentId,
    required Map<String, dynamic> payload,
  }) => _request(
    '/entity/processing/$documentId',
    method: 'PUT',
    requestBody: payload,
  );

  Future<Map<String, dynamic>> postProcessing(String documentId) =>
      _request('/entity/processing/$documentId/applicable', method: 'POST');

  Future<Map<String, dynamic>> unpostProcessing(String documentId) async {
    try {
      return await _request(
        '/entity/processing/$documentId/unapplicable',
        method: 'POST',
      );
    } on MoySkladApiException catch (error) {
      // Some MoySklad accounts reject the unapplicable action route for
      // processing documents. Fall back to updating the applicable flag.
      if (!error.toString().toLowerCase().contains('unapplicable')) rethrow;
      return _request(
        '/entity/processing/$documentId',
        method: 'PUT',
        requestBody: {'applicable': false},
      );
    }
  }

  Future<Map<String, dynamic>> getLoss(String documentId) =>
      _request('/entity/loss/$documentId');

  /// Reads the exact positions of a loss document for post-create verification.
  Future<List<Map<String, dynamic>>> getLossPositions(String documentId) async {
    final normalizedId = documentId.trim();
    if (normalizedId.isEmpty) {
      throw const MoySkladApiException(
        'Не указан ID документа списания МойСклад.',
      );
    }
    final response = await _request(
      '/entity/loss/$normalizedId/positions?limit=100&expand=assortment,assortment.uom',
    );
    final rawRows = response['rows'];
    if (rawRows is! List) {
      throw MoySkladApiException(
        'МойСклад вернул неожиданный формат позиций списания $normalizedId.',
      );
    }
    return rawRows
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  Future<List<Map<String, dynamic>>> createLossesBatch(
    List<Map<String, dynamic>> payloads,
  ) async {
    if (payloads.isEmpty) return <Map<String, dynamic>>[];
    if (payloads.length > 1000) {
      throw ArgumentError.value(
        payloads.length,
        'payloads',
        'MoySklad accepts at most 1000 entities per collection request.',
      );
    }
    final response = await _request(
      '/entity/loss',
      method: 'POST',
      requestBody: payloads,
    );
    return (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  Future<Map<String, dynamic>> createLoss(Map<String, dynamic> payload) async {
    final response = await _request(
      '/entity/loss',
      method: 'POST',
      requestBody: payload,
    );
    final rows = response['rows'] as List?;
    if (rows != null && rows.isNotEmpty && rows.first is Map) {
      return Map<String, dynamic>.from(rows.first as Map);
    }
    return response;
  }

  Future<Map<String, dynamic>> updateLoss({
    required String documentId,
    required Map<String, dynamic> payload,
  }) =>
      _request('/entity/loss/$documentId', method: 'PUT', requestBody: payload);

  Future<Map<String, dynamic>> postLoss(String documentId) =>
      _request('/entity/loss/$documentId/applicable', method: 'POST');

  Future<Map<String, dynamic>> unpostLoss(String documentId) async {
    try {
      return await _request(
        '/entity/loss/$documentId/unapplicable',
        method: 'POST',
      );
    } on MoySkladApiException catch (error) {
      // Keep deletion/editing possible if the account does not expose the
      // unapplicable action route for loss documents.
      if (!error.toString().toLowerCase().contains('unapplicable')) rethrow;
      return _request(
        '/entity/loss/$documentId',
        method: 'PUT',
        requestBody: {'applicable': false},
      );
    }
  }

  /// Removes a workplace processing document. Posted documents are first
  /// unposted so MoySklad can accept the deletion.
  Future<void> deleteProcessing(String documentId) async {
    final document = await getProcessing(documentId);
    if (document['isDeleted'] == true) return;
    if (document['applicable'] == true) {
      await unpostProcessing(documentId);
    }
    await _request('/entity/processing/$documentId', method: 'DELETE');
  }

  /// Removes a workplace loss document. Posted documents are first
  /// unposted so MoySklad can accept the deletion.
  Future<void> deleteLoss(String documentId) async {
    final document = await getLoss(documentId);
    if (document['isDeleted'] == true) return;
    if (document['applicable'] == true) {
      await unpostLoss(documentId);
    }
    await _request('/entity/loss/$documentId', method: 'DELETE');
  }

  /// Creates one unposted Enter or Loss document with optional warehouse-slot positions.
  /// Each line represents the balance in one specific slot, or the balance outside slots.
}
