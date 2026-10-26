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

  Future<Map<String, dynamic>> _request(String path) async {
    final token = (await _secureStorage.read(key: _tokenKey))?.trim();
    if (token == null || token.isEmpty) {
      throw const MoySkladApiException('Сначала укажи токен МойСклад в настройках.');
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..autoUncompress = true;
    try {
      final request = await client.getUrl(Uri.parse('$_baseUrl$path'));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json;charset=utf-8');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      request.headers.set(HttpHeaders.userAgentHeader, 'LZakup Android app');
      final response = await request.close().timeout(const Duration(seconds: 30));
      final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 30));
      dynamic decoded;
      if (body.isNotEmpty) {
        try {
          decoded = jsonDecode(body);
        } on FormatException {
          throw const MoySkladApiException('МойСклад вернул ответ в неизвестном формате.');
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
        );
      }
      if (decoded is! Map<String, dynamic>) {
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
