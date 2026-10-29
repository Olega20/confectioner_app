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
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _groups = [];
  List<Map<String, Object?>> _warehouses = [];
  List<Map<String, Object?>> _locations = [];
  Map<String, Map<String, Object?>> _assignments = {};
  String? _selectedGroupId;
  String _search = '';
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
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
      final assignmentRows = await db.query('moysklad_product_locations');
      final assignments = <String, Map<String, Object?>>{
        for (final row in assignmentRows) row['product_id'].toString(): row,
      };
      if (!mounted) return;
      setState(() {
        _products = results[0];
        _groups = results[1];
        _warehouses = warehouses;
        _locations = locations;
        _assignments = assignments;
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

  String _locationLabel(Map<String, Object?>? assignment) {
    if (assignment == null) return 'Место хранения не назначено';
    final warehouse = assignment['warehouse_name']?.toString() ?? '';
    final location = assignment['storage_location_name']?.toString() ?? '';
    if (location.isEmpty) return warehouse.isEmpty ? 'Место хранения не назначено' : '$warehouse · весь склад';
    return warehouse.isEmpty ? location : '$warehouse · $location';
  }

  Future<void> _editLocation(Map<String, dynamic> product) async {
    final productId = _idOf(product);
    if (productId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('У товара нет ID МойСклад.')),
      );
      return;
    }
    final current = _assignments[productId];
    final options = <_LocalLocationOption>[
      for (final warehouse in _warehouses)
        _LocalLocationOption(
          warehouseId: warehouse['id'] as int,
          warehouseName: warehouse['name'].toString(),
          locationId: null,
          locationName: 'Весь склад',
        ),
      for (final location in _locations)
        _LocalLocationOption(
          warehouseId: location['warehouse_id'] as int,
          warehouseName: _warehouses.firstWhere(
            (warehouse) => warehouse['id'] == location['warehouse_id'],
            orElse: () => {'name': 'Склад'},
          )['name'].toString(),
          locationId: location['id'] as int,
          locationName: location['name'].toString(),
        ),
    ];
    String? selectedKey = current == null
        ? null
        : '${current['warehouse_id']}:${current['storage_location_id'] ?? 'all'}';
    final result = await showDialog<_LocalLocationOption?>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Место хранения\n${product['name'] ?? ''}'),
          content: SizedBox(
            width: 480,
            child: options.isEmpty
                ? const Text('Сначала создай склад и места хранения в разделе «Список складов».')
                : DropdownButtonFormField<String>(
                    initialValue: selectedKey != null && options.any((option) => option.key == selectedKey)
                        ? selectedKey
                        : null,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Место в приложении',
                      border: OutlineInputBorder(),
                    ),
                    items: options.map((option) => DropdownMenuItem<String>(
                      value: option.key,
                      child: Text(option.label, overflow: TextOverflow.ellipsis),
                    )).toList(),
                    onChanged: (value) => setDialogState(() => selectedKey = value),
                  ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Отмена')),
            if (current != null)
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, _LocalLocationOption.clear()),
                child: const Text('Убрать место'),
              ),
            FilledButton(
              onPressed: selectedKey == null
                  ? null
                  : () => Navigator.pop(
                        dialogContext,
                        options.firstWhere((option) => option.key == selectedKey),
                      ),
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return;
    final db = await DatabaseHelper.instance.database;
    if (result.clearAssignment) {
      await db.delete('moysklad_product_locations', where: 'product_id = ?', whereArgs: [productId]);
      setState(() => _assignments.remove(productId));
    } else {
      final values = <String, Object?>{
        'product_id': productId,
        'product_name': product['name']?.toString() ?? '',
        'warehouse_id': result.warehouseId,
        'warehouse_name': result.warehouseName,
        'storage_location_id': result.locationId,
        'storage_location_name': result.locationId == null ? '' : result.locationName,
        'updated_at': DateTime.now().toIso8601String(),
      };
      await db.insert('moysklad_product_locations', values, conflictAlgorithm: ConflictAlgorithm.replace);
      setState(() => _assignments[productId] = values);
    }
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
              future: _api.isConfigured,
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
                          Text('Назначено мест: ${_assignments.length}'),
                        ],
                      ),
                    ),
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: _load,
                        child: filtered.isEmpty
                            ? ListView(children: const [SizedBox(height: 140), Center(child: Text('Товары не найдены.'))])
                            : ListView.separated(
                                padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                                itemCount: filtered.length,
                                separatorBuilder: (context, index) => const SizedBox(height: 6),
                                itemBuilder: (context, index) {
                                  final product = filtered[index];
                                  final id = _idOf(product);
                                  final assignment = _assignments[id];
                                  final folder = product['productFolder'] as Map?;
                                  final groupName = folder?['name']?.toString() ?? 'Без группы';
                                  final code = product['code']?.toString() ?? '';
                                  return Card(
                                    child: ListTile(
                                      leading: const CircleAvatar(child: Icon(Icons.inventory_2_outlined)),
                                      title: Text(product['name']?.toString() ?? 'Товар', maxLines: 2, overflow: TextOverflow.ellipsis),
                                      subtitle: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(groupName, maxLines: 1, overflow: TextOverflow.ellipsis),
                                          if (code.isNotEmpty) Text('Код: $code'),
                                          Text(_locationLabel(assignment), style: TextStyle(
                                            color: assignment == null ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.primary,
                                            fontWeight: FontWeight.w600,
                                          )),
                                        ],
                                      ),
                                      isThreeLine: true,
                                      trailing: const Icon(Icons.edit_location_alt_outlined),
                                      onTap: () => _editLocation(product),
                                    ),
                                  );
                                },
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

class _LocalLocationOption {
  const _LocalLocationOption({
    required this.warehouseId,
    required this.warehouseName,
    required this.locationId,
    required this.locationName,
  }) : clearAssignment = false;

  const _LocalLocationOption.clear()
      : warehouseId = null,
        warehouseName = '',
        locationId = null,
        locationName = '',
        clearAssignment = true;

  final int? warehouseId;
  final String warehouseName;
  final int? locationId;
  final String locationName;
  final bool clearAssignment;

  String get key => '${warehouseId}:${locationId ?? 'all'}';
  String get label => '$warehouseName · $locationName';
}
