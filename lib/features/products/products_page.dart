
import 'package:flutter/material.dart';

import '../../utils/smart_search.dart';

import '../../data/database_helper.dart';

class ProductsPage extends StatefulWidget {
  const ProductsPage({super.key, this.initialProductId});

  final int? initialProductId;

  @override
  State<ProductsPage> createState() => _ProductsPageState();
}

class _ProductsPageState extends State<ProductsPage> {
  List<Map<String, Object?>> _products = [];
  bool _isLoading = true;
  String _searchQuery = '';
  String _filter = 'Все';
  final Set<int> _selectedIds = {};
  bool _openedInitialProductEditor = false;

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

    final initialProductId = widget.initialProductId;
    if (initialProductId != null && !_openedInitialProductEditor) {
      final matching = products.where((product) => product['id'] == initialProductId);
      if (matching.isNotEmpty) {
        _openedInitialProductEditor = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _editProduct(product: matching.first);
        });
      }
    }
  }

  List<Map<String, Object?>> get _filteredProducts {
    final query = _searchQuery.trim().toLowerCase();

    return _products.where((product) {
      final name = (product['name'] as String).toLowerCase();
      final matchesSearch = matchesSmartSearch(query, [name]);
      final purchaseEnabled = product['purchase_enabled'] == 1;
      final orderEnabled = product['order_enabled'] == 1;
      final transferEnabled = product['transfer_enabled'] == 1;

      final matchesFilter = switch (_filter) {
        'Закуп' => purchaseEnabled,
        'Заказ' => orderEnabled,
        'Перемещение' => transferEnabled,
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
        'transfer_enabled': result.transferEnabled ? 1 : 0,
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

  Future<void> _editProductLocations(Map<String, Object?> product) async {
    final db = await DatabaseHelper.instance.database;
    final productId = product['id'] as int;
    final warehouses = await db.query('warehouses', orderBy: 'name COLLATE NOCASE');
    final locations = await db.query('storage_locations', orderBy: 'name COLLATE NOCASE');
    final existing = await db.query(
      'product_warehouses',
      where: 'product_id = ?',
      whereArgs: [productId],
      orderBy: 'warehouse_id',
    );
    final assignments = existing.map((row) => _ProductLocationDraft(
      warehouseId: row['warehouse_id'] as int,
      storageLocationId: row['storage_location_id'] as int?,
    )).toList();
    if (assignments.isEmpty) assignments.add(_ProductLocationDraft());

    if (!mounted) return;
    final shouldSave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Склады и места: ${product['name']}'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final assignment in assignments)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 5,
                            child: DropdownButtonFormField<int>(
                              key: ValueKey('warehouse-${identityHashCode(assignment)}-${assignment.warehouseId}'),
                              initialValue: assignment.warehouseId,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Склад',
                                border: OutlineInputBorder(),
                              ),
                              items: warehouses.where((warehouse) {
                                final id = warehouse['id'] as int;
                                return !assignments.any((other) =>
                                  !identical(other, assignment) && other.warehouseId == id);
                              }).map((warehouse) => DropdownMenuItem<int>(
                                value: warehouse['id'] as int,
                                child: Text(warehouse['name'].toString(), overflow: TextOverflow.ellipsis),
                              )).toList(),
                              onChanged: (value) => setDialogState(() {
                                assignment.warehouseId = value;
                                assignment.storageLocationId = null;
                              }),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 5,
                            child: DropdownButtonFormField<int?>(
                              key: ValueKey('location-${identityHashCode(assignment)}-${assignment.warehouseId}-${assignment.storageLocationId}'),
                              initialValue: assignment.storageLocationId,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Место хранения',
                                border: OutlineInputBorder(),
                              ),
                              items: [
                                const DropdownMenuItem<int?>(value: null, child: Text('Весь склад')),
                                ...locations.where((location) =>
                                  location['warehouse_id'] == assignment.warehouseId
                                ).map((location) => DropdownMenuItem<int?>(
                                  value: location['id'] as int,
                                  child: Text(location['name'].toString(), overflow: TextOverflow.ellipsis),
                                )),
                              ],
                              onChanged: assignment.warehouseId == null
                                  ? null
                                  : (value) => setDialogState(() => assignment.storageLocationId = value),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Убрать привязку',
                            onPressed: assignments.length <= 1 ? null : () => setDialogState(() => assignments.remove(assignment)),
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                        ],
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: warehouses.length <= assignments.where((row) => row.warehouseId != null).map((row) => row.warehouseId).toSet().length
                          ? null
                          : () => setDialogState(() => assignments.add(_ProductLocationDraft())),
                      icon: const Icon(Icons.add),
                      label: const Text('Добавить склад'),
                    ),
                  ),
                  if (warehouses.isEmpty)
                    const Text('Сначала добавьте склад в справочнике.'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Сохранить')),
          ],
        ),
      ),
    );

    if (shouldSave != true || !mounted) return;
    final selected = assignments.where((row) => row.warehouseId != null).toList();
    final selectedWarehouseIds = selected.map((row) => row.warehouseId!).toSet();
    if (selectedWarehouseIds.length != selected.length) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Каждый склад можно указать только один раз.')),
      );
      return;
    }
    for (final assignment in selected) {
      if (assignment.storageLocationId != null &&
          !locations.any((location) =>
            location['id'] == assignment.storageLocationId &&
            location['warehouse_id'] == assignment.warehouseId)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Место хранения не относится к выбранному складу.')),
        );
        return;
      }
    }

    await db.transaction((txn) async {
      final oldRows = await txn.query(
        'product_warehouses',
        where: 'product_id = ?',
        whereArgs: [productId],
      );
      for (final old in oldRows) {
        final warehouseId = old['warehouse_id'] as int;
        final updated = selected.where((row) => row.warehouseId == warehouseId).toList();
        if (updated.isEmpty) {
          await txn.delete(
            'product_warehouses',
            where: 'product_id = ? AND warehouse_id = ?',
            whereArgs: [productId, warehouseId],
          );
        } else {
          await txn.update(
            'product_warehouses',
            {'storage_location_id': updated.first.storageLocationId},
            where: 'product_id = ? AND warehouse_id = ?',
            whereArgs: [productId, warehouseId],
          );
        }
      }
      for (final assignment in selected) {
        if (!oldRows.any((row) => row['warehouse_id'] == assignment.warehouseId)) {
          await txn.insert('product_warehouses', {
            'product_id': productId,
            'warehouse_id': assignment.warehouseId,
            'storage_location_id': assignment.storageLocationId,
          });
        }
      }
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Склады и места хранения сохранены.')),
      );
    }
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

    await db.transaction((txn) async {
      await txn.delete('product_warehouse_suppliers', where: 'product_id = ?', whereArgs: [id]);
      await txn.delete('product_warehouses', where: 'product_id = ?', whereArgs: [id]);
      await txn.delete('product_suppliers', where: 'product_id = ?', whereArgs: [id]);
      await txn.update('purchase_items', {'product_id': null}, where: 'product_id = ?', whereArgs: [id]);
      await txn.delete('products',
      where: 'id = ?',
      whereArgs: [id],
      );
    });

    setState(() => _selectedIds.remove(id));
    await _loadData();
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить выбранные товары?'),
        content: Text('Будет удалено товаров: ${_selectedIds.length}. Сохранённые названия товаров в строках закупок останутся.'),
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
        await txn.delete('product_warehouse_suppliers', where: 'product_id = ?', whereArgs: [id]);
        await txn.delete('product_warehouses', where: 'product_id = ?', whereArgs: [id]);
        await txn.delete('product_suppliers', where: 'product_id = ?', whereArgs: [id]);
        await txn.update('purchase_items', {'product_id': null}, where: 'product_id = ?', whereArgs: [id]);
        await txn.delete('products', where: 'id = ?', whereArgs: [id]);
      }
    });
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    await _loadData();
  }

  void _toggleSelected(int id) {
    setState(() {
      if (!_selectedIds.add(id)) _selectedIds.remove(id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final products = _filteredProducts;

    return Scaffold(
      appBar: AppBar(
        title: Text(_selectedIds.isEmpty ? 'Список товаров' : 'Выбрано: ${_selectedIds.length}'),
        actions: [
          if (_selectedIds.isNotEmpty) ...[
            IconButton(tooltip: 'Выбрать всё', icon: const Icon(Icons.select_all), onPressed: () => setState(() => _selectedIds.addAll(products.map((p) => p['id'] as int))),),
            IconButton(tooltip: 'Удалить выбранные', icon: const Icon(Icons.delete_outline), onPressed: _deleteSelected),
            IconButton(tooltip: 'Снять выделение', icon: const Icon(Icons.close), onPressed: () => setState(_selectedIds.clear)),
          ],
        ],
      ),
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
                      ButtonSegment(value: 'Перемещение', label: Text('Перемещение')),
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
                            final orderEnabled = product['order_enabled'] == 1;
                            final transferEnabled = product['transfer_enabled'] == 1;
                            final id = product['id'] as int;
                            final selected = _selectedIds.contains(id);

                            return ListTile(
                              selected: selected,
                              leading: _selectedIds.isNotEmpty
                                  ? Checkbox(value: selected, onChanged: (_) => _toggleSelected(id))
                                  : null,
                              title: Text(product['name'] as String),
                              subtitle: Text([
                                if (purchaseEnabled) 'Закуп',
                                if (orderEnabled) 'Заказ',
                                if (transferEnabled) 'Перемещение',
                                if (!purchaseEnabled && !orderEnabled)
                                  'Без отметок',
                              ].join(' • ')),
                              onLongPress: () => _toggleSelected(id),
                              onTap: _selectedIds.isNotEmpty
                                  ? () => _toggleSelected(id)
                                  : () => _editProduct(product: product),
                              trailing: PopupMenuButton<String>(
                                onSelected: (value) {
                                  if (value == 'edit') {
                                    _editProduct(product: product);
                                  } else if (value == 'locations') {
                                    _editProductLocations(product);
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
                                    value: 'locations',
                                    child: Text('Склад и место хранения'),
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
  late bool _transferEnabled;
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
    _transferEnabled = widget.product?['transfer_enabled'] == 1;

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
        transferEnabled: _transferEnabled,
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
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Перемещение'),
                  value: _transferEnabled,
                  onChanged: (value) => setState(() => _transferEnabled = value ?? false),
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
  final bool transferEnabled;
  final int? primarySupplierId;
  final List<int> backupSupplierIds;

  const _ProductFormResult({
    required this.name,
    required this.purchaseEnabled,
    required this.orderEnabled,
    required this.transferEnabled,
    required this.primarySupplierId,
    required this.backupSupplierIds,
  });
}

class _ProductLocationDraft {
  int? warehouseId;
  int? storageLocationId;

  _ProductLocationDraft({this.warehouseId, this.storageLocationId});
}
