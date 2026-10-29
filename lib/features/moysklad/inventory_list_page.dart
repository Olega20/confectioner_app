import 'package:flutter/material.dart';

import '../../data/database_helper.dart';
import 'moysklad_api_client.dart';
import 'moysklad_settings_page.dart';
import 'inventory_entry_page.dart';
import 'inventory_count_draft_page.dart';

class InventoryListPage extends StatefulWidget {
  const InventoryListPage({super.key});

  @override
  State<InventoryListPage> createState() => _InventoryListPageState();
}

class _InventoryListPageState extends State<InventoryListPage> {
  final _api = MoySkladApiClient();
  List<Map<String, dynamic>> _inventories = [];
  List<Map<String, Object?>> _localDrafts = [];
  bool _loading = true;
  bool _creating = false;
  String? _error;

  Future<void> _createInventoryByFilter() async {
    if (_creating) return;
    setState(() => _creating = true);
    try {
      final db = await DatabaseHelper.instance.database;
      final data = await Future.wait([
        _api.getProductCatalog(),
        _api.getProductFolders(),
        _api.getStores(),
        _api.getOrganizations(),
        _api.getUnitsOfMeasure(),
      ]);
      final savedOrg = await _api.getDefaultOrganizationSetting();
      final warehouses = await db.query('warehouses', orderBy: 'name COLLATE NOCASE');
      final locations = await db.rawQuery('''
        SELECT storage_locations.*, warehouses.name AS warehouse_name
        FROM storage_locations LEFT JOIN warehouses
          ON warehouses.id = storage_locations.warehouse_id
        ORDER BY warehouses.name COLLATE NOCASE, storage_locations.name COLLATE NOCASE
      ''');
      final assignmentRows = await db.query('moysklad_product_warehouse_locations');
      final assignments = <String, List<Map<String, Object?>>>{};
      for (final row in assignmentRows) {
        (assignments[row['product_id'].toString()] ??= <Map<String, Object?>>[]).add(row);
      }
      final products = data[0];
      final groups = data[1];
      final stores = data[2];
      final organizations = data[3];
      final units = data[4];
      String apiId(Map row) {
        final direct = row['id']?.toString().trim() ?? '';
        if (direct.isNotEmpty) return direct;
        final href = (row['meta'] as Map?)?['href']?.toString() ?? '';
        final parts = href.split('/').where((part) => part.isNotEmpty).toList();
        return parts.isEmpty ? '' : parts.last;
      }
      final unitNamesById = <String, String>{};
      for (final unit in units) {
        final id = apiId(unit);
        final name = unit['name']?.toString().trim() ?? '';
        if (id.isNotEmpty && name.isNotEmpty) unitNamesById[id] = name;
      }
      for (final product in products) {
        final rawUnit = product['uom'];
        if (rawUnit is! Map) continue;
        final currentName = rawUnit['name']?.toString().trim() ?? '';
        if (currentName.isNotEmpty) continue;
        final href = (rawUnit['meta'] as Map?)?['href']?.toString() ?? '';
        final parts = href.split('/').where((part) => part.isNotEmpty).toList();
        final id = rawUnit['id']?.toString() ?? (parts.isEmpty ? '' : parts.last);
        final resolvedName = unitNamesById[id];
        product['uom'] = {'name': resolvedName?.isNotEmpty == true ? resolvedName : 'шт'};
      }
      if (!mounted) return;
      if (products.isEmpty || stores.isEmpty || organizations.isEmpty) {
        final message = products.isEmpty ? 'В МойСклад не найдено товаров.'
            : stores.isEmpty ? 'В МойСклад не найдено складов.'
            : 'В МойСклад не найдена ни одна организация.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message), backgroundColor: Colors.red),
        );
        return;
      }

      String idOf(Map row) {
        final direct = row['id']?.toString().trim() ?? '';
        if (direct.isNotEmpty) return direct;
        final href = (row['meta'] as Map?)?['href']?.toString() ?? '';
        final parts = href.split('/').where((part) => part.isNotEmpty).toList();
        return parts.isEmpty ? '' : parts.last;
      }
      final groupMap = <String, Map<String, dynamic>>{
        for (final group in groups) idOf(group): group,
      };
      String parentOf(Map<String, dynamic> group) {
        final parent = group['parentFolder'];
        return parent is Map ? idOf(parent) : '';
      }
      Set<String> descendantsOf(String root) {
        final result = <String>{root};
        var changed = true;
        while (changed) {
          changed = false;
          for (final group in groups) {
            final id = idOf(group);
            if (!result.contains(id) && result.contains(parentOf(group))) {
              result.add(id);
              changed = true;
            }
          }
        }
        return result;
      }
      int depthOf(String groupId) {
        var depth = 0;
        var current = groupMap[groupId];
        final seen = <String>{groupId};
        while (current != null) {
          final parentId = parentOf(current);
          if (parentId.isEmpty || !seen.add(parentId)) break;
          depth++;
          current = groupMap[parentId];
        }
        return depth.clamp(0, 8).toInt();
      }
      final sortedGroups = [...groups]..sort((x, y) =>
          (x['name']?.toString() ?? '').toLowerCase().compareTo(
              (y['name']?.toString() ?? '').toLowerCase()));

      final selectedGroups = <String>{};
      final selectedWarehouses = <int>{};
      final selectedLocations = <int>{};
      String? orgId = organizations.any((x) => idOf(x) == savedOrg['id'])
          ? savedOrg['id']
          : idOf(organizations.first);
      String? storeId = idOf(stores.first);
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            final groupProductIds = <String>{};
            for (final groupId in selectedGroups) {
              groupProductIds.addAll(descendantsOf(groupId));
            }
            final chosen = <String, Map<String, dynamic>>{};
            for (final product in products) {
              final folder = product['productFolder'] as Map?;
              final productGroup = folder == null ? '' : idOf(folder);
              final assigned = assignments[idOf(product)] ?? const <Map<String, Object?>>[];
              final hasSelectedWarehouse = assigned.any((row) {
                final warehouseId = row['warehouse_id'];
                return warehouseId is int && selectedWarehouses.contains(warehouseId);
              });
              final hasSelectedLocation = assigned.any((row) {
                final locationId = row['storage_location_id'];
                return locationId is int && selectedLocations.contains(locationId);
              });
              if (groupProductIds.contains(productGroup) ||
                  hasSelectedWarehouse ||
                  hasSelectedLocation) {
                final productId = idOf(product);
                if (productId.isNotEmpty) chosen[productId] = product;
              }
            }
            return AlertDialog(
              title: const Text('Новая инвентаризация'),
              content: SizedBox(
                width: 560,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Отметь группы МойСклад, склады приложения и/или места хранения. Выбор склада включает закреплённые за ним товары даже без места хранения. Дочерние группы включаются автоматически, дубли убираются.'),
                      const SizedBox(height: 12),
                      Text('Группы МойСклад: ${selectedGroups.length} выбрано',
                          style: Theme.of(context).textTheme.titleMedium),
                      Container(
                        height: 220,
                        decoration: BoxDecoration(
                          border: Border.all(color: Theme.of(context).dividerColor),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: ListView(
                          children: [
                            for (final group in sortedGroups)
                              CheckboxListTile(
                                dense: true,
                                contentPadding: EdgeInsets.only(
                                  left: 8 + depthOf(idOf(group)) * 14,
                                  right: 8,
                                ),
                                value: selectedGroups.contains(idOf(group)),
                                title: Text(group['name']?.toString() ?? 'Без названия'),
                                controlAffinity: ListTileControlAffinity.leading,
                                onChanged: (value) => setDialogState(() {
                                  if (value == true) {
                                    selectedGroups.add(idOf(group));
                                  } else {
                                    selectedGroups.remove(idOf(group));
                                  }
                                }),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Склады приложения: ${selectedWarehouses.length} · места хранения: ${selectedLocations.length}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (warehouses.isEmpty)
                        const Text('Склады приложения не настроены.')
                      else
                        Container(
                          height: 220,
                          decoration: BoxDecoration(
                            border: Border.all(color: Theme.of(context).dividerColor),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: ListView(
                            children: [
                              for (final warehouse in warehouses)
                                ExpansionTile(
                                  tilePadding: const EdgeInsets.symmetric(horizontal: 8),
                                  leading: Checkbox(
                                    value: selectedWarehouses.contains(warehouse['id']),
                                    onChanged: (value) => setDialogState(() {
                                      final warehouseId = warehouse['id'] as int;
                                      if (value == true) {
                                        selectedWarehouses.add(warehouseId);
                                      } else {
                                        selectedWarehouses.remove(warehouseId);
                                      }
                                    }),
                                  ),
                                  title: Text(warehouse['name']?.toString() ?? 'Склад'),
                                  subtitle: locations.any((row) => row['warehouse_id'] == warehouse['id'])
                                      ? null
                                      : const Text('Без мест хранения'),
                                  children: [
                                    for (final location in locations.where(
                                      (row) => row['warehouse_id'] == warehouse['id']))
                                      CheckboxListTile(
                                        dense: true,
                                        value: selectedLocations.contains(location['id']),
                                        title: Text(location['name']?.toString() ?? ''),
                                        controlAffinity: ListTileControlAffinity.leading,
                                        onChanged: (value) => setDialogState(() {
                                          final locationId = location['id'] as int;
                                          if (value == true) {
                                            selectedLocations.add(locationId);
                                          } else {
                                            selectedLocations.remove(locationId);
                                          }
                                        }),
                                      ),
                                    if (!locations.any((row) => row['warehouse_id'] == warehouse['id']))
                                      const Padding(
                                        padding: EdgeInsets.all(12),
                                        child: Text('Товары можно включить выбором склада, даже если мест хранения нет.'),
                                      ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 14),
                      DropdownButtonFormField<String>(
                        initialValue: storeId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Склад инвентаризации',
                          border: OutlineInputBorder(),
                        ),
                        items: stores.map((item) => DropdownMenuItem<String>(
                          value: idOf(item),
                          child: Text(item['name']?.toString() ?? 'Склад'),
                        )).toList(),
                        onChanged: (value) => setDialogState(() => storeId = value),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: orgId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Организация в МойСклад',
                          border: OutlineInputBorder(),
                        ),
                        items: organizations.map((item) => DropdownMenuItem<String>(
                          value: idOf(item),
                          child: Text(item['name']?.toString() ?? 'Без названия'),
                        )).toList(),
                        onChanged: (value) => setDialogState(() => orgId = value),
                      ),
                      const SizedBox(height: 12),
                      const SizedBox(height: 12),
                      Text('Товаров для пересчёта: ${chosen.length}'),
                      if (chosen.isEmpty)
                        const Text('Отметь хотя бы одну группу, склад или место хранения.'),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Отмена'),
                ),
                FilledButton.icon(
                  onPressed: chosen.isNotEmpty && orgId != null && storeId != null
                      ? () => Navigator.pop(dialogContext, true)
                      : null,
                  icon: const Icon(Icons.playlist_add_check_rounded),
                  label: const Text('Начать пересчёт'),
                ),
              ],
            );
          },
        ),
      );
      if (confirmed != true || !mounted || orgId == null || storeId == null) return;

      final includedGroups = <String>{};
      for (final groupId in selectedGroups) {
        includedGroups.addAll(descendantsOf(groupId));
      }
      final selected = <String, Map<String, dynamic>>{};
      for (final product in products) {
        final folder = product['productFolder'] as Map?;
        final productGroup = folder == null ? '' : idOf(folder);
        final assigned = assignments[idOf(product)] ?? const <Map<String, Object?>>[];
        final hasSelectedWarehouse = assigned.any((row) {
          final warehouseId = row['warehouse_id'];
          return warehouseId is int && selectedWarehouses.contains(warehouseId);
        });
        final hasSelectedLocation = assigned.any((row) {
          final locationId = row['storage_location_id'];
          return locationId is int && selectedLocations.contains(locationId);
        });
        if (includedGroups.contains(productGroup) ||
            hasSelectedWarehouse ||
            hasSelectedLocation) {
          final productId = idOf(product);
          if (productId.isNotEmpty) selected[productId] = product;
        }
      }
      final selectedProducts = selected.values.toList()
        ..sort((x, y) => (x['name']?.toString() ?? '').toLowerCase().compareTo(
            (y['name']?.toString() ?? '').toLowerCase()));
      if (selectedProducts.isEmpty) return;
      final description = [
        if (selectedGroups.isNotEmpty)
          'Группы МойСклад: ${selectedGroups.map((id) => groupMap[id]?['name'] ?? id).join(', ')}',
        if (selectedWarehouses.isNotEmpty)
          'Склады приложения: ${warehouses.where((row) => selectedWarehouses.contains(row['id'])).map((row) => row['name']).join(', ')}',
        if (selectedLocations.isNotEmpty)
          'Места хранения приложения: ${locations.where((row) => selectedLocations.contains(row['id'])).map((row) => row['name']).join(', ')}',
      ].join('; ');
      final stockRows = await _api.getStockByStoreCurrent(storeId!);
      if (!mounted) return;
      final stockByProductId = <String, double>{};
      for (final row in stockRows) {
        final productId = row['assortmentId']?.toString() ?? '';
        if (productId.isEmpty) continue;
        final stock = row['stock'];
        final quantity = stock is num ? stock.toDouble() : double.tryParse(stock?.toString() ?? '');
        if (quantity != null && quantity.isFinite) {
          stockByProductId[productId] = (stockByProductId[productId] ?? 0) + quantity;
        }
      }
      final result = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) => InventoryCountDraftPage(
            api: _api,
            products: selectedProducts,
            storeId: storeId!,
            organizationId: orgId!,
            description: description,
            stockByProductId: stockByProductId,
          ),
        ),
      );
      if (result == true && mounted) await _load();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось подготовить инвентаризацию: $error'),
            backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _searchByNumber() async {
    final controller = TextEditingController();
    final number = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Найти инвентаризацию'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Номер документа'),
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()), child: const Text('Найти')),
        ],
      ),
    );
    controller.dispose();
    if (number == null || number.trim().isEmpty || !mounted) return;
    try {
      final matches = await _api.searchInventoriesByNumber(number);
      if (!mounted) return;
      if (matches.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Инвентаризация №$number не найдена в ответе МойСклад.')),
        );
        return;
      }
      final match = matches.first;
      final id = _inventoryId(match);
      final name = match['name']?.toString().trim().isNotEmpty == true
          ? match['name'].toString()
          : 'Инвентаризация $number';
      if (id.isEmpty) {
        throw const MoySkladApiException('У документа отсутствует идентификатор API.');
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => InventoryEntryPage(inventoryId: id, inventoryName: name),
        ),
      );
      if (mounted) await _load();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось открыть инвентаризацию: $error'), backgroundColor: Colors.red),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const MoySkladSettingsPage()),
    );
    if (mounted) await _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final db = await DatabaseHelper.instance.database;
      final drafts = await db.query('inventory_sessions', where: "status = 'local_draft'", orderBy: 'updated_at DESC');
      if (!await _api.isConfigured) {
        if (mounted) setState(() { _localDrafts = drafts; _loading = false; });
        return;
      }
      final inventories = await _api.getInventories();
      if (!mounted) return;
      setState(() { _localDrafts = drafts; _inventories = inventories; _loading = false; });
    } catch (error) {
      if (!mounted) return;
      setState(() { _error = error.toString(); _loading = false; });
    }
  }

  Future<void> _resumeLocalDraft(Map<String, Object?> draft) async {
    final draftId = draft['inventory_id']?.toString() ?? '';
    if (draftId.isEmpty) return;
    try {
      final db = await DatabaseHelper.instance.database;
      final rows = await db.query('inventory_items', where: 'inventory_id = ?', whereArgs: [draftId], orderBy: 'item_order, id');
      if (rows.isEmpty) {
        await db.delete('inventory_sessions', where: 'inventory_id = ?', whereArgs: [draftId]);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('В локальном пересчёте нет товаров. Создай пересчёт заново.')));
          await _load();
        }
        return;
      }
      final products = <Map<String, dynamic>>[];
      final stockByProductId = <String, double>{};
      for (final row in rows) {
        final id = row['position_id']?.toString() ?? '';
        if (id.isEmpty) continue;
        products.add({'id': id, 'name': row['product_name']?.toString() ?? 'Товар', 'uom': {'name': row['unit']?.toString() ?? 'шт'}});
        final rawStock = row['calculated_quantity'];
        if (rawStock is num) stockByProductId[id] = rawStock.toDouble();
      }
      final storeId = draft['store_id']?.toString() ?? '';
      final organizationId = draft['organization_id']?.toString() ?? '';
      if (storeId.isEmpty || organizationId.isEmpty || products.isEmpty) throw Exception('В сохранённом пересчёте отсутствуют склад, организация или товары.');
      if (!mounted) return;
      final result = await Navigator.of(context).push<bool>(MaterialPageRoute<bool>(
        builder: (_) => InventoryCountDraftPage(
          api: _api, products: products, storeId: storeId, organizationId: organizationId,
          description: draft['description']?.toString() ?? '', stockByProductId: stockByProductId,
          localDraftId: draftId,
        ),
      ));
      if (mounted && result == true) await _load();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не удалось открыть сохранённый пересчёт: $error'), backgroundColor: Colors.red));
    }
  }

  String _inventoryId(Map<String, dynamic> row) {
    final id = row['id']?.toString();
    if (id != null && id.isNotEmpty) return id;
    final href = (row['meta'] as Map?)?['href']?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  @override
  Widget build(BuildContext context) {
    final configuredFuture = _api.isConfigured;
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _creating || _loading ? null : _createInventoryByFilter,
        icon: _creating
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.playlist_add_rounded),
        label: Text(_creating ? 'Создание…' : 'Создать по фильтру'),
      ),
      appBar: AppBar(
        title: const Text('Инвентаризация'),
        actions: [
          IconButton(
            tooltip: 'Настройки МойСклад',
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
          IconButton(
            tooltip: 'Создать по фильтру',
            icon: const Icon(Icons.playlist_add_rounded),
            onPressed: _creating || _loading ? null : _createInventoryByFilter,
          ),
          IconButton(
            tooltip: 'Найти по номеру',
            icon: const Icon(Icons.search_rounded),
            onPressed: _searchByNumber,
          ),
          IconButton(
            tooltip: 'Обновить список',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: FutureBuilder<bool>(
        future: configuredFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done || _loading) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.data != true) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.cloud_off_outlined, size: 48),
                    const SizedBox(height: 12),
                    const Text('Сначала подключи МойСклад и сохрани токен.'),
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
                    const Icon(Icons.error_outline_rounded, size: 42),
                    const SizedBox(height: 12),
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
          if (_inventories.isEmpty && _localDrafts.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('В МойСклад нет доступных инвентаризаций.'),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _creating ? null : _createInventoryByFilter,
                    icon: const Icon(Icons.playlist_add_rounded),
                    label: const Text('Создать по фильтру'),
                  ),
                ],
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: _load,
            child: ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: _localDrafts.length + _inventories.length,
              separatorBuilder: (context, index) => const SizedBox(height: 6),
              itemBuilder: (context, index) {
                if (index < _localDrafts.length) {
                  final draft = _localDrafts[index];
                  final draftId = draft['inventory_id']?.toString() ?? '';
                  return FutureBuilder<List<Map<String, Object?>>>(
                    future: DatabaseHelper.instance.database.then((db) => db.query('inventory_items', where: 'inventory_id = ?', whereArgs: [draftId])),
                    builder: (context, snapshot) {
                      final count = snapshot.data?.length ?? 0;
                      final filled = snapshot.data?.where((row) => row['is_entered'] == 1).length ?? 0;
                      return Card(child: ListTile(
                        leading: const CircleAvatar(child: Icon(Icons.save_outlined)),
                        title: const Text('Незавершённый локальный пересчёт'),
                        subtitle: Text('Сохранено товаров: $count · заполнено: $filled'),
                        trailing: const Icon(Icons.play_arrow_rounded),
                        onTap: () => _resumeLocalDraft(draft),
                      ));
                    },
                  );
                }
                final inventory = _inventories[index - _localDrafts.length];
                final name = inventory['name']?.toString().trim().isNotEmpty == true
                    ? inventory['name'].toString()
                    : 'Инвентаризация ${inventory['code'] ?? ''}';
                final store = (inventory['store'] as Map?)?['name']?.toString() ?? 'Склад не указан';
                final moment = inventory['moment']?.toString() ?? '';
                return Card(
                  child: ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.fact_check_outlined)),
                    title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text('$store${moment.isEmpty ? '' : '\n$moment'}'),
                    isThreeLine: moment.isNotEmpty,
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () {
                      final id = _inventoryId(inventory);
                      if (id.isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('У документа отсутствует идентификатор API.')),
                        );
                        return;
                      }
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => InventoryEntryPage(
                            inventoryId: id,
                            inventoryName: name,
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

