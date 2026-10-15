import 'dart:io';

import 'package:excel_plus/excel_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:sqflite/sqflite.dart';

class CatalogImportService {
  static const _headers = [
    'Закупка',
    'Заказ',
    'Перемещение',
    'Поставщик',
    'Склад',
    'Место хранения',
    'Способ оплаты',
    'Наименование',
    'Альтернативный поставщик 1',
    'Альтернативный поставщик 2',
    'Альтернативный поставщик 3',
    'Альтернативный поставщик 4',
    'Альтернативный поставщик 5',
  ];

  static const _paymentMethods = {
    'Наличный расчёт',
    'Безналичный расчёт',
  };

  Future<int> importExcel(Database db, PlatformFile file) async {
    final bytes = file.bytes ??
        (file.path != null ? await File(file.path!).readAsBytes() : null);

    if (bytes == null) {
      throw Exception('Не удалось прочитать выбранный файл.');
    }

    final excel = Excel.decodeBytes(bytes);
    final sheet = excel.tables['Каталог'];

    if (sheet == null || sheet.rows.isEmpty) {
      throw Exception('В файле не найден лист «Каталог».');
    }

    final headers = sheet.rows.first
        .map((cell) => cell?.value?.toString().trim() ?? '')
        .toList();

    if (headers.length < _headers.length ||
        !_headers.asMap().entries.every(
          (entry) => headers[entry.key] == entry.value,
        )) {
      throw Exception(
        'Столбцы не совпадают с шаблоном каталога из 13 колонок.',
      );
    }

    String valueAt(List<Data?> row, int index) {
      if (index >= row.length) return '';
      return row[index]?.value?.toString().trim() ?? '';
    }

    String normalizeSpaces(String value) =>
        value.trim().replaceAll(RegExp(r'\s+'), ' ');

    String normalizePaymentMethod(String value) {
      final normalized = normalizeSpaces(value)
          .toLowerCase()
          .replaceAll('ё', 'е');
      if (normalized == 'безналичная оплата' ||
          normalized == 'безналичный расчет' ||
          normalized == 'безналичный расчёт') {
        return 'Безналичный расчёт';
      }
      if (normalized == 'наличная оплата' ||
          normalized == 'наличный расчет' ||
          normalized == 'наличный расчёт') {
        return 'Наличный расчёт';
      }
      return '';
    }

    // Флаги одного товара объединяем по всем строкам Excel:
    // если хотя бы в одной строке стоит «Да», признак остаётся включённым.
    final productFlags = <String, List<int>>{};
    for (var i = 1; i < sheet.rows.length; i++) {
      final row = sheet.rows[i];
      final productName = normalizeSpaces(valueAt(row, 7));
      if (productName.isEmpty) continue;
      final flags = productFlags.putIfAbsent(
        productName.toLowerCase(),
        () => [0, 0, 0],
      );
      flags[0] = flags[0] | _parseFlag(valueAt(row, 0));
      flags[1] = flags[1] | _parseFlag(valueAt(row, 1));
      flags[2] = flags[2] | _parseFlag(valueAt(row, 2));
    }

    var importedRows = 0;

    await db.transaction((txn) async {
      // Сначала создаём все физические склады и явно указанные места.
      // Благодаря этому пустые места можно назначить по актуальному списку.
      for (var i = 1; i < sheet.rows.length; i++) {
        final row = sheet.rows[i];
        final warehouseName = normalizeSpaces(valueAt(row, 4));
        final locationName = normalizeSpaces(valueAt(row, 5));
        if (warehouseName.isEmpty) continue;

        final warehouseId = await _getOrCreate(
          txn,
          'warehouses',
          warehouseName,
        );

        if (locationName.isNotEmpty) {
          await _getOrCreateStorageLocation(
            txn,
            warehouseId,
            locationName,
          );
        }
      }

      for (var i = 1; i < sheet.rows.length; i++) {
        final row = sheet.rows[i];
        final productName = normalizeSpaces(valueAt(row, 7));
        if (productName.isEmpty) continue;

        final flags =
            productFlags[productName.toLowerCase()] ?? [0, 0, 0];
        final purchase = flags[0];
        final order = flags[1];
        final transfer = flags[2];
        final primarySupplier = normalizeSpaces(valueAt(row, 3));
        final warehouseName = normalizeSpaces(valueAt(row, 4));
        final requestedLocation = normalizeSpaces(valueAt(row, 5));
        final paymentMethod = normalizePaymentMethod(valueAt(row, 6));

        final alternatives = <String>[];
        for (var col = 8; col <= 12; col++) {
          final name = normalizeSpaces(valueAt(row, col));
          if (name.isNotEmpty &&
              name.toLowerCase() != primarySupplier.toLowerCase() &&
              !alternatives.any(
                (existing) => existing.toLowerCase() == name.toLowerCase(),
              )) {
            alternatives.add(name);
          }
        }

        final products = await txn.query(
          'products',
          where: 'name = ? COLLATE NOCASE',
          whereArgs: [productName],
          limit: 1,
        );

        final int productId;
        if (products.isEmpty) {
          productId = await txn.insert('products', {
            'name': productName,
            'purchase_enabled': purchase,
            'order_enabled': order,
            'transfer_enabled': transfer,
          });
        } else {
          productId = products.first['id'] as int;
          await txn.update(
            'products',
            {
              'purchase_enabled': purchase,
              'order_enabled': order,
              'transfer_enabled': transfer,
            },
            where: 'id = ?',
            whereArgs: [productId],
          );
        }

        final supplierNames = <String>[
          if (primarySupplier.isNotEmpty) primarySupplier,
          ...alternatives,
        ];

        for (var s = 0; s < supplierNames.length; s++) {
          final supplierId = await _getOrCreate(
            txn,
            'suppliers',
            supplierNames[s],
          );

          final supplierValues = <String, Object?>{
            'product_id': productId,
            'supplier_id': supplierId,
            'is_primary': s == 0 && primarySupplier.isNotEmpty ? 1 : 0,
          };
          await txn.insert(
            'product_suppliers',
            supplierValues,
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );

          if (s == 0 &&
              primarySupplier.isNotEmpty &&
              _paymentMethods.contains(paymentMethod)) {
            await txn.update(
              'suppliers',
              {'payment_method': paymentMethod},
              where: 'id = ?',
              whereArgs: [supplierId],
            );
          }
        }

        if (warehouseName.isNotEmpty) {
          final warehouseId = await _getOrCreate(
            txn,
            'warehouses',
            warehouseName,
          );

          int? storageLocationId;
          if (requestedLocation.isNotEmpty) {
            storageLocationId = await _getOrCreateStorageLocation(
              txn,
              warehouseId,
              requestedLocation,
            );
          } else {
            final locations = await txn.query(
              'storage_locations',
              columns: ['id'],
              where: 'warehouse_id = ?',
              whereArgs: [warehouseId],
              orderBy: 'name COLLATE NOCASE',
              limit: 1,
            );
            if (locations.isNotEmpty) {
              storageLocationId = locations.first['id'] as int;
            }
          }

          await txn.insert(
            'product_warehouses',
            {
              'product_id': productId,
              'warehouse_id': warehouseId,
              'storage_location_id': storageLocationId,
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );

          // Обновляем место хранения даже для уже существующей связи.
          await txn.update(
            'product_warehouses',
            {'storage_location_id': storageLocationId},
            where: 'product_id = ? AND warehouse_id = ?',
            whereArgs: [productId, warehouseId],
          );

          for (var s = 0; s < supplierNames.length; s++) {
            final supplierId = await _getOrCreate(
              txn,
              'suppliers',
              supplierNames[s],
            );

            await txn.insert(
              'product_warehouse_suppliers',
              {
                'product_id': productId,
                'warehouse_id': warehouseId,
                'supplier_id': supplierId,
                'is_primary':
                    s == 0 && primarySupplier.isNotEmpty ? 1 : 0,
                'alternative_order': s,
              },
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );

            await txn.update(
              'product_warehouse_suppliers',
              {
                'is_primary':
                    s == 0 && primarySupplier.isNotEmpty ? 1 : 0,
                'alternative_order': s,
              },
              where: 'product_id = ? AND warehouse_id = ? AND supplier_id = ?',
              whereArgs: [productId, warehouseId, supplierId],
            );
          }
        }

        importedRows++;
      }
    });

    return importedRows;
  }

  int _parseFlag(String value) {
    switch (value.trim().toLowerCase()) {
      case 'да':
      case 'true':
      case '1':
        return 1;
      default:
        return 0;
    }
  }

  Future<int> _getOrCreate(
    Transaction txn,
    String table,
    String name,
  ) async {
    final existing = await txn.query(
      table,
      columns: ['id'],
      where: 'name = ? COLLATE NOCASE',
      whereArgs: [name],
      limit: 1,
    );

    if (existing.isNotEmpty) {
      return existing.first['id'] as int;
    }

    return txn.insert(table, {'name': name});
  }

  Future<int> _getOrCreateStorageLocation(
    Transaction txn,
    int warehouseId,
    String name,
  ) async {
    final existing = await txn.query(
      'storage_locations',
      columns: ['id'],
      where: 'warehouse_id = ? AND name = ? COLLATE NOCASE',
      whereArgs: [warehouseId, name],
      limit: 1,
    );

    if (existing.isNotEmpty) {
      return existing.first['id'] as int;
    }

    return txn.insert('storage_locations', {
      'warehouse_id': warehouseId,
      'name': name,
    });
  }
}
