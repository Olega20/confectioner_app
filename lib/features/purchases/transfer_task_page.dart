import 'dart:typed_data';

import 'package:excel_plus/excel_plus.dart';
import 'package:flutter/material.dart' hide Border, BorderStyle;
import 'package:share_plus/share_plus.dart';

import '../../data/database_helper.dart';

class TransferTaskPage extends StatefulWidget {
  const TransferTaskPage({super.key});

  @override
  State<TransferTaskPage> createState() => _TransferTaskPageState();
}

class _TransferTaskPageState extends State<TransferTaskPage> {
  List<Map<String, Object?>> _warehouses = [];
  List<Map<String, Object?>> _locations = [];
  List<Map<String, Object?>> _products = [];
  final Map<int, TextEditingController> _quantities = {};
  int? _warehouseId;
  int? _locationId;
  bool _loading = true;
  bool _loadingProducts = false;

  @override
  void initState() {
    super.initState();
    _loadWarehouses();
  }

  @override
  void dispose() {
    for (final controller in _quantities.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _loadWarehouses() async {
    try {
      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('warehouses', orderBy: 'name COLLATE NOCASE');
      final locations = <Map<String, Object?>>[];
      for (final warehouse in rows) {
        final items = await db.query(
          'storage_locations',
          where: 'warehouse_id = ?',
          whereArgs: [warehouse['id']],
          orderBy: 'name COLLATE NOCASE',
        );
        if (items.isEmpty) {
          locations.add({
            'id': null,
            'warehouse_id': warehouse['id'],
            'name': 'Весь склад (отдельных мест нет)',
          });
        } else {
          locations.addAll(items.map((item) => {
            ...item,
            'name': item['name'],
          }));
        }
      }
      if (!mounted) return;
      setState(() {
        _warehouses = rows;
        _locations = locations;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось загрузить склады: $e')),
      );
    }
  }

  Future<void> _selectWarehouse(int? id) async {
    final warehouseLocations = _locations.where((location) => location['warehouse_id'] == id).toList();
    setState(() {
      _warehouseId = id;
      _locationId = warehouseLocations.isEmpty ? null : warehouseLocations.first['id'] as int?;
      _loadingProducts = id != null;
      _products = [];
      for (final controller in _quantities.values) {
        controller.dispose();
      }
      _quantities.clear();
    });
    if (id == null) {
      setState(() => _loadingProducts = false);
      return;
    }
    try {
      final db = await DatabaseHelper.instance.database;
      final locationCondition = _locationId == null
          ? 'pw.storage_location_id IS NULL'
          : 'pw.storage_location_id = ?';
      final rows = await db.rawQuery('''
        SELECT p.id, p.name, pw.storage_location_id, sl.name AS storage_location_name
        FROM products p
        INNER JOIN product_warehouses pw ON pw.product_id = p.id
        LEFT JOIN storage_locations sl ON sl.id = pw.storage_location_id
        WHERE pw.warehouse_id = ? AND $locationCondition AND p.transfer_enabled = 1
        ORDER BY p.name COLLATE NOCASE
      ''', _locationId == null ? [id] : [id, _locationId]);
      if (!mounted) return;
      setState(() {
        _products = rows;
        for (final product in rows) {
          _quantities[product['id'] as int] = TextEditingController();
        }
        _loadingProducts = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingProducts = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось загрузить товары для перемещения: $e')),
      );
    }
  }

  Future<void> _selectLocation(int? id) async {
    if (_warehouseId == null) return;
    setState(() {
      _locationId = id;
      _loadingProducts = true;
      _products = [];
      for (final controller in _quantities.values) {
        controller.dispose();
      }
      _quantities.clear();
    });
    try {
      final db = await DatabaseHelper.instance.database;
      final locationCondition = id == null
          ? 'pw.storage_location_id IS NULL'
          : 'pw.storage_location_id = ?';
      final rows = await db.rawQuery('''
        SELECT p.id, p.name, pw.storage_location_id, sl.name AS storage_location_name
        FROM products p
        INNER JOIN product_warehouses pw ON pw.product_id = p.id
        LEFT JOIN storage_locations sl ON sl.id = pw.storage_location_id
        WHERE pw.warehouse_id = ? AND $locationCondition AND p.transfer_enabled = 1
        ORDER BY p.name COLLATE NOCASE
      ''', id == null ? [_warehouseId] : [_warehouseId, id]);
      if (!mounted) return;
      setState(() {
        _products = rows;
        for (final product in rows) {
          _quantities[product['id'] as int] = TextEditingController();
        }
        _loadingProducts = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingProducts = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось загрузить товары для перемещения: $e')),
      );
    }
  }

  String _formatNumber(num value) =>
      value == value.roundToDouble() ? value.toInt().toString() : value.toString();

  String _taskText(String warehouseName, List<Map<String, Object?>> selected) {
    final buffer = StringBuffer()
      ..writeln('Задание на перемещение')
      ..writeln('Склад назначения: $warehouseName')
      ..writeln();
    for (final product in selected) {
      buffer.writeln(
        '• ${product['name']} — ${_formatNumber(product['task_quantity'] as num)}'
        '${(product['storage_location_name']?.toString() ?? '').isNotEmpty ? ' (место хранения: ${product['storage_location_name']})' : ''}',
      );
    }
    return buffer.toString().trim();
  }

  Future<Uint8List> _createTaskExcel(
    String warehouseName,
    List<Map<String, Object?>> selected,
  ) async {
    final excel = Excel.createExcel();
    final sheet = excel['Задание'];
    sheet.appendRow([
      TextCellValue('Склад назначения'),
      TextCellValue(warehouseName),
    ]);
    sheet.appendRow([
      TextCellValue('Товар'),
      TextCellValue('Место хранения'),
      TextCellValue('Количество'),
    ]);
    for (final product in selected) {
      final quantity = product['task_quantity'] as num;
      sheet.appendRow([
        TextCellValue(product['name'].toString()),
        TextCellValue(product['storage_location_name']?.toString() ?? ''),
        quantity % 1 == 0
            ? IntCellValue(quantity.toInt())
            : DoubleCellValue(quantity.toDouble()),
      ]);
    }
    for (var column = 0; column < 3; column++) {
      sheet.setColumnWidth(column, [36.0, 28.0, 16.0][column]);
    }
    final bytes = excel.encode();
    if (bytes == null || bytes.isEmpty) {
      throw Exception('Не удалось сформировать Excel-файл.');
    }
    return Uint8List.fromList(bytes);
  }

  Future<void> _shareTaskExcel(
    String warehouseName,
    List<Map<String, Object?>> selected,
  ) async {
    try {
      final bytes = await _createTaskExcel(warehouseName, selected);
      if (!mounted) return;
      final date = DateTime.now();
      final fileName = 'Перемещение_${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}.xlsx';
      await SharePlus.instance.share(
        ShareParams(
          title: 'Задание на перемещение — $warehouseName',
          files: [
            XFile.fromData(
              bytes,
              name: fileName,
              mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            ),
          ],
          fileNameOverrides: [fileName],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось подготовить Excel: $e')),
      );
    }
  }

  Future<void> _shareTaskText(
    String warehouseName,
    List<Map<String, Object?>> selected,
  ) async {
    try {
      await SharePlus.instance.share(
        ShareParams(
          title: 'Задание на перемещение — $warehouseName',
          text: _taskText(warehouseName, selected),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось передать текст задания: $e')),
      );
    }
  }

  Future<void> _createTask() async {
    final selected = <Map<String, Object?>>[];
    for (final product in _products) {
      final id = product['id'] as int;
      final raw = _quantities[id]?.text.trim() ?? '';
      if (raw.isEmpty) continue;
      final quantity = num.tryParse(raw.replaceAll(',', '.'));
      if (quantity == null || !quantity.isFinite || quantity <= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Проверь количество для «${product['name']}». Укажи число больше нуля.')),
        );
        return;
      }
      selected.add({...product, 'task_quantity': quantity});
    }
    if (selected.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Укажи количество хотя бы для одного товара.')),
      );
      return;
    }
    final warehouse = _warehouses.firstWhere((w) => w['id'] == _warehouseId);
    final selectedLocation = _locations.firstWhere(
      (location) => location['warehouse_id'] == _warehouseId && location['id'] == _locationId,
      orElse: () => {'name': 'Весь склад'},
    );
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Задание на перемещение'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Склад: ${warehouse['name']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                Text('Место хранения: ${selectedLocation['name'] ?? 'Весь склад'}'),
                const SizedBox(height: 12),
                for (final product in selected)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.inventory_2_outlined, size: 19),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(product['name'].toString(), style: const TextStyle(fontWeight: FontWeight.w600)),
                              if ((product['storage_location_name']?.toString() ?? '').isNotEmpty)
                                Text('Место хранения: ${product['storage_location_name']}'),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(_formatNumber(product['task_quantity'] as num), style: const TextStyle(fontWeight: FontWeight.w800)),
                      ],
                    ),
                  ),
                const Divider(),
                const Text('Задание не меняет остатки и не сохраняется в истории.'),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Закрыть'),
          ),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.pop(dialogContext);
              _shareTaskText('${warehouse['name']} — ${selectedLocation['name'] ?? 'Весь склад'}', selected);
            },
            icon: const Icon(Icons.chat_outlined),
            label: const Text('Текст'),
          ),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(dialogContext);
              _shareTaskExcel('${warehouse['name']} — ${selectedLocation['name'] ?? 'Весь склад'}', selected);
            },
            icon: const Icon(Icons.file_download_outlined),
            label: const Text('Excel'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Перемещение')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _warehouses.isEmpty
              ? const Center(child: Text('Сначала добавь физический склад в справочнике.', textAlign: TextAlign.center))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Склад назначения', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                            const SizedBox(height: 6),
                            const Text('Показываются только товары, привязанные к выбранному складу, у которых включён признак «Перемещение».'),
                            const SizedBox(height: 14),
                            DropdownButtonFormField<int>(
                              initialValue: _warehouseId,
                              isExpanded: true,
                              decoration: const InputDecoration(labelText: 'Выбери склад'),
                              items: [
                                for (final warehouse in _warehouses)
                                  DropdownMenuItem<int>(
                                    value: warehouse['id'] as int,
                                    child: Text(warehouse['name'] as String, overflow: TextOverflow.ellipsis),
                                  ),
                              ],
                              onChanged: _selectWarehouse,
                            ),
                            const SizedBox(height: 12),
                            DropdownButtonFormField<int?>(
                              key: ValueKey('transfer-location-$_warehouseId-$_locationId'),
                              initialValue: _locationId,
                              isExpanded: true,
                              decoration: const InputDecoration(labelText: 'Место хранения'),
                              items: [
                                for (final location in _locations.where((item) => item['warehouse_id'] == _warehouseId))
                                  DropdownMenuItem<int?>(
                                    value: location['id'] as int?,
                                    child: Text(location['name']?.toString() ?? 'Весь склад', overflow: TextOverflow.ellipsis),
                                  ),
                              ],
                              onChanged: _warehouseId == null ? null : _selectLocation,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_loadingProducts)
                      const Padding(padding: EdgeInsets.all(36), child: Center(child: CircularProgressIndicator()))
                    else if (_warehouseId != null && _products.isEmpty)
                      const Card(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Column(
                            children: [
                              Icon(Icons.inventory_2_outlined, size: 38),
                              SizedBox(height: 10),
                              Text('Нет товаров для перемещения на этом складе.', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w700)),
                              SizedBox(height: 6),
                              Text('Проверь привязку товара к складу и признак «Перемещение» в карточке товара.', textAlign: TextAlign.center),
                            ],
                          ),
                        ),
                      )
                    else if (_warehouseId != null) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                        child: Text('Товары для задания', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                      ),
                      for (final product in _products)
                        Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            child: Row(
                              children: [
                                Container(
                                  width: 42,
                                  height: 42,
                                  decoration: BoxDecoration(color: theme.colorScheme.primaryContainer, borderRadius: BorderRadius.circular(13)),
                                  child: Icon(Icons.inventory_2_outlined, color: theme.colorScheme.onPrimaryContainer),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(product['name'].toString(), style: const TextStyle(fontWeight: FontWeight.w700)),
                                      if ((product['storage_location_name']?.toString() ?? '').isNotEmpty)
                                        Text(product['storage_location_name'].toString(), style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),
                                SizedBox(
                                  width: 94,
                                  child: TextField(
                                    controller: _quantities[product['id'] as int],
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                    textAlign: TextAlign.center,
                                    decoration: const InputDecoration(labelText: 'Кол-во', hintText: '0'),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _createTask,
                        icon: const Icon(Icons.assignment_turned_in_outlined),
                        label: const Text('Сформировать задание'),
                      ),
                    ],
                  ],
                ),
    );
  }
}
