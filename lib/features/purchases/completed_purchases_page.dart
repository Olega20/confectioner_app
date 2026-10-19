
import 'dart:typed_data';

import 'package:excel_plus/excel_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Border, BorderStyle;
import 'package:share_plus/share_plus.dart';

import '../../data/database_helper.dart';
import 'purchase_product_page.dart';

class CompletedPurchasesPage extends StatefulWidget {
  const CompletedPurchasesPage({super.key});

  @override
  State<CompletedPurchasesPage> createState() =>
      _CompletedPurchasesPageState();
}

class _CompletedPurchasesPageState
    extends State<CompletedPurchasesPage> {
  bool _loading = true;
  List<Map<String, Object?>> _purchases = [];
  final Set<int> _busyIds = {};
  final Set<int> _selectedIds = {};
  final Map<int, Future<String>> _titleFutures = {};

  @override
  void initState() {
    super.initState();
    _loadPurchases();
  }

  Future<void> _loadPurchases() async {
    try {
      final db = await DatabaseHelper.instance.database;

      final rows = await db.query(
        'purchases',
        where: 'status = ?',
        whereArgs: ['completed'],
        orderBy: 'completed_at DESC, id DESC',
      );

      if (!mounted) return;

      setState(() {
        _purchases = rows;
        _titleFutures.clear();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() => _loading = false);

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось загрузить историю: $e'),
        ),
      );
    }
  }

  String _formatDate(Object? value) {
    if (value == null) return 'Дата не указана';

    final date = DateTime.tryParse(value.toString());
    if (date == null) return value.toString();

    final local = date.toLocal();
    final day = local.day.toString().padLeft(2, '0');
    final month = local.month.toString().padLeft(2, '0');
    final year = local.year.toString();
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');

    return '$day.$month.$year, $hour:$minute';
  }

  String _fileDate(Object? value) {
    final date = value == null
        ? DateTime.now()
        : DateTime.tryParse(value.toString()) ?? DateTime.now();

    final local = date.toLocal();

    return '${local.year}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}_'
        '${local.hour.toString().padLeft(2, '0')}-'
        '${local.minute.toString().padLeft(2, '0')}';
  }

  String _fileName(Map<String, Object?> purchase) {
    final id = purchase['id'];
    final type =
        purchase['operation_type']?.toString() ?? 'Закупка';
    final date = _fileDate(
      purchase['completed_at'] ?? purchase['created_at'],
    );

    return '${type}_${id}_$date.xlsx';
  }

  Future<String> _loadDisplayTitle(Map<String, Object?> purchase) async {
    final id = purchase['id'] as int;
    final type = purchase['operation_type']?.toString() ?? 'Закупка';
    if (type != 'Перемещение') return '$type №$id';

    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'purchase_warehouses',
      columns: ['warehouse_name', 'warehouse_order'],
      where: 'purchase_id = ?',
      whereArgs: [id],
      orderBy: 'warehouse_order',
    );
    final names = <String>[];
    for (final row in rows) {
      final name = row['warehouse_name']?.toString().trim() ?? '';
      if (name.isNotEmpty && !names.contains(name)) names.add(name);
    }
    return names.isEmpty ? 'Перемещение №$id' : 'Перемещение — ${names.join(', ')}';
  }

  Future<String> _titleFor(Map<String, Object?> purchase) {
    final id = purchase['id'] as int;
    return _titleFutures.putIfAbsent(id, () => _loadDisplayTitle(purchase));
  }

  Future<List<Map<String, Object?>>> _getItems(int id) async {
    final db = await DatabaseHelper.instance.database;

    return db.query(
      'purchase_items',
      where: 'purchase_id = ? AND quantity > 0',
      whereArgs: [id],
      orderBy: 'warehouse_name COLLATE NOCASE, item_order',
    );
  }

  /// Получает основного и альтернативных поставщиков позиции.
  ///
  /// Приоритет:
  /// 1. Сохранённый поставщик позиции.
  /// 2. Поставщики, заданные для конкретного склада.
  /// 3. Общие поставщики товара из product_suppliers.
  Future<Map<String, String>> _getSupplierNames(
    Map<String, Object?> item,
  ) async {
    final db = await DatabaseHelper.instance.database;

    final productId = item['product_id'];
    final warehouseId = item['warehouse_id'];

    var primary = item['supplier_name']?.toString().trim() ?? '';
    final alternatives = <String>[];

    if (productId == null) {
      return {
        'primary': primary,
        'alternatives': '',
      };
    }

    List<Map<String, Object?>> suppliers = [];

    // Сначала проверяем поставщиков, настроенных для конкретного склада.
    if (warehouseId != null) {
      suppliers = await db.rawQuery(
        '''
        SELECT s.name, pws.is_primary
        FROM product_warehouse_suppliers pws
        INNER JOIN suppliers s ON s.id = pws.supplier_id
        WHERE pws.product_id = ?
          AND pws.warehouse_id = ?
        ORDER BY pws.is_primary DESC,
                 pws.alternative_order ASC,
                 s.name COLLATE NOCASE
        ''',
        [productId, warehouseId],
      );
    }

    // Если для склада поставщики не настроены,
    // используем общие настройки товара.
    if (suppliers.isEmpty) {
      suppliers = await db.rawQuery(
        '''
        SELECT s.name, ps.is_primary
        FROM product_suppliers ps
        INNER JOIN suppliers s ON s.id = ps.supplier_id
        WHERE ps.product_id = ?
        ORDER BY ps.is_primary DESC, s.name COLLATE NOCASE
        ''',
        [productId],
      );
    }

    for (final supplier in suppliers) {
      final name = supplier['name']?.toString().trim() ?? '';

      if (name.isEmpty) continue;

      final isPrimary = supplier['is_primary'] == 1;

      if (isPrimary) {
        // Не перезаписываем поставщика, сохранённого в позиции.
        if (primary.isEmpty) {
          primary = name;
        }
      } else {
        // Не добавляем основного поставщика в альтернативные.
        if (name.toLowerCase() == primary.toLowerCase()) {
          continue;
        }

        // Убираем повторения без учёта регистра.
        final alreadyAdded = alternatives.any(
          (existing) =>
              existing.toLowerCase() == name.toLowerCase(),
        );

        if (!alreadyAdded) {
          alternatives.add(name);
        }
      }
    }

    // Если основной поставщик был найден в настройках после обхода
    // альтернативных, ещё раз исключаем его из альтернативного списка.
    alternatives.removeWhere(
      (name) => name.toLowerCase() == primary.toLowerCase(),
    );

    return {
      'primary': primary,
      'alternatives': alternatives.join(', '),
    };
  }

  Future<void> _openPurchase(
    Map<String, Object?> purchase,
  ) async {
    try {
      final id = purchase['id'] as int;
      final items = await _getItems(id);

      if (!mounted) return;

      final shouldEdit = await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        builder: (sheetContext) => SafeArea(
          child: SizedBox(
            height: MediaQuery.of(sheetContext).size.height * 0.8,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    '${purchase['operation_type'] ?? 'Закупка'} №$id',
                    style: Theme.of(sheetContext)
                        .textTheme
                        .titleLarge,
                  ),
                ),
                Expanded(
                  child: items.isEmpty
                      ? const Center(
                          child: Text(
                            'В этой операции нет позиций.',
                          ),
                        )
                      : ListView(
                          children: [
                            for (final item in items)
                              ListTile(
                                title: Text(
                                  item['product_name']?.toString() ??
                                      '',
                                ),
                                subtitle: Text([
                                  item['warehouse_name']?.toString() ?? '',
                                  if ((item['storage_location_name']?.toString() ?? '').isNotEmpty)
                                    'Место: ${item['storage_location_name']}',
                                ].where((value) => value.isNotEmpty).join(' • ')),
                                trailing: Text(
                                  '${item['quantity']} '
                                  '${item['unit'] ?? 'шт'}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                          ],
                        ),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        icon: const Icon(Icons.edit_outlined),
                        label: const Text('Редактировать операцию'),
                        onPressed: () => Navigator.of(sheetContext).pop(true),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      if (shouldEdit == true && mounted) {
        final db = await DatabaseHelper.instance.database;
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => PurchaseProductPage(
              operationType: purchase['operation_type']?.toString() ?? 'Закупка',
              warehouses: const [],
              existingPurchaseId: id,
            ),
          ),
        );
        if (mounted) await _loadPurchases();
      }
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось открыть операцию: $e'),
        ),
      );
    }
  }

  Future<String> _getSupplierPaymentMethod(String supplierName) async {
    if (supplierName.trim().isEmpty) return 'Наличный расчёт';

    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'suppliers',
      columns: ['payment_method'],
      where: 'name = ? COLLATE NOCASE',
      whereArgs: [supplierName.trim()],
      limit: 1,
    );

    final method = rows.isEmpty
        ? null
        : rows.first['payment_method']?.toString();

    return method == 'Безналичный расчёт'
        ? 'Безналичный расчёт'
        : 'Наличный расчёт';
  }

  String _formatExportQuantity(Object? value) {
    final number = value is num ? value : num.tryParse(value?.toString() ?? '');
    if (number == null) return value?.toString() ?? '';
    return number == number.roundToDouble()
        ? number.toInt().toString()
        : number.toString();
  }

  Future<String> _transferTitle(
    Map<String, Object?> purchase,
    List<Map<String, Object?>> items,
  ) async {
    final db = await DatabaseHelper.instance.database;
    final warehouses = await db.query(
      'purchase_warehouses',
      columns: ['warehouse_name'],
      where: 'purchase_id = ?',
      whereArgs: [purchase['id']],
      orderBy: 'warehouse_order',
    );
    final names = <String>[];
    for (final row in warehouses) {
      final name = row['warehouse_name']?.toString().trim() ?? '';
      if (name.isNotEmpty && !names.contains(name)) names.add(name);
    }
    if (names.isEmpty) {
      for (final item in items) {
        final name = item['warehouse_name']?.toString().trim() ?? '';
        if (name.isNotEmpty && !names.contains(name)) names.add(name);
      }
    }
    return names.isEmpty
        ? 'Перемещение'
        : 'Перемещение на ${names.join(', ')}';
  }

  Future<Uint8List> _createTransferExcel(
    Map<String, Object?> purchase,
    List<Map<String, Object?>> items,
  ) async {
    final title = await _transferTitle(purchase, items);
    final excel = Excel.createExcel();
    final sheet = excel['Sheet1'];
    sheet.pageSetup = PageSetup(
      orientation: PageOrientation.portrait,
      paperSize: PaperSize.a4,
      fitToWidth: 1,
      fitToHeight: 0,
      printGridLines: false,
      margins: PageMargins.narrow(),
    );
    sheet.setColumnWidth(0, 40);
    sheet.setColumnWidth(1, 14);
    sheet.setColumnWidth(2, 16);

    final border = Border(
      borderStyle: BorderStyle.Thin,
      borderColorHex: ExcelColor.fromHexString('#B8B8B8'),
    );
    final titleStyle = CellStyle(
      bold: true,
      fontSize: 14,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
      textWrapping: TextWrapping.WrapText,
    );
    final headerStyle = CellStyle(
      bold: true,
      fontSize: 11,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
      textWrapping: TextWrapping.WrapText,
      topBorder: border,
      leftBorder: border,
      rightBorder: border,
      bottomBorder: border,
    );
    final bodyStyle = CellStyle(
      fontSize: 11,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
      textWrapping: TextWrapping.WrapText,
      topBorder: border,
      leftBorder: border,
      rightBorder: border,
      bottomBorder: border,
    );
    final quantityStyle = CellStyle(
      fontSize: 11,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
      textWrapping: TextWrapping.WrapText,
      numberFormat: NumFormat.standard_0,
      topBorder: border,
      leftBorder: border,
      rightBorder: border,
      bottomBorder: border,
    );

    sheet.appendRow([TextCellValue(title)]);
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0)).cellStyle = titleStyle;
    sheet.setRowHeight(0, 30);
    sheet.appendRow([
      TextCellValue('Товар'),
      TextCellValue('Кол-во'),
      TextCellValue('Ед измер'),
    ]);
    for (var column = 0; column < 3; column++) {
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: column, rowIndex: 1)).cellStyle = headerStyle;
    }
    sheet.setRowHeight(1, 26);

    for (var index = 0; index < items.length; index++) {
      final item = items[index];
      final quantity = item['quantity'];
      sheet.appendRow([
        TextCellValue(item['product_name']?.toString() ?? ''),
        DoubleCellValue(
          quantity is num
              ? quantity.toDouble()
              : double.tryParse(quantity?.toString() ?? '') ?? 0,
        ),
        TextCellValue(item['unit']?.toString() ?? 'шт'),
      ]);
      final rowIndex = index + 2;
      for (var column = 0; column < 3; column++) {
        sheet.cell(CellIndex.indexByColumnRow(columnIndex: column, rowIndex: rowIndex)).cellStyle =
            column == 1 ? quantityStyle : bodyStyle;
      }
      sheet.setRowHeight(rowIndex, 26);
    }

    sheet.setAutoFilter(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 1),
      CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: items.length + 1),
    );
    final bytes = excel.encode();
    if (bytes == null || bytes.isEmpty) {
      throw Exception('Не удалось сформировать Excel-файл перемещения.');
    }
    return Uint8List.fromList(bytes);
  }

  Future<void> _sharePurchaseText(Map<String, Object?> purchase) async {
    final id = purchase['id'] as int;
    if (_busyIds.contains(id)) return;
    setState(() => _busyIds.add(id));
    try {
      final items = await _getItems(id);
      if (items.isEmpty) throw Exception('В операции нет позиций для сообщения.');
      final type = purchase['operation_type']?.toString() ?? 'Закупка';
      final title = type == 'Перемещение'
          ? await _transferTitle(purchase, items)
          : '$type №$id';
      final lines = <String>[
        title,
        '',
        'Товар | Кол-во | Ед измер',
        for (final item in items)
          '${item['product_name']?.toString() ?? ''} | ${_formatExportQuantity(item['quantity'])} | ${item['unit']?.toString() ?? 'шт'}',
      ];
      if (!mounted) return;
      await SharePlus.instance.share(
        ShareParams(title: title, text: lines.join('\n')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось сформировать текст: $e')),
      );
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  Future<Uint8List> _createExcel(
    Map<String, Object?> purchase,
  ) async {
    final id = purchase['id'] as int;
    final items = await _getItems(id);

    if (items.isEmpty) {
      throw Exception('В операции нет позиций для экспорта.');
    }

    if (purchase['operation_type']?.toString() == 'Перемещение') {
      return _createTransferExcel(purchase, items);
    }

    // Сначала собираем строки с уже определёнными поставщиками,
    // чтобы отсортировать файл по поставщику, а затем по складу.
    final exportRows = <Map<String, Object?>>[];

    for (final item in items) {
      final supplierNames = await _getSupplierNames(item);
      final primarySupplier = supplierNames['primary'] ?? '';
      final paymentMethod =
          await _getSupplierPaymentMethod(primarySupplier);

      exportRows.add({
        'item': item,
        'supplier': primarySupplier,
        'payment': paymentMethod,
        'alternatives': supplierNames['alternatives'] ?? '',
      });
    }

    exportRows.sort((a, b) {
      final supplierComparison = (a['supplier'] as String)
          .toLowerCase()
          .compareTo((b['supplier'] as String).toLowerCase());
      if (supplierComparison != 0) return supplierComparison;

      final itemA = a['item'] as Map<String, Object?>;
      final itemB = b['item'] as Map<String, Object?>;
      final warehouseComparison =
          (itemA['warehouse_name']?.toString() ?? '')
              .toLowerCase()
              .compareTo(
                (itemB['warehouse_name']?.toString() ?? '')
                    .toLowerCase(),
              );
      if (warehouseComparison != 0) return warehouseComparison;

      final orderA = itemA['item_order'];
      final orderB = itemB['item_order'];
      final numericA = orderA is num ? orderA : 0;
      final numericB = orderB is num ? orderB : 0;
      return numericA.compareTo(numericB);
    });

    final excel = Excel.createExcel();
    final sheet = excel['Sheet1'];

    // Для печати: книжная ориентация A4, без цветной заливки.
    sheet.pageSetup = PageSetup(
      orientation: PageOrientation.portrait,
      paperSize: PaperSize.a4,
      fitToWidth: 1,
      fitToHeight: 0,
      printGridLines: false,
      margins: PageMargins.narrow(),
    );
    sheet.setPrintTitleRows(0, 0);

    // Ширины колонок ограничивают чрезмерно длинные значения,
    // а перенос текста позволяет прочитать их в ячейке.
    const columnWidths = <double>[18, 23, 21, 30, 13, 21, 34];
    for (var column = 0; column < columnWidths.length; column++) {
      sheet.setColumnWidth(column, columnWidths[column]);
    }

    final thinBorder = Border(
      borderStyle: BorderStyle.Thin,
      borderColorHex: ExcelColor.fromHexString('#B8B8B8'),
    );
    final groupBorder = Border(
      borderStyle: BorderStyle.Medium,
      borderColorHex: ExcelColor.fromHexString('#555555'),
    );

    final headerStyle = CellStyle(
      bold: true,
      fontSize: 10,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
      textWrapping: TextWrapping.WrapText,
      topBorder: thinBorder,
      leftBorder: thinBorder,
      rightBorder: thinBorder,
      bottomBorder: groupBorder,
    );
    final bodyStyle = CellStyle(
      fontSize: 10,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
      textWrapping: TextWrapping.WrapText,
      topBorder: thinBorder,
      leftBorder: thinBorder,
      rightBorder: thinBorder,
      bottomBorder: thinBorder,
    );
    final groupEndStyle = CellStyle(
      fontSize: 10,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
      textWrapping: TextWrapping.WrapText,
      topBorder: thinBorder,
      leftBorder: thinBorder,
      rightBorder: thinBorder,
      bottomBorder: groupBorder,
    );
    final quantityStyle = CellStyle(
      fontSize: 10,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
      textWrapping: TextWrapping.WrapText,
      numberFormat: NumFormat.standard_0,
      topBorder: thinBorder,
      leftBorder: thinBorder,
      rightBorder: thinBorder,
      bottomBorder: thinBorder,
    );
    final quantityGroupEndStyle = CellStyle(
      fontSize: 10,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
      textWrapping: TextWrapping.WrapText,
      numberFormat: NumFormat.standard_0,
      topBorder: thinBorder,
      leftBorder: thinBorder,
      rightBorder: thinBorder,
      bottomBorder: groupBorder,
    );

    // Семь колонок в согласованном порядке.
    sheet.appendRow([
      TextCellValue('Склад'),
      TextCellValue('Поставщик'),
      TextCellValue('Способ оплаты'),
      TextCellValue('Товар'),
      TextCellValue('Количество'),
      TextCellValue('Единица измерения'),
      TextCellValue('Альтернативные поставщики'),
    ]);

    for (final cell in sheet.row(0)) {
      if (cell != null) cell.cellStyle = headerStyle;
    }
    sheet.setRowHeight(0, 32);

    for (var index = 0; index < exportRows.length; index++) {
      final row = exportRows[index];
      final item = row['item'] as Map<String, Object?>;
      final supplier = row['supplier'] as String;
      final isLastForSupplier = index == exportRows.length - 1 ||
          (exportRows[index + 1]['supplier'] as String)
                  .toLowerCase() !=
              supplier.toLowerCase();

      final quantity = item['quantity'];
      sheet.appendRow([
        TextCellValue(item['warehouse_name']?.toString() ?? ''),
        TextCellValue(supplier),
        TextCellValue(row['payment'] as String),
        TextCellValue(item['product_name']?.toString() ?? ''),
        DoubleCellValue(
          quantity is num
              ? quantity.toDouble()
              : double.tryParse(quantity?.toString() ?? '') ?? 0,
        ),
        TextCellValue(item['unit']?.toString() ?? 'шт'),
        TextCellValue(row['alternatives'] as String),
      ]);

      final excelRow = index + 1;
      final style = isLastForSupplier ? groupEndStyle : bodyStyle;
      for (var column = 0; column < 7; column++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(
            columnIndex: column,
            rowIndex: excelRow,
          ),
        );
        cell.cellStyle = column == 4
            ? (isLastForSupplier ? quantityGroupEndStyle : quantityStyle)
            : style;
      }
      sheet.setRowHeight(excelRow, 30);
    }

    // Фильтр охватывает заголовок и все строки данных.
    sheet.setAutoFilter(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0),
      CellIndex.indexByColumnRow(
        columnIndex: 6,
        rowIndex: exportRows.length,
      ),
    );

    final bytes = excel.encode();

    if (bytes == null || bytes.isEmpty) {
      throw Exception('Не удалось сформировать Excel-файл.');
    }

    return Uint8List.fromList(bytes);
  }

  Future<void> _exportPurchase(
    Map<String, Object?> purchase, {
    required bool share,
  }) async {
    final id = purchase['id'] as int;

    if (_busyIds.contains(id)) return;

    setState(() => _busyIds.add(id));

    try {
      final bytes = await _createExcel(purchase);

      if (!mounted) return;

      final name = _fileName(purchase);

      if (share) {
        await SharePlus.instance.share(
          ShareParams(
            title:
                '${purchase['operation_type'] ?? 'Закупка'} №$id',
            files: [
              XFile.fromData(
                bytes,
                name: name,
                mimeType:
                    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
              ),
            ],
            fileNameOverrides: [name],
          ),
        );
      } else {
        final path = await FilePicker.platform.saveFile(
          dialogTitle: 'Сохранить Excel-файл',
          fileName: name,
          type: FileType.custom,
          allowedExtensions: ['xlsx'],
          bytes: bytes,
        );

        if (!mounted || path == null) return;

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Файл сохранён: $path'),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка экспорта операции №$id: $e'),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(id));
      }
    }
  }

  Future<void> _exportSelected() async {
    final selected = _purchases.where((p) => _selectedIds.contains(p['id'] as int)).toList();
    for (final purchase in selected) {
      if (!mounted) return;
      await _exportPurchase(purchase, share: false);
    }
    if (mounted) setState(() => _selectedIds.clear());
  }

  Future<void> _mergeSelected() async {
    if (_selectedIds.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Выбери минимум две операции одного типа.')));
      return;
    }
    final selected = _purchases.where((p) => _selectedIds.contains(p['id'] as int)).toList();
    final types = selected.map((p) => p['operation_type']?.toString() ?? 'Закупка').toSet();
    if (types.length != 1) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Можно объединять только операции одного типа.')));
      return;
    }
    final type = types.first;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Объединить операции?'),
        content: Text('Будет создана одна операция «$type» из ${selected.length} выбранных. Исходные операции заменятся объединённой, все строки и дубли сохранятся.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Нет')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Да, объединить')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ids = selected.map((p) => p['id'] as int).toList();
    final db = await DatabaseHelper.instance.database;
    final now = DateTime.now().toIso8601String();
    try {
      await db.transaction((txn) async {
        final newId = await txn.insert('purchases', {
          'status': 'completed',
          'operation_type': type,
          'created_at': now,
          'updated_at': now,
          'completed_at': now,
          'current_warehouse_index': 0,
          'current_product_index': 0,
        });
        final seenWarehouses = <int>{};
        var warehouseOrder = 0;
        var itemOrder = 0;
        for (final oldId in ids) {
          final warehouses = await txn.query('purchase_warehouses', where: 'purchase_id = ?', whereArgs: [oldId], orderBy: 'warehouse_order');
          for (final warehouse in warehouses) {
            final warehouseId = warehouse['warehouse_id'] as int;
            if (seenWarehouses.add(warehouseId)) {
              await txn.insert('purchase_warehouses', {
                'purchase_id': newId,
                'warehouse_id': warehouseId,
                'warehouse_name': warehouse['warehouse_name'],
                'warehouse_order': warehouseOrder++,
              });
            }
          }
          final items = await txn.query('purchase_items', where: 'purchase_id = ?', whereArgs: [oldId], orderBy: 'item_order, id');
          for (final item in items) {
            final values = Map<String, Object?>.from(item)
              ..remove('id')
              ..['purchase_id'] = newId
              ..['item_order'] = itemOrder++;
            await txn.insert('purchase_items', values);
          }
        }
        for (final oldId in ids) {
          await txn.delete('purchase_items', where: 'purchase_id = ?', whereArgs: [oldId]);
          await txn.delete('purchase_warehouses', where: 'purchase_id = ?', whereArgs: [oldId]);
          await txn.delete('purchases', where: 'id = ?', whereArgs: [oldId]);
        }
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не удалось объединить операции: $e')));
      return;
    }
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    await _loadPurchases();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Операции объединены.')));
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty) return;
    final ids = _selectedIds.toList();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить выбранные операции?'),
        content: Text('Будут удалены операции: ${ids.length}. Восстановить их будет невозможно.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Нет')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Да, удалить')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final db = await DatabaseHelper.instance.database;
    try {
      await db.transaction((txn) async {
        for (final id in ids) {
          await txn.delete('purchase_items', where: 'purchase_id = ?', whereArgs: [id]);
          await txn.delete('purchase_warehouses', where: 'purchase_id = ?', whereArgs: [id]);
          await txn.delete('purchases', where: 'id = ? AND status = ?', whereArgs: [id, 'completed']);
        }
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не удалось удалить операции: $e')));
      return;
    }
    if (!mounted) return;
    setState(() {
      _selectedIds.clear();
    });
    await _loadPurchases();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Удалено операций: ${ids.length}.')),
      );
    }
  }

  void _toggleSelected(int id) {
    setState(() { if (!_selectedIds.add(id)) _selectedIds.remove(id); });
  }

  Future<void> _deletePurchase(
    Map<String, Object?> purchase,
  ) async {
    final id = purchase['id'] as int;

    if (_busyIds.contains(id)) return;

    final type =
        purchase['operation_type']?.toString() ?? 'Закупка';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить операцию?'),
        content: Text(
          'Удалить $type №$id?\n\n'
          'Все позиции этой операции будут удалены. '
          'Восстановить их будет невозможно.',
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(false),
            child: const Text('Нет'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor:
                  Theme.of(context).colorScheme.error,
              foregroundColor:
                  Theme.of(context).colorScheme.onError,
            ),
            child: const Text('Да, удалить'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _busyIds.add(id));

    try {
      final db = await DatabaseHelper.instance.database;

      await db.transaction((txn) async {
        await txn.delete(
          'purchase_items',
          where: 'purchase_id = ?',
          whereArgs: [id],
        );

        await txn.delete(
          'purchase_warehouses',
          where: 'purchase_id = ?',
          whereArgs: [id],
        );

        final deleted = await txn.delete(
          'purchases',
          where: 'id = ? AND status = ?',
          whereArgs: [id, 'completed'],
        );

        if (deleted != 1) {
          throw Exception(
            'Операция не найдена или уже не завершена.',
          );
        }
      });
    } catch (e) {
      if (!mounted) return;

      setState(() => _busyIds.remove(id));

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось удалить операцию: $e'),
        ),
      );
      return;
    }

    if (!mounted) return;

    setState(() => _busyIds.remove(id));
    await _loadPurchases();
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$type №$id удалена.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_selectedIds.isEmpty ? 'Завершённые операции' : 'Выбрано: ${_selectedIds.length}'),
        actions: [
          if (_selectedIds.isNotEmpty) ...[
            IconButton(tooltip: 'Выбрать все', icon: const Icon(Icons.select_all), onPressed: () => setState(() => _selectedIds.addAll(_purchases.map((p) => p['id'] as int)))),
            IconButton(tooltip: 'Экспортировать выбранные', icon: const Icon(Icons.file_download_outlined), onPressed: _exportSelected),
            IconButton(tooltip: 'Объединить выбранные', icon: const Icon(Icons.merge_type_rounded), onPressed: _mergeSelected),
            IconButton(tooltip: 'Удалить выбранные', icon: const Icon(Icons.delete_outline), onPressed: _deleteSelected),
            IconButton(tooltip: 'Снять выделение', icon: const Icon(Icons.close), onPressed: () => setState(_selectedIds.clear)),
          ],
        ],
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(),
            )
          : _purchases.isEmpty
              ? RefreshIndicator(
                  onRefresh: _loadPurchases,
                  child: ListView(
                    physics:
                        const AlwaysScrollableScrollPhysics(),
                    children: const [
                      SizedBox(height: 180),
                      Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'Завершённых операций пока нет.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadPurchases,
                  child: ListView.builder(
                    physics:
                        const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(12),
                    itemCount: _purchases.length,
                    itemBuilder: (context, index) {
                      final purchase = _purchases[index];
                      final id = purchase['id'] as int;

                      final type =
                          purchase['operation_type']?.toString() ??
                              'Закупка';

                      final busy = _busyIds.contains(id);
                      final selected = _selectedIds.contains(id);

                      return Card(
                        child: ListTile(
                          leading: _selectedIds.isNotEmpty
                              ? Checkbox(value: selected, onChanged: busy ? null : (_) => _toggleSelected(id))
                              : Icon(
                                  type == 'Заказ'
                                      ? Icons.assignment_outlined
                                      : type == 'Перемещение'
                                          ? Icons.swap_horiz_rounded
                                          : Icons.shopping_cart_outlined,
                                ),
                          title: FutureBuilder<String>(
                            future: _titleFor(purchase),
                            builder: (context, snapshot) => Text(
                              snapshot.data ?? '$type №$id',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          subtitle: Text(
                            'Завершено: '
                            '${_formatDate(purchase['completed_at'])}',
                          ),
                          onLongPress: busy ? null : () => _toggleSelected(id),
                          onTap: busy ? null : _selectedIds.isNotEmpty ? () => _toggleSelected(id) : () => _openPurchase(purchase),
                          trailing: busy
                              ? const SizedBox(
                                  width: 24,
                                  height: 24,
                                  child:
                                      CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : PopupMenuButton<String>(
                                  tooltip: 'Действия',
                                  onSelected: (value) {
                                    switch (value) {
                                      case 'save':
                                        _exportPurchase(
                                          purchase,
                                          share: false,
                                        );
                                        break;
                                      case 'share':
                                        _exportPurchase(
                                          purchase,
                                          share: true,
                                        );
                                        break;
                                      case 'text':
                                        _sharePurchaseText(purchase);
                                        break;
                                      case 'delete':
                                        _deletePurchase(purchase);
                                        break;
                                    }
                                  },
                                  itemBuilder: (context) => [
                                    const PopupMenuItem(
                                      value: 'save',
                                      child: ListTile(
                                        leading: Icon(
                                          Icons.save_alt,
                                        ),
                                        title: Text(
                                          'Сохранить Excel',
                                        ),
                                        contentPadding:
                                            EdgeInsets.zero,
                                      ),
                                    ),
                                    PopupMenuItem(
                                      value: 'share',
                                      child: ListTile(
                                        leading: Icon(
                                          Icons.share_outlined,
                                        ),
                                        title: Text(
                                          'Поделиться / печать',
                                        ),
                                        contentPadding:
                                            EdgeInsets.zero,
                                      ),
                                    ),
                                    if (type == 'Перемещение')
                                      const PopupMenuItem(
                                        value: 'text',
                                        child: ListTile(
                                          leading: Icon(Icons.message_outlined),
                                          title: Text('Поделиться текстом'),
                                          contentPadding: EdgeInsets.zero,
                                        ),
                                      ),
                                    PopupMenuItem(
                                      value: 'delete',
                                      child: ListTile(
                                        leading: Icon(
                                          Icons.delete_outline,
                                        ),
                                        title: Text('Удалить'),
                                        contentPadding:
                                            EdgeInsets.zero,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}
