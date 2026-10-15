
import 'package:flutter/material.dart';
import '../../data/database_helper.dart';

class WarehousesPage extends StatefulWidget {
  const WarehousesPage({super.key});

  @override
  State<WarehousesPage> createState() => _WarehousesPageState();
}

class _WarehousesPageState extends State<WarehousesPage> {
  List<Map<String, Object?>> _warehouses = [];
  final Map<int, List<Map<String, Object?>>> _locations = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadWarehouses();
  }

  Future<void> _loadWarehouses() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'warehouses',
      orderBy: 'name COLLATE NOCASE',
    );
    final locations = <int, List<Map<String, Object?>>>{};
    for (final warehouse in rows) {
      final id = warehouse['id'] as int;
      locations[id] = await db.query(
        'storage_locations',
        where: 'warehouse_id = ?',
        whereArgs: [id],
        orderBy: 'name COLLATE NOCASE',
      );
    }

    if (!mounted) return;

    setState(() {
      _warehouses = rows;
      _locations..clear()..addAll(locations);
      _loading = false;
    });
  }

  Future<void> _editWarehouse({
    Map<String, Object?>? warehouse,
  }) async {
    final formKey = GlobalKey<FormState>();

    String enteredName = warehouse == null
        ? ''
        : warehouse['name'] as String;

    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(
            warehouse == null
                ? 'Добавить склад'
                : 'Переименовать склад',
          ),
          content: Form(
            key: formKey,
            child: TextFormField(
              initialValue: enteredName,
              autofocus: true,
              maxLength: 80,
              decoration: const InputDecoration(
                labelText: 'Название склада',
                border: OutlineInputBorder(),
              ),
              validator: (value) {
                if (value == null || value.trim().isEmpty) {
                  return 'Введите название склада';
                }
                return null;
              },
              onSaved: (value) {
                enteredName = value?.trim() ?? '';
              },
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
                  Navigator.pop(dialogContext, enteredName);
                }
              },
              child: const Text('Сохранить'),
            ),
          ],
        );
      },
    );

    if (name == null || name.isEmpty || !mounted) return;

    final db = await DatabaseHelper.instance.database;

    try {
      if (warehouse == null) {
        await db.insert('warehouses', {'name': name});
      } else {
        await db.update(
          'warehouses',
          {'name': name},
          where: 'id = ?',
          whereArgs: [warehouse['id']],
        );
      }

      await _loadWarehouses();
    } catch (_) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Не удалось сохранить склад. Возможно, такое имя уже есть.',
          ),
        ),
      );
    }
  }

  Future<void> _addStorageLocation(int warehouseId) async {
    final key = GlobalKey<FormState>();
    var name = '';
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Новое место хранения'),
        content: Form(
          key: key,
          child: TextFormField(
            autofocus: true,
            maxLength: 80,
            decoration: const InputDecoration(labelText: 'Название места'),
            validator: (value) => value == null || value.trim().isEmpty ? 'Введите название' : null,
            onSaved: (value) => name = value!.trim(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Отмена')),
          FilledButton(onPressed: () { if (key.currentState!.validate()) { key.currentState!.save(); Navigator.pop(dialogContext, name); } }, child: const Text('Добавить')),
        ],
      ),
    );
    if (result == null || !mounted) return;
    final db = await DatabaseHelper.instance.database;
    try {
      await db.insert('storage_locations', {'warehouse_id': warehouseId, 'name': result});
      await _loadWarehouses();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Такое место уже существует в этом складе.')));
    }
  }

  Future<void> _deleteWarehouse(
    Map<String, Object?> warehouse,
  ) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Удалить склад?'),
          content: Text(
            'Склад «${warehouse['name']}» будет удалён.',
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

    final db = await DatabaseHelper.instance.database;

    try {
      await db.delete(
        'warehouses',
        where: 'id = ?',
        whereArgs: [warehouse['id']],
      );

      await _loadWarehouses();
    } catch (_) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Не удалось удалить склад'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Список складов'),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(),
            )
          : _warehouses.isEmpty
              ? const Center(
                  child: Text(
                    'Складов пока нет.\nНажмите +, чтобы добавить склад.',
                    textAlign: TextAlign.center,
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: _warehouses.length,
                  separatorBuilder: (_, index) =>
                      const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final warehouse = _warehouses[index];

                    final id = warehouse['id'] as int;
                    final locations = _locations[id] ?? [];
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Column(
                          children: [
                            ListTile(
                              leading: const CircleAvatar(child: Icon(Icons.warehouse_outlined)),
                              title: Text(warehouse['name'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                              subtitle: Text(locations.isEmpty ? 'Склад без отдельных мест хранения' : 'Мест хранения: ${locations.length}'),
                              onTap: () => _editWarehouse(warehouse: warehouse),
                              trailing: IconButton(
                                tooltip: 'Удалить склад',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _deleteWarehouse(warehouse),
                              ),
                            ),
                            if (locations.isNotEmpty)
                              for (final location in locations)
                                ListTile(
                                  dense: true,
                                  contentPadding: const EdgeInsets.only(left: 28, right: 16),
                                  leading: const Icon(Icons.location_on_outlined, size: 20),
                                  title: Text(location['name'] as String),
                                ),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: Padding(
                                padding: const EdgeInsets.only(left: 16, bottom: 4),
                                child: TextButton.icon(
                                  onPressed: () => _addStorageLocation(id),
                                  icon: const Icon(Icons.add_location_alt_outlined),
                                  label: const Text('Добавить место хранения'),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _editWarehouse(),
        tooltip: 'Добавить склад',
        child: const Icon(Icons.add),
      ),
    );
  }
}
