import 'package:flutter/material.dart';

import '../../data/database_helper.dart';
import 'moysklad_api_client.dart';
import 'moysklad_settings_page.dart';
import 'inventory_entry_page.dart';

class InventoryListPage extends StatefulWidget {
  const InventoryListPage({super.key});

  @override
  State<InventoryListPage> createState() => _InventoryListPageState();
}

class _InventoryListPageState extends State<InventoryListPage> {
  final _api = MoySkladApiClient();
  List<Map<String, dynamic>> _inventories = [];
  bool _loading = true;
  bool _creating = false;
  String? _error;

  String _rowId(Map row) {
    final direct = row['id']?.toString().trim() ?? '';
    if (direct.isNotEmpty) return direct;
    final href = (row['meta'] as Map?)?['href']?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  Future<void> _createInventoryByFilter() async {
    if (_creating) return;
    setState(() => _creating = true);
    try {
      final db = await DatabaseHelper.instance.database;
      final results = await Future.wait([
        _api.getProductCatalog(),
        _api.getProductFolders(),
        _api.getStores(),
        _api.getOrganizations(),
      ]);
      final savedOrganization = await _api.getDefaultOrganizationSetting();
      final locations = await db.query(
        'storage_locations',
        orderBy: 'name COLLATE NOCASE',
      );
      final assignmentsRows = await db.query('moysklad_product_locations');
      final assignments = <String, Map<String, Object?>>{
        for (final row in assignmentsRows) row['product_id'].toString(): row,
      };
      final products = results[0];
      final groups = results[1];
      final stores = results[2];
      final organizations = results[3];
      if (!mounted) return;
      if (products.isEmpty || stores.isEmpty || organizations.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(products.isEmpty
                ? 'В МойСклад не найдено товаров.'
                : stores.isEmpty
                    ? 'В МойСклад не найдено складов.'
                    : 'В МойСклад не найдена ни одна организация.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      String filterType = 'group';
      String? selectedGroupId;
      int? selectedLocationId;
      String? selectedStoreId = _rowId(stores.first);
      final savedOrganizationId = savedOrganization['id'] ?? '';
      String? selectedOrganizationId = organizations.any(
        (organization) => _rowId(organization) == savedOrganizationId,
      )
          ? savedOrganizationId
          : _rowId(organizations.first);
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            final filteredProducts = products.where((product) {
              if (filterType == 'group') {
                final folder = product['productFolder'] as Map?;
                final groupId = folder == null ? '' : _rowId(folder);
                return selectedGroupId != null && groupId == selectedGroupId;
              }
              final productId = _rowId(product);
              final assignment = assignments[productId];
              return selectedLocationId != null &&
                  assignment?['storage_location_id'] == selectedLocationId;
            }).toList();
            return AlertDialog(
              title: const Text('Новая инвентаризация'),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Создать документ по товарам из выбранного фильтра.'),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        initialValue: filterType,
                        decoration: const InputDecoration(
                          labelText: 'Фильтр товаров',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(value: 'group', child: Text('Группа товаров МойСклад')),
                          DropdownMenuItem(value: 'location', child: Text('Место хранения приложения')),
                        ],
                        onChanged: (value) => setDialogState(() {
                          filterType = value ?? 'group';
                          selectedGroupId = null;
                          selectedLocationId = null;
                        }),
                      ),
                      const SizedBox(height: 12),
                      if (filterType == 'group')
                        DropdownButtonFormField<String>(
                          initialValue: selectedGroupId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Группа',
                            border: OutlineInputBorder(),
                          ),
                          items: groups.map((group) => DropdownMenuItem<String>(
                            value: _rowId(group),
                            child: Text(group['name']?.toString() ?? 'Без названия',
                                overflow: TextOverflow.ellipsis),
                          )).toList(),
                          onChanged: (value) => setDialogState(() => selectedGroupId = value),
                        )
                      else if (locations.isEmpty)
                        const Text('Нет мест хранения. Создай их в разделе «Список складов», затем назначь товарам в «Товары из МойСклад».')
                      else
                        DropdownButtonFormField<int>(
                          initialValue: selectedLocationId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Место хранения в приложении',
                            border: OutlineInputBorder(),
                          ),
                          items: locations.map((location) => DropdownMenuItem<int>(
                            value: location['id'] as int,
                            child: Text(location['name']?.toString() ?? '',
                                overflow: TextOverflow.ellipsis),
                          )).toList(),
                          onChanged: (value) => setDialogState(() => selectedLocationId = value),
                        ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: selectedOrganizationId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Организация в МойСклад',
                          border: OutlineInputBorder(),
                        ),
                        items: organizations.map((organization) => DropdownMenuItem<String>(
                          value: _rowId(organization),
                          child: Text(organization['name']?.toString() ?? 'Без названия',
                              overflow: TextOverflow.ellipsis),
                        )).toList(),
                        onChanged: (value) => setDialogState(() => selectedOrganizationId = value),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: selectedStoreId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Склад в МойСклад',
                          border: OutlineInputBorder(),
                        ),
                        items: stores.map((store) => DropdownMenuItem<String>(
                          value: _rowId(store),
                          child: Text(store['name']?.toString() ?? 'Склад',
                              overflow: TextOverflow.ellipsis),
                        )).toList(),
                        onChanged: (value) => setDialogState(() => selectedStoreId = value),
                      ),
                      const SizedBox(height: 12),
                      Text('Товаров в инвентаризации: ${filteredProducts.length}'),
                      if (filteredProducts.isEmpty)
                        const Padding(
                          padding: EdgeInsets.only(top: 6),
                          child: Text('По этому фильтру товары не найдены или им не назначено место хранения.'),
                        ),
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
                  onPressed: filteredProducts.isEmpty ||
                          selectedStoreId == null ||
                          selectedOrganizationId == null
                      ? null
                      : () => Navigator.pop(dialogContext, true),
                  icon: const Icon(Icons.add_task_rounded),
                  label: const Text('Создать'),
                ),
              ],
            );
          },
        ),
      );
      if (confirmed != true || !mounted) return;

      final selectedProducts = products.where((product) {
        if (filterType == 'group') {
          final folder = product['productFolder'] as Map?;
          return selectedGroupId != null &&
              (folder == null ? '' : _rowId(folder)) == selectedGroupId;
        }
        final assignment = assignments[_rowId(product)];
        return selectedLocationId != null &&
            assignment?['storage_location_id'] == selectedLocationId;
      }).toList();
      if (selectedProducts.isEmpty ||
          selectedStoreId == null ||
          selectedOrganizationId == null) {
        return;
      }

      final created = await _api.createInventoryForProducts(
        storeId: selectedStoreId!,
        organizationId: selectedOrganizationId!,
        products: selectedProducts,
        description: filterType == 'group'
            ? 'Создано в LZakup по группе товаров МойСклад.'
            : 'Создано в LZakup по локальному месту хранения.',
      );
      final inventoryId = _inventoryId(created);
      if (inventoryId.isEmpty) {
        throw const MoySkladApiException('МойСклад создал документ, но не вернул его ID.');
      }
      final name = created['name']?.toString() ?? 'Новая инвентаризация';
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Создана «$name»: ${selectedProducts.length} позиций.')),
      );
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => InventoryEntryPage(inventoryId: inventoryId, inventoryName: name),
        ),
      );
      if (mounted) await _load();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось создать инвентаризацию: $error'), backgroundColor: Colors.red),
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
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!await _api.isConfigured) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      final inventories = await _api.getInventories();
      if (!mounted) return;
      setState(() {
        _inventories = inventories;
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
          if (_inventories.isEmpty) {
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
              itemCount: _inventories.length,
              separatorBuilder: (context, index) => const SizedBox(height: 6),
              itemBuilder: (context, index) {
                final inventory = _inventories[index];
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

