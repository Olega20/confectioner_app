
import 'package:flutter/material.dart';

import '../../data/database_helper.dart';

class SuppliersPage extends StatefulWidget {
  const SuppliersPage({super.key});

  @override
  State<SuppliersPage> createState() => _SuppliersPageState();
}

class _SuppliersPageState extends State<SuppliersPage> {
  List<Map<String, Object?>> _suppliers = [];
  bool _loading = true;
  final Set<int> _selectedIds = {};

  @override
  void initState() {
    super.initState();
    _loadSuppliers();
  }

  Future<void> _loadSuppliers() async {
    final db = await DatabaseHelper.instance.database;

    final rows = await db.query(
      'suppliers',
      orderBy: 'name COLLATE NOCASE',
    );

    if (!mounted) return;

    setState(() {
      _suppliers = rows;
      _loading = false;
    });
  }

  static const _paymentMethods = [
    'Наличный расчёт',
    'Безналичный расчёт',
  ];

  Future<void> _editSupplier({
    Map<String, Object?>? supplier,
  }) async {
    final formKey = GlobalKey<FormState>();

    String enteredName =
        supplier == null ? '' : supplier['name'] as String;
    String selectedPaymentMethod =
        _paymentMethods.contains(supplier?['payment_method'])
            ? supplier!['payment_method'] as String
            : _paymentMethods.first;

    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text(
              supplier == null
                  ? 'Добавить поставщика'
                  : 'Редактировать поставщика',
            ),
            content: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      initialValue: enteredName,
                      autofocus: true,
                      maxLength: 120,
                      decoration: const InputDecoration(
                        labelText: 'Название поставщика',
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Введите название поставщика';
                        }
                        return null;
                      },
                      onSaved: (value) {
                        enteredName = value?.trim() ?? '';
                      },
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: selectedPaymentMethod,
                      decoration: const InputDecoration(
                        labelText: 'Способ оплаты',
                        border: OutlineInputBorder(),
                      ),
                      items: _paymentMethods
                          .map(
                            (method) => DropdownMenuItem(
                              value: method,
                              child: Text(method),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null) return;
                        setDialogState(
                          () => selectedPaymentMethod = value,
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () {
                  if (formKey.currentState!.validate()) {
                    formKey.currentState!.save();
                    Navigator.pop(dialogContext, {
                      'name': enteredName,
                      'payment_method': selectedPaymentMethod,
                    });
                  }
                },
                child: const Text('Сохранить'),
              ),
            ],
          ),
        );
      },
    );

    if (result == null || result['name']!.isEmpty || !mounted) return;

    final name = result['name']!;
    final paymentMethod = result['payment_method']!;
    final db = await DatabaseHelper.instance.database;

    try {
      if (supplier == null) {
        await db.insert('suppliers', {
          'name': name,
          'payment_method': paymentMethod,
        });
      } else {
        await db.update(
          'suppliers',
          {
            'name': name,
            'payment_method': paymentMethod,
          },
          where: 'id = ?',
          whereArgs: [supplier['id']],
        );
      }

      await _loadSuppliers();
    } catch (_) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Не удалось сохранить поставщика. '
            'Возможно, такое имя уже существует.',
          ),
        ),
      );
    }
  }

  Future<void> _deleteSupplier(
    Map<String, Object?> supplier,
  ) async {
    final db = await DatabaseHelper.instance.database;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Удалить поставщика?'),
          content: Text(
            'Поставщик «${supplier['name']}» будет удалён.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Удалить'),
            ),
          ],
        );
      },
    );

    if (confirm != true || !mounted) return;

    try {
      final id = supplier['id'] as int;
      await db.transaction((txn) async {
        await txn.delete('product_warehouse_suppliers', where: 'supplier_id = ?', whereArgs: [id]);
        await txn.delete('product_suppliers', where: 'supplier_id = ?', whereArgs: [id]);
        await txn.delete('suppliers', where: 'id = ?', whereArgs: [id]);
      });

      await _loadSuppliers();
    } catch (_) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Не удалось удалить поставщика.'),
        ),
      );
    }
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить выбранных поставщиков?'),
        content: Text('Будет удалено поставщиков: ${_selectedIds.length}. Их связи с товарами будут удалены, сохранённые названия в строках закупок останутся.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Нет')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Да, удалить')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ids = _selectedIds.toList();
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      for (final id in ids) {
        await txn.delete('product_warehouse_suppliers', where: 'supplier_id = ?', whereArgs: [id]);
        await txn.delete('product_suppliers', where: 'supplier_id = ?', whereArgs: [id]);
        await txn.delete('suppliers', where: 'id = ?', whereArgs: [id]);
      }
    });
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    await _loadSuppliers();
  }

  void _toggleSelected(int id) {
    setState(() { if (!_selectedIds.add(id)) _selectedIds.remove(id); });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_selectedIds.isEmpty ? 'Список поставщиков' : 'Выбрано: ${_selectedIds.length}'),
        actions: [
          if (_selectedIds.isNotEmpty) ...[
            IconButton(tooltip: 'Выбрать всех', icon: const Icon(Icons.select_all), onPressed: () => setState(() => _selectedIds.addAll(_suppliers.map((s) => s['id'] as int)))),
            IconButton(tooltip: 'Удалить выбранных', icon: const Icon(Icons.delete_outline), onPressed: _deleteSelected),
            IconButton(tooltip: 'Снять выделение', icon: const Icon(Icons.close), onPressed: () => setState(_selectedIds.clear)),
          ],
        ],
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(),
            )
          : _suppliers.isEmpty
              ? const Center(
                  child: Text(
                    'Поставщиков пока нет.\n'
                    'Нажмите +, чтобы добавить поставщика.',
                    textAlign: TextAlign.center,
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: _suppliers.length,
                  separatorBuilder: (_, index) =>
                      const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final supplier = _suppliers[index];
                    final id = supplier['id'] as int;
                    final selected = _selectedIds.contains(id);

                    return Card(
                      child: ListTile(
                        leading: _selectedIds.isNotEmpty
                            ? Checkbox(value: selected, onChanged: (_) => _toggleSelected(id))
                            : const Icon(Icons.local_shipping_outlined),
                        title: Text(
                          supplier['name'] as String,
                        ),
                        subtitle: Text(
                          supplier['payment_method']?.toString() ??
                              'Наличный расчёт',
                        ),
                        onLongPress: () => _toggleSelected(id),
                        onTap: _selectedIds.isNotEmpty
                            ? () => _toggleSelected(id)
                            : () => _editSupplier(supplier: supplier),
                        trailing: IconButton(
                          tooltip: 'Удалить поставщика',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _deleteSupplier(supplier),
                        ),
                      ),
                    );
                  },
                ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _editSupplier(),
        tooltip: 'Добавить поставщика',
        child: const Icon(Icons.add),
      ),
    );
  }
}
