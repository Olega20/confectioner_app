import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import '../../data/database_helper.dart';
import 'moysklad_api_client.dart';
import 'moysklad_settings_page.dart';

class MoySkladProductsPage extends StatefulWidget {
  const MoySkladProductsPage({super.key});

  @override
  State<MoySkladProductsPage> createState() => _MoySkladProductsPageState();
}

class _MoySkladProductsPageState extends State<MoySkladProductsPage> {
  final _api = MoySkladApiClient();
  final _searchController = TextEditingController();
  // Keep the product list's scroll position stable when a product is hidden
  // or its storage assignment is updated.
  final _productsScrollController = ScrollController();
  late final Future<bool> _configuredFuture;
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _groups = [];
  List<Map<String, Object?>> _warehouses = [];
  List<Map<String, Object?>> _locations = [];
  Map<String, List<Map<String, Object?>>> _assignments = {};
  Set<String> _hiddenProductIds = {};
  String? _selectedGroupId;
  String _search = '';
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _configuredFuture = _api.isConfigured;
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _productsScrollController.dispose();
    super.dispose();
  }

  String _idOf(Map row) {
    final direct = row['id']?.toString().trim() ?? '';
    if (direct.isNotEmpty) return direct;
    final href = (row['meta'] as Map?)?['href']?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const MoySkladSettingsPage()),
    );
    if (mounted) await _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!await _api.isConfigured) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      final results = await Future.wait([
        _api.getProductCatalog(),
        _api.getProductFolders(),
      ]);
      final db = await DatabaseHelper.instance.database;
      final warehouses = await db.query('warehouses', orderBy: 'name COLLATE NOCASE');
      final locations = await db.query('storage_locations', orderBy: 'name COLLATE NOCASE');
      final assignmentRows = await db.query('moysklad_product_warehouse_locations');
      final hiddenRows = await db.query('moysklad_hidden_products');
      final hiddenProductIds = hiddenRows.map((row) => row['product_id'].toString()).toSet();
      final assignments = <String, List<Map<String, Object?>>>{};
      for (final row in assignmentRows) {
        (assignments[row['product_id'].toString()] ??= <Map<String, Object?>>[]).add(row);
      }
      if (!mounted) return;
      setState(() {
        _products = results[0];
        _groups = results[1];
        _warehouses = warehouses;
        _locations = locations;
        _assignments = assignments;
        _hiddenProductIds = hiddenProductIds;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  List<Map<String, dynamic>> get _filteredProducts {
    final query = _search.trim().toLowerCase();
    return _products.where((product) {
      if (_hiddenProductIds.contains(_idOf(product))) return false;
      final folder = product['productFolder'] as Map?;
      final groupId = folder == null ? '' : _idOf(folder);
      final matchesGroup = _selectedGroupId == null || groupId == _selectedGroupId;
      final name = product['name']?.toString().toLowerCase() ?? '';
      final code = product['code']?.toString().toLowerCase() ?? '';
      final article = product['article']?.toString().toLowerCase() ?? '';
      return matchesGroup && (query.isEmpty || name.contains(query) || code.contains(query) || article.contains(query));
    }).toList()
      ..sort((a, b) => (a['name']?.toString() ?? '').toLowerCase().compareTo((b['name']?.toString() ?? '').toLowerCase()));
  }

  List<Map<String, dynamic>> get _filteredHiddenProducts {
    final query = _search.trim().toLowerCase();
    return _products.where((product) {
      if (!_hiddenProductIds.contains(_idOf(product))) return false;
      final folder = product['productFolder'] as Map?;
      final groupId = folder == null ? '' : _idOf(folder);
      final matchesGroup = _selectedGroupId == null || groupId == _selectedGroupId;
      final name = product['name']?.toString().toLowerCase() ?? '';
      final code = product['code']?.toString().toLowerCase() ?? '';
      final article = product['article']?.toString().toLowerCase() ?? '';
      return matchesGroup && (query.isEmpty || name.contains(query) || code.contains(query) || article.contains(query));
    }).toList()
      ..sort((a, b) => (a['name']?.toString() ?? '').toLowerCase().compareTo((b['name']?.toString() ?? '').toLowerCase()));
  }

  Future<void> _setProductHidden(Map<String, dynamic> product, bool hidden) async {
    final productId = _idOf(product);
    if (productId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('У товара нет ID МойСклад.')),
      );
      return;
    }
    final db = await DatabaseHelper.instance.database;
    if (hidden) {
      await db.insert(
        'moysklad_hidden_products',
        {
          'product_id': productId,
          'product_name': product['name']?.toString() ?? 'Товар',
          'hidden_at': DateTime.now().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } else {
      await db.delete(
        'moysklad_hidden_products',
        where: 'product_id = ?',
        whereArgs: [productId],
      );
    }
    if (!mounted) return;
    setState(() {
      if (hidden) {
        _hiddenProductIds.add(productId);
      } else {
        _hiddenProductIds.remove(productId);
      }
    });
  }

  Widget _buildProductCard(Map<String, dynamic> product, {required bool hidden}) {
    final id = _idOf(product);
    final assignment = _assignments[id];
    final folder = product['productFolder'] as Map?;
    final groupName = folder?['name']?.toString() ?? 'Без группы';
    final code = product['code']?.toString() ?? '';
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          child: Icon(hidden ? Icons.visibility_off_outlined : Icons.inventory_2_outlined),
        ),
        title: Text(product['name']?.toString() ?? 'Товар', maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(groupName, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (code.isNotEmpty) Text('Код: $code'),
            if (!hidden)
              Text(_locationLabel(assignment), style: TextStyle(
                color: assignment == null || assignment.isEmpty ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w600,
              )),
          ],
        ),
        isThreeLine: !hidden,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!hidden)
              IconButton(
                tooltip: 'Настроить размещение',
                onPressed: () => _editLocation(product),
                icon: const Icon(Icons.edit_location_alt_outlined),
              ),
            PopupMenuButton<String>(
              tooltip: 'Действия с товаром',
              onSelected: (value) {
                if (value == 'hide') _setProductHidden(product, true);
                if (value == 'show') _setProductHidden(product, false);
              },
              itemBuilder: (context) => [
                if (!hidden)
                  const PopupMenuItem<String>(
                    value: 'hide',
                    child: Text('Не показывать в приложении'),
                  )
                else
                  const PopupMenuItem<String>(
                    value: 'show',
                    child: Text('Вернуть в основной список'),
                  ),
              ],
            ),
          ],
        ),
        onTap: hidden ? null : () => _editLocation(product),
      ),
    );
  }

  String _locationLabel(List<Map<String, Object?>>? assignments) {
    if (assignments == null || assignments.isEmpty) return 'Склады и места хранения не назначены';
    return assignments.map((assignment) {
      final warehouse = assignment['warehouse_name']?.toString() ?? 'Склад';
      final location = assignment['storage_location_name']?.toString() ?? '';
      return location.isEmpty ? '$warehouse · место не выбрано' : '$warehouse · $location';
    }).join('\n');
  }

  Future<void> _editLocation(Map<String, dynamic> product) async {
    final productId = _idOf(product);
    if (productId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('У товара нет ID МойСклад.')),
      );
      return;
    }
    if (_warehouses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Сначала создай склады в разделе «Список складов».')),
      );
      return;
    }
    final current = _assignments[productId] ?? const <Map<String, Object?>>[];
    final selectedWarehouses = <int>{
      for (final row in current)
        if (row['warehouse_id'] is int) row['warehouse_id'] as int,
    };
    final selectedLocations = <int, int>{
      for (final row in current)
        if (row['warehouse_id'] is int && row['storage_location_id'] is int)
          row['warehouse_id'] as int: row['storage_location_id'] as int,
    };
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Где хранится товар?\n${product['name'] ?? ''}'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Отметь каждый склад, на котором есть товар. Место хранения можно выбрать дополнительно; если его нет, товар всё равно будет закреплён за складом.'),
                  const SizedBox(height: 8),
                  for (final warehouse in _warehouses)
                    Builder(builder: (context) {
                      final warehouseId = warehouse['id'] as int;
                      final warehouseName = warehouse['name'].toString();
                      final options = _locations.where((location) =>
                          location['warehouse_id'] == warehouseId).toList();
                      final checked = selectedWarehouses.contains(warehouseId);
                      return Card(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                title: Text(warehouseName),
                                value: checked,
                                controlAffinity: ListTileControlAffinity.leading,
                                onChanged: (value) => setDialogState(() {
                                  if (value == true) {
                                    selectedWarehouses.add(warehouseId);
                                  } else {
                                    selectedWarehouses.remove(warehouseId);
                                    selectedLocations.remove(warehouseId);
                                  }
                                }),
                              ),
                              if (checked)
                                if (options.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.only(left: 12, bottom: 8),
                                    child: Text('Для этого склада нет мест хранения. Создай их в «Списке складов».'),
                                  )
                                else
                                  Padding(
                                    padding: const EdgeInsets.only(left: 12, bottom: 8),
                                    child: DropdownButtonFormField<int>(
                                      initialValue: options.any((location) =>
                                              location['id'] == selectedLocations[warehouseId])
                                          ? selectedLocations[warehouseId]
                                          : null,
                                      isExpanded: true,
                                      decoration: const InputDecoration(
                                        labelText: 'Место хранения',
                                        border: OutlineInputBorder(),
                                      ),
                                      items: options.map((location) => DropdownMenuItem<int>(
                                        value: location['id'] as int,
                                        child: Text(location['name'].toString(),
                                            overflow: TextOverflow.ellipsis),
                                      )).toList(),
                                      onChanged: (value) => setDialogState(() {
                                        if (value == null) {
                                          selectedLocations.remove(warehouseId);
                                        } else {
                                          selectedLocations[warehouseId] = value;
                                        }
                                      }),
                                    ),
                                  ),
                            ],
                          ),
                        ),
                      );
                    }),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),
            ),
            TextButton(
              onPressed: () => setDialogState(() {
                selectedWarehouses.clear();
                selectedLocations.clear();
              }),
              child: const Text('Снять все отметки'),
            ),
            FilledButton(
              onPressed: selectedWarehouses.isEmpty ||
                      selectedWarehouses.every((warehouseId) {
                        final locationId = selectedLocations[warehouseId];
                        if (locationId == null) return true;
                        return _locations.any((location) =>
                            location['id'] == locationId &&
                            location['warehouse_id'] == warehouseId);
                      })
                  ? () => Navigator.pop(dialogContext, true)
                  : null,
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (saved != true || !mounted) return;

    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      await txn.delete('moysklad_product_warehouse_locations',
          where: 'product_id = ?', whereArgs: [productId]);
      await txn.delete('moysklad_product_locations',
          where: 'product_id = ?', whereArgs: [productId]);
      for (final warehouse in _warehouses) {
        final warehouseId = warehouse['id'] as int;
        if (!selectedWarehouses.contains(warehouseId)) continue;
        final locationId = selectedLocations[warehouseId];
        Map<String, Object?>? location;
        for (final row in _locations) {
          if (row['id'] == locationId && row['warehouse_id'] == warehouseId) {
            location = row;
            break;
          }
        }
        if (locationId != null && location == null) continue;
        await txn.insert('moysklad_product_warehouse_locations', {
          'product_id': productId,
          'product_name': product['name']?.toString() ?? '',
          'warehouse_id': warehouseId,
          'warehouse_name': warehouse['name']?.toString() ?? '',
          'storage_location_id': locationId,
          'storage_location_name': location?['name']?.toString() ?? '',
          'updated_at': DateTime.now().toIso8601String(),
        });
      }
    });
    final refreshed = await db.query(
      'moysklad_product_warehouse_locations',
      where: 'product_id = ?',
      whereArgs: [productId],
      orderBy: 'warehouse_name COLLATE NOCASE',
    );
    if (!mounted) return;
    setState(() {
      if (refreshed.isEmpty) {
        _assignments.remove(productId);
      } else {
        _assignments[productId] = refreshed;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Товары из МойСклад'),
        actions: [
          IconButton(
            tooltip: 'Настройки МойСклад',
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_outlined),
          ),
          IconButton(
            tooltip: 'Обновить товары',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : FutureBuilder<bool>(
              future: _configuredFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.data != true) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Сначала подключи МойСклад и сохрани токен.', textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: _openSettings,
                            icon: const Icon(Icons.link_rounded),
                            label: const Text('Настроить подключение'),
                          ),
                        ],
                      ),
                    ),
                  );
                }
                if (_error != null) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: _load,
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('Повторить'),
                          ),
                        ],
                      ),
                    ),
                  );
                }
                final filtered = _filteredProducts;
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                      child: TextField(
                        controller: _searchController,
                        decoration: InputDecoration(
                          labelText: 'Поиск товара, кода или артикула',
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: _search.isEmpty
                              ? null
                              : IconButton(
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() => _search = '');
                                  },
                                  icon: const Icon(Icons.clear),
                                ),
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (value) => setState(() => _search = value),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                      child: DropdownButtonFormField<String?>(
                        initialValue: _selectedGroupId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Группа товаров МойСклад',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          const DropdownMenuItem<String?>(value: null, child: Text('Все группы')),
                          ..._groups.map((group) => DropdownMenuItem<String?>(
                            value: _idOf(group),
                            child: Text(group['name']?.toString() ?? 'Без названия', overflow: TextOverflow.ellipsis),
                          )),
                        ],
                        onChanged: (value) => setState(() => _selectedGroupId = value),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      child: Row(
                        children: [
                          Expanded(child: Text('Товаров: ${filtered.length} из ${_products.length}')),
                          Text('Товаров с размещением: ${_assignments.length}'),
                        ],
                      ),
                    ),
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: _load,
                        child: ListView(
                          controller: _productsScrollController,
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                          children: [
                            if (filtered.isEmpty)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 40),
                                child: Center(child: Text('Товары не найдены.')),
                              ),
                            for (final product in filtered)
                              _buildProductCard(product, hidden: false),
                            const Divider(height: 28),
                            ExpansionTile(
                              leading: const Icon(Icons.visibility_off_outlined),
                              title: Text('Не показывать в приложении (${_filteredHiddenProducts.length})'),
                              subtitle: const Text('Скрытые товары не отображаются в основном списке'),
                              children: [
                                if (_filteredHiddenProducts.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.all(16),
                                    child: Text('Скрытых товаров нет.'),
                                  ),
                                for (final product in _filteredHiddenProducts)
                                  _buildProductCard(product, hidden: true),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }
}

