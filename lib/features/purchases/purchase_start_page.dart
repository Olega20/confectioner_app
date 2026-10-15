import 'package:flutter/material.dart';

import '../../data/database_helper.dart';
import 'purchase_product_page.dart';

class PurchaseStartPage extends StatefulWidget {
  const PurchaseStartPage({super.key, required this.operationType});

  final String operationType;

  @override
  State<PurchaseStartPage> createState() => _PurchaseStartPageState();
}

class _PurchaseStartPageState extends State<PurchaseStartPage> {
  List<Map<String, Object?>> _locations = [];
  final Set<String> _selectedKeys = {};
  bool _loading = true;

  String _key(Map<String, Object?> row) =>
      '${row['warehouse_id']}_${row['storage_location_id'] ?? 'none'}';

  @override
  void initState() {
    super.initState();
    _loadLocations();
  }

  Future<void> _loadLocations() async {
    try {
      final db = await DatabaseHelper.instance.database;
      final warehouses = await db.query('warehouses', orderBy: 'name COLLATE NOCASE');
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
        _locations = rows;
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

  void _continue() {
    if (_selectedKeys.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Выбери хотя бы один склад или место хранения.')),
      );
      return;
    }
    final selected = _locations.where((row) => _selectedKeys.contains(_key(row))).toList();
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PurchaseProductPage(
        warehouses: selected,
        operationType: widget.operationType,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('Новый ${widget.operationType.toLowerCase()}')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _locations.isEmpty
              ? const Center(
                  child: Text('Складов пока нет.\nСначала добавь склады в справочнике.', textAlign: TextAlign.center),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Row(
                        children: [
                          Icon(Icons.warehouse_outlined, color: theme.colorScheme.primary, size: 28),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Выбери склад и место хранения', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                                const SizedBox(height: 4),
                                Text('Можно выбрать несколько мест.', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                        children: [
                          for (final row in _locations)
                            Card(
                              margin: const EdgeInsets.only(bottom: 8),
                              child: CheckboxListTile(
                                value: _selectedKeys.contains(_key(row)),
                                onChanged: (checked) => setState(() {
                                  if (checked == true) {
                                    _selectedKeys.add(_key(row));
                                  } else {
                                    _selectedKeys.remove(_key(row));
                                  }
                                }),
                                secondary: Icon(
                                  row['storage_location_id'] == null ? Icons.warehouse_outlined : Icons.inventory_2_outlined,
                                  color: theme.colorScheme.primary,
                                ),
                                title: Text(row['warehouse_name']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w700)),
                                subtitle: Text((row['storage_location_name']?.toString() ?? '').isEmpty
                                    ? 'Весь склад (отдельных мест нет)'
                                    : 'Место хранения: ${row['storage_location_name']}'),
                                controlAffinity: ListTileControlAffinity.trailing,
                              ),
                            ),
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
