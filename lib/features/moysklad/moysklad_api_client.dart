import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';

class MoySkladApiException implements Exception {
  const MoySkladApiException(
    this.message, {
    this.statusCode,
    this.retryAfterSeconds,
  });

  final String message;
  final int? statusCode;
  final int? retryAfterSeconds;

  @override
  String toString() => message;
}

class MoySkladApiClient {
  MoySkladApiClient({FlutterSecureStorage? secureStorage})
      : _secureStorage = secureStorage ?? const FlutterSecureStorage();

  static const _tokenKey = 'moysklad_access_token';
  static const _baseUrl = 'https://api.moysklad.ru/api/remap/1.2';
  final FlutterSecureStorage _secureStorage;

  // Serialize requests across client instances in this app. This prevents
  // parallel taps/screens from flooding the same MoySklad account.
  static Future<void> _requestTail = Future<void>.value();

  Future<bool> get isConfigured async =>
      (await _secureStorage.read(key: _tokenKey))?.trim().isNotEmpty ?? false;

  Future<void> saveToken(String token) async {
    final normalized = token.trim();
    if (normalized.isEmpty) {
      await _secureStorage.delete(key: _tokenKey);
    } else {
      await _secureStorage.write(key: _tokenKey, value: normalized);
    }
  }

  Future<void> clearToken() => _secureStorage.delete(key: _tokenKey);

  static const _defaultOrganizationIdKey = 'moysklad_default_organization_id';
  static const _defaultOrganizationNameKey = 'moysklad_default_organization_name';

  Future<Map<String, String>> getDefaultOrganizationSetting() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'app_settings',
      columns: ['setting_key', 'setting_value'],
      where: 'setting_key IN (?, ?)',
      whereArgs: [_defaultOrganizationIdKey, _defaultOrganizationNameKey],
    );
    final values = <String, String>{
      for (final row in rows)
        row['setting_key'].toString(): row['setting_value']?.toString() ?? '',
    };
    return {
      'id': values[_defaultOrganizationIdKey] ?? '',
      'name': values[_defaultOrganizationNameKey] ?? '',
    };
  }

  Future<void> saveDefaultOrganization({
    required String id,
    required String name,
  }) async {
    final db = await DatabaseHelper.instance.database;
    await db.insert(
      'app_settings',
      {'setting_key': _defaultOrganizationIdKey, 'setting_value': id.trim()},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await db.insert(
      'app_settings',
      {'setting_key': _defaultOrganizationNameKey, 'setting_value': name.trim()},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Map<String, dynamic>> _requireDefaultOrganizationMeta() async {
    final saved = await getDefaultOrganizationSetting();
    final id = saved['id']?.trim() ?? '';
    if (id.isEmpty) {
      throw const MoySkladApiException(
        'Не выбрана организация по умолчанию. Укажи её в настройках МойСклад.',
      );
    }
    return {
      'meta': {
        'href': '$_baseUrl/entity/organization/$id',
        'type': 'organization',
        'mediaType': 'application/json',
      },
    };
  }

  Future<Map<String, dynamic>> _request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? requestBody,
  }) {
    final completer = Completer<Map<String, dynamic>>();
    _requestTail = _requestTail.then((_) async {
      try {
        for (var attempt = 0; ; attempt++) {
          try {
            completer.complete(await _performRequest(
              path,
              method: method,
              requestBody: requestBody,
            ));
            return;
          } on MoySkladApiException catch (error) {
            // Retry safe GET requests after rate limits or temporary service
            // outages. Never automatically retry writes: a 503 can occur after
            // the server has already processed a POST/PUT.
            final canRetry = method == 'GET' &&
                (error.statusCode == 429 || error.statusCode == 503);
            if (!canRetry || attempt >= 3) rethrow;
            final seconds = error.retryAfterSeconds ?? (1 << attempt);
            await Future<void>.delayed(
              Duration(seconds: seconds.clamp(1, 60).toInt()),
            );
          }
        }
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  String _diagnosticPreview(String? value, {int limit = 8000}) {
    if (value == null || value.isEmpty) return value ?? '';
    if (value.length <= limit) return value;
    return '${value.substring(0, limit)}… [обрезано, всего символов: ${value.length}]';
  }

  Future<void> _writeDiagnosticLog({
    required String method,
    required String path,
    int? statusCode,
    String? requestBody,
    String? responseBody,
    String? error,
  }) async {
    try {
      final db = await DatabaseHelper.instance.database;
      await db.insert('moysklad_api_logs', {
        'created_at': DateTime.now().toIso8601String(),
        'method': method,
        'path': path,
        'status_code': statusCode,
        'request_body': requestBody,
        'response_body': responseBody,
        'error': error,
      });
      await db.rawDelete(
        'DELETE FROM moysklad_api_logs WHERE id NOT IN '
        '(SELECT id FROM moysklad_api_logs ORDER BY id DESC LIMIT 500)',
      );
    } catch (_) {
      // Diagnostics must never break a business request.
    }
  }

  Future<Map<String, dynamic>> _performRequest(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? requestBody,
  }) async {
    final token = (await _secureStorage.read(key: _tokenKey))?.trim();
    if (token == null || token.isEmpty) {
      const message = 'Сначала укажи токен МойСклад в настройках.';
      await _writeDiagnosticLog(method: method, path: path, error: message);
      throw const MoySkladApiException(message);
    }
    final requestPreview = requestBody == null
        ? null
        : _diagnosticPreview(jsonEncode(requestBody), limit: 4000);

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..autoUncompress = true;
    var responseLogged = false;
    try {
      final request = await client.openUrl(method, Uri.parse('$_baseUrl$path'));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json;charset=utf-8');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      request.headers.set(HttpHeaders.userAgentHeader, 'LZakup Android app');
      // MoySklad validates Content-Type on body-less write actions too,
      // including applicable/unapplicable POST and DELETE requests.
      if (requestBody != null || method != 'GET') {
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json;charset=utf-8');
      }
      if (requestBody != null) {
        request.write(jsonEncode(requestBody));
      }
      final response = await request.close().timeout(const Duration(seconds: 30));
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 30));
      await _writeDiagnosticLog(
        method: method,
        path: path,
        statusCode: response.statusCode,
        requestBody: requestPreview,
        responseBody: _diagnosticPreview(body),
      );
      responseLogged = true;
      final responseContentType =
          response.headers.contentType?.mimeType ?? 'не указан';
      final responsePreview = body.replaceAll(RegExp(r'\s+'), ' ').trim();
      dynamic decoded;
      if (body.isNotEmpty) {
        try {
          decoded = jsonDecode(body);
        } on FormatException {
          final preview = responsePreview.length > 240
              ? '${responsePreview.substring(0, 240)}…'
              : responsePreview;
          throw MoySkladApiException(
            'МойСклад вернул невалидный JSON для запроса $method $path '
            '(HTTP ${response.statusCode}, Content-Type: $responseContentType). '
            'Начало ответа: "$preview"',
            statusCode: response.statusCode,
          );
        }
      }

      // Some HTTP layers can wrap an otherwise valid JSON object in a JSON
      // string. Unwrap exactly one extra layer, but only accept an object.
      if (decoded is String) {
        try {
          final nestedDecoded = jsonDecode(decoded);
          if (nestedDecoded is Map) {
            decoded = Map<String, dynamic>.from(nestedDecoded);
          }
        } on FormatException {
          // Keep the original scalar so the validation below can explain it.
        }
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        final message = decoded is Map<String, dynamic>
            ? (decoded['errors'] is List && (decoded['errors'] as List).isNotEmpty
                ? ((decoded['errors'] as List).first as Map)['error']?.toString()
                : decoded['message']?.toString())
            : null;
        throw MoySkladApiException(
          message ?? switch (response.statusCode) {
            401 => 'Токен МойСклад недействителен.',
            403 => 'У токена нет прав для этой операции.',
            404 => 'Документ или позиция не найдены в МойСклад.',
            429 => 'МойСклад ограничил частоту запросов. Попробуй позже.',
            _ => 'Ошибка API МойСклад (HTTP ${response.statusCode}).',
          },
          statusCode: response.statusCode,
          retryAfterSeconds: int.tryParse(
            response.headers.value('X-Lognex-Retry-After') ??
                response.headers.value('Retry-After') ??
                '',
          ),
        );
      }
      // MoySklad DELETE endpoints may return HTTP 200 with an empty body
      // or the JSON literal null. Both mean the deletion succeeded; callers
      // use the empty map as the normalized no-content response.
      if (method == 'DELETE' &&
          (body.isEmpty || decoded == null)) {
        return <String, dynamic>{};
      }
      if (body.isEmpty && (response.statusCode == HttpStatus.noContent || response.statusCode == HttpStatus.resetContent)) {
        return <String, dynamic>{};
      }

      // Current stock-by-store and stock-by-slot reports return a JSON array
      // directly, unlike entity list endpoints that wrap records in "rows".
      // Normalize only these known report endpoints to the common rows shape.
      if (decoded is List &&
          (path.startsWith('/report/stock/bystore/current') ||
              path.startsWith('/report/stock/byslot/current') ||
              path.startsWith('/context/companysettings/pricetype'))) {
        return <String, dynamic>{
          'rows': decoded
              .whereType<Map>()
              .map((row) => Map<String, dynamic>.from(row))
              .toList(),
        };
      }

      if (decoded is! Map<String, dynamic>) {
        throw MoySkladApiException(
          'МойСклад вернул JSON неожиданной структуры для запроса $method $path: '
          'ожидался объект, получен ${decoded.runtimeType} '
          '(HTTP ${response.statusCode}, Content-Type: $responseContentType). '
          'Тело ответа: ${body.isEmpty ? '(пусто)' : body}',
          statusCode: response.statusCode,
        );
      }
      return decoded;
    } on TimeoutException {
      const message = 'МойСклад не ответил вовремя. Проверь соединение.';
      await _writeDiagnosticLog(
        method: method,
        path: path,
        requestBody: requestPreview,
        error: message,
      );
      throw const MoySkladApiException(message);
    } on SocketException {
      const message = 'Нет соединения с МойСклад. Проверь интернет.';
      await _writeDiagnosticLog(
        method: method,
        path: path,
        requestBody: requestPreview,
        error: message,
      );
      throw const MoySkladApiException(message);
    } catch (error) {
      if (!responseLogged) {
        await _writeDiagnosticLog(
          method: method,
          path: path,
          requestBody: requestPreview,
          error: error.toString(),
        );
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  Future<List<Map<String, dynamic>>> _getRows(
    String path, {
    int pageSize = 100,
  }) async {
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final separator = path.contains('?') ? '&' : '?';
      final response = await _request(
        '$path${separator}limit=$pageSize&offset=$offset',
      );
      final page = (response['rows'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      rows.addAll(page);
      if (page.length < pageSize) break;
      offset += page.length;
    }
    return rows;
  }

  /// Reads only the latest document by moment, including unposted drafts.
  /// This avoids paging through the complete document history during sync.
  Future<List<Map<String, dynamic>>> _getRecentRows(String path) async {
    const limit = 1;
    final separator = path.contains('?') ? '&' : '?';
    final response = await _request(
      '$path${separator}limit=$limit&offset=0',
    );
    return (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  /// Reads active and archived cards; UI can hide archived cards by default.
  Future<List<Map<String, dynamic>>> getProcessingPlans() =>
      _getRows('/entity/processingplan?order=name');

  Future<Map<String, dynamic>> getProcessingPlan(String planId) =>
      _request('/entity/processingplan/$planId');

  /// Returns the next number for a specific document type, using only the
  /// latest document of that type (including unposted drafts) and preserving
  /// its zero-padding.
  Future<String> _getNextNumericDocumentNumber(String entity) async {
    final rows = await _getRecentRows('/entity/$entity?order=moment,desc');
    if (rows.isEmpty) return '001';

    final name = rows.first['name']?.toString().trim() ?? '';
    final match = RegExp(r'^(\d+)$').firstMatch(name);
    if (match == null) {
      throw MoySkladApiException(
        'Не удалось определить следующий номер для $entity: '
        'последний документ имеет номер "$name". Номер не изменён, чтобы '
        'не создать документ с ошибочной нумерацией.',
      );
    }
    final digits = match.group(1)!;
    final number = int.tryParse(digits);
    if (number == null) {
      throw MoySkladApiException(
        'Не удалось прочитать номер последнего документа $entity: "$name".',
      );
    }
    return (number + 1).toString().padLeft(digits.length, '0');
  }

  /// Independent sequences: processing, moves, enters, and losses must not
  /// borrow numbers from one another.
  Future<String> getNextProcessingNumber() =>
      _getNextNumericDocumentNumber('processing');

  Future<String> getNextMoveNumber() =>
      _getNextNumericDocumentNumber('move');

  /// Continue compound numbering for enter documents.
  Future<String> getNextEnterNumber() async {
    final rows = await _getRecentRows('/entity/enter?order=moment,desc');
    if (rows.isEmpty) return '00001-001';
    final name = rows.first['name']?.toString().trim() ?? '';
    final splitMatch = RegExp(r'^(\d+)-(\d+)$').firstMatch(name);
    if (splitMatch != null) {
      final prefix = splitMatch.group(1)!;
      final suffix = splitMatch.group(2)!;
      final suffixNumber = int.tryParse(suffix);
      if (suffixNumber == null) throw MoySkladApiException('Не удалось прочитать номер последнего приходного документа: "$name".');
      final nextNumber = suffixNumber + 1;
      return '$prefix-${nextNumber.toString().padLeft(suffix.length, '0')}';
    }
    final numberMatch = RegExp(r'^(\d+)$').firstMatch(name);
    if (numberMatch != null) return '${numberMatch.group(1)!}-001';
    throw MoySkladApiException('Не удалось определить следующий номер приходного документа: последний документ имеет номер "$name". Номер не изменён, чтобы избежать ошибки.');
  }

  /// Returns the next write-off number in the existing NNNNN-NNN format.
  /// The sequence is read from the latest loss, including unposted drafts.
  Future<String> getNextLossNumber() async {
    final rows = await _getRecentRows('/entity/loss?order=moment,desc');
    if (rows.isEmpty) return '00001-001';

    final name = rows.first['name']?.toString().trim() ?? '';
    final splitMatch = RegExp(r'^(\d+)-(\d+)$').firstMatch(name);
    if (splitMatch != null) {
      final prefix = splitMatch.group(1)!;
      final suffix = splitMatch.group(2)!;
      final suffixNumber = int.tryParse(suffix);
      if (suffixNumber == null) {
        throw MoySkladApiException(
          'Не удалось прочитать номер последнего списания: "$name".',
        );
      }
      final next = suffixNumber + 1;
      return '$prefix-${next.toString().padLeft(suffix.length, '0')}';
    }

    final numberMatch = RegExp(r'^(\d+)$').firstMatch(name);
    if (numberMatch != null) return '${numberMatch.group(1)!}-001';

    throw MoySkladApiException(
      'Не удалось определить следующий номер списания: последний документ '
      'имеет номер "$name". Номер не изменён, чтобы избежать ошибки.',
    );
  }
  /// Returns the next inventory number based on the most recently created
  /// inventory, regardless of whether it has been posted. Older app versions
  /// used timestamp-based names; when the latest name is not numeric, start
  /// the new sequential series at 001.
  Future<String> getNextInventoryNumber() async {
    final rows = await _getRecentRows('/entity/inventory?order=created,desc');
    if (rows.isEmpty) return '001';

    final name = rows.first['name']?.toString().trim() ?? '';
    final match = RegExp(r'^(\d+)$').firstMatch(name);
    if (match == null) return '001';

    final digits = match.group(1)!;
    final number = int.tryParse(digits);
    if (number == null) {
      throw MoySkladApiException(
        'Не удалось прочитать номер последней инвентаризации: "$name".',
      );
    }
    return (number + 1).toString().padLeft(digits.length, '0');
  }

  Future<List<Map<String, dynamic>>> getUnitsOfMeasure() =>
      _getRows('/entity/uom?order=name');

  Future<Map<String, dynamic>> getUnitOfMeasure(String unitId) =>
      _request('/entity/uom/$unitId');

  Future<List<Map<String, dynamic>>> getProcessingPlanProducts(
    String planId,
  ) =>
      _getRows('/entity/processingplan/$planId/products?expand=assortment,assortment.uom');

  Future<List<Map<String, dynamic>>> getProcessingPlanMaterials(
    String planId,
  ) =>
      _getRows(
        '/entity/processingplan/$planId/materials?expand=assortment,assortment.uom',
      );

  Future<List<Map<String, dynamic>>> getStores() =>
      _getRows('/entity/store?order=name');

  /// Verifies the saved token with a lightweight request, without loading
  /// production documents or inventory records.
  Future<void> checkConnection() async {
    await _request('/entity/organization?limit=1');
  }

  Future<List<Map<String, dynamic>>> getOrganizations() =>
      _getRows('/entity/organization?order=name');

  Future<List<Map<String, dynamic>>> getCounterparties() =>
      _getRows('/entity/counterparty?order=name');

  Future<List<Map<String, dynamic>>> getPriceTypes() =>
      _getRows('/context/companysettings/pricetype');


  /// Read-only slot data used by the initial placement workflow.
  Future<List<Map<String, dynamic>>> getStoreZones(String storeId) =>
      _getRows('/entity/store/$storeId/zones');

  Future<List<Map<String, dynamic>>> getStoreSlots(String storeId) =>
      _getRows('/entity/store/$storeId/slots');

  Future<List<Map<String, dynamic>>> getStockByStoreCurrent(String storeId) =>
      _getRows('/report/stock/bystore/current?stockType=stock&filter=storeId=$storeId', pageSize: 1000);

  Future<List<Map<String, dynamic>>> getStockBySlotCurrent(String storeId) =>
      _getRows('/report/stock/byslot/current?stockType=stock&filter=storeId=$storeId', pageSize: 1000);

  /// Goods from MoySklad with their product-folder relation for local filtering.
  Future<List<Map<String, dynamic>>> getProductCatalog() =>
      _getRows('/entity/product?expand=uom,productFolder', pageSize: 1000);

  /// Unit dictionary used to resolve product UOM metadata when expand is incomplete.
  Future<List<Map<String, dynamic>>> getUnitsOfMeasureCatalog() =>
      _getRows('/entity/uom?order=name', pageSize: 1000);

  /// Product groups (folders) from MoySklad.
  Future<List<Map<String, dynamic>>> getProductFolders() =>
      _getRows('/entity/productfolder?order=name&expand=parentFolder', pageSize: 1000);

  Future<List<Map<String, dynamic>>> getAssortmentCatalog() =>
      _getRows('/entity/assortment?expand=uom', pageSize: 1000);

  /// Current stock balance split by warehouse, including negative balances.
  Future<List<Map<String, dynamic>>> getStockByStore() =>
      _getRows('/report/stock/bystore');

  Future<List<Map<String, dynamic>>> searchAssortment(String search) async {
    final query = Uri.encodeQueryComponent(search.trim());
    return _getRows('/entity/assortment?search=$query&expand=uom');
  }

  Future<Map<String, dynamic>> getAssortment(String assortmentId) =>
      _request('/entity/assortment/$assortmentId?expand=uom');

  Future<Map<String, dynamic>?> findProcessingByExternalCode(
    String externalCode,
  ) async {
    final encoded = Uri.encodeQueryComponent(externalCode);
    final response = await _request(
      '/entity/processing?filter=externalCode=$encoded&limit=100',
    );
    final rows = (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    if (rows.isEmpty) return null;
    return rows.first;
  }

  Future<Map<String, dynamic>?> findLossByExternalCode(
    String externalCode,
  ) async {
    final encoded = Uri.encodeQueryComponent(externalCode);
    final response = await _request(
      '/entity/loss?filter=externalCode=$encoded&limit=100',
    );
    final rows = (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    if (rows.isEmpty) return null;
    return rows.first;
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
        '$normalizedId: поле rows отсутствует или не является списком. '
        'Получены поля: ${response.keys.join(', ')}.',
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

  Future<Map<String, dynamic>> createProcessing(
    Map<String, dynamic> payload,
  ) =>
      _request('/entity/processing', method: 'POST', requestBody: payload);

  Future<Map<String, dynamic>> updateProcessing({
    required String documentId,
    required Map<String, dynamic> payload,
  }) =>
      _request('/entity/processing/$documentId', method: 'PUT', requestBody: payload);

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

  Future<Map<String, dynamic>> createLoss(Map<String, dynamic> payload) =>
      _request('/entity/loss', method: 'POST', requestBody: payload);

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
  Future<Map<String, dynamic>> createDraftSlotBalanceDocument({
    required Map<String, dynamic> store,
    required List<Map<String, dynamic>> lines,
    required bool writeOff,
  }) async {
    final storeId = store['id']?.toString() ?? '';
    if (storeId.isEmpty || lines.isEmpty) {
      throw const MoySkladApiException('Не удалось подготовить документ обнуления: нет склада или позиций.');
    }
    final storeMeta = store['meta'] is Map
        ? Map<String, dynamic>.from(store['meta'] as Map)
        : <String, dynamic>{
            'href': '$_baseUrl/entity/store/$storeId',
            'type': 'store',
            'mediaType': 'application/json',
          };
    final positions = <Map<String, dynamic>>[];
    for (final line in lines) {
      final assortmentHref = line['assortmentHref']?.toString() ?? '';
      final assortmentType = line['assortmentType']?.toString() ?? '';
      final slotHref = line['slotHref']?.toString() ?? '';
      final quantity = (line['quantity'] as num?)?.toDouble() ?? 0;
      if (assortmentHref.isEmpty || assortmentType.isEmpty || quantity <= 0) {
        throw const MoySkladApiException(
          'В документе обнуления должны быть номенклатура и положительное количество.',
        );
      }
      final position = <String, dynamic>{
        'assortment': {
          'meta': {
            'href': assortmentHref,
            'type': assortmentType,
            'mediaType': 'application/json',
          },
        },
        'quantity': quantity,
      };
      if (slotHref.isNotEmpty) {
        position['slot'] = {
          'meta': {
            'href': slotHref,
            'type': 'slot',
            'mediaType': 'application/json',
          },
        };
      }
      positions.add(position);
    }

    final entity = writeOff ? 'loss' : 'enter';
    final number = writeOff
        ? await getNextLossNumber()
        : await getNextEnterNumber();
    final organization = await _requireDefaultOrganizationMeta();
    final payload = <String, dynamic>{
      'name': number,
      'description': writeOff
          ? 'Черновик LZakup для обнуления положительных остатков по складу и ячейкам. Проверь позиции и проведи вручную.'
          : 'Черновик LZakup для обнуления отрицательных остатков по складу и ячейкам. Проверь позиции и проведи вручную.',
      'applicable': false,
      'store': {'meta': storeMeta},
      'positions': positions,
    };
    payload['organization'] = organization;
    return _request('/entity/$entity', method: 'POST', requestBody: payload);
  }

  Future<Map<String, dynamic>> createDraftSlotPlacementMove({
    required Map<String, dynamic> store,
    required List<Map<String, dynamic>> lines,
    String nameSuffix = 'первичное размещение',
  }) async {
    final storeId = store['id']?.toString() ?? '';
    if (storeId.isEmpty || lines.isEmpty) {
      throw const MoySkladApiException('Не удалось подготовить документ: нет склада или позиций.');
    }

    final storeMeta = store['meta'] is Map
        ? Map<String, dynamic>.from(store['meta'] as Map)
        : <String, dynamic>{
            'href': '$_baseUrl/entity/store/$storeId',
            'type': 'store',
            'mediaType': 'application/json',
          };
    final positions = <Map<String, dynamic>>[];
    for (final line in lines) {
      final assortmentHref = line['assortmentHref']?.toString() ?? '';
      final assortmentType = line['assortmentType']?.toString() ?? '';
      final slotHref = line['slotHref']?.toString() ?? '';
      final sourceSlotHref = line['sourceSlotHref']?.toString() ?? '';
      final quantity = (line['quantity'] as num?)?.toDouble() ?? 0;
      final hasTargetSlot = slotHref.isNotEmpty;
      final hasSourceSlot = sourceSlotHref.isNotEmpty;
      if (assortmentHref.isEmpty ||
          assortmentType.isEmpty ||
          quantity <= 0 ||
          hasTargetSlot == hasSourceSlot) {
        throw const MoySkladApiException(
          'В перемещении должна быть номенклатура, положительное количество и ровно одна ячейка-источник или ячейка-приёмник.',
        );
      }

      final position = <String, dynamic>{
        'assortment': {
          'meta': {
            'href': assortmentHref,
            'type': assortmentType,
            'mediaType': 'application/json',
          },
        },
        'quantity': quantity,
      };
      if (hasTargetSlot) {
        position['targetSlot'] = {
          'meta': {
            'href': slotHref,
            'type': 'slot',
            'mediaType': 'application/json',
          },
        };
      }
      if (hasSourceSlot) {
        position['sourceSlot'] = {
          'meta': {
            'href': sourceSlotHref,
            'type': 'slot',
            'mediaType': 'application/json',
          },
        };
      }
      positions.add(position);
    }

    final isCorrection = nameSuffix.toLowerCase().contains('отрицательных');
    final description = isCorrection
        ? 'Корректирующий черновик LZakup: перемещение из выбранных ячеек на склад без ячейки для обнуления отрицательных неразмещённых остатков. Проверь строки и проведи вручную.'
        : 'Черновик создан приложением LZakup для размещения существующих положительных остатков по ячейкам. Проверь документ и проведи вручную только если состав и количества верны.';
    final number = await getNextMoveNumber();
    final organization = await _requireDefaultOrganizationMeta();
    final response = await _request('/entity/move', method: 'POST', requestBody: {
      'name': number,
      'description': description,
      'applicable': false,
      'organization': organization,
      'sourceStore': {'meta': storeMeta},
      'targetStore': {'meta': storeMeta},
      'positions': positions,
    });
    return response;
  }

  /// Customer orders belonging to the selected employee counterparty.
  /// Positions are loaded with assortment and unit details for the history view.
  Future<List<Map<String, dynamic>>> getCustomerOrdersForCounterparty(
    String counterpartyId,
  ) async {
    final id = counterpartyId.trim();
    if (id.isEmpty) {
      throw const MoySkladApiException('Не выбран контрагент по умолчанию.');
    }
    final agentHref = '$_baseUrl/entity/counterparty/$id';
    final filter = Uri.encodeQueryComponent('agent=$agentHref');
    final orders = await _getRows(
      '/entity/customerorder?filter=$filter&order=moment,desc&expand=agent,store',
      pageSize: 100,
    );
    return orders;
  }

  Future<List<Map<String, dynamic>>> getCustomerOrderPositions(
    String orderId,
  ) =>
      _getRows(
        '/entity/customerorder/$orderId/positions?expand=assortment,assortment.uom',
        pageSize: 100,
      );

  /// Returns the next customer-order number for the selected organization,
  /// including unposted drafts, while preserving the existing zero-padding.
  Future<String> getNextCustomerOrderNumber({
    required String organizationId,
  }) async {
    final id = organizationId.trim();
    if (id.isEmpty) {
      throw const MoySkladApiException(
        'Не выбрана организация для определения номера заказа покупателя.',
      );
    }
    final organizationHref = '$_baseUrl/entity/organization/$id';
    final filter = Uri.encodeQueryComponent('organization=$organizationHref');
    final rows = await _getRecentRows(
      '/entity/customerorder?filter=$filter&order=moment,desc',
    );
    if (rows.isEmpty) return '001';

    final name = rows.first['name']?.toString().trim() ?? '';
    final match = RegExp(r'^(\\d+)

  /// Creates an unposted customer order for products selected by a workplace employee.
  Future<Map<String, dynamic>> createDraftCustomerOrder({
    required String organizationId,
    required String counterpartyId,
    required String storeId,
    required List<Map<String, dynamic>> lines,
  }) async {
    if (organizationId.trim().isEmpty ||
        counterpartyId.trim().isEmpty ||
        storeId.trim().isEmpty ||
        lines.isEmpty) {
      throw const MoySkladApiException(
        'Для заказа нужны организация, контрагент, склад и хотя бы один товар.',
      );
    }

    final positions = <Map<String, dynamic>>[];
    for (final line in lines) {
      final productId = line['productId']?.toString().trim() ?? '';
      final quantity = (line['quantity'] as num?)?.toDouble() ?? 0;
      final price = (line['price'] as num?)?.round() ?? 0;
      final rawVat = line['vat'];
      final vat = rawVat is num
          ? rawVat.round()
          : double.tryParse(rawVat?.toString() ?? '')?.round() ?? 0;
      if (productId.isEmpty || quantity <= 0 || price < 0) {
        throw const MoySkladApiException(
          'Проверь товары, количество и цену в заказе.',
        );
      }
      final position = <String, dynamic>{
        'assortment': {
          'meta': {
            'href': '$_baseUrl/entity/product/$productId',
            'type': 'product',
            'mediaType': 'application/json',
          },
        },
        'quantity': quantity,
        'price': price,
        'discount': 0,
        'vat': vat,
        'vatEnabled': line['vatEnabled'] == true,
      };
      positions.add(position);
    }

    final number = await getNextCustomerOrderNumber(\n      organizationId: organizationId,\n    );
    final payload = <String, dynamic>{
      'name': number,
      'description': 'Заказ создан сотрудником через рабочее место цеха. Документ оставлен непроведённым.',
      'applicable': false,
      'organization': {
        'meta': {
          'href': '$_baseUrl/entity/organization/$organizationId',
          'type': 'organization',
          'mediaType': 'application/json',
        },
      },
      'agent': {
        'meta': {
          'href': '$_baseUrl/entity/counterparty/$counterpartyId',
          'type': 'counterparty',
          'mediaType': 'application/json',
        },
      },
      'store': {
        'meta': {
          'href': '$_baseUrl/entity/store/$storeId',
          'type': 'store',
          'mediaType': 'application/json',
        },
      },
      'positions': positions,
    };
    return _request('/entity/customerorder', method: 'POST', requestBody: payload);
  }

  /// Creates an unposted inventory document and adds the selected products.
  /// Quantities start at zero so the user must enter actual counts in the app.
  Future<Map<String, dynamic>> createInventoryForProducts({
    required String storeId,
    required String organizationId,
    required List<Map<String, dynamic>> products,
    Map<String, double> quantitiesByProductId = const {},
    String description = '',
  }) async {
    if (storeId.trim().isEmpty ||
        organizationId.trim().isEmpty ||
        products.isEmpty) {
      throw const MoySkladApiException(
        'Для создания инвентаризации нужны организация, склад и хотя бы один товар.',
      );
    }
    final organization = <String, dynamic>{
      'meta': {
        'href': '$_baseUrl/entity/organization/$organizationId',
        'type': 'organization',
        'mediaType': 'application/json',
      },
    };
    final store = <String, dynamic>{
      'meta': {
        'href': '$_baseUrl/entity/store/$storeId',
        'type': 'store',
        'mediaType': 'application/json',
      },
    };
    final documentName = await getNextInventoryNumber();
    final created = await _request(
      '/entity/inventory',
      method: 'POST',
      requestBody: {
        'name': documentName,
        'description': description,
        'applicable': false,
        'organization': organization,
        'store': store,
      },
    );
    final inventoryId = created['id']?.toString().trim() ??
        ((created['meta'] as Map?)?['href']?.toString().split('/').last ?? '');
    if (inventoryId.isEmpty) {
      throw const MoySkladApiException(
        'Инвентаризация создана, но API не вернул её идентификатор.',
      );
    }

    final positions = <Map<String, dynamic>>[];
    final seenIds = <String>{};
    for (final product in products) {
      final id = product['id']?.toString().trim() ?? '';
      final meta = product['meta'];
      final href = meta is Map ? meta['href']?.toString() ?? '' : '';
      final productId = id.isNotEmpty
          ? id
          : (href.split('/').where((part) => part.isNotEmpty).toList().isNotEmpty
              ? href.split('/').where((part) => part.isNotEmpty).toList().last
              : '');
      if (productId.isEmpty || !seenIds.add(productId)) continue;
      positions.add({
        'assortment': {
          'meta': {
            'href': href.isNotEmpty ? href : '$_baseUrl/entity/product/$productId',
            'type': 'product',
            'mediaType': 'application/json',
          },
        },
        'quantity': quantitiesByProductId[productId] ?? 0,
      });
    }
    if (positions.isEmpty) {
      throw const MoySkladApiException(
        'Не удалось получить идентификаторы выбранных товаров.',
      );
    }
    try {
      final updated = await _request(
        '/entity/inventory/$inventoryId',
        method: 'PUT',
        requestBody: {'positions': positions},
      );
      return updated.isNotEmpty ? updated : created;
    } catch (error) {
      throw MoySkladApiException(
        'Документ $documentName создан в МойСклад, но добавить позиции не удалось: $error',
      );
    }
  }

  Future<List<Map<String, dynamic>>> getInventories() async {
    // This screen displays only inventory number and ID, so do not expand
    // store relations. Without expand, request the API maximum page size and
    // use explicit offsets to avoid truncating the collection at 100 rows.
    const pageSize = 1000;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    final seenIds = <String>{};

    while (true) {
      final response = await _request(
        '/entity/inventory?limit=$pageSize&offset=$offset&order=created,desc',
      );
      final page = (response['rows'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();

      for (final row in page) {
        final meta = row['meta'];
        final hrefId = meta is Map
            ? meta['href']?.toString().split('/').last ?? ''
            : '';
        final directId = row['id']?.toString().trim() ?? '';
        final id = directId.isNotEmpty ? directId : hrefId;
        if (id.isEmpty || seenIds.add(id)) {
          rows.add(row);
        }
      }

      offset += page.length;
      final collectionMeta = response['meta'];
      final total = collectionMeta is Map
          ? int.tryParse(collectionMeta['size']?.toString() ?? '')
          : null;
      if (page.isEmpty ||
          page.length < pageSize ||
          (total != null && offset >= total)) {
        break;
      }
    }
    return rows;
  }

  /// Returns the 20 most recently created inventory documents.
  /// Creation time, not the business moment, determines which documents appear.
  Future<List<Map<String, dynamic>>> getInventoriesForInventory2() async {
    final response = await _request(
      '/entity/inventory?limit=20&offset=0&order=created,desc&expand=store',
    );
    final rows = (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    rows.sort((a, b) {
      final aDate = DateTime.tryParse(a['created']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      final bDate = DateTime.tryParse(b['created']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      return bDate.compareTo(aDate);
    });
    return rows;
  }

  /// Searches inventory documents by their exact number/name.
  /// API failures are allowed to propagate so the UI can display the real error.
  Future<List<Map<String, dynamic>>> searchInventoriesByNumber(
    String number,
  ) async {
    final query = number.trim();
    if (query.isEmpty) {
      throw const MoySkladApiException('Введи номер инвентаризации для поиска.');
    }
    final encodedNumber = Uri.encodeQueryComponent(query);
    final response = await _request(
      '/entity/inventory?filter=name=$encodedNumber&limit=100&order=moment,desc&expand=store',
    );
    final rows = (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .where((row) => row['name']?.toString().trim() == query)
        .toList();
    return rows;
  }

  /// Fetch one inventory with its warehouse relation expanded. This is
  /// used when the list endpoint returned only a partial relation or no store.
  Future<Map<String, dynamic>> getInventory(String inventoryId) =>
      _request('/entity/inventory/$inventoryId?expand=store');

  Future<List<Map<String, dynamic>>> getInventoryPositions(String inventoryId) async {
    const pageSize = 100;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final response = await _request(
        '/entity/inventory/$inventoryId/positions?limit=$pageSize&offset=$offset&expand=assortment,assortment.uom,uom,slot,slot.zone',
      );
      final page = (response['rows'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      rows.addAll(page);
      if (page.length < pageSize) break;
      offset += page.length;
    }
    return rows;
  }

  Future<void> updateInventoryPosition({
    required String inventoryId,
    required String positionId,
    required double quantity,
  }) async {
    final token = (await _secureStorage.read(key: _tokenKey))?.trim();
    if (token == null || token.isEmpty) {
      throw const MoySkladApiException('Сначала укажи токен МойСклад в настройках.');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..autoUncompress = true;
    try {
      final uri = Uri.parse('$_baseUrl/entity/inventory/$inventoryId/positions/$positionId');
      final request = await client.putUrl(uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json;charset=utf-8');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json;charset=utf-8');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      request.headers.set(HttpHeaders.userAgentHeader, 'LZakup Android app');
      request.write(jsonEncode({'quantity': quantity}));
      final response = await request.close().timeout(const Duration(seconds: 30));
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        String? message;
        try {
          final decoded = jsonDecode(body);
          if (decoded is Map && decoded['errors'] is List && (decoded['errors'] as List).isNotEmpty) {
            message = ((decoded['errors'] as List).first as Map)['error']?.toString();
          }
        } catch (_) {}
        throw MoySkladApiException(
          message ?? 'Не удалось обновить позицию (HTTP ${response.statusCode}).',
          statusCode: response.statusCode,
        );
      }
    } on TimeoutException {
      throw const MoySkladApiException('Истекло время ожидания при отправке позиции.');
    } on SocketException {
      throw const MoySkladApiException('Нет соединения с МойСклад при отправке позиции.');
    } finally {
      client.close(force: true);
    }
  }

  Future<void> deleteInventoryPosition({
    required String inventoryId,
    required String positionId,
  }) async {
    final token = (await _secureStorage.read(key: _tokenKey))?.trim();
    if (token == null || token.isEmpty) {
      throw const MoySkladApiException('Сначала укажи токен МойСклад в настройках.');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..autoUncompress = true;
    try {
      final uri = Uri.parse(
        '$_baseUrl/entity/inventory/$inventoryId/positions/$positionId',
      );
      final request = await client.deleteUrl(uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json;charset=utf-8');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      request.headers.set(HttpHeaders.userAgentHeader, 'LZakup Android app');
      final response = await request.close().timeout(const Duration(seconds: 30));
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        String? message;
        try {
          final decoded = jsonDecode(body);
          if (decoded is Map && decoded['errors'] is List && (decoded['errors'] as List).isNotEmpty) {
            message = ((decoded['errors'] as List).first as Map)['error']?.toString();
          }
        } catch (_) {}
        throw MoySkladApiException(
          message ?? 'Не удалось удалить позицию инвентаризации (HTTP ${response.statusCode}).',
          statusCode: response.statusCode,
        );
      }
    } on TimeoutException {
      throw const MoySkladApiException('Истекло время ожидания при удалении позиции.');
    } on SocketException {
      throw const MoySkladApiException('Нет соединения с МойСклад при удалении позиции.');
    } finally {
      client.close(force: true);
    }
  }

}
).firstMatch(name);
    if (match == null) {
      throw MoySkladApiException(
        'Не удалось определить следующий номер заказа покупателя: '
        'последний заказ этой организации имеет номер "$name". '
        'Номер не изменён, чтобы не создать заказ с ошибочной нумерацией.',
      );
    }
    final digits = match.group(1)!;
    final number = int.tryParse(digits);
    if (number == null) {
      throw MoySkladApiException(
        'Не удалось прочитать номер последнего заказа покупателя: "$name".',
      );
    }
    return (number + 1).toString().padLeft(digits.length, '0');
  }

  /// Creates an unposted customer order for products selected by a workplace employee.
  Future<Map<String, dynamic>> createDraftCustomerOrder({
    required String organizationId,
    required String counterpartyId,
    required String storeId,
    required List<Map<String, dynamic>> lines,
  }) async {
    if (organizationId.trim().isEmpty ||
        counterpartyId.trim().isEmpty ||
        storeId.trim().isEmpty ||
        lines.isEmpty) {
      throw const MoySkladApiException(
        'Для заказа нужны организация, контрагент, склад и хотя бы один товар.',
      );
    }

    final positions = <Map<String, dynamic>>[];
    for (final line in lines) {
      final productId = line['productId']?.toString().trim() ?? '';
      final quantity = (line['quantity'] as num?)?.toDouble() ?? 0;
      final price = (line['price'] as num?)?.round() ?? 0;
      final rawVat = line['vat'];
      final vat = rawVat is num
          ? rawVat.round()
          : double.tryParse(rawVat?.toString() ?? '')?.round() ?? 0;
      if (productId.isEmpty || quantity <= 0 || price < 0) {
        throw const MoySkladApiException(
          'Проверь товары, количество и цену в заказе.',
        );
      }
      final position = <String, dynamic>{
        'assortment': {
          'meta': {
            'href': '$_baseUrl/entity/product/$productId',
            'type': 'product',
            'mediaType': 'application/json',
          },
        },
        'quantity': quantity,
        'price': price,
        'discount': 0,
        'vat': vat,
        'vatEnabled': line['vatEnabled'] == true,
      };
      positions.add(position);
    }

    final number = await getNextCustomerOrderNumber();
    final payload = <String, dynamic>{
      'name': number,
      'description': 'Заказ создан сотрудником через рабочее место цеха. Документ оставлен непроведённым.',
      'applicable': false,
      'organization': {
        'meta': {
          'href': '$_baseUrl/entity/organization/$organizationId',
          'type': 'organization',
          'mediaType': 'application/json',
        },
      },
      'agent': {
        'meta': {
          'href': '$_baseUrl/entity/counterparty/$counterpartyId',
          'type': 'counterparty',
          'mediaType': 'application/json',
        },
      },
      'store': {
        'meta': {
          'href': '$_baseUrl/entity/store/$storeId',
          'type': 'store',
          'mediaType': 'application/json',
        },
      },
      'positions': positions,
    };
    return _request('/entity/customerorder', method: 'POST', requestBody: payload);
  }

  /// Creates an unposted inventory document and adds the selected products.
  /// Quantities start at zero so the user must enter actual counts in the app.
  Future<Map<String, dynamic>> createInventoryForProducts({
    required String storeId,
    required String organizationId,
    required List<Map<String, dynamic>> products,
    Map<String, double> quantitiesByProductId = const {},
    String description = '',
  }) async {
    if (storeId.trim().isEmpty ||
        organizationId.trim().isEmpty ||
        products.isEmpty) {
      throw const MoySkladApiException(
        'Для создания инвентаризации нужны организация, склад и хотя бы один товар.',
      );
    }
    final organization = <String, dynamic>{
      'meta': {
        'href': '$_baseUrl/entity/organization/$organizationId',
        'type': 'organization',
        'mediaType': 'application/json',
      },
    };
    final store = <String, dynamic>{
      'meta': {
        'href': '$_baseUrl/entity/store/$storeId',
        'type': 'store',
        'mediaType': 'application/json',
      },
    };
    final documentName = await getNextInventoryNumber();
    final created = await _request(
      '/entity/inventory',
      method: 'POST',
      requestBody: {
        'name': documentName,
        'description': description,
        'applicable': false,
        'organization': organization,
        'store': store,
      },
    );
    final inventoryId = created['id']?.toString().trim() ??
        ((created['meta'] as Map?)?['href']?.toString().split('/').last ?? '');
    if (inventoryId.isEmpty) {
      throw const MoySkladApiException(
        'Инвентаризация создана, но API не вернул её идентификатор.',
      );
    }

    final positions = <Map<String, dynamic>>[];
    final seenIds = <String>{};
    for (final product in products) {
      final id = product['id']?.toString().trim() ?? '';
      final meta = product['meta'];
      final href = meta is Map ? meta['href']?.toString() ?? '' : '';
      final productId = id.isNotEmpty
          ? id
          : (href.split('/').where((part) => part.isNotEmpty).toList().isNotEmpty
              ? href.split('/').where((part) => part.isNotEmpty).toList().last
              : '');
      if (productId.isEmpty || !seenIds.add(productId)) continue;
      positions.add({
        'assortment': {
          'meta': {
            'href': href.isNotEmpty ? href : '$_baseUrl/entity/product/$productId',
            'type': 'product',
            'mediaType': 'application/json',
          },
        },
        'quantity': quantitiesByProductId[productId] ?? 0,
      });
    }
    if (positions.isEmpty) {
      throw const MoySkladApiException(
        'Не удалось получить идентификаторы выбранных товаров.',
      );
    }
    try {
      final updated = await _request(
        '/entity/inventory/$inventoryId',
        method: 'PUT',
        requestBody: {'positions': positions},
      );
      return updated.isNotEmpty ? updated : created;
    } catch (error) {
      throw MoySkladApiException(
        'Документ $documentName создан в МойСклад, но добавить позиции не удалось: $error',
      );
    }
  }

  Future<List<Map<String, dynamic>>> getInventories() async {
    // This screen displays only inventory number and ID, so do not expand
    // store relations. Without expand, request the API maximum page size and
    // use explicit offsets to avoid truncating the collection at 100 rows.
    const pageSize = 1000;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    final seenIds = <String>{};

    while (true) {
      final response = await _request(
        '/entity/inventory?limit=$pageSize&offset=$offset&order=created,desc',
      );
      final page = (response['rows'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();

      for (final row in page) {
        final meta = row['meta'];
        final hrefId = meta is Map
            ? meta['href']?.toString().split('/').last ?? ''
            : '';
        final directId = row['id']?.toString().trim() ?? '';
        final id = directId.isNotEmpty ? directId : hrefId;
        if (id.isEmpty || seenIds.add(id)) {
          rows.add(row);
        }
      }

      offset += page.length;
      final collectionMeta = response['meta'];
      final total = collectionMeta is Map
          ? int.tryParse(collectionMeta['size']?.toString() ?? '')
          : null;
      if (page.isEmpty ||
          page.length < pageSize ||
          (total != null && offset >= total)) {
        break;
      }
    }
    return rows;
  }

  /// Returns the 20 most recently created inventory documents.
  /// Creation time, not the business moment, determines which documents appear.
  Future<List<Map<String, dynamic>>> getInventoriesForInventory2() async {
    final response = await _request(
      '/entity/inventory?limit=20&offset=0&order=created,desc&expand=store',
    );
    final rows = (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    rows.sort((a, b) {
      final aDate = DateTime.tryParse(a['created']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      final bDate = DateTime.tryParse(b['created']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      return bDate.compareTo(aDate);
    });
    return rows;
  }

  /// Searches inventory documents by their exact number/name.
  /// API failures are allowed to propagate so the UI can display the real error.
  Future<List<Map<String, dynamic>>> searchInventoriesByNumber(
    String number,
  ) async {
    final query = number.trim();
    if (query.isEmpty) {
      throw const MoySkladApiException('Введи номер инвентаризации для поиска.');
    }
    final encodedNumber = Uri.encodeQueryComponent(query);
    final response = await _request(
      '/entity/inventory?filter=name=$encodedNumber&limit=100&order=moment,desc&expand=store',
    );
    final rows = (response['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .where((row) => row['name']?.toString().trim() == query)
        .toList();
    return rows;
  }

  /// Fetch one inventory with its warehouse relation expanded. This is
  /// used when the list endpoint returned only a partial relation or no store.
  Future<Map<String, dynamic>> getInventory(String inventoryId) =>
      _request('/entity/inventory/$inventoryId?expand=store');

  Future<List<Map<String, dynamic>>> getInventoryPositions(String inventoryId) async {
    const pageSize = 100;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final response = await _request(
        '/entity/inventory/$inventoryId/positions?limit=$pageSize&offset=$offset&expand=assortment,assortment.uom,uom,slot,slot.zone',
      );
      final page = (response['rows'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      rows.addAll(page);
      if (page.length < pageSize) break;
      offset += page.length;
    }
    return rows;
  }

  Future<void> updateInventoryPosition({
    required String inventoryId,
    required String positionId,
    required double quantity,
  }) async {
    final token = (await _secureStorage.read(key: _tokenKey))?.trim();
    if (token == null || token.isEmpty) {
      throw const MoySkladApiException('Сначала укажи токен МойСклад в настройках.');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..autoUncompress = true;
    try {
      final uri = Uri.parse('$_baseUrl/entity/inventory/$inventoryId/positions/$positionId');
      final request = await client.putUrl(uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json;charset=utf-8');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json;charset=utf-8');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      request.headers.set(HttpHeaders.userAgentHeader, 'LZakup Android app');
      request.write(jsonEncode({'quantity': quantity}));
      final response = await request.close().timeout(const Duration(seconds: 30));
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        String? message;
        try {
          final decoded = jsonDecode(body);
          if (decoded is Map && decoded['errors'] is List && (decoded['errors'] as List).isNotEmpty) {
            message = ((decoded['errors'] as List).first as Map)['error']?.toString();
          }
        } catch (_) {}
        throw MoySkladApiException(
          message ?? 'Не удалось обновить позицию (HTTP ${response.statusCode}).',
          statusCode: response.statusCode,
        );
      }
    } on TimeoutException {
      throw const MoySkladApiException('Истекло время ожидания при отправке позиции.');
    } on SocketException {
      throw const MoySkladApiException('Нет соединения с МойСклад при отправке позиции.');
    } finally {
      client.close(force: true);
    }
  }

  Future<void> deleteInventoryPosition({
    required String inventoryId,
    required String positionId,
  }) async {
    final token = (await _secureStorage.read(key: _tokenKey))?.trim();
    if (token == null || token.isEmpty) {
      throw const MoySkladApiException('Сначала укажи токен МойСклад в настройках.');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..autoUncompress = true;
    try {
      final uri = Uri.parse(
        '$_baseUrl/entity/inventory/$inventoryId/positions/$positionId',
      );
      final request = await client.deleteUrl(uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json;charset=utf-8');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      request.headers.set(HttpHeaders.userAgentHeader, 'LZakup Android app');
      final response = await request.close().timeout(const Duration(seconds: 30));
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        String? message;
        try {
          final decoded = jsonDecode(body);
          if (decoded is Map && decoded['errors'] is List && (decoded['errors'] as List).isNotEmpty) {
            message = ((decoded['errors'] as List).first as Map)['error']?.toString();
          }
        } catch (_) {}
        throw MoySkladApiException(
          message ?? 'Не удалось удалить позицию инвентаризации (HTTP ${response.statusCode}).',
          statusCode: response.statusCode,
        );
      }
    } on TimeoutException {
      throw const MoySkladApiException('Истекло время ожидания при удалении позиции.');
    } on SocketException {
      throw const MoySkladApiException('Нет соединения с МойСклад при удалении позиции.');
    } finally {
      client.close(force: true);
    }
  }

}
