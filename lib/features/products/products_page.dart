
import 'package:flutter/material.dart';

import '../../data/database_helper.dart';

class ProductsPage extends StatefulWidget {
  const ProductsPage({super.key});

  @override
  State<ProductsPage> createState() => _ProductsPageState();
}

class _ProductsPageState extends State<ProductsPage> {
  List<Map<String, Object?>> _products = [];
  bool _isLoading = true;
  String _searchQuery = '';
  String _filter = 'Все';

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    final db = await DatabaseHelper.instance.database;
    final products = await db.query(
      'products',
      orderBy: 'name COLLATE NOCASE',
    );

    if (!mounted) return;

    setState(() {
      _products = products;
      _isLoading = false;
    });
  }

  List<Map<String, Object?>> get _filteredProducts {
    final query = _searchQuery.trim().toLowerCase();

    return _products.where((product) {
      final name = (product['name'] as String).toLowerCase();
      final matchesSearch = name.contains(query);
      final purchaseEnabled = product['purchase_enabled'] == 1;
      final orderEnabled = product['order_enabled'] == 1;

      final matchesFilter = switch (_filter) {
        'Закуп' => purchaseEnabled,
        'Заказ' => orderEnabled,
        _ => true,
      };

      return matchesSearch && matchesFilter;
    }).toList();
  }

  Future<void> _editProduct({Map<String, Object?>? product}) async {
    final db = await DatabaseHelper.instance.database;
    final suppliers = await db.query(
      'suppliers',
      orderBy: 'name COLLATE NOCASE',
    );

    final productId = product?['id'] as int?;
    int? primarySupplierId;
    final backupSupplierIds = <int>{};

    if (productId != null) {
      final links = await db.query(
        'product_suppliers',
        where: 'product_id = ?',
        whereArgs: [productId],
      );

      for (final link in links) {
        final supplierId = link['supplier_id'] as int;
        if (link['is_primary'] == 1) {
          primarySupplierId = supplierId;
        } else {
          backupSupplierIds.add(supplierId);
        }
      }
    }

    if (!mounted) return;

    final result = await showDialog<_ProductFormResult>(
      context: context,
      builder: (_) => _ProductFormDialog(
        product: product,
        suppliers: suppliers,
        initialPrimarySupplierId: primarySupplierId,
        initialBackupSupplierIds: backupSupplierIds,
      ),
    );

    if (result == null || !mounted) return;

    await db.transaction((txn) async {
      final values = <String, Object?>{
        'name': result.name,
        'purchase_enabled': result.purchaseEnabled ? 1 : 0,
        'order_enabled': result.orderEnabled ? 1 : 0,
      };

      int savedProductId;

      if (productId == null) {
        savedProductId = await txn.insert('products', values);
      } else {
        await txn.update(
          'products',
          values,
          where: 'id = ?',
          whereArgs: [productId],
        );
        savedProductId = productId;
      }

      await txn.delete(
        'product_suppliers',
        where: 'product_id = ?',
        whereArgs: [savedProductId],
      );

      final primaryId = result.primarySupplierId;

      if (primaryId != null) {
        await txn.insert('product_suppliers', {
          'product_id': savedProductId,
          'supplier_id': primaryId,
          'is_primary': 1,
        });
      }

      for (final supplierId in result.backupSupplierIds) {
        if (supplierId == primaryId) continue;

        await txn.insert('product_suppliers', {
          'product_id': savedProductId,
          'supplier_id': supplierId,
          'is_primary': 0,
        });
      }
    });

    await _loadData();
  }

  Future<void> _deleteProduct(Map<String, Object?> product) async {
    final id = product['id'] as int;
    final name = product['name'] as String;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Удалить товар?'),
          content: Text('Удалить товар «$name»?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Удалить'),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;

    final db = await DatabaseHelper.instance.database;

    await db.delete(
      'product_suppliers',
      where: 'product_id = ?',
      whereArgs: [id],
    );

    await db.delete(
      'products',
      where: 'id = ?',
      whereArgs: [id],
    );

    await _loadData();
  }

  @override
  Widget build(BuildContext context) {
    final products = _filteredProducts;

    return Scaffold(
      appBar: AppBar(title: const Text('Список товаров')),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    decoration: const InputDecoration(
                      labelText: 'Поиск товара',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) {
                      setState(() => _searchQuery = value);
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'Все', label: Text('Все')),
                      ButtonSegment(value: 'Закуп', label: Text('Закуп')),
                      ButtonSegment(value: 'Заказ', label: Text('Заказ')),
                    ],
                    selected: {_filter},
                    onSelectionChanged: (selection) {
                      setState(() => _filter = selection.first);
                    },
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: products.isEmpty
                      ? const Center(child: Text('Товары не найдены.'))
                      : ListView.builder(
                          itemCount: products.length,
                          itemBuilder: (context, index) {
                            final product = products[index];
                            final purchaseEnabled =
                                product['purchase_enabled'] == 1;
                            final orderEnabled =
                                product['order_enabled'] == 1;

                            return ListTile(
                              title: Text(product['name'] as String),
                              subtitle: Text([
                                if (purchaseEnabled) 'Закуп',
                                if (orderEnabled) 'Заказ',
                                if (!purchaseEnabled && !orderEnabled)
                                  'Без отметок',
                              ].join(' • ')),
                              onTap: () => _editProduct(product: product),
                              trailing: PopupMenuButton<String>(
                                onSelected: (value) {
                                  if (value == 'edit') {
                                    _editProduct(product: product);
                                  } else if (value == 'delete') {
                                    _deleteProduct(product);
                                  }
                                },
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                    value: 'edit',
                                    child: Text('Редактировать'),
                                  ),
                                  PopupMenuItem(
                                    value: 'delete',
                                    child: Text('Удалить'),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _editProduct(),
        child: const Icon(Icons.add),
      ),
    );
  }
}

class _ProductFormDialog extends StatefulWidget {
  final Map<String, Object?>? product;
  final List<Map<String, Object?>> suppliers;
  final int? initialPrimarySupplierId;
  final Set<int> initialBackupSupplierIds;

  const _ProductFormDialog({
    required this.product,
    required this.suppliers,
    required this.initialPrimarySupplierId,
    required this.initialBackupSupplierIds,
  });

  @override
  State<_ProductFormDialog> createState() => _ProductFormDialogState();
}

class _ProductFormDialogState extends State<_ProductFormDialog> {
  late final TextEditingController _nameController;
  final _formKey = GlobalKey<FormState>();

  late bool _purchaseEnabled;
  late bool _orderEnabled;
  int? _primarySupplierId;
  final Set<int> _backupSupplierIds = {};

  @override
  void initState() {
    super.initState();

    _nameController = TextEditingController(
      text: widget.product?['name'] as String? ?? '',
    );

    _purchaseEnabled = widget.product?['purchase_enabled'] == 1;
    _orderEnabled = widget.product?['order_enabled'] == 1;

    _primarySupplierId = widget.suppliers.any(
      (supplier) => supplier['id'] == widget.initialPrimarySupplierId,
    )
        ? widget.initialPrimarySupplierId
        : null;

    _backupSupplierIds.addAll(widget.initialBackupSupplierIds);
    if (_primarySupplierId != null) {
      _backupSupplierIds.remove(_primarySupplierId);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;

    Navigator.of(context).pop(
      _ProductFormResult(
        name: _nameController.text.trim(),
        purchaseEnabled: _purchaseEnabled,
        orderEnabled: _orderEnabled,
        primarySupplierId: _primarySupplierId,
        backupSupplierIds: _backupSupplierIds.toList(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.product == null ? 'Новый товар' : 'Редактировать товар',
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  controller: _nameController,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Название товара',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Введите название товара';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Закуп'),
                  value: _purchaseEnabled,
                  onChanged: (value) {
                    setState(() => _purchaseEnabled = value ?? false);
                  },
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Заказ'),
                  value: _orderEnabled,
                  onChanged: (value) {
                    setState(() => _orderEnabled = value ?? false);
                  },
                ),
                const SizedBox(height: 12),
                const Text(
                  'Основной поставщик',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int?>(
                  initialValue: _primarySupplierId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                  ),
                  hint: const Text('Не выбран'),
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('Не выбран'),
                    ),
                    ...widget.suppliers.map((supplier) {
                      return DropdownMenuItem<int?>(
                        value: supplier['id'] as int,
                        child: Text(
                          supplier['name'] as String,
                          overflow: TextOverflow.ellipsis,
                        ),
                      );
                    }),
                  ],
                  onChanged: (value) {
                    setState(() {
                      _primarySupplierId = value;
                      if (value != null) _backupSupplierIds.remove(value);
                    });
                  },
                ),
                const SizedBox(height: 16),
                const Text(
                  'Запасные поставщики',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                if (widget.suppliers.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Поставщики ещё не добавлены. '
                      'Сначала добавьте их в разделе '
                      '«Список поставщиков».',
                    ),
                  )
                else
                  ...widget.suppliers.map((supplier) {
                    final id = supplier['id'] as int;

                    return CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(supplier['name'] as String),
                      value: _backupSupplierIds.contains(id),
                      onChanged: id == _primarySupplierId
                          ? null
                          : (value) {
                              setState(() {
                                if (value == true) {
                                  _backupSupplierIds.add(id);
                                } else {
                                  _backupSupplierIds.remove(id);
                                }
                              });
                            },
                    );
                  }),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}

class _ProductFormResult {
  final String name;
  final bool purchaseEnabled;
  final bool orderEnabled;
  final int? primarySupplierId;
  final List<int> backupSupplierIds;

  const _ProductFormResult({
    required this.name,
    required this.purchaseEnabled,
    required this.orderEnabled,
    required this.primarySupplierId,
    required this.backupSupplierIds,
  });
}
