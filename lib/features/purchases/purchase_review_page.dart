
import 'package:flutter/material.dart';

import '../../data/database_helper.dart';

class PurchaseReviewPage extends StatefulWidget {
  const PurchaseReviewPage({
    super.key,
    required this.purchaseId,
    required this.operationType,
  });

  final int purchaseId;
  final String operationType;

  @override
  State<PurchaseReviewPage> createState() => _PurchaseReviewPageState();
}

class _PurchaseReviewPageState extends State<PurchaseReviewPage> {
  bool _loading = true;
  bool _finishing = false;
  List<Map<String, Object?>> _items = [];

  @override
  void initState() {
    super.initState();
    _loadItems();
  }

  Future<void> _loadItems() async {
    try {
      final db = await DatabaseHelper.instance.database;
      final rows = await db.query(
        'purchase_items',
        where: 'purchase_id = ? AND quantity > 0',
        whereArgs: [widget.purchaseId],
        orderBy: 'warehouse_name COLLATE NOCASE, item_order',
      );

      if (!mounted) return;
      setState(() {
        _items = rows;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось загрузить итог: $e')),
      );
    }
  }

  DateTime _nextDeliveryDate(DateTime completedAt, String schedule) {
    final days = schedule.split(',').map((value) => int.tryParse(value.trim())).whereType<int>().where((day) => day >= 1 && day <= 7).toSet();
    var candidate = DateTime(completedAt.year, completedAt.month, completedAt.day).add(const Duration(days: 1));
    if (days.isEmpty) return candidate;
    for (var i = 0; i < 7; i++) {
      if (days.contains(candidate.weekday)) return candidate;
      candidate = candidate.add(const Duration(days: 1));
    }
    return candidate;
  }

  Future<void> _complete() async {
    if (_finishing) return;

    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Нельзя завершить операцию без указанных количеств.'),
        ),
      );
      return;
    }

    setState(() => _finishing = true);

    try {
      final db = await DatabaseHelper.instance.database;
      final completedAt = DateTime.now();
      final now = completedAt.toIso8601String();
      final items = await db.query(
        'purchase_items',
        where: 'purchase_id = ? AND quantity > 0',
        whereArgs: [widget.purchaseId],
      );
      if (widget.operationType != 'Перемещение') {
        for (final item in items) {
          final supplierName = item['supplier_name']?.toString().trim() ?? '';
          var schedule = '';
          if (supplierName.isNotEmpty) {
            final supplierRows = await db.query(
              'suppliers',
              columns: ['delivery_days'],
              where: 'name = ? COLLATE NOCASE',
              whereArgs: [supplierName],
              limit: 1,
            );
            if (supplierRows.isNotEmpty) {
              schedule = supplierRows.first['delivery_days']?.toString() ?? '';
            }
          }
          final deliveryDate = widget.operationType == 'Закупка'
              ? DateTime(completedAt.year, completedAt.month, completedAt.day)
              : _nextDeliveryDate(completedAt, schedule);
          await db.update(
            'purchase_items',
            {
              'delivery_date': '${deliveryDate.year.toString().padLeft(4, '0')}-${deliveryDate.month.toString().padLeft(2, '0')}-${deliveryDate.day.toString().padLeft(2, '0')}',
              'is_received': 0,
            },
            where: 'id = ?',
            whereArgs: [item['id']],
          );
        }
      }

      await db.update(
        'purchases',
        {
          'status': 'completed',
          'completed_at': now,
          'updated_at': now,
        },
        where: 'id = ? AND status = ?',
        whereArgs: [widget.purchaseId, 'draft'],
      );

      if (!mounted) return;
      Navigator.of(context).pop(-1);
    } catch (e) {
      if (!mounted) return;
      setState(() => _finishing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось завершить операцию: $e')),
      );
    }
  }

  Map<String, List<Map<String, Object?>>> get _groupedItems {
    final groups = <String, List<Map<String, Object?>>>{};

    for (final item in _items) {
      final warehouse = item['warehouse_name']?.toString() ?? 'Без склада';
      groups.putIfAbsent(warehouse, () => []).add(item);
    }

    return groups;
  }

  String _formatQuantity(Object? value) {
    if (value == null) return '';
    final number = value is num ? value : num.tryParse(value.toString());
    if (number == null) return value.toString();
    return number == number.roundToDouble()
        ? number.toInt().toString()
        : number.toString();
  }

  @override
  Widget build(BuildContext context) {
    final groups = _groupedItems;

    return Scaffold(
      appBar: AppBar(
        title: Text('Итог: ${widget.operationType.toLowerCase()}'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Row(
                    children: [
                      const Icon(Icons.fact_check_outlined),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Проверь количество перед завершением',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: _items.isEmpty
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.all(24),
                            child: Text(
                              'Нет товаров с указанным количеством.\n'
                              'Вернись к товарам и введи количество '
                              'хотя бы для одной позиции.',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        )
                      : ListView(
                          padding: const EdgeInsets.only(bottom: 12),
                          children: [
                            for (final entry in groups.entries) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16, 18, 16, 8,
                                ),
                                child: Text(
                                  entry.key,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleLarge
                                      ?.copyWith(
                                        fontWeight: FontWeight.bold,
                                      ),
                                ),
                              ),
                              for (final item in entry.value)
                                ListTile(
                                  leading: const Icon(
                                    Icons.inventory_2_outlined,
                                  ),
                                  title: Text(
                                    item['product_name']?.toString() ?? '',
                                  ),
                                  subtitle: Text(
                                    [
                                      if ((item['storage_location_name']?.toString() ?? '').isNotEmpty)
                                        'Место: ${item['storage_location_name']}',
                                      '${_formatQuantity(item['quantity'])} ${item['unit'] ?? 'шт'}',
                                    ].join(' • '),
                                  ),
                                  trailing: const Icon(Icons.edit_outlined),
                                  onTap: () {
                                    final index =
                                        item['item_order'] as int? ?? -1;
                                    Navigator.of(context).pop(index);
                                  },
                                ),
                            ],
                          ],
                        ),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _finishing ? null : _complete,
                        icon: const Icon(Icons.check_circle_outline),
                        label: Text(
                          _finishing ? 'Завершение…' : 'Завершить',
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
