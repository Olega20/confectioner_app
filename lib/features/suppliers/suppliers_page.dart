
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

    final links = await db.query(
      'product_suppliers',
      where: 'supplier_id = ?',
      whereArgs: [supplier['id']],
      limit: 1,
    );

    if (!mounted) return;

    if (links.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Нельзя удалить поставщика: он назначен одному или '
            'нескольким товарам. Сначала измените карточки этих товаров.',
          ),
          duration: Duration(seconds: 4),
        ),
      );
      return;
    }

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
      await db.delete(
        'suppliers',
        where: 'id = ?',
        whereArgs: [supplier['id']],
      );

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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Список поставщиков'),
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

                    return Card(
                      child: ListTile(
                        leading: const Icon(
                          Icons.local_shipping_outlined,
                        ),
                        title: Text(
                          supplier['name'] as String,
                        ),
                        subtitle: Text(
                          supplier['payment_method']?.toString() ??
                              'Наличный расчёт',
                        ),
                        onTap: () => _editSupplier(
                          supplier: supplier,
                        ),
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
