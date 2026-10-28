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
      if (requestBody != null) {
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json;charset=utf-8');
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
      if (body.isEmpty && (response.statusCode == HttpStatus.noContent || response.statusCode == HttpStatus.resetContent)) {
        return <String, dynamic>{};
      }

      // Current stock-by-store and stock-by-slot reports return a JSON array
      // directly, unlike entity list endpoints that wrap records in "rows".
      // Normalize only these known report endpoints to the common rows shape.
      if (decoded is List &&
          (path.startsWith('/report/stock/bystore/current') ||
              path.startsWith('/report/stock/byslot/current'))) {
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

  /// Enter documents can use the same compound number format as losses
  /// (for example 00139-00005), so continue the format already in use.
  /// Enter documents can use the same compound number format as losses
  /// (for example 00139-00005), so continue the format already in use.
  Future<String> getNextEnterNumber() async {
    final rows = await _getRecentRows('/entity/enter?order=moment,desc');
    if (rows.isEmpty) return '00001-001';

    final name = rows.first['name']?.toString().trim() ?? '';
    final splitMatch = RegExp(r'^(\d+)-(\d+)$').firstMatch(name);
    if (splitMatch != null) {
      final prefix = splitMatch.group(1)!;
      final suffix = splitMatch.group(2)!;
      final suffixNumber = int.tryParse(suffix);
      if (suffixNumber == null) {
        throw MoySkladApiException(
          'Не удалось прочитать номер последнего приходного документа: "$name".',
        );
      }
      final next = suffixNumber + 1;
      return '$prefix-${next.toString().padLeft(suffix.length, '0')}';
    }

    final numberMatch = RegExp(r'^(\d+)$').firstMatch(name);
    if (numberMatch != null) return '${numberMatch.group(1)!}-001';

    throw MoySkladApiException(
      'Не удалось определить следующий номер приходного документа: последний '
      'документ имеет номер "$name". Номер не изменён, чтобы избежать ошибки.',
    );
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

  Future<List<Map<String, dynamic>>> getOrganizations() =>
      _getRows('/entity/organization?order=name');

  /// Read-only slot data used by the initial placement workflow.
  Future<List<Map<String, dynamic>>> getStoreZones(String storeId) =>
      _getRows('/entity/store/$storeId/zones');

  Future<List<Map<String, dynamic>>> getStoreSlots(String storeId) =>
      _getRows('/entity/store/$storeId/slots');

  Future<List<Map<String, dynamic>>> getStockByStoreCurrent(String storeId) =>
      _getRows('/report/stock/bystore/current?stockType=stock&filter=storeId=$storeId', pageSize: 1000);

  Future<List<Map<String, dynamic>>> getStockBySlotCurrent(String storeId) =>
      _getRows('/report/stock/byslot/current?stockType=stock&filter=storeId=$storeId', pageSize: 1000);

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

  Future<Map<String, dynamic>> createProcessing(
    Map<String, dynamic> payload,
  ) =>
      _request('/entity/processing', method: 'POST', requestBody: payload);

  Future<Map<String, dynamic>> updateProcessing({
    required String documentId,
    required Map<String, dynamic> payload,
  }) =>
      _request('/entity/processing/$documentId', method: 'PUT', requestBody: payload);

  Future<Map<String, dynamic>> getLoss(String documentId) =>
      _request('/entity/loss/$documentId');

  Future<Map<String, dynamic>> createLoss(Map<String, dynamic> payload) =>
      _request('/entity/loss', method: 'POST', requestBody: payload);

  Future<Map<String, dynamic>> updateLoss({
    required String documentId,
    required Map<String, dynamic> payload,
  }) =>
      _request('/entity/loss/$documentId', method: 'PUT', requestBody: payload);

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

  Future<List<Map<String, dynamic>>> getInventories() async {
    const pageSize = 100;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final response = await _request(
        '/entity/inventory?limit=$pageSize&offset=$offset&order=moment,desc&expand=store',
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

  Future<List<Map<String, dynamic>>> getInventoryPositions(String inventoryId) async {
    const pageSize = 100;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final response = await _request(
        '/entity/inventory/$inventoryId/positions?limit=$pageSize&offset=$offset&expand=assortment,assortment.uom,uom',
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
    if (splitMatch != null) {
      final prefix = splitMatch.group(1)!;
      final suffix = splitMatch.group(2)!;
      final suffixNumber = int.tryParse(suffix);
      if (suffixNumber == null) {
        throw MoySkladApiException(
          'Не удалось прочитать номер последнего приходного документа: "$name".',
        );
      }
      return '$prefix-${(suffixNumber + 1).toString().padLeft(suffix.length, '0')}';
    }

    final numberMatch = RegExp(r'^(\\d+)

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

  Future<List<Map<String, dynamic>>> getOrganizations() =>
      _getRows('/entity/organization?order=name');

  /// Read-only slot data used by the initial placement workflow.
  Future<List<Map<String, dynamic>>> getStoreZones(String storeId) =>
      _getRows('/entity/store/$storeId/zones');

  Future<List<Map<String, dynamic>>> getStoreSlots(String storeId) =>
      _getRows('/entity/store/$storeId/slots');

  Future<List<Map<String, dynamic>>> getStockByStoreCurrent(String storeId) =>
      _getRows('/report/stock/bystore/current?stockType=stock&filter=storeId=$storeId', pageSize: 1000);

  Future<List<Map<String, dynamic>>> getStockBySlotCurrent(String storeId) =>
      _getRows('/report/stock/byslot/current?stockType=stock&filter=storeId=$storeId', pageSize: 1000);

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

  Future<Map<String, dynamic>> createProcessing(
    Map<String, dynamic> payload,
  ) =>
      _request('/entity/processing', method: 'POST', requestBody: payload);

  Future<Map<String, dynamic>> updateProcessing({
    required String documentId,
    required Map<String, dynamic> payload,
  }) =>
      _request('/entity/processing/$documentId', method: 'PUT', requestBody: payload);

  Future<Map<String, dynamic>> getLoss(String documentId) =>
      _request('/entity/loss/$documentId');

  Future<Map<String, dynamic>> createLoss(Map<String, dynamic> payload) =>
      _request('/entity/loss', method: 'POST', requestBody: payload);

  Future<Map<String, dynamic>> updateLoss({
    required String documentId,
    required Map<String, dynamic> payload,
  }) =>
      _request('/entity/loss/$documentId', method: 'PUT', requestBody: payload);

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

  Future<List<Map<String, dynamic>>> getInventories() async {
    const pageSize = 100;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final response = await _request(
        '/entity/inventory?limit=$pageSize&offset=$offset&order=moment,desc&expand=store',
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

  Future<List<Map<String, dynamic>>> getInventoryPositions(String inventoryId) async {
    const pageSize = 100;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final response = await _request(
        '/entity/inventory/$inventoryId/positions?limit=$pageSize&offset=$offset&expand=assortment,assortment.uom,uom',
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
    if (numberMatch != null) {
      return '${numberMatch.group(1)!}-001';
    }

    throw MoySkladApiException(
      'Не удалось определить следующий номер приходного документа: последний '
      'документ имеет номер "$name". Номер не изменён, чтобы избежать ошибки.',
    );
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

  Future<List<Map<String, dynamic>>> getOrganizations() =>
      _getRows('/entity/organization?order=name');

  /// Read-only slot data used by the initial placement workflow.
  Future<List<Map<String, dynamic>>> getStoreZones(String storeId) =>
      _getRows('/entity/store/$storeId/zones');

  Future<List<Map<String, dynamic>>> getStoreSlots(String storeId) =>
      _getRows('/entity/store/$storeId/slots');

  Future<List<Map<String, dynamic>>> getStockByStoreCurrent(String storeId) =>
      _getRows('/report/stock/bystore/current?stockType=stock&filter=storeId=$storeId', pageSize: 1000);

  Future<List<Map<String, dynamic>>> getStockBySlotCurrent(String storeId) =>
      _getRows('/report/stock/byslot/current?stockType=stock&filter=storeId=$storeId', pageSize: 1000);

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

  Future<Map<String, dynamic>> createProcessing(
    Map<String, dynamic> payload,
  ) =>
      _request('/entity/processing', method: 'POST', requestBody: payload);

  Future<Map<String, dynamic>> updateProcessing({
    required String documentId,
    required Map<String, dynamic> payload,
  }) =>
      _request('/entity/processing/$documentId', method: 'PUT', requestBody: payload);

  Future<Map<String, dynamic>> getLoss(String documentId) =>
      _request('/entity/loss/$documentId');

  Future<Map<String, dynamic>> createLoss(Map<String, dynamic> payload) =>
      _request('/entity/loss', method: 'POST', requestBody: payload);

  Future<Map<String, dynamic>> updateLoss({
    required String documentId,
    required Map<String, dynamic> payload,
  }) =>
      _request('/entity/loss/$documentId', method: 'PUT', requestBody: payload);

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

  Future<List<Map<String, dynamic>>> getInventories() async {
    const pageSize = 100;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final response = await _request(
        '/entity/inventory?limit=$pageSize&offset=$offset&order=moment,desc&expand=store',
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

  Future<List<Map<String, dynamic>>> getInventoryPositions(String inventoryId) async {
    const pageSize = 100;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final response = await _request(
        '/entity/inventory/$inventoryId/positions?limit=$pageSize&offset=$offset&expand=assortment,assortment.uom,uom',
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
