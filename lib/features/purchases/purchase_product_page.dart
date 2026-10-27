
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';
import 'purchase_review_page.dart';
import 'quantity_keyboard.dart';

class PurchaseProductPage extends StatefulWidget {
  const PurchaseProductPage({
    super.key,
    required this.operationType,
    required this.warehouses,
    this.databaseHelper,
    this.existingPurchaseId,
    this.initialDeliveryDate,
  });

  final String operationType;
  final List<Map<String, Object?>> warehouses;
  final DatabaseHelper? databaseHelper;
  final int? existingPurchaseId;
  final DateTime? initialDeliveryDate;

  @override
  State<PurchaseProductPage> createState() => _PurchaseProductPageState();
}

class _PurchaseProductPageState extends State<PurchaseProductPage> {
  DatabaseHelper get _databaseHelper =>
      widget.databaseHelper ?? DatabaseHelper.instance;

  List<Map<String, Object?>> _items = [];
  bool _loading = true;
  bool _saving = false;
  int _index = 0;
  int? _purchaseId;
  String _unit = 'шт';
  Timer? _autoSaveTimer;

  final TextEditingController _quantityController =
      TextEditingController();

  List<String> _units = ['шт', 'кг', 'упак', 'пак'];

  @override
  void initState() {
    super.initState();
    // Render the initial loading frame before starting database I/O. This keeps
    // the first frame independent from SQLite/plugin scheduling and makes the
    // loading state responsive on slower devices as well as in widget tests.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadItems();
    });
  }

  @override
  void dispose() {
    _autoSaveTimer?.cancel();
    _quantityController.dispose();
    super.dispose();
  }

  Future<void> _loadItems() async {
    try {
      final db = await _databaseHelper.database;
      final customUnitRows =
          await db.query('custom_units', orderBy: 'name COLLATE NOCASE');
      _units = [
        ..._units,
        ...customUnitRows
            .map((row) => row['name'].toString())
            .where((name) => !_units.contains(name)),
      ];

      if (widget.existingPurchaseId != null) {
        final purchaseRows = await db.query(
          'purchases',
          where: 'id = ?',
          whereArgs: [widget.existingPurchaseId],
          limit: 1,
        );
        if (purchaseRows.isEmpty) {
          if (mounted) setState(() => _loading = false);
          return;
        }
        final purchase = purchaseRows.first;
        final savedItems = await db.rawQuery('''
          SELECT pi.*, p.default_unit
          FROM purchase_items pi
          LEFT JOIN products p ON p.id = pi.product_id
          WHERE pi.purchase_id = ?
          ORDER BY pi.warehouse_name COLLATE NOCASE, pi.item_order, pi.id
        ''', [widget.existingPurchaseId]);

        List<Map<String, Object?>> itemsToLoad;
        var resumeIndex = 0;
        if (purchase['status'] == 'draft') {
          final operationType = purchase['operation_type']?.toString() ?? widget.operationType;
          final flag = switch (operationType) {
            'Закупка' => 'p.purchase_enabled',
            'Перемещение' => 'p.transfer_enabled',
            _ => 'p.order_enabled',
          };
          final selectedWarehouses = await db.query(
            'purchase_warehouses',
            where: 'purchase_id = ?',
            whereArgs: [widget.existingPurchaseId],
            orderBy: 'warehouse_order',
          );
          itemsToLoad = [];
          final includedKeys = <String>{};
          String itemKey(Object? warehouseId, Object? productId, Object? locationId) =>
              '${warehouseId}_${productId}_${locationId ?? 'none'}';

          for (final warehouse in selectedWarehouses) {
            final warehouseId = warehouse['warehouse_id'] as int;
            final locationId = warehouse['storage_location_id'];
            final products = operationType == 'Перемещение'
                ? await db.rawQuery('''
                    SELECT p.id AS product_id, p.name AS product_name, p.default_unit,
                           pw.storage_location_id, sl.name AS storage_location_name
                    FROM products p
                    INNER JOIN product_warehouses pw ON pw.product_id = p.id
                    LEFT JOIN storage_locations sl ON sl.id = pw.storage_location_id
                    WHERE pw.warehouse_id = ? AND $flag = 1
                    ORDER BY p.name COLLATE NOCASE
                  ''', [warehouseId])
                : await db.rawQuery('''
                    SELECT p.id AS product_id, p.name AS product_name, p.default_unit,
                           pw.storage_location_id, sl.name AS storage_location_name
                    FROM products p
                    INNER JOIN product_warehouses pw ON pw.product_id = p.id
                    LEFT JOIN storage_locations sl ON sl.id = pw.storage_location_id
                    WHERE pw.warehouse_id = ?
                      AND ${locationId == null ? 'pw.storage_location_id IS NULL' : 'pw.storage_location_id = ?'}
                      AND $flag = 1
                    ORDER BY p.name COLLATE NOCASE
                  ''', locationId == null ? [warehouseId] : [warehouseId, locationId]);

            for (final product in products) {
              final key = itemKey(warehouseId, product['product_id'], product['storage_location_id']);
              final saved = savedItems.where((row) =>
                itemKey(row['warehouse_id'], row['product_id'], row['storage_location_id']) == key
              ).toList();
              // A zero-quantity row is a deliberate "removed from this operation" marker.
              if (saved.any((row) => (row['quantity'] as num?) == 0)) continue;
              includedKeys.add(key);
              itemsToLoad.add({
                'product_id': product['product_id'],
                'product_name': product['product_name'],
                'default_unit': product['default_unit']?.toString() ?? 'шт',
                'warehouse_id': warehouseId,
                'warehouse_name': warehouse['warehouse_name'],
                'storage_location_id': product['storage_location_id'],
                'storage_location_name': product['storage_location_name']?.toString() ?? '',
              });
            }
          }

          // Keep previously saved lines even if their catalog product or warehouse
          // link was removed since the draft was created.
          for (final row in savedItems) {
            if ((row['quantity'] as num?) == 0) continue;
            final key = itemKey(row['warehouse_id'], row['product_id'], row['storage_location_id']);
            if (includedKeys.add(key)) {
              itemsToLoad.add({
                'product_id': row['product_id'],
                'product_name': row['product_name'],
                'default_unit': row['default_unit']?.toString() ?? row['unit']?.toString() ?? 'шт',
                'warehouse_id': row['warehouse_id'],
                'warehouse_name': row['warehouse_name'],
                'storage_location_id': row['storage_location_id'],
                'storage_location_name': row['storage_location_name']?.toString() ?? '',
              });
            }
          }
          resumeIndex = (purchase['current_product_index'] as int? ?? 0);
        } else {
          itemsToLoad = savedItems.map((row) => <String, Object?>{
            'product_id': row['product_id'],
            'product_name': row['product_name'],
            'default_unit': row['default_unit']?.toString() ?? row['unit']?.toString() ?? 'шт',
            'warehouse_id': row['warehouse_id'],
            'warehouse_name': row['warehouse_name'],
            'storage_location_id': row['storage_location_id'],
            'storage_location_name': row['storage_location_name']?.toString() ?? '',
          }).toList();
        }

        if (!mounted) return;
        if (itemsToLoad.isEmpty) {
          setState(() => _loading = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('В этой операции не осталось товаров для продолжения.')),
          );
          return;
        }
        setState(() {
          _purchaseId = widget.existingPurchaseId;
          _items = itemsToLoad;
          _index = resumeIndex.clamp(0, itemsToLoad.length - 1).toInt();
        });
        // Keep the page blocked until the first quantity/unit load completes.
        // Otherwise the user can select a unit while this async read is still
        // pending, and the stale result can overwrite that selection.
        await _loadQuantityForCurrentItem();
        if (mounted) setState(() => _loading = false);
        return;
      }

      final flag = switch (widget.operationType) {
        'Закупка' => 'p.purchase_enabled',
        'Перемещение' => 'p.transfer_enabled',
        _ => 'p.order_enabled',
      };

      // Load the eligible products first. Do not create a draft purchase or
      // its warehouse links until we know this operation has something to do.
      final result = <Map<String, Object?>>[];
      for (final warehouse in widget.warehouses) {
        final warehouseId = warehouse['warehouse_id'] as int;
        final locationId = warehouse['storage_location_id'];
        final isTransfer = widget.operationType == 'Перемещение';

        final products = isTransfer
            ? await db.rawQuery('''
                SELECT p.id, p.name, p.default_unit, pw.storage_location_id,
                       sl.name AS storage_location_name
                FROM products p
                INNER JOIN product_warehouses pw ON pw.product_id = p.id
                LEFT JOIN storage_locations sl ON sl.id = pw.storage_location_id
                WHERE pw.warehouse_id = ? AND $flag = 1
                ORDER BY p.name COLLATE NOCASE
              ''', [warehouseId])
            : await db.rawQuery('''
                SELECT p.id, p.name, p.default_unit, pw.storage_location_id,
                       sl.name AS storage_location_name
                FROM products p
                INNER JOIN product_warehouses pw ON pw.product_id = p.id
                LEFT JOIN storage_locations sl ON sl.id = pw.storage_location_id
                WHERE pw.warehouse_id = ?
                  AND ${locationId == null ? 'pw.storage_location_id IS NULL' : 'pw.storage_location_id = ?'}
                  AND $flag = 1
                ORDER BY p.name COLLATE NOCASE
              ''', locationId == null ? [warehouseId] : [warehouseId, locationId]);

        for (final product in products) {
          result.add({
            'product_id': product['id'],
            'product_name': product['name'],
            'default_unit': product['default_unit']?.toString() ?? 'шт',
            'warehouse_id': warehouseId,
            'warehouse_name': warehouse['warehouse_name'],
            'storage_location_id': product['storage_location_id'],
            'storage_location_name':
                product['storage_location_name']?.toString() ?? '',
          });
        }
      }

      if (!mounted) return;
      if (result.isEmpty) {
        setState(() => _loading = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final navigator = Navigator.of(context);
          final messenger = ScaffoldMessenger.of(context);
          if (navigator.canPop()) navigator.pop();
          messenger.showSnackBar(
            const SnackBar(content: Text('Нет подходящих товаров')),
          );
        });
        return;
      }

      final now = DateTime.now().toIso8601String();
      final purchaseId = await db.insert('purchases', {
        'status': 'draft',
        'operation_type': widget.operationType,
        'created_at': now,
        'updated_at': now,
        'current_warehouse_index': 0,
        'current_product_index': 0,
      });

      for (var i = 0; i < widget.warehouses.length; i++) {
        final warehouse = widget.warehouses[i];
        await db.insert('purchase_warehouses', {
          'purchase_id': purchaseId,
          'warehouse_id': warehouse['warehouse_id'],
          'warehouse_name': warehouse['warehouse_name'],
          'warehouse_order': i,
          'storage_location_id': warehouse['storage_location_id'],
          'storage_location_name': warehouse['storage_location_name'] ?? '',
        });
      }

      setState(() {
        _purchaseId = purchaseId;
        _items = result;
      });
      // Do not expose interactive controls before the initial async read has
      // populated the quantity and unit for the first product.
      await _loadQuantityForCurrentItem();
      if (mounted) setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось загрузить товары: $e')),
      );
    }
  }

  Future<String?> _getPrimarySupplierName(
    Map<String, Object?> current,
  ) async {
    final db = await _databaseHelper.database;

    final productId = current['product_id'];
    final warehouseId = current['warehouse_id'];

    if (productId == null) return null;

    // Сначала ищем основного поставщика для конкретного склада.
    final warehouseSuppliers = await db.rawQuery(
      '''
      SELECT s.name
      FROM product_warehouse_suppliers pws
      INNER JOIN suppliers s ON s.id = pws.supplier_id
      WHERE pws.product_id = ?
        AND pws.warehouse_id = ?
        AND pws.is_primary = 1
      LIMIT 1
      ''',
      [productId, warehouseId],
    );

    if (warehouseSuppliers.isNotEmpty) {
      return warehouseSuppliers.first['name']?.toString();
    }

    // Если для склада основной поставщик не задан,
    // используем общего основного поставщика товара.
    final productSuppliers = await db.rawQuery(
      '''
      SELECT s.name
      FROM product_suppliers ps
      INNER JOIN suppliers s ON s.id = ps.supplier_id
      WHERE ps.product_id = ?
        AND ps.is_primary = 1
      LIMIT 1
      ''',
      [productId],
    );

    if (productSuppliers.isNotEmpty) {
      return productSuppliers.first['name']?.toString();
    }

    return null;
  }

  Future<bool> _saveCurrentItem() async {
    if (_items.isEmpty || _purchaseId == null) return false;

    final text = _quantityController.text.trim();
    final quantity = double.tryParse(text.replaceAll(',', '.'));
    final current = _items[_index];

    if (text.isNotEmpty && (quantity == null || quantity <= 0)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Введи корректное количество больше нуля.'),
          ),
        );
      }
      return false;
    }

    final db = await _databaseHelper.database;

    final locationId = current['storage_location_id'];
    final locationCondition = locationId == null
        ? 'storage_location_id IS NULL'
        : 'storage_location_id = ?';
    final existing = await db.query(
      'purchase_items',
      where: 'purchase_id = ? AND warehouse_id = ? AND product_id = ? AND $locationCondition',
      whereArgs: [
        _purchaseId,
        current['warehouse_id'],
        current['product_id'],
        ?locationId,
      ],
      limit: 1,
    );

    if (text.isEmpty) {
      if (existing.isNotEmpty) {
        await db.delete(
          'purchase_items',
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
      }
    } else {
      final supplierName = widget.existingPurchaseId != null &&
              existing.isNotEmpty &&
              (existing.first['supplier_name']?.toString().trim().isNotEmpty ?? false)
          ? existing.first['supplier_name']?.toString()
          : await _getPrimarySupplierName(current);

      final itemData = <String, Object?>{
        'purchase_id': _purchaseId,
        'product_id': current['product_id'],
        'warehouse_id': current['warehouse_id'],
        'product_name': current['product_name'],
        'warehouse_name': current['warehouse_name'],
        'storage_location_id': current['storage_location_id'],
        'storage_location_name': current['storage_location_name'] ?? '',
        'supplier_name': supplierName,
        'quantity': quantity,
        'unit': _unit,
        'item_order': _index,
      };

      if (existing.isEmpty) {
        await db.insert('purchase_items', itemData);
      } else {
        await db.update(
          'purchase_items',
          itemData,
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
      }
      if (current['product_id'] != null && widget.operationType != 'Перемещение') {
        await db.update(
          'products',
          {'default_unit': _unit},
          where: 'id = ?',
          whereArgs: [current['product_id']],
        );
        current['default_unit'] = _unit;
      }
    }

    await db.update(
      'purchases',
      {
        'updated_at': DateTime.now().toIso8601String(),
        'current_warehouse_index': 0,
        'current_product_index': _index,
      },
      where: 'id = ?',
      whereArgs: [_purchaseId],
    );

    return true;
  }

  Future<void> _loadQuantityForCurrentItem() async {
    if (_items.isEmpty || _purchaseId == null) return;

    final current = _items[_index];
    final db = await _databaseHelper.database;
    await db.update('purchases', {'current_product_index': _index},
        where: 'id = ?', whereArgs: [_purchaseId]);

    final locationId = current['storage_location_id'];
    final locationCondition = locationId == null
        ? 'storage_location_id IS NULL'
        : 'storage_location_id = ?';
    final rows = await db.query(
      'purchase_items',
      where: 'purchase_id = ? AND warehouse_id = ? AND product_id = ? AND $locationCondition',
      whereArgs: [
        _purchaseId,
        current['warehouse_id'],
        current['product_id'],
        ?locationId,
      ],
      limit: 1,
    );

    if (!mounted) return;

    setState(() {
      if (rows.isNotEmpty) {
        final saved = rows.first;
        final quantity = saved['quantity'];

        _quantityController.text =
            quantity == null ? '' : quantity.toString();

        final savedUnit = saved['unit']?.toString() ?? 'шт';
        _unit = _units.contains(savedUnit) ? savedUnit : 'шт';
      } else {
        _quantityController.clear();
        final defaultUnit = current['default_unit']?.toString() ?? 'шт';
        _unit = _units.contains(defaultUnit) ? defaultUnit : 'шт';
      }
    });
  }

  Future<void> _addCustomUnit() async {
    // The dialog's reverse transition can outlive the showDialog future.
    // Keep its controller in the dialog State so it is disposed only when
    // the TextField has actually left the widget tree.
    final unit = await showDialog<String>(
      context: context,
      builder: (_) => const _AddCustomUnitDialog(),
    );
    if (unit == null || unit.trim().isEmpty || !mounted) return;
    final normalized = unit.trim();
    final db = await _databaseHelper.database;
    try {
      // SQLite's built-in NOCASE collation only folds ASCII characters.
      // Compare in Dart as well so Cyrillic unit names are deduplicated.
      final existingRows = await db.query('custom_units');
      final alreadyExists = existingRows.any(
        (row) =>
            row['name'].toString().toLowerCase() == normalized.toLowerCase(),
      );
      if (!alreadyExists) {
        await db.insert(
          'custom_units',
          {'name': normalized},
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      final rows = await db.query('custom_units', orderBy: 'name COLLATE NOCASE');
      if (!mounted) return;
      setState(() {
        _units = [
          'шт', 'кг', 'упак', 'пак',
          ...rows.map((row) => row['name'].toString())
              .where((name) => !['шт', 'кг', 'упак', 'пак'].contains(name)),
        ];
        _unit = _units.firstWhere(
          (name) => name.toLowerCase() == normalized.toLowerCase(),
          orElse: () => _unit,
        );
      });
      _scheduleAutoSave();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось добавить единицу: $e')),
        );
      }
    }
  }

  Future<void> _manageCustomUnits() async {
    final db = await _databaseHelper.database;
    final rows = await db.query('custom_units', orderBy: 'name COLLATE NOCASE');
    if (!mounted) return;
    if (rows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Нет пользовательских единиц для удаления.')),
      );
      return;
    }

    final selectedId = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Единицы измерения'),
        content: SizedBox(
          width: 420,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final row in rows)
                ListTile(
                  title: Text(row['name'].toString()),
                  trailing: IconButton(
                    tooltip: 'Удалить единицу',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => Navigator.pop(
                      dialogContext,
                      row['id'] as int,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Готово'),
          ),
        ],
      ),
    );
    if (selectedId == null || !mounted) return;

    final row = rows.firstWhere((unit) => unit['id'] == selectedId);
    final name = row['name'].toString();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить единицу измерения?'),
        content: Text(
          '«$name» исчезнет из списка выбора. Уже сохранённые позиции и история не изменятся.',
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
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await db.transaction((txn) async {
        await txn.delete(
          'custom_units',
          where: 'id = ?',
          whereArgs: [selectedId],
        );
        // Products can use a custom unit as their default. Reset those
        // defaults while preserving historical purchase_items.unit values.
        final products = await txn.query(
          'products',
          columns: ['id', 'default_unit'],
        );
        for (final product in products) {
          if (product['default_unit']?.toString().toLowerCase() ==
              name.toLowerCase()) {
            await txn.update(
              'products',
              {'default_unit': 'шт'},
              where: 'id = ?',
              whereArgs: [product['id']],
            );
          }
        }
      });
      final remaining = await db.query(
        'custom_units',
        orderBy: 'name COLLATE NOCASE',
      );
      if (!mounted) return;
      setState(() {
        _units = [
          'шт', 'кг', 'упак', 'пак',
          ...remaining
              .map((unit) => unit['name'].toString())
              .where((unit) => !['шт', 'кг', 'упак', 'пак'].contains(unit)),
        ];
        if (!_units.contains(_unit)) _unit = 'шт';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Единица «$name» удалена из списка.')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить единицу: $e')),
        );
      }
    }
  }

  Future<void> _selectItem(int index) async {
    if (_saving || index < 0 || index >= _items.length) return;
    _autoSaveTimer?.cancel();

    setState(() => _saving = true);

    try {
      final saved = await _saveCurrentItem();
      if (!saved || !mounted) return;

      setState(() => _index = index);
      await _loadQuantityForCurrentItem();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить количество: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _next() async {
    if (_items.isEmpty || _purchaseId == null || _saving) return;
    _autoSaveTimer?.cancel();

    setState(() => _saving = true);

    try {
      final saved = await _saveCurrentItem();
      if (!saved || !mounted) return;

      if (_index < _items.length - 1) {
        setState(() => _index++);
        await _loadQuantityForCurrentItem();
      } else {
        final db = await _databaseHelper.database;

        await db.update(
          'purchases',
          {
            'updated_at': DateTime.now().toIso8601String(),
            'current_product_index': _index + 1,
          },
          where: 'id = ?',
          whereArgs: [_purchaseId],
        );

        if (!mounted) return;

        final purchaseId = _purchaseId!;
        final result = await Navigator.of(context).push<int>(
          MaterialPageRoute<int>(
            builder: (_) => PurchaseReviewPage(
              purchaseId: purchaseId,
              operationType: widget.operationType,
              databaseHelper: _databaseHelper,
              editingCompleted: widget.existingPurchaseId != null,
              initialDeliveryDate: widget.initialDeliveryDate,
            ),
          ),
        );

        if (!mounted) return;

        if (result == -1) {
          Navigator.of(context).pop();
          return;
        }

        // Снимаем блокировку перед выбором товара из итогового списка.
        setState(() => _saving = false);

        if (result != null &&
            result >= 0 &&
            result < _items.length) {
          await _selectItem(result);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить количество: $e')),
        );
      }
    } finally {
      if (mounted && _saving) {
        setState(() => _saving = false);
      }
    }
  }

  String _locationKey(Map<String, Object?> row) =>
      '${row['warehouse_id']}_${row['storage_location_id'] ?? 'none'}';

  Future<void> _selectWarehouse(String? locationKey) async {
    if (locationKey == null || _saving) return;
    final index = _items.indexWhere((item) => _locationKey(item) == locationKey);
    if (index >= 0) await _selectItem(index);
  }

  void _scheduleAutoSave() {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted || _saving) return;
      final text = _quantityController.text.trim();
      if (text.isNotEmpty) {
        final value = double.tryParse(text.replaceAll(',', '.'));
        if (value == null || value <= 0) return;
      }
      setState(() => _saving = true);
      try {
        await _saveCurrentItem();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Не удалось автоматически сохранить: $e')),
          );
        }
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    });
  }

  Future<void> _manageOperationItems() async {
    if (_saving || _items.isEmpty || _purchaseId == null) return;
    _autoSaveTimer?.cancel();
    final saved = await _saveCurrentItem();
    if (!saved || !mounted) return;

    final result = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Товары в операции'),
        content: SizedBox(
          width: 460,
          height: 420,
          child: ListView.builder(
            itemCount: _items.length,
            itemBuilder: (context, index) {
              final item = _items[index];
              final location = item['storage_location_name']?.toString() ?? '';
              return ListTile(
                title: Text(item['product_name']?.toString() ?? 'Товар'),
                subtitle: Text('${item['warehouse_name'] ?? 'Без склада'}${location.isEmpty ? '' : ' • $location'}'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Редактировать количество',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => Navigator.pop(dialogContext, index),
                    ),
                    IconButton(
                      tooltip: 'Убрать товар из операции',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => Navigator.pop(dialogContext, -index - 1),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Закрыть'))],
      ),
    );
    if (result == null || !mounted) return;
    if (result >= 0) {
      await _selectItem(result);
    } else {
      await _removeOperationItem(-result - 1);
    }
  }

  Future<void> _removeOperationItem(int index) async {
    if (index < 0 || index >= _items.length || _items.length <= 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('В операции должен остаться хотя бы один товар.')),
      );
      return;
    }
    final item = _items[index];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Убрать товар из операции?'),
        content: Text('«${item['product_name']}» не будет включён в эту операцию. В каталоге товар останется.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Убрать')),
        ],
      ),
    );
    if (confirmed != true || !mounted || _purchaseId == null) return;
    _autoSaveTimer?.cancel();
    final db = await _databaseHelper.database;
    final locationId = item['storage_location_id'];
    final locationCondition = locationId == null ? 'storage_location_id IS NULL' : 'storage_location_id = ?';
    final args = <Object?>[_purchaseId, item['warehouse_id'], item['product_id'], ?locationId];
    await db.transaction((txn) async {
      final purchaseRows = await txn.query(
        'purchases',
        columns: ['status'],
        where: 'id = ?',
        whereArgs: [_purchaseId],
        limit: 1,
      );
      final isCompleted = purchaseRows.isNotEmpty && purchaseRows.first['status'] == 'completed';
      final existing = await txn.query('purchase_items',
        where: 'purchase_id = ? AND warehouse_id = ? AND product_id = ? AND $locationCondition',
        whereArgs: args, limit: 1);
      if (isCompleted) {
        if (existing.isNotEmpty) {
          await txn.delete('purchase_items', where: 'id = ?', whereArgs: [existing.first['id']]);
        }
      } else if (existing.isEmpty) {
        await txn.insert('purchase_items', {
          'purchase_id': _purchaseId,
          'product_id': item['product_id'],
          'warehouse_id': item['warehouse_id'],
          'product_name': item['product_name'],
          'warehouse_name': item['warehouse_name'],
          'storage_location_id': item['storage_location_id'],
          'storage_location_name': item['storage_location_name'] ?? '',
          'supplier_name': null,
          'quantity': 0,
          'unit': item['default_unit']?.toString() ?? 'шт',
          'item_order': index,
          'is_received': 0,
        });
      } else {
        await txn.update('purchase_items', {'quantity': 0, 'item_order': index},
          where: 'id = ?', whereArgs: [existing.first['id']]);
      }
      await txn.update('purchases', {'updated_at': DateTime.now().toIso8601String()},
        where: 'id = ?', whereArgs: [_purchaseId]);
    });
    setState(() {
      _items.removeAt(index);
      if (_index > index) _index--;
      if (_index >= _items.length) _index = _items.length - 1;
    });
    await _loadQuantityForCurrentItem();
  }

  Future<void> _confirmExit() async {
    if (_saving) return;
    _autoSaveTimer?.cancel();

    final shouldExit = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text('Выйти из ${widget.operationType.toLowerCase()}?'),
        content: const Text(
          'Введённые количества будут сохранены. '
          'Незавершённая операция останется доступной для продолжения.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Нет'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Да'),
          ),
        ],
      ),
    );

    if (shouldExit != true || !mounted) return;

    try {
      final saved = await _saveCurrentItem();
      if (!saved || !mounted) return;

      _autoSaveTimer?.cancel();
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить количество: $e')),
        );
      }
    }
  }

  Future<void> _openCatalog() async {
    if (_purchaseId == null || _saving) return;
    _autoSaveTimer?.cancel();

    try {
      setState(() => _saving = true);

      final saved = await _saveCurrentItem();
      if (!saved || !mounted) return;

      final db = await _databaseHelper.database;
      final savedItems = await db.query(
        'purchase_items',
        where: 'purchase_id = ?',
        whereArgs: [_purchaseId],
      );

      final savedByKey = <String, Map<String, Object?>>{};
      for (final item in savedItems) {
        savedByKey[
          '${item['warehouse_id']}_${item['product_id']}'
        ] = item;
      }

      final warehouseGroups = <int, List<int>>{};
      final warehouseNames = <int, String>{};

      for (var i = 0; i < _items.length; i++) {
        final item = _items[i];
        final warehouseId = item['warehouse_id'] as int;

        warehouseGroups.putIfAbsent(warehouseId, () => []).add(i);
        warehouseNames[warehouseId] =
            item['warehouse_name'] as String;
      }

      if (!mounted) return;
      setState(() => _saving = false);

      final catalogScrollController = ScrollController();
      final visibleWarehouseIds = <int>{};
      var precedingWarehouseHeaders = 0;
      for (var i = 0; i <= _index && i < _items.length; i++) {
        final warehouseId = _items[i]['warehouse_id'] as int;
        if (visibleWarehouseIds.add(warehouseId)) {
          precedingWarehouseHeaders++;
        }
      }
      final estimatedCurrentOffset =
          (_index * 72.0) + (precedingWarehouseHeaders * 52.0);

      final selectedIndex = await showModalBottomSheet<int>(
        context: context,
        isScrollControlled: true,
        builder: (sheetContext) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (catalogScrollController.hasClients) {
              final maxOffset =
                  catalogScrollController.position.maxScrollExtent;
              catalogScrollController.jumpTo(
                estimatedCurrentOffset.clamp(0.0, maxOffset).toDouble(),
              );
            }
          });
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.of(sheetContext).size.height * 0.8,
              child: ListView(
                controller: catalogScrollController,
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  for (final warehouseId in warehouseGroups.keys) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Text(
                        (warehouseNames[warehouseId] ?? '').toUpperCase(),
                        style: Theme.of(sheetContext)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                    for (final i in warehouseGroups[warehouseId]!)
                      Builder(
                        builder: (context) {
                          final product = _items[i];
                          final key =
                              '${product['warehouse_id']}_${product['product_id']}';
                          final savedItem = savedByKey[key];

                          String quantityText = 'Не указано';
                          if (savedItem != null &&
                              savedItem['quantity'] != null) {
                            quantityText =
                                '${savedItem['quantity']} ${savedItem['unit'] ?? 'шт'}';
                          }

                          return ListTile(
                            contentPadding: const EdgeInsets.only(
                              left: 28,
                              right: 16,
                            ),
                            title: Text(
                              product['product_name'] as String,
                            ),
                            trailing: Text(quantityText),
                            onTap: () => Navigator.pop(sheetContext, i),
                          );
                        },
                      ),
                  ],
                ],
              ),
            ),
          );
        },
      );

      catalogScrollController.dispose();
      if (selectedIndex != null && mounted) {
        await _selectItem(selectedIndex);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось открыть каталог: $e')),
        );
      }
    } finally {
      if (mounted && _saving) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = _items.isNotEmpty ? _items[_index] : null;

    final locationRows = <Map<String, Object?>>[];
    final seenLocationKeys = <String>{};
    for (final item in _items) {
      final key = _locationKey(item);
      if (seenLocationKeys.add(key)) {
        locationRows.add(item);
      }
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          _confirmExit();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.operationType),
          actions: [
            IconButton(
              tooltip: 'Редактировать или убрать товар',
              icon: const Icon(Icons.edit_note),
              onPressed: _items.isEmpty || _saving ? null : _manageOperationItems,
            ),
            IconButton(
              tooltip: 'Каталог',
              icon: const Icon(Icons.list_alt),
              onPressed: _items.isEmpty || _saving ? null : _openCatalog,
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _items.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Для выбранных складов не найдено товаров, '
                        'отмеченных для этой операции.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : Column(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: InputDecorator(
                          decoration: const InputDecoration(
                            labelText: 'Склад и место хранения',
                            border: OutlineInputBorder(),
                            prefixIcon: Icon(Icons.warehouse_outlined),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: _locationKey(current!),
                              isExpanded: true,
                              items: [
                                for (final row in locationRows)
                                  DropdownMenuItem<String>(
                                    value: _locationKey(row),
                                    child: Text(
                                      '${row['warehouse_name']} — ${(row['storage_location_name']?.toString() ?? '').isEmpty ? 'весь склад' : row['storage_location_name']}',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: _saving ? null : _selectWarehouse,
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          children: [
                            SizedBox(
                              height: 68,
                              child: Center(
                                child: Text(
                                  current['product_name']?.toString() ?? '',
                                  textAlign: TextAlign.center,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                                    fontSize: (current['product_name']?.toString().length ?? 0) > 150
                                        ? 11
                                        : (current['product_name']?.toString().length ?? 0) > 100
                                            ? 13
                                            : (current['product_name']?.toString().length ?? 0) > 70
                                                ? 16
                                                : (current['product_name']?.toString().length ?? 0) > 40
                                                    ? 19
                                                    : 24,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 20),
                            TextField(
                              controller: _quantityController,
                              readOnly: true,
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 32),
                              decoration: const InputDecoration(
                                labelText: 'Количество',
                                border: OutlineInputBorder(),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                for (final unit in _units)
                                  ChoiceChip(
                                    label: Text(unit),
                                    selected: _unit == unit,
                                    onSelected: _saving
                                        ? null
                                        : (_) {
                                              setState(() => _unit = unit);
                                              _scheduleAutoSave();
                                            },
                                  ),
                                ActionChip(
                                  avatar: const Icon(Icons.add, size: 18),
                                  label: const Text('Добавить'),
                                  onPressed: _saving ? null : _addCustomUnit,
                                ),
                                ActionChip(
                                  avatar: const Icon(Icons.tune, size: 18),
                                  label: const Text('Управлять'),
                                  onPressed: _saving ? null : _manageCustomUnits,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      QuantityKeyboard(
                        controller: _quantityController,
                        enabled: !_saving,
                        onChanged: _scheduleAutoSave,
                      ),
                      SafeArea(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: _saving ? null : _next,
                              child: Text(
                                _saving ? 'Сохранение…' : 'Далее',
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
      ),
    );
  }
}

class _AddCustomUnitDialog extends StatefulWidget {
  const _AddCustomUnitDialog();

  @override
  State<_AddCustomUnitDialog> createState() => _AddCustomUnitDialogState();
}

class _AddCustomUnitDialogState extends State<_AddCustomUnitDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Добавить единицу измерения'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 24,
        decoration: const InputDecoration(
          labelText: 'Название единицы',
          hintText: 'например, короб',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () {
            final value = _controller.text.trim();
            if (value.isNotEmpty) Navigator.pop(context, value);
          },
          child: const Text('Добавить'),
        ),
      ],
    );
  }
}
