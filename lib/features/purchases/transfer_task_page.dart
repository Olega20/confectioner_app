import 'package:flutter/material.dart';

import '../../data/database_helper.dart';

class TransferTaskPage extends StatefulWidget {
  const TransferTaskPage({super.key});

  @override
  State<TransferTaskPage> createState() => _TransferTaskPageState();
}

class _TransferTaskPageState extends State<TransferTaskPage> {
  List<Map<String, Object?>> _warehouses = [];
  List<Map<String, Object?>> _products = [];
  final Map<int, TextEditingController> _quantities = {};
  int? _warehouseId;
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
      if (!mounted) return;
      setState(() {
        _warehouses = rows;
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
    setState(() {
      _warehouseId = id;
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
      final rows = await db.rawQuery('''
        SELECT p.id, p.name, pw.storage_location_id, sl.name AS storage_location_name
        FROM products p
        INNER JOIN product_warehouses pw ON pw.product_id = p.id
        LEFT JOIN storage_locations sl ON sl.id = pw.storage_location_id
        WHERE pw.warehouse_id = ? AND p.transfer_enabled = 1
        ORDER BY p.name COLLATE NOCASE
      ''', [id]);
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
                Text('Склад назначения: ${warehouse['name']}', style: const TextStyle(fontWeight: FontWeight.w700)),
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
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Закрыть')),
          FilledButton.icon(
            onPressed: () {
              final lines = [
                'Задание на перемещение',
                'Склад назначения: ${warehouse['name']}',
                '',
                for (final product in selected)
                  '${product['name']} — ${_formatNumber(product['task_quantity'] as num)}${(product['storage_location_name']?.toString() ?? '').isEmpty ? '' : ' (место хранения: ${product['storage_location_name']})'}',
              ].join('\n');
              Navigator.pop(dialogContext);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Состав задания подготовлен. Для передачи в файл уточним нужный формат.')),
              );
            },
            icon: const Icon(Icons.check),
            label: const Text('Готово'),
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
                              value: _warehouseId,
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
