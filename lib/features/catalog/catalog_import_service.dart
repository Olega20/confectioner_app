
import 'dart:io';

import 'package:excel_plus/excel_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:sqflite/sqflite.dart';

class CatalogImportService {
  static const _headers = [
    'Закупка',
    'Заказ',
    'Поставщик',
    'Склад',
    'Наименование',
    'Альтернативный поставщик 1',
    'Альтернативный поставщик 2',
    'Альтернативный поставщик 3',
    'Альтернативный поставщик 4',
    'Альтернативный поставщик 5',
  ];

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
        'Столбцы не совпадают с шаблоном экспорта каталога.',
      );
    }

    var importedRows = 0;

    await db.transaction((txn) async {
      for (var i = 1; i < sheet.rows.length; i++) {
        final row = sheet.rows[i];

        String valueAt(int index) {
          if (index >= row.length) return '';
          return row[index]?.value?.toString().trim() ?? '';
        }

        final productName = valueAt(4);
        if (productName.isEmpty) continue;

        final purchase = _parseFlag(valueAt(0));
        final order = _parseFlag(valueAt(1));
        final primarySupplier = valueAt(2);
        final warehouseName = valueAt(3);

        final alternatives = <String>[];
        for (var col = 5; col <= 9; col++) {
          final name = valueAt(col);
          if (name.isNotEmpty &&
              name.toLowerCase() != primarySupplier.toLowerCase() &&
              !alternatives.any(
                (existing) => existing.toLowerCase() == name.toLowerCase(),
              )) {
            alternatives.add(name);
          }
        }

        int productId;
        final products = await txn.query(
          'products',
          where: 'name = ? COLLATE NOCASE',
          whereArgs: [productName],
          limit: 1,
        );

        if (products.isEmpty) {
          productId = await txn.insert('products', {
            'name': productName,
            'purchase_enabled': purchase,
            'order_enabled': order,
          });
        } else {
          productId = products.first['id'] as int;
          await txn.update(
            'products',
            {
              'purchase_enabled': purchase,
              'order_enabled': order,
            },
            where: 'id = ?',
            whereArgs: [productId],
          );
        }

        // Сохраняем поставщиков в таблице, которую использует карточка товара.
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

          await txn.insert(
            'product_suppliers',
            {
              'product_id': productId,
              'supplier_id': supplierId,
              'is_primary': s == 0 && primarySupplier.isNotEmpty ? 1 : 0,
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }

        // Если указан склад, сохраняем связь товара со складом
        // и поставщиков для конкретного склада.
        if (warehouseName.isNotEmpty) {
          final warehouseId = await _getOrCreate(
            txn,
            'warehouses',
            warehouseName,
          );

          await txn.insert(
            'product_warehouses',
            {
              'product_id': productId,
              'warehouse_id': warehouseId,
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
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
}
