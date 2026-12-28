import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';
import 'moysklad_catalog_cache.dart';

part 'moysklad_api_client_access_mixin.dart';
part 'moysklad_production_documents_mixin.dart';
part 'moysklad_warehouse_documents_mixin.dart';
part 'moysklad_inventory_mixin.dart';
part 'moysklad_orders_mixin.dart';

class MoySkladSecureStorageException implements Exception {
  const MoySkladSecureStorageException(this.message);

  final String message;

  @override
  String toString() => message;
}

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

typedef MoySkladTokenReader = Future<String?> Function();

typedef MoySkladRequestTransport = Future<MoySkladTransportResponse> Function({
  required String method,
  required Uri uri,
  required Map<String, String> headers,
  String? body,
  required Duration connectionTimeout,
  required Duration requestTimeout,
});

class MoySkladTransportResponse {
  const MoySkladTransportResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final Map<String, String> headers;
  final String body;

  String? header(String name) {
    final key = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == key) return entry.value;
    }
    return null;
  }
}

class MoySkladApiClient
    with
        MoySkladApiClientAccessMixin,
        MoySkladProductionDocumentsMixin,
        MoySkladWarehouseDocumentsMixin,
        MoySkladInventoryMixin,
        MoySkladOrdersMixin {
  MoySkladApiClient({
    FlutterSecureStorage? secureStorage,
    this._tokenReader,
    this._transport,
    DatabaseHelper? databaseHelper,
  }) : _secureStorage =
           secureStorage ??
           const FlutterSecureStorage(
             aOptions: AndroidOptions(
               migrateOnAlgorithmChange: true,
               resetOnError: true,
             ),
           ),
       _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
       _catalogCache = MoySkladCatalogCache(
         databaseHelper: databaseHelper ?? DatabaseHelper.instance,
       );

  static const _tokenKey = 'moysklad_access_token';
  static const _baseUrl = 'https://api.moysklad.ru/api/remap/1.2';
  final FlutterSecureStorage _secureStorage;
  final MoySkladTokenReader? _tokenReader;
  final MoySkladRequestTransport? _transport;
  final DatabaseHelper _databaseHelper;
  final MoySkladCatalogCache _catalogCache;

  Future<String?> _readAccessToken() async {
    try {
      return await (_tokenReader?.call() ??
          _secureStorage.read(key: _tokenKey));
    } on PlatformException {
      throw const MoySkladSecureStorageException(
        'Не удалось расшифровать сохранённый токен МойСклад. Восстановление защищённого хранилища включено; введи токен заново. Локальные производственные записи не затронуты.',
      );
    }
  }

  Future<MoySkladTransportResponse> _sendWithIo({
    required String method,
    required Uri uri,
    required Map<String, String> headers,
    String? body,
    required Duration connectionTimeout,
    required Duration requestTimeout,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = connectionTimeout
      ..autoUncompress = true;
    try {
      final request = await client.openUrl(method, uri);
      for (final entry in headers.entries) {
        request.headers.set(entry.key, entry.value);
      }
      if (body != null) request.write(body);
      final response = await request.close().timeout(requestTimeout);
      final responseBody = await utf8.decoder
          .bind(response)
          .join()
          .timeout(requestTimeout);
      final responseHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        responseHeaders[name] = values.join(',');
      });
      return MoySkladTransportResponse(
        statusCode: response.statusCode,
        headers: responseHeaders,
        body: responseBody,
      );
    } finally {
      client.close(force: true);
    }
  }

  // Pace request starts globally to respect MoySklad's shared rate limit,
  // but do not serialize network responses. A slow request in one sync scope
  // must not hold the other scope behind a global future.
  static Future<void> _requestTail = Future<void>.value();
  static DateTime? _lastRequestStartedAt;
  static const _minimumRequestInterval = Duration(milliseconds: 350);

  static Future<void> _reserveRequestSlot() {
    final completer = Completer<void>();
    _requestTail = _requestTail.then((_) async {
      final lastStartedAt = _lastRequestStartedAt;
      if (lastStartedAt != null) {
        final remaining =
            _minimumRequestInterval - DateTime.now().difference(lastStartedAt);
        if (remaining > Duration.zero) {
          await Future<void>.delayed(remaining);
        }
      }
      _lastRequestStartedAt = DateTime.now();
      completer.complete();
    });
    return completer.future;
  }

  final Map<String, Future<void>> _catalogRefreshes = <String, Future<void>>{};

  Future<bool> get isConfigured async =>
      (await _readAccessToken())?.trim().isNotEmpty ?? false;

  Future<void> saveToken(String token) async {
    final normalized = token.trim();
    try {
      if (normalized.isEmpty) {
        await _secureStorage.delete(key: _tokenKey);
      } else {
        await _secureStorage.write(key: _tokenKey, value: normalized);
      }
    } on PlatformException {
      throw const MoySkladSecureStorageException(
        'Не удалось сохранить токен в защищённом хранилище Android. Повтори попытку; локальные производственные записи не затрагиваются.',
      );
    }
  }

  Future<void> clearToken() async {
    try {
      await _secureStorage.delete(key: _tokenKey);
    } on PlatformException {
      throw const MoySkladSecureStorageException(
        'Не удалось удалить токен из защищённого хранилища Android.',
      );
    }
  }

  static const _defaultOrganizationIdKey = 'moysklad_default_organization_id';
  static const _defaultOrganizationNameKey =
      'moysklad_default_organization_name';

  Future<Map<String, String>> getDefaultOrganizationSetting() async {
    final db = await _databaseHelper.database;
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
    final db = await _databaseHelper.database;
    await db.insert('app_settings', {
      'setting_key': _defaultOrganizationIdKey,
      'setting_value': id.trim(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await db.insert('app_settings', {
      'setting_key': _defaultOrganizationNameKey,
      'setting_value': name.trim(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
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

  @override
  Future<Map<String, dynamic>> _request(
    String path, {
    String method = 'GET',
    dynamic requestBody,
  }) async {
    for (var attempt = 0; ; attempt++) {
      // Reserve only the request start. The HTTP call runs outside the global
      // scheduler, so another queue can progress while this response is slow.
      await _reserveRequestSlot();
      try {
        return await _performRequest(
          path,
          method: method,
          requestBody: requestBody,
        );
      } on MoySkladApiException catch (error) {
        // Never replay a mutation automatically. Even a rate-limit response
        // must not cause a second create/update request from this client.
        // Read-only requests may be retried because they cannot create duplicates.
        final canRetry =
            method == 'GET' &&
            (error.statusCode == 429 ||
                error.statusCode == 502 ||
                error.statusCode == 503 ||
                error.statusCode == 504);
        if (!canRetry || attempt >= 3) rethrow;
        // Gateway failures are usually short-lived proxy/service incidents.
        // Retry read-only requests with a short bounded delay; never replay
        // POST/PUT/DELETE because the remote side may have applied a mutation.
        final seconds =
            error.retryAfterSeconds ??
            (error.statusCode == 502 || error.statusCode == 504
                ? 1
                : (1 << attempt));
        await Future<void>.delayed(
          Duration(seconds: seconds.clamp(1, 60).toInt()),
        );
      }
    }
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
      final db = await _databaseHelper.database;
      await db.insert('moysklad_api_logs', {
        'created_at': DateTime.now().toIso8601String(),
        'method': method,
        'path': path,
        'status_code': statusCode,
        'request_body': requestBody == null
            ? null
            : '[скрыто, ${requestBody.length} символов]',
        'response_body': responseBody == null
            ? null
            : _diagnosticPreview(responseBody, limit: 2000),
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
    dynamic requestBody,
  }) async {
    final token = (await _readAccessToken())?.trim();
    if (token == null || token.isEmpty) {
      const message = 'Сначала укажи токен МойСклад в настройках.';
      await _writeDiagnosticLog(method: method, path: path, error: message);
      throw const MoySkladApiException(message);
    }
    final requestPreview = requestBody == null
        ? null
        : _diagnosticPreview(jsonEncode(requestBody), limit: 4000);

    var responseLogged = false;
    try {
      final headers = <String, String>{
        HttpHeaders.authorizationHeader: 'Bearer $token',
        HttpHeaders.acceptHeader: 'application/json;charset=utf-8',
        HttpHeaders.acceptEncodingHeader: 'gzip',
        HttpHeaders.userAgentHeader: 'Confectioner Workplace Android app',
      };
      // MoySklad validates Content-Type on body-less write actions too.
      if (requestBody != null || method != 'GET') {
        headers[HttpHeaders.contentTypeHeader] =
            'application/json;charset=utf-8';
      }
      final transport = _transport ?? _sendWithIo;
      final response = await transport(
        method: method,
        uri: Uri.parse('$_baseUrl$path'),
        headers: headers,
        body: requestBody == null ? null : jsonEncode(requestBody),
        connectionTimeout: const Duration(seconds: 20),
        requestTimeout: const Duration(seconds: 30),
      );
      final body = response.body;
      final responseIsError =
          response.statusCode < 200 || response.statusCode >= 300;
      await _writeDiagnosticLog(
        method: method,
        path: path,
        statusCode: response.statusCode,
        requestBody: requestPreview,
        responseBody: responseIsError
            ? _diagnosticPreview(body, limit: 2000)
            : null,
      );
      // Successful payloads are not persisted. If a successful HTTP response
      // contains malformed data, the catch below records the parsing error.
      responseLogged = responseIsError;
      final responseContentType =
          response.header('content-type')?.split(';').first ?? 'не указан';
      final responsePreview = body.replaceAll(RegExp(r'\s+'), ' ').trim();
      dynamic decoded;
      if (body.isNotEmpty) {
        try {
          decoded = jsonDecode(body);
        } on FormatException {
          final preview = responsePreview.length > 240
              ? '${responsePreview.substring(0, 240)}…'
              : responsePreview;
          final isGatewayFailure =
              response.statusCode == 502 ||
              response.statusCode == 503 ||
              response.statusCode == 504;
          throw MoySkladApiException(
            isGatewayFailure
                ? 'МойСклад временно недоступен: шлюз вернул HTTP ${response.statusCode} '
                      'для запроса $method $path (Content-Type: $responseContentType). '
                      'Повторите попытку позже.'
                : 'МойСклад вернул невалидный JSON для запроса $method $path '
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
            ? (decoded['errors'] is List &&
                      (decoded['errors'] as List).isNotEmpty
                  ? ((decoded['errors'] as List).first as Map)['error']
                        ?.toString()
                  : decoded['message']?.toString())
            : null;
        throw MoySkladApiException(
          message ??
              switch (response.statusCode) {
                401 => 'Токен МойСклад недействителен.',
                403 => 'У токена нет прав для этой операции.',
                404 => 'Документ или позиция не найдены в МойСклад.',
                429 => 'МойСклад ограничил частоту запросов. Попробуй позже.',
                _ => 'Ошибка API МойСклад (HTTP ${response.statusCode}).',
              },
          statusCode: response.statusCode,
          // MoySklad's X-Lognex-Retry-After is milliseconds, while the
          // standard Retry-After header is seconds. Do not interpret both
          // units as seconds or a 429 can stall the entire serialized queue.
          retryAfterSeconds: () {
            final moySkladMilliseconds = int.tryParse(
              response.header('X-Lognex-Retry-After') ?? '',
            );
            if (moySkladMilliseconds != null) {
              return ((moySkladMilliseconds + 999) ~/ 1000)
                  .clamp(1, 60)
                  .toInt();
            }
            return int.tryParse(response.header('Retry-After') ?? '');
          }(),
        );
      }
      // MoySklad DELETE endpoints may return HTTP 200 with an empty body
      // or the JSON literal null. Both mean the deletion succeeded; callers
      // use the empty map as the normalized no-content response.
      if (method == 'DELETE' && (body.isEmpty || decoded == null)) {
        return <String, dynamic>{};
      }
      if (body.isEmpty &&
          (response.statusCode == HttpStatus.noContent ||
              response.statusCode == HttpStatus.resetContent)) {
        return <String, dynamic>{};
      }

      // Collection POST normally returns an array. Also normalize a single
      // object response for one-element collections to keep the transport
      // boundary tolerant of legacy/proxy responses.
      if (method == 'POST' &&
          (path == '/entity/processing' || path == '/entity/loss') &&
          (decoded is List || decoded is Map<String, dynamic>)) {
        final rows = decoded is List ? decoded : [decoded];
        return <String, dynamic>{
          'rows': rows
              .map(
                (row) => row is Map
                    ? Map<String, dynamic>.from(row)
                    : <String, dynamic>{
                        'errors': [
                          {'error': 'Некорректный элемент ответа МойСклад.'},
                        ],
                      },
              )
              .toList(),
        };
      }

      // Current stock-by-store and stock-by-slot reports return a JSON array
      // directly, unlike entity list endpoints that wrap records in "rows".
      // Normalize only these known report endpoints to the common rows shape.
      if (decoded is List &&
          (path.startsWith('/report/stock/bystore/current') ||
              path.startsWith('/report/stock/byslot/current') ||
              path.startsWith('/context/companysettings/pricetype'))) {
        if (path.startsWith('/report/stock/bystore/current') &&
            decoded.any((row) => row is! Map)) {
          throw const MoySkladApiException('Invalid stock report row');
        }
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
      const message =
          'Не удалось установить соединение с API МойСклад. Сервис или сеть временно недоступны.';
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
    }
  }

  Future<void> _saveCatalogCache(String path, Object value) =>
      _catalogCache.save(path, value);

  Future<Object?> _readCatalogCache(String path) => _catalogCache.read(path);

  Future<void> _refreshCachedMap(String path) {
    return _runCatalogRefresh('map:$path', () async {
      try {
        await _getCachedMap(path);
      } catch (_) {
        // Keep the stale local snapshot when the background refresh fails.
      }
    });
  }

  Future<void> _runCatalogRefresh(String key, Future<void> Function() refresh) {
    final active = _catalogRefreshes[key];
    if (active != null) return active;
    late final Future<void> task;
    task = refresh().whenComplete(() {
      if (identical(_catalogRefreshes[key], task)) {
        _catalogRefreshes.remove(key);
      }
    });
    _catalogRefreshes[key] = task;
    return task;
  }

  Future<Map<String, dynamic>> _getCachedMap(
    String path, {
    bool cacheFirst = false,
  }) async {
    if (cacheFirst) {
      final cached = await _readCatalogCache(path);
      if (cached is Map) {
        unawaited(_refreshCachedMap(path));
        return Map<String, dynamic>.from(cached);
      }
    }
    try {
      final response = await _request(path);
      try {
        await _saveCatalogCache(path, response);
      } catch (_) {
        // A cache write failure must not discard a fresh API response.
      }
      return response;
    } catch (_) {
      final cached = await _readCatalogCache(path);
      if (cached is Map) return Map<String, dynamic>.from(cached);
      rethrow;
    }
  }

  Future<void> _refreshCatalogRows(String path, int pageSize) {
    return _runCatalogRefresh('rows:$path:$pageSize', () async {
      try {
        await _getRows(path, pageSize: pageSize, cacheOffline: true);
      } catch (_) {
        // Keep the stale local snapshot when the background refresh fails.
      }
    });
  }

  @override
  Future<List<Map<String, dynamic>>> _getRows(
    String path, {
    int pageSize = 100,
    bool cacheOffline = false,
    bool cacheFirst = false,
  }) async {
    if (cacheFirst && cacheOffline) {
      final cached = await _readCatalogCache(path);
      if (cached is List) {
        unawaited(_refreshCatalogRows(path, pageSize));
        return cached
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .toList();
      }
    }
    try {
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
      if (cacheOffline) {
        try {
          await _saveCatalogCache(path, rows);
        } catch (_) {
          // Keep fresh catalog data usable even if local cache storage fails.
        }
      }
      return rows;
    } catch (_) {
      if (!cacheOffline) rethrow;
      final cached = await _readCatalogCache(path);
      if (cached is List) {
        return cached
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .toList();
      }
      rethrow;
    }
  }

  /// Reads processing plans. When search is provided, MoySklad performs
  /// contextual server-side search instead of downloading the full catalog.
  Future<List<Map<String, dynamic>>> getProcessingPlans({
    String? search,
    bool cacheFirst = false,
  }) async {
    final normalizedSearch = search?.trim() ?? '';
    if (normalizedSearch.isEmpty) {
      return _getRows(
        '/entity/processingplan?order=name',
        cacheOffline: true,
        cacheFirst: cacheFirst,
      );
    }
    if (cacheFirst) {
      const fullCatalogPath = '/entity/processingplan?order=name';
      final cachedCatalog = await _readCatalogCache(fullCatalogPath);
      if (cachedCatalog is List) {
        unawaited(_refreshCatalogRows(fullCatalogPath, 1000));
        final allPlans = cachedCatalog
            .whereType<Map>()
            .map((plan) => Map<String, dynamic>.from(plan))
            .toList();
        final needle = normalizedSearch.toLowerCase();
        return allPlans
            .where(
              (plan) =>
                  [
                    plan['name'],
                    plan['code'],
                    plan['article'],
                    plan['description'],
                  ].any(
                    (value) =>
                        value?.toString().toLowerCase().contains(needle) ==
                        true,
                  ),
            )
            .toList();
      }
    }
    final query = Uri.encodeQueryComponent(normalizedSearch);
    try {
      return await _getRows(
        '/entity/processingplan?search=$query&order=name',
        cacheOffline: true,
        cacheFirst: cacheFirst,
      );
    } catch (_) {
      // If this exact query was never cached, search the last full local
      // catalog instead of making saved tech cards disappear offline.
      final cachedCatalog = await _readCatalogCache(
        '/entity/processingplan?order=name',
      );
      if (cachedCatalog is! List) rethrow;
      final allPlans = cachedCatalog
          .whereType<Map>()
          .map((plan) => Map<String, dynamic>.from(plan))
          .toList();
      final needle = normalizedSearch.toLowerCase();
      return allPlans
          .where(
            (plan) =>
                [
                  plan['name'],
                  plan['code'],
                  plan['article'],
                  plan['description'],
                ].any(
                  (value) =>
                      value?.toString().toLowerCase().contains(needle) == true,
                ),
          )
          .toList();
    }
  }

  Future<Map<String, dynamic>> getProcessingPlan(
    String planId, {
    bool cacheFirst = false,
  }) => _getCachedMap('/entity/processingplan/$planId', cacheFirst: cacheFirst);

  Future<List<Map<String, dynamic>>> getUnitsOfMeasure() =>
      _getRows('/entity/uom?order=name', cacheOffline: true);

  Future<Map<String, dynamic>> getUnitOfMeasure(String unitId) =>
      _getCachedMap('/entity/uom/$unitId');

  Future<List<Map<String, dynamic>>> getProcessingPlanProducts(
    String planId, {
    bool cacheFirst = false,
  }) => _getRows(
    '/entity/processingplan/$planId/products?expand=assortment,assortment.uom',
    cacheOffline: true,
    cacheFirst: cacheFirst,
  );

  Future<List<Map<String, dynamic>>> getProcessingPlanMaterials(
    String planId, {
    bool cacheFirst = false,
  }) => _getRows(
    '/entity/processingplan/$planId/materials?expand=assortment,assortment.uom',
    cacheOffline: true,
    cacheFirst: cacheFirst,
  );

  Future<List<Map<String, dynamic>>> getStores({bool cacheFirst = false}) =>
      _getRows(
        '/entity/store?order=name',
        cacheOffline: true,
        cacheFirst: cacheFirst,
      );

  /// Verifies the saved token with a lightweight request, without loading
  /// production documents or inventory records.
  Future<void> checkConnection() async {
    await _request('/entity/organization?limit=1');
  }

  Future<List<Map<String, dynamic>>> getOrganizations({
    bool cacheFirst = false,
  }) => _getRows(
    '/entity/organization?order=name',
    cacheOffline: true,
    cacheFirst: cacheFirst,
  );

  Future<List<Map<String, dynamic>>> getCounterparties() =>
      _getRows('/entity/counterparty?order=name', cacheOffline: true);

  Future<List<Map<String, dynamic>>> getPriceTypes() =>
      _getRows('/context/companysettings/pricetype', cacheOffline: true);

  /// Read-only slot data used by the initial placement workflow.
  Future<List<Map<String, dynamic>>> getStoreZones(String storeId) =>
      _getRows('/entity/store/$storeId/zones', cacheOffline: true);

  Future<List<Map<String, dynamic>>> getStoreSlots(String storeId) =>
      _getRows('/entity/store/$storeId/slots', cacheOffline: true);

  /// The current stock report is a complete array, not a paginated entity
  /// collection. Expose null while the server is recalculating a balance.
  Future<List<Map<String, dynamic>>> getStockByStoreCurrent(
    String storeId,
  ) async {
    final path =
        '/report/stock/bystore/current?stockType=stock'
        '&withRecalculate=true&include=zeroLines'
        '&filter=storeId=$storeId';
    final response = await _request(path);
    final rawRows = response['rows'];
    if (rawRows is! List) {
      throw const MoySkladApiException('Invalid current stock report');
    }
    final rows = <Map<String, dynamic>>[];
    final seen = <(String, String)>{};
    for (final raw in rawRows) {
      if (raw is! Map) {
        throw const MoySkladApiException('Invalid stock report row');
      }
      final row = Map<String, dynamic>.from(raw);
      final product = row['assortmentId'];
      final store = row['storeId'];
      final value = row['stock'];
      if (product is! String ||
          product.isEmpty ||
          store is! String ||
          store.isEmpty ||
          store != storeId ||
          !row.containsKey('stock') ||
          (value != null && (value is! num || !value.isFinite)) ||
          !seen.add((product, store))) {
        throw const MoySkladApiException('Invalid or incomplete stock report');
      }
      rows.add(row);
    }
    return rows;
  }

  Future<List<Map<String, dynamic>>> getStockBySlotCurrent(String storeId) =>
      _getRows(
        '/report/stock/byslot/current?stockType=stock&filter=storeId=$storeId',
        pageSize: 1000,
      );

  /// Goods from MoySklad with their product-folder relation for local filtering.
  Future<List<Map<String, dynamic>>> getProductCatalog() => _getRows(
    '/entity/product?expand=uom,productFolder',
    pageSize: 1000,
    cacheOffline: true,
  );

  /// Unit dictionary used to resolve product UOM metadata when expand is incomplete.
  Future<List<Map<String, dynamic>>> getUnitsOfMeasureCatalog() =>
      _getRows('/entity/uom?order=name', pageSize: 1000, cacheOffline: true);

  /// Product groups (folders) from MoySklad.
  Future<List<Map<String, dynamic>>> getProductFolders() => _getRows(
    '/entity/productfolder?order=name&expand=parentFolder',
    pageSize: 1000,
    cacheOffline: true,
  );

  Future<List<Map<String, dynamic>>> getAssortmentCatalog({
    bool cacheFirst = false,
  }) => _getRows(
    '/entity/assortment?expand=uom',
    pageSize: 1000,
    cacheOffline: true,
    cacheFirst: cacheFirst,
  );

  /// Current stock balance split by warehouse, including negative balances.
  Future<List<Map<String, dynamic>>> getStockByStore() =>
      _getRows('/report/stock/bystore');

  Future<List<Map<String, dynamic>>> searchAssortment(
    String search, {
    bool cacheFirst = false,
  }) async {
    final normalizedSearch = search.trim();
    const fullCatalogPath = '/entity/assortment?expand=uom';
    if (cacheFirst) {
      final cachedCatalog = await _readCatalogCache(fullCatalogPath);
      if (cachedCatalog is List) {
        unawaited(_refreshCatalogRows(fullCatalogPath, 1000));
        final allProducts = cachedCatalog
            .whereType<Map>()
            .map((product) => Map<String, dynamic>.from(product))
            .toList();
        final needle = normalizedSearch.toLowerCase();
        return allProducts
            .where(
              (product) =>
                  [
                    product['name'],
                    product['code'],
                    product['article'],
                    product['description'],
                  ].any(
                    (value) =>
                        value?.toString().toLowerCase().contains(needle) ==
                        true,
                  ),
            )
            .toList();
      }
    }
    final query = Uri.encodeQueryComponent(normalizedSearch);
    try {
      return await _getRows(
        '/entity/assortment?search=$query&expand=uom',
        cacheOffline: true,
      );
    } catch (_) {
      final cachedCatalog = await _readCatalogCache(
        '/entity/assortment?expand=uom',
      );
      if (cachedCatalog is! List) rethrow;
      final allProducts = cachedCatalog
          .whereType<Map>()
          .map((product) => Map<String, dynamic>.from(product))
          .toList();
      final needle = normalizedSearch.toLowerCase();
      return allProducts
          .where(
            (product) =>
                [
                  product['name'],
                  product['code'],
                  product['article'],
                  product['description'],
                ].any(
                  (value) =>
                      value?.toString().toLowerCase().contains(needle) == true,
                ),
          )
          .toList();
    }
  }

  Future<Map<String, dynamic>> getAssortment(
    String assortmentId, {
    bool cacheFirst = false,
  }) => _getCachedMap(
    '/entity/assortment/$assortmentId?expand=uom',
    cacheFirst: cacheFirst,
  );
}
