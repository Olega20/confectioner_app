import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';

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

class MoySkladApiClient {
  MoySkladApiClient({
    FlutterSecureStorage? secureStorage,
    this._tokenReader,
    this._transport,
    DatabaseHelper? databaseHelper,
  })  : _secureStorage = secureStorage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(
                encryptedSharedPreferences: true,
                migrateOnAlgorithmChange: true,
                resetOnError: true,
              ),
            ),
        _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  static const _tokenKey = 'moysklad_access_token';
  static const _baseUrl = 'https://api.moysklad.ru/api/remap/1.2';
  final FlutterSecureStorage _secureStorage;
  final MoySkladTokenReader? _tokenReader;
  final MoySkladRequestTransport? _transport;
  final DatabaseHelper _databaseHelper;

  Future<String?> _readAccessToken() async {
    try {
      return await (_tokenReader?.call() ?? _secureStorage.read(key: _tokenKey));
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
      final responseBody = await utf8.decoder.bind(response).join().timeout(requestTimeout);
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
        final remaining = _minimumRequestInterval -
            DateTime.now().difference(lastStartedAt);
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
  static const _defaultOrganizationNameKey = 'moysklad_default_organization_name';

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
        final canRetry = method == 'GET' &&
            (error.statusCode == 429 || error.statusCode == 503);
        if (!canRetry || attempt >= 3) rethrow;
        final seconds = error.retryAfterSeconds ?? (1 << attempt);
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
        headers[HttpHeaders.contentTypeHeader] = 'application/json;charset=utf-8';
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
            return int.tryParse(
              response.header('Retry-After') ?? '',
            );
          }(),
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

      // Collection POST normally returns an array. Also normalize a single
      // object response for one-element collections to keep the transport
      // boundary tolerant of legacy/proxy responses.
      if (method == 'POST' &&
          (path == '/entity/processing' || path == '/entity/loss') &&
          (decoded is List || decoded is Map<String, dynamic>)) {
        final rows = decoded is List ? decoded : [decoded];
        return <String, dynamic>{
          'rows': rows
              .map((row) => row is Map
                  ? Map<String, dynamic>.from(row)
                  : <String, dynamic>{
                      'errors': [
                        {'error': 'Некорректный элемент ответа МойСклад.'}
                      ]
                    })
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
      const message = 'Не удалось установить соединение с API МойСклад. Сервис или сеть временно недоступны.';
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

  String _catalogCacheKey(String path) =>
      'moysklad_catalog_cache_${base64Url.encode(utf8.encode(path))}';

  String _catalogCacheChunkKey(String path, int index) =>
      '${_catalogCacheKey(path)}.chunk.$index';

  static const _catalogCacheMaxEntries = 100;
  static const _catalogCacheMaxBytes = 10 * 1024 * 1024;
  // Keep each SQLite value well below Android CursorWindow's per-row limit.
  static const _catalogCacheChunkMaxBytes = 256 * 1024;
  static const _catalogCacheReadChunkCharacters = 128 * 1024;

  List<List<dynamic>> _splitCatalogRowsIntoCacheChunks(List<dynamic> rows) {
    final chunks = <List<dynamic>>[];
    var current = <dynamic>[];
    var currentBytes = 2; // JSON array brackets.
    for (final row in rows) {
      final rowBytes = utf8.encode(jsonEncode(row)).length;
      if (rowBytes > _catalogCacheChunkMaxBytes) {
        throw StateError('A single MoySklad catalog row exceeds the local cache chunk limit.');
      }
      final nextBytes = currentBytes + rowBytes + (current.isEmpty ? 0 : 1);
      if (current.isNotEmpty && nextBytes > _catalogCacheChunkMaxBytes) {
        chunks.add(current);
        current = <dynamic>[];
        currentBytes = 2;
      }
      current.add(row);
      currentBytes += rowBytes + (current.length == 1 ? 0 : 1);
    }
    if (current.isNotEmpty) chunks.add(current);
    return chunks;
  }

  Future<void> _saveCatalogCache(String path, Object value) async {
    final db = await _databaseHelper.database;
    await db.transaction((txn) async {
      final key = _catalogCacheKey(path);
      await txn.delete(
        'app_settings',
        where: 'setting_key = ? OR setting_key GLOB ?',
        whereArgs: [key, '$key.chunk.*'],
      );

      if (value is List) {
        final chunks = _splitCatalogRowsIntoCacheChunks(value);
        await txn.insert('app_settings', {
          'setting_key': key,
          'setting_value': jsonEncode({
            'cached_at': DateTime.now().toUtc().toIso8601String(),
            'format': 2,
            'data_type': 'list_chunks',
            'chunk_count': chunks.length,
            'item_count': value.length,
          }),
        });
        final batch = txn.batch();
        for (var index = 0; index < chunks.length; index++) {
          batch.insert('app_settings', {
            'setting_key': _catalogCacheChunkKey(path, index),
            'setting_value': jsonEncode(chunks[index]),
          });
        }
        await batch.commit(noResult: true);
      } else {
        await txn.insert(
          'app_settings',
          {
            'setting_key': key,
            'setting_value': jsonEncode({
              'cached_at': DateTime.now().toUtc().toIso8601String(),
              'data': value,
            }),
          },
        );
      }

      // Evict whole catalog snapshots, never individual chunks. The newest
      // snapshot is retained even when it alone exceeds the aggregate budget.
      final rows = await txn.rawQuery(
        "SELECT setting_key, length(CAST(setting_value AS BLOB)) AS value_bytes, "
        "rowid AS cache_rowid FROM app_settings "
        "WHERE setting_key LIKE 'moysklad_catalog_cache_%' "
        "ORDER BY rowid DESC",
      );
      final groups = <String, Map<String, int>>{};
      for (final row in rows) {
        final storedKey = row['setting_key']?.toString();
        if (storedKey == null) continue;
        final chunkMarker = storedKey.lastIndexOf('.chunk.');
        final rootKey = chunkMarker < 0
            ? storedKey
            : storedKey.substring(0, chunkMarker);
        final group = groups.putIfAbsent(
          rootKey,
          () => <String, int>{'bytes': 0, 'newest': 0},
        );
        group['bytes'] = group['bytes']! +
            ((row['value_bytes'] as num?)?.toInt() ?? 0);
        final rowId = (row['cache_rowid'] as num?)?.toInt() ?? 0;
        if (rowId > group['newest']!) group['newest'] = rowId;
      }

      final orderedGroups = groups.entries.toList()
        ..sort((a, b) => b.value['newest']!.compareTo(a.value['newest']!));
      final keepRoots = <String>{};
      var retainedBytes = 0;
      for (final entry in orderedGroups) {
        if (keepRoots.length >= _catalogCacheMaxEntries) break;
        final bytes = entry.value['bytes']!;
        if (keepRoots.isNotEmpty &&
            retainedBytes + bytes > _catalogCacheMaxBytes) {
          continue;
        }
        keepRoots.add(entry.key);
        retainedBytes += bytes;
      }
      for (final entry in orderedGroups) {
        if (keepRoots.contains(entry.key)) continue;
        await txn.delete(
          'app_settings',
          where: 'setting_key = ? OR setting_key GLOB ?',
          whereArgs: [entry.key, '${entry.key}.chunk.*'],
        );
      }
    });
  }

  Future<String?> _readCatalogCacheValue(
    dynamic db,
    String key,
    int characterCount,
  ) async {
    if (characterCount <= _catalogCacheReadChunkCharacters) {
      final rows = await db.query(
        'app_settings',
        columns: ['setting_value'],
        where: 'setting_key = ?',
        whereArgs: [key],
        limit: 1,
      );
      return rows.isEmpty ? null : rows.single['setting_value']?.toString();
    }

    // Legacy catalog snapshots were stored as one large string. Read them
    // through SQLite substr() so old installations can migrate without
    // materializing an oversized value in Android's CursorWindow.
    final buffer = StringBuffer();
    for (var offset = 0; offset < characterCount;
        offset += _catalogCacheReadChunkCharacters) {
      final rows = await db.rawQuery(
        'SELECT substr(setting_value, ?, ?) AS part '
        'FROM app_settings WHERE setting_key = ?',
        [
          offset + 1,
          _catalogCacheReadChunkCharacters,
          key,
        ],
      );
      if (rows.isEmpty) return null;
      buffer.write(rows.single['part']?.toString() ?? '');
    }
    return buffer.toString();
  }

  Future<Object?> _readCatalogCache(String path) async {
    final db = await _databaseHelper.database;
    final key = _catalogCacheKey(path);
    try {
      final lengthRows = await db.rawQuery(
        'SELECT length(setting_value) AS value_length '
        'FROM app_settings WHERE setting_key = ? LIMIT 1',
        [key],
      );
      if (lengthRows.isEmpty) return null;
      final characterCount =
          (lengthRows.single['value_length'] as num?)?.toInt() ?? 0;
      final raw = await _readCatalogCacheValue(db, key, characterCount);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;

      if (decoded['format'] == 2 &&
          decoded['data_type'] == 'list_chunks') {
        final chunkCount = decoded['chunk_count'];
        if (chunkCount is! int || chunkCount < 0) return null;
        final result = <dynamic>[];
        for (var index = 0; index < chunkCount; index++) {
          final chunkRows = await db.query(
            'app_settings',
            columns: ['setting_value'],
            where: 'setting_key = ?',
            whereArgs: [_catalogCacheChunkKey(path, index)],
            limit: 1,
          );
          if (chunkRows.isEmpty) return null;
          final chunk = jsonDecode(
            chunkRows.single['setting_value']?.toString() ?? 'null',
          );
          if (chunk is! List) return null;
          result.addAll(chunk);
        }
        if (decoded['item_count'] is int &&
            result.length != decoded['item_count']) {
          return null;
        }
        return result;
      }

      if (!decoded.containsKey('data')) return null;
      final data = decoded['data'];
      if (data is List) {
        // Migrate old single-row catalog snapshots to bounded chunk rows.
        try {
          await _saveCatalogCache(path, data);
        } catch (_) {
          // A readable legacy snapshot remains usable if migration fails.
        }
      }
      return data;
    } catch (_) {
      // A damaged/oversized cache must never prevent a fresh API request.
      return null;
    }
  }

  Future<void> _refreshCachedMap(String path) {
    return _runCatalogRefresh('map:$path', () async {
      try {
        await _getCachedMap(path);
      } catch (_) {
        // Keep the stale local snapshot when the background refresh fails.
      }
    });
  }

  Future<void> _runCatalogRefresh(
    String key,
    Future<void> Function() refresh,
  ) {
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
        return allPlans.where((plan) => [
              plan['name'],
              plan['code'],
              plan['article'],
              plan['description'],
            ].any((value) =>
                value?.toString().toLowerCase().contains(needle) == true)).toList();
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
      final cachedCatalog =
          await _readCatalogCache('/entity/processingplan?order=name');
      if (cachedCatalog is! List) rethrow;
      final allPlans = cachedCatalog
          .whereType<Map>()
          .map((plan) => Map<String, dynamic>.from(plan))
          .toList();
      final needle = normalizedSearch.toLowerCase();
      return allPlans.where((plan) => [
            plan['name'],
            plan['code'],
            plan['article'],
            plan['description'],
          ].any((value) =>
              value?.toString().toLowerCase().contains(needle) == true)).toList();
    }
  }

  Future<Map<String, dynamic>> getProcessingPlan(
    String planId, {
    bool cacheFirst = false,
  }) =>
      _getCachedMap('/entity/processingplan/$planId', cacheFirst: cacheFirst);

  Future<List<Map<String, dynamic>>> getUnitsOfMeasure() =>
      _getRows('/entity/uom?order=name', cacheOffline: true);

  Future<Map<String, dynamic>> getUnitOfMeasure(String unitId) =>
      _getCachedMap('/entity/uom/$unitId');

  Future<List<Map<String, dynamic>>> getProcessingPlanProducts(
    String planId, {
    bool cacheFirst = false,
  }) =>
      _getRows(
        '/entity/processingplan/$planId/products?expand=assortment,assortment.uom',
        cacheOffline: true,
        cacheFirst: cacheFirst,
      );

  Future<List<Map<String, dynamic>>> getProcessingPlanMaterials(
    String planId, {
    bool cacheFirst = false,
  }) =>
      _getRows(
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
  }) =>
      _getRows(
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

  Future<List<Map<String, dynamic>>> getStockByStoreCurrent(String storeId) =>
      _getRows('/report/stock/bystore/current?stockType=stock&filter=storeId=$storeId', pageSize: 1000);

  Future<List<Map<String, dynamic>>> getStockBySlotCurrent(String storeId) =>
      _getRows('/report/stock/byslot/current?stockType=stock&filter=storeId=$storeId', pageSize: 1000);

  /// Goods from MoySklad with their product-folder relation for local filtering.
  Future<List<Map<String, dynamic>>> getProductCatalog() =>
      _getRows('/entity/product?expand=uom,productFolder', pageSize: 1000, cacheOffline: true);

  /// Unit dictionary used to resolve product UOM metadata when expand is incomplete.
  Future<List<Map<String, dynamic>>> getUnitsOfMeasureCatalog() =>
      _getRows('/entity/uom?order=name', pageSize: 1000, cacheOffline: true);

  /// Product groups (folders) from MoySklad.
  Future<List<Map<String, dynamic>>> getProductFolders() =>
      _getRows('/entity/productfolder?order=name&expand=parentFolder', pageSize: 1000, cacheOffline: true);

  Future<List<Map<String, dynamic>>> getAssortmentCatalog({
    bool cacheFirst = false,
  }) =>
      _getRows(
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
        return allProducts.where((product) => [
              product['name'],
              product['code'],
              product['article'],
              product['description'],
            ].any((value) =>
                value?.toString().toLowerCase().contains(needle) == true)).toList();
      }
    }
    final query = Uri.encodeQueryComponent(normalizedSearch);
    try {
      return await _getRows(
        '/entity/assortment?search=$query&expand=uom',
        cacheOffline: true,
      );
    } catch (_) {
      final cachedCatalog =
          await _readCatalogCache('/entity/assortment?expand=uom');
      if (cachedCatalog is! List) rethrow;
      final allProducts = cachedCatalog
          .whereType<Map>()
          .map((product) => Map<String, dynamic>.from(product))
          .toList();
      final needle = normalizedSearch.toLowerCase();
      return allProducts.where((product) => [
            product['name'],
            product['code'],
            product['article'],
            product['description'],
          ].any((value) =>
              value?.toString().toLowerCase().contains(needle) == true)).toList();
    }
  }

  Future<Map<String, dynamic>> getAssortment(
    String assortmentId, {
    bool cacheFirst = false,
  }) =>
      _getCachedMap(
        '/entity/assortment/$assortmentId?expand=uom',
        cacheFirst: cacheFirst,
      );

  Future<Map<String, dynamic>?> findProcessingByExternalCode(
    String externalCode,
  ) async {
    final encoded = Uri.encodeQueryComponent(externalCode);
    final rows = (await _getRows(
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
    final rows = (await _getRows(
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
  ) =>
      _findTrashedDocuments('processing', externalCode);

  Future<List<Map<String, dynamic>>> findTrashedLossByExternalCode(
    String externalCode,
  ) =>
      _findTrashedDocuments('loss', externalCode);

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
        .where((row) =>
            row['externalCode']?.toString() == externalCode &&
            row['id']?.toString().trim().isNotEmpty == true)
        .toList();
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

  Future<List<Map<String, dynamic>>> createProcessingsBatch(
    List<Map<String, dynamic>> payloads,
  ) async {
    if (payloads.isEmpty) return <Map<String, dynamic>>[];
    if (payloads.length > 1000) {
      throw ArgumentError.value(payloads.length, 'payloads', 'MoySklad accepts at most 1000 entities per collection request.');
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
    final response =
        await _request('/entity/processing', method: 'POST', requestBody: payload);
    final rows = response['rows'] as List?;
    if (rows != null && rows.isNotEmpty && rows.first is Map) {
      return Map<String, dynamic>.from(rows.first as Map);
    }
    return response;
  }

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
      throw ArgumentError.value(payloads.length, 'payloads', 'MoySklad accepts at most 1000 entities per collection request.');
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
    final response =
        await _request('/entity/loss', method: 'POST', requestBody: payload);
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
    final organization = await _requireDefaultOrganizationMeta();
    final payload = <String, dynamic>{
      'description': writeOff
          ? 'Черновик приложения «Рабочее место кондитера» для обнуления положительных остатков по складу и ячейкам. Проверь позиции и проведи вручную.'
          : 'Черновик приложения «Рабочее место кондитера» для обнуления отрицательных остатков по складу и ячейкам. Проверь позиции и проведи вручную.',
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
        ? 'Корректирующий черновик приложения «Рабочее место кондитера»: перемещение из выбранных ячеек на склад без ячейки для обнуления отрицательных неразмещённых остатков. Проверь строки и проведи вручную.'
        : 'Черновик создан приложением «Рабочее место кондитера» для размещения существующих положительных остатков по ячейкам. Проверь документ и проведи вручную только если состав и количества верны.';
    final organization = await _requireDefaultOrganizationMeta();
    final response = await _request('/entity/move', method: 'POST', requestBody: {
      'description': description,
      'applicable': false,
      'organization': organization,
      'sourceStore': {'meta': storeMeta},
      'targetStore': {'meta': storeMeta},
      'positions': positions,
    });
    return response;
  }

  /// Posted shipments belonging to the selected employee counterparty.
  /// Positions are loaded with assortment and unit details for the history view.
  Future<List<Map<String, dynamic>>> getDemandsForCounterparty(
    String counterpartyId,
  ) async {
    final id = counterpartyId.trim();
    if (id.isEmpty) {
      throw const MoySkladApiException('Не выбран контрагент по умолчанию.');
    }
    final agentHref = '$_baseUrl/entity/counterparty/$id';
    final filter = Uri.encodeQueryComponent('agent=$agentHref;applicable=true');
    return _getRows(
      '/entity/demand?filter=$filter&order=moment,desc&expand=agent,store',
      pageSize: 100,
    );
  }

  Future<List<Map<String, dynamic>>> getDemandPositions(String demandId) =>
      _getRows(
        '/entity/demand/$demandId/positions?expand=assortment,assortment.uom',
        pageSize: 100,
      );

  /// Creates a shipment for products selected by a workplace employee and
  /// guarantees that the returned document is posted before reporting success.
  ///
  /// MoySklad stores document moment with minute precision in MSK.
  Future<Map<String, dynamic>> createPostedDemand({
    required String organizationId,
    required String counterpartyId,
    required String storeId,
    required List<Map<String, dynamic>> lines,
    DateTime? moment,
  }) async {
    if (organizationId.trim().isEmpty ||
        counterpartyId.trim().isEmpty ||
        storeId.trim().isEmpty ||
        lines.isEmpty) {
      throw const MoySkladApiException(
        'Для отгрузки нужны организация, контрагент, склад и хотя бы один товар.',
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
          'Проверь товары, количество и цену в отгрузке.',
        );
      }
      positions.add({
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
      });
    }

    final documentMoment = moment ?? DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final momentValue =
        '${documentMoment.year}-${two(documentMoment.month)}-${two(documentMoment.day)} '
        '${two(documentMoment.hour)}:${two(documentMoment.minute)}:00';

    final created = await _request(
      '/entity/demand',
      method: 'POST',
      requestBody: {
        'description': 'Отгрузка создана сотрудником через рабочее место цеха.',
        'moment': momentValue,
        'applicable': true,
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
      },
    );

    final demandId = created['id']?.toString().trim() ??
        ((created['meta'] as Map?)?['href']?.toString().split('/').last ?? '');
    if (demandId.isEmpty) {
      throw const MoySkladApiException(
        'МойСклад принял создание отгрузки, но не вернул её идентификатор. '
        'Проверь историю перед повторной отправкой, чтобы не создать дубль.',
      );
    }

    var confirmed = created;
    if (confirmed['applicable'] != true) {
      await _request(
        '/entity/demand/$demandId/applicable',
        method: 'POST',
      );
      confirmed = await _request('/entity/demand/$demandId');
    }
    if (confirmed['applicable'] != true) {
      throw MoySkladApiException(
        'Отгрузка $demandId создана, но МойСклад не подтвердил её проведение. '
        'Проверь документ в МойСклад; не отправляй его повторно.',
      );
    }
    return confirmed;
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
    final created = await _request(
      '/entity/inventory',
      method: 'POST',
      requestBody: {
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
        'Документ ${created['name']?.toString() ?? 'без номера'} создан в МойСклад, но добавить позиции не удалось: $error',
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
    await _request(
      '/entity/inventory/$inventoryId/positions/$positionId',
      method: 'PUT',
      requestBody: {'quantity': quantity},
    );
  }

  Future<void> deleteInventoryPosition({
    required String inventoryId,
    required String positionId,
  }) async {
    await _request(
      '/entity/inventory/$inventoryId/positions/$positionId',
      method: 'DELETE',
    );
  }

}