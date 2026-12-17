import 'dart:convert';

import '../../data/database_helper.dart';

/// Owns the bounded SQLite cache for MoySklad catalog snapshots.
class MoySkladCatalogCache {
  MoySkladCatalogCache({DatabaseHelper? databaseHelper})
      : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  final DatabaseHelper _databaseHelper;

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

  Future<void> save(String path, Object value) async {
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

  Future<Object?> read(String path) async {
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
}
