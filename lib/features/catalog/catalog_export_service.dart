import 'package:excel_plus/excel_plus.dart';
import 'package:sqflite/sqflite.dart';

class CatalogExportService {
  Future<List<int>> createExcel(Database db) async {
    final excel = Excel.createExcel()..rename('Sheet1', 'Каталог');
    final sheet = excel['Каталог'];

    sheet.appendRow([
      TextCellValue('Закупка'),
      TextCellValue('Заказ'),
      TextCellValue('Перемещение'),
      TextCellValue('Поставщик'),
      TextCellValue('Склад'),
      TextCellValue('Место хранения'),
      TextCellValue('Способ оплаты'),
      TextCellValue('Наименование'),
      TextCellValue('Альтернативный поставщик 1'),
      TextCellValue('Альтернативный поставщик 2'),
      TextCellValue('Альтернативный поставщик 3'),
      TextCellValue('Альтернативный поставщик 4'),
      TextCellValue('Альтернативный поставщик 5'),
    ]);

    final products = await db.rawQuery('''
      SELECT
        p.id AS product_id,
        p.name AS product_name,
        p.purchase_enabled,
        p.order_enabled,
        p.transfer_enabled,
        pw.warehouse_id,
        w.name AS warehouse_name,
        sl.name AS storage_location_name
      FROM products p
      LEFT JOIN product_warehouses pw
        ON pw.product_id = p.id
      LEFT JOIN warehouses w
        ON w.id = pw.warehouse_id
      LEFT JOIN storage_locations sl
        ON sl.id = pw.storage_location_id
      ORDER BY
        p.name COLLATE NOCASE,
        w.name COLLATE NOCASE,
        sl.name COLLATE NOCASE
    ''');

    for (final product in products) {
      final productId = product['product_id'] as int;
      final warehouseId = product['warehouse_id'] as int?;

      List<Map<String, Object?>> suppliers = [];
      if (warehouseId != null) {
        suppliers = await db.rawQuery('''
          SELECT
            s.id AS supplier_id,
            s.name AS supplier_name,
            s.payment_method,
            pws.is_primary,
            COALESCE(pws.alternative_order, 999) AS supplier_order
          FROM product_warehouse_suppliers pws
          JOIN suppliers s ON s.id = pws.supplier_id
          WHERE pws.product_id = ? AND pws.warehouse_id = ?
          ORDER BY pws.is_primary DESC, supplier_order, s.name COLLATE NOCASE
        ''', [productId, warehouseId]);
      }

      if (suppliers.isEmpty) {
        suppliers = await db.rawQuery('''
          SELECT
            s.id AS supplier_id,
            s.name AS supplier_name,
            s.payment_method,
            ps.is_primary,
            999 AS supplier_order
          FROM product_suppliers ps
          JOIN suppliers s ON s.id = ps.supplier_id
          WHERE ps.product_id = ?
          ORDER BY ps.is_primary DESC, s.name COLLATE NOCASE
        ''', [productId]);
      }

      String? primarySupplier;
      String? paymentMethod;
      final alternatives = <String>[];

      for (final supplier in suppliers) {
        final supplierName = supplier['supplier_name'] as String?;
        if (supplierName == null || supplierName.trim().isEmpty) continue;

        if (supplier['is_primary'] == 1) {
          primarySupplier ??= supplierName;
          paymentMethod ??= supplier['payment_method'] as String?;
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
        TextCellValue(product['purchase_enabled'] == 1 ? 'Да' : 'Нет'),
        TextCellValue(product['order_enabled'] == 1 ? 'Да' : 'Нет'),
        TextCellValue(product['transfer_enabled'] == 1 ? 'Да' : 'Нет'),
        TextCellValue(primarySupplier ?? ''),
        TextCellValue(product['warehouse_name'] as String? ?? ''),
        TextCellValue(product['storage_location_name'] as String? ?? ''),
        TextCellValue(paymentMethod ?? ''),
        TextCellValue(product['product_name'] as String),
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
