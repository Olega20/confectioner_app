import 'package:excel_plus/excel_plus.dart';
import 'package:sqflite/sqflite.dart';

class CatalogExportService {
  Future<List<int>> createExcel(Database db) async {
    final excel = Excel.createExcel()..rename('Sheet1', 'Каталог');
    final sheet = excel['Каталог'];

    sheet.appendRow([
      TextCellValue('Закупка'),
      TextCellValue('Заказ'),
      TextCellValue('Поставщик'),
      TextCellValue('Склад'),
      TextCellValue('Наименование'),
      TextCellValue('Альтернативный поставщик 1'),
      TextCellValue('Альтернативный поставщик 2'),
      TextCellValue('Альтернативный поставщик 3'),
      TextCellValue('Альтернативный поставщик 4'),
      TextCellValue('Альтернативный поставщик 5'),
    ]);

    final rows = await db.rawQuery('''
      SELECT
        p.id AS product_id,
        p.name AS product_name,
        p.purchase_enabled,
        p.order_enabled,
        w.id AS warehouse_id,
        w.name AS warehouse_name,
        COALESCE(ws.name, ps.name) AS supplier_name,
        COALESCE(pws.is_primary, ps_link.is_primary, 0) AS is_primary,
        COALESCE(pws.alternative_order, 999) AS alternative_order
      FROM products p
      LEFT JOIN product_warehouses pw
        ON pw.product_id = p.id
      LEFT JOIN warehouses w
        ON w.id = pw.warehouse_id
      LEFT JOIN product_warehouse_suppliers pws
        ON pws.product_id = p.id
        AND pws.warehouse_id = w.id
      LEFT JOIN suppliers ws
        ON ws.id = pws.supplier_id
      LEFT JOIN product_suppliers ps_link
        ON ps_link.product_id = p.id
      LEFT JOIN suppliers ps
        ON ps.id = ps_link.supplier_id
        AND ws.id IS NULL
      ORDER BY
        p.name COLLATE NOCASE,
        w.name COLLATE NOCASE,
        is_primary DESC,
        alternative_order,
        supplier_name COLLATE NOCASE
    ''');

    final grouped = <String, List<Map<String, Object?>>>{};

    for (final row in rows) {
      final key = '${row['product_id']}:${row['warehouse_id'] ?? 'none'}';
      grouped.putIfAbsent(key, () => []).add(row);
    }

    for (final group in grouped.values) {
      final first = group.first;
      String? primarySupplier;
      final alternatives = <String>[];

      for (final row in group) {
        final supplierName = row['supplier_name'] as String?;

        if (supplierName == null || supplierName.trim().isEmpty) {
          continue;
        }

        if (row['is_primary'] == 1) {
          primarySupplier ??= supplierName;
        } else if (supplierName.toLowerCase() !=
                primarySupplier?.toLowerCase() &&
            !alternatives.any(
              (name) => name.toLowerCase() == supplierName.toLowerCase(),
            )) {
          alternatives.add(supplierName);
        }
      }

      if (primarySupplier != null) {
        alternatives.removeWhere(
          (name) => name.toLowerCase() == primarySupplier!.toLowerCase(),
        );
      }

      sheet.appendRow([
        TextCellValue(first['purchase_enabled'] == 1 ? 'Да' : 'Нет'),
        TextCellValue(first['order_enabled'] == 1 ? 'Да' : 'Нет'),
        TextCellValue(primarySupplier ?? ''),
        TextCellValue(first['warehouse_name'] as String? ?? ''),
        TextCellValue(first['product_name'] as String),
        for (var i = 0; i < 5; i++)
          TextCellValue(i < alternatives.length ? alternatives[i] : ''),
      ]);
    }

    final bytes = excel.encode();

    if (bytes == null) {
      throw StateError('Не удалось сформировать Excel-файл.');
    }

    return bytes;
  }
}