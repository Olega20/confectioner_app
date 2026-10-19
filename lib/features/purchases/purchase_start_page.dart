import 'package:flutter/material.dart';

import '../../data/database_helper.dart';
import 'purchase_product_page.dart';

class PurchaseStartPage extends StatefulWidget {
  const PurchaseStartPage({
    super.key,
    required this.operationType,
    this.databaseHelper,
    this.initialDeliveryDate,
  });

  final String operationType;
  final DatabaseHelper? databaseHelper;
  final DateTime? initialDeliveryDate;

  @override
  State<PurchaseStartPage> createState() => _PurchaseStartPageState();
}

class _PurchaseStartPageState extends State<PurchaseStartPage> {
  List<Map<String, Object?>> _warehouses = [];
  List<Map<String, Object?>> _locations = [];
  List<Map<String, Object?>> _drafts = [];
  final Set<String> _selectedKeys = {};
  bool _loading = true;

  DatabaseHelper get _databaseHelper =>
      widget.databaseHelper ?? DatabaseHelper.instance;

  bool get _isTransfer => widget.operationType == 'Перемещение';

  String _key(Map<String, Object?> row) =>
      '${row['warehouse_id']}_${row['storage_location_id'] ?? 'none'}';

  List<Map<String, Object?>> _locationsFor(int warehouseId) =>
      _locations.where((row) => row['warehouse_id'] == warehouseId).toList();

  bool _allSelected(List<Map<String, Object?>> rows) =>
      rows.isNotEmpty && rows.every((row) => _selectedKeys.contains(_key(row)));

  void _toggleRows(List<Map<String, Object?>> rows, bool selected) {
    setState(() {
      for (final row in rows) {
        if (selected) {
          _selectedKeys.add(_key(row));
        } else {
          _selectedKeys.remove(_key(row));
        }
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _loadLocations();
  }

  Future<void> _loadLocations() async {
    try {
      final db = await _databaseHelper.database;
      final warehouses = await db.query('warehouses', orderBy: 'name COLLATE NOCASE');
      final drafts = await db.query(
        'purchases',
        where: 'status = ? AND operation_type = ?',
        whereArgs: ['draft', widget.operationType],
        orderBy: 'updated_at DESC',
      );
      final rows = <Map<String, Object?>>[];
      for (final warehouse in warehouses) {
        final warehouseId = warehouse['id'] as int;
        final locations = await db.query(
          'storage_locations',
          where: 'warehouse_id = ?',
          whereArgs: [warehouseId],
          orderBy: 'name COLLATE NOCASE',
        );
        if (locations.isEmpty) {
          rows.add({
            'warehouse_id': warehouseId,
            'warehouse_name': warehouse['name'],
            'storage_location_id': null,
            'storage_location_name': '',
          });
        } else {
          for (final location in locations) {
            rows.add({
              'warehouse_id': warehouseId,
              'warehouse_name': warehouse['name'],
              'storage_location_id': location['id'],
              'storage_location_name': location['name'],
            });
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _warehouses = warehouses;
        _locations = rows;
        _drafts = drafts;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось загрузить места хранения: $e')),
      );
    }
  }

  Future<void> _resumeDraft(int purchaseId) async {
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => PurchaseProductPage(
        operationType: widget.operationType,
        warehouses: const [],
        databaseHelper: widget.databaseHelper,
        existingPurchaseId: purchaseId,
        initialDeliveryDate: widget.initialDeliveryDate,
      ),
    ));
    if (mounted) await _loadLocations();
  }

  Future<void> _continue() async {
    if (_selectedKeys.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_isTransfer
              ? 'Выбери хотя бы один склад.'
              : 'Выбери хотя бы один склад или место хранения.'),
        ),
      );
      return;
    }

    final selected = _isTransfer
        ? _warehouses
            .map((warehouse) => <String, Object?>{
                  'warehouse_id': warehouse['id'],
                  'warehouse_name': warehouse['name'],
                  'storage_location_id': null,
                  'storage_location_name': '',
                })
            .where((row) => _selectedKeys.contains(_key(row)))
            .toList()
        : _locations.where((row) => _selectedKeys.contains(_key(row))).toList();

    // Validate the chosen warehouse/location and operation category before
    // pushing the purchase screen. An empty product list must never create an
    // unfinishable draft purchase.
    try {
      final db = await _databaseHelper.database;
      final flag = switch (widget.operationType) {
        'Закупка' => 'p.purchase_enabled',
        'Перемещение' => 'p.transfer_enabled',
        _ => 'p.order_enabled',
      };

      var hasMatchingProducts = false;
      for (final row in selected) {
        final warehouseId = row['warehouse_id'] as int;
        final locationId = row['storage_location_id'];
        final rows = _isTransfer
            ? await db.rawQuery(
                'SELECT 1 FROM products p '
                'INNER JOIN product_warehouses pw ON pw.product_id = p.id '
                'WHERE pw.warehouse_id = ? AND $flag = 1 LIMIT 1',
                [warehouseId],
              )
            : await db.rawQuery(
                'SELECT 1 FROM products p '
                'INNER JOIN product_warehouses pw ON pw.product_id = p.id '
                'WHERE pw.warehouse_id = ? '
                'AND ${locationId == null ? 'pw.storage_location_id IS NULL' : 'pw.storage_location_id = ?'} '
                'AND $flag = 1 LIMIT 1',
                locationId == null ? [warehouseId] : [warehouseId, locationId],
              );
        if (rows.isNotEmpty) {
          hasMatchingProducts = true;
          break;
        }
      }

      if (!mounted) return;
      if (!hasMatchingProducts) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Нет подходящих товаров')),
        );
        return;
      }

      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => PurchaseProductPage(
          warehouses: selected,
          operationType: widget.operationType,
          databaseHelper: widget.databaseHelper,
          initialDeliveryDate: widget.initialDeliveryDate,
        ),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось проверить товары: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(_isTransfer ? 'Новое перемещение' : 'Новый ${widget.operationType.toLowerCase()}')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _warehouses.isEmpty
              ? const Center(
                  child: Text('Складов пока нет.\nСначала добавь склады в справочнике.',
                      textAlign: TextAlign.center),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Row(
                        children: [
                          Icon(Icons.warehouse_outlined,
                              color: theme.colorScheme.primary, size: 28),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _isTransfer ? 'Выбери склады назначения' : 'Выбери склад и места хранения',
                                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _isTransfer
                                      ? 'Можно выбрать несколько складов. Для каждого будут показаны все товары для перемещения.'
                                      : 'Отметь весь склад, чтобы выбрать все места, или раскрой список и убери ненужные.',
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_drafts.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Черновики — можно продолжить', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                            const SizedBox(height: 6),
                            SizedBox(
                              height: 86,
                              child: ListView(
                                scrollDirection: Axis.horizontal,
                                children: [
                                  for (final draft in _drafts)
                                    SizedBox(
                                      width: 280,
                                      child: Card(
                                        margin: const EdgeInsets.only(right: 8),
                                        child: ListTile(
                                          dense: true,
                                          leading: const Icon(Icons.restore),
                                          title: Text(widget.operationType),
                                          subtitle: Text('Обновлено: ${draft['updated_at'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis),
                                          trailing: const Icon(Icons.play_arrow),
                                          onTap: () => _resumeDraft(draft['id'] as int),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                        children: _isTransfer
                            ? [
                                for (final warehouse in _warehouses)
                                  Builder(builder: (context) {
                                    final row = <String, Object?>{
                                      'warehouse_id': warehouse['id'],
                                      'storage_location_id': null,
                                    };
                                    return Card(
                                      margin: const EdgeInsets.only(bottom: 8),
                                      child: CheckboxListTile(
                                        value: _selectedKeys.contains(_key(row)),
                                        onChanged: (checked) => _toggleRows([row], checked == true),
                                        secondary: Icon(Icons.warehouse_outlined, color: theme.colorScheme.primary),
                                        title: Text(warehouse['name'].toString(), style: const TextStyle(fontWeight: FontWeight.w700)),
                                        subtitle: const Text('Все места хранения этого склада'),
                                        controlAffinity: ListTileControlAffinity.trailing,
                                      ),
                                    );
                                  }),
                              ]
                            : [
                                for (final warehouse in _warehouses)
                                  Builder(builder: (context) {
                                    final warehouseId = warehouse['id'] as int;
                                    final rows = _locationsFor(warehouseId);
                                    final allSelected = _allSelected(rows);
                                    return Card(
                                      margin: const EdgeInsets.only(bottom: 8),
                                      child: ExpansionTile(
                                        leading: Checkbox(
                                          value: allSelected,
                                          onChanged: (checked) => _toggleRows(rows, checked == true),
                                        ),
                                        title: Text(warehouse['name'].toString(), style: const TextStyle(fontWeight: FontWeight.w800)),
                                        subtitle: Text(allSelected
                                            ? 'Выбраны все места'
                                            : 'Выбрано мест: ${rows.where((row) => _selectedKeys.contains(_key(row))).length} из ${rows.length}'),
                                        children: [
                                          for (final row in rows)
                                            Padding(
                                              padding: const EdgeInsets.only(left: 18),
                                              child: CheckboxListTile(
                                                value: _selectedKeys.contains(_key(row)),
                                                onChanged: (checked) => _toggleRows([row], checked == true),
                                                secondary: Icon(
                                                  row['storage_location_id'] == null
                                                      ? Icons.warehouse_outlined
                                                      : Icons.inventory_2_outlined,
                                                  color: theme.colorScheme.primary,
                                                ),
                                                title: Text(
                                                  (row['storage_location_name']?.toString() ?? '').isEmpty
                                                      ? 'Весь склад (отдельных мест нет)'
                                                      : row['storage_location_name'].toString(),
                                                ),
                                                controlAffinity: ListTileControlAffinity.trailing,
                                              ),
                                            ),
                                        ],
                                      ),
                                    );
                                  }),
                              ],
                      ),
                    ),
                    SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: _continue,
                            icon: const Icon(Icons.arrow_forward),
                            label: const Text('Далее'),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}
