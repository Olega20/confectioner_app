import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class MoySkladApiException implements Exception {
  const MoySkladApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class MoySkladApiClient {
  MoySkladApiClient({FlutterSecureStorage? secureStorage})
      : _secureStorage = secureStorage ?? const FlutterSecureStorage();

  static const _tokenKey = 'moysklad_access_token';
  static const _baseUrl = 'https://api.moysklad.ru/api/remap/1.2';
  final FlutterSecureStorage _secureStorage;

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

  Future<dynamic> _requestData(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final token = (await _secureStorage.read(key: _tokenKey))?.trim();
    if (token == null || token.isEmpty) {
      throw const MoySkladApiException('Сначала укажи токен МойСклад в настройках.');
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..autoUncompress = true;
    try {
      final uri = Uri.parse('$_baseUrl$path');
      final request = method == 'GET'
          ? await client.getUrl(uri)
          : await client.openUrl(method, uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json;charset=utf-8');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      request.headers.set(HttpHeaders.userAgentHeader, 'LZakup Android app');
      if (body != null) {
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json;charset=utf-8');
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(const Duration(seconds: 30));
      final responseBody =
          await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 30));
      dynamic decoded;
      if (responseBody.isNotEmpty) {
        try {
          decoded = jsonDecode(responseBody);
        } on FormatException {
          throw const MoySkladApiException('МойСклад вернул ответ в неизвестном формате.');
        }
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final message = decoded is Map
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
        );
      }
      if (decoded == null) return <String, dynamic>{};
      if (decoded is! Map && decoded is! List) {
        throw const MoySkladApiException('МойСклад вернул некорректный JSON.');
      }
      return decoded;
    } on TimeoutException {
      throw const MoySkladApiException('МойСклад не ответил вовремя. Проверь соединение.');
    } on SocketException {
      throw const MoySkladApiException('Нет соединения с МойСклад. Проверь интернет.');
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _request(String path) async {
    final decoded = await _requestData('GET', path);
    if (decoded is Map<String, dynamic>) return decoded;
    throw const MoySkladApiException('МойСклад вернул ответ неожиданного формата.');
  }

  Future<List<Map<String, dynamic>>> _getRows(String path) async {
    final decoded = await _requestData('GET', path);
    final rows = decoded is List
        ? decoded
        : decoded is Map
            ? decoded['rows'] as List? ?? const []
            : const [];
    return rows
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  Future<List<Map<String, dynamic>>> _getPagedRows(String path) async {
    const pageSize = 100;
    var offset = 0;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final separator = path.contains('?') ? '&' : '?';
      final page = await _getRows(
        '$path${separator}limit=$pageSize&offset=$offset',
      );
      rows.addAll(page);
      if (page.length < pageSize) break;
      offset += page.length;
    }
    return rows;
  }

  /// Read-only lists used by the initial slot placement workflow.
  Future<List<Map<String, dynamic>>> getStores() =>
      _getPagedRows('/entity/store');

  Future<List<Map<String, dynamic>>> getStoreZones(String storeId) =>
      _getPagedRows('/entity/store/$storeId/zones');

  Future<List<Map<String, dynamic>>> getStoreSlots(String storeId) =>
      _getPagedRows('/entity/store/$storeId/slots');

  Future<List<Map<String, dynamic>>> getAssortment() =>
      _getPagedRows('/entity/assortment?expand=uom');

  Future<List<Map<String, dynamic>>> getStockByStoreCurrent(String storeId) =>
      _getRows('/report/stock/bystore/current?stockType=stock&filter=storeId=$storeId');

  Future<List<Map<String, dynamic>>> getStockBySlotCurrent(String storeId) =>
      _getRows('/report/stock/byslot/current?stockType=stock&filter=storeId=$storeId');

  /// Creates a non-applicable draft movement for manual review.
  ///
  /// No stock changes until a user opens and conducts the document in MoySklad.
  /// Lines are expected to contain assortmentHref, assortmentType, quantity,
  /// and slotHref. Source and target are the same warehouse because this is
  /// an initial placement from the warehouse's unassigned balance into cells.
  Future<Map<String, dynamic>> createDraftSlotPlacementMove({
    required Map<String, dynamic> store,
    required List<Map<String, dynamic>> lines,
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
      final quantity = (line['quantity'] as num?)?.toDouble() ?? 0;
      if (assortmentHref.isEmpty ||
          assortmentType.isEmpty ||
          slotHref.isEmpty ||
          quantity <= 0) {
        throw const MoySkladApiException(
          'В размещении есть товар без номенклатуры, ячейки или корректного количества.',
        );
      }
      positions.add({
        'assortment': {
          'meta': {
            'href': assortmentHref,
            'type': assortmentType,
            'mediaType': 'application/json',
          },
        },
        'quantity': quantity,
        'targetSlot': {
          'meta': {
            'href': slotHref,
            'type': 'storeSlot',
            'mediaType': 'application/json',
          },
        },
      });
    }

    final storeName = store['name']?.toString() ?? 'склад';
    final response = await _requestData('POST', '/entity/move', body: {
      'name': 'LZakup — первичное размещение — $storeName',
      'description':
          'Черновик создан приложением LZakup для размещения существующих остатков по ячейкам. Проверь документ и проведи вручную только если состав и количества верны.',
      'applicable': false,
      'sourceStore': {'meta': storeMeta},
      'targetStore': {'meta': storeMeta},
      'positions': positions,
    });
    if (response is Map<String, dynamic>) return response;
    throw const MoySkladApiException('МойСклад не вернул созданный документ перемещения.');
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
