import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';
import '../purchases/quantity_keyboard.dart';
import 'moysklad_api_client.dart';

class InventoryCountDraftPage extends StatefulWidget {
  const InventoryCountDraftPage({super.key, required this.api, required this.products, required this.storeId, required this.organizationId, required this.description, this.stockByProductId = const {}, this.localDraftId});
  final MoySkladApiClient api;
  final List<Map<String, dynamic>> products;
  final String storeId;
  final String organizationId;
  final String description;
  final Map<String, double> stockByProductId;
  final String? localDraftId;
  @override
  State<InventoryCountDraftPage> createState() => _InventoryCountDraftPageState();
}

class _InventoryCountDraftPageState extends State<InventoryCountDraftPage> {
  final _controller = TextEditingController();
  final Map<String, double?> _quantities = {};
  int _index = 0;
  bool _creating = false;
  bool _initializing = true;
  Timer? _autoSaveTimer;
  String? _localDraftId;

  String _id(Map<String, dynamic> row) {
    final id = row['id']?.toString().trim() ?? '';
    if (id.isNotEmpty) return id;
    final href = (row['meta'] as Map?)?['href']?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  void _load() {
    if (widget.products.isEmpty) { _controller.clear(); return; }
    _controller.text = _quantities[_id(widget.products[_index])]?.toString() ?? '';
  }
  String _unitName(Map<String, dynamic> row) {
    final direct = row['uom'];
    if (direct is Map) {
      final name = direct['name']?.toString().trim() ?? '';
      if (name.isNotEmpty) return name;
    }
    final assortment = row['assortment'] as Map?;
    final assortmentUnit = assortment?['uom'];
    if (assortmentUnit is Map) {
      final name = assortmentUnit['name']?.toString().trim() ?? '';
      if (name.isNotEmpty) return name;
    }
    final saved = row['unit']?.toString().trim() ?? '';
    return saved.isNotEmpty ? saved : 'шт';
  }

  Future<void> _initializeLocalDraft() async {
    _localDraftId = widget.localDraftId ??
        'local-inventory-${DateTime.now().microsecondsSinceEpoch}';
    try {
      final db = await DatabaseHelper.instance.database;
      await db.transaction((txn) async {
        await txn.insert('inventory_sessions', {
          'inventory_id': _localDraftId,
          'inventory_name': 'Локальный пересчёт',
          'status': 'local_draft',
          'current_index': 0,
          'store_id': widget.storeId,
          'organization_id': widget.organizationId,
          'description': widget.description,
          'updated_at': DateTime.now().toIso8601String(),
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        final savedSession = await txn.query('inventory_sessions',
            where: 'inventory_id = ?', whereArgs: [_localDraftId], limit: 1);
        final savedRows = await txn.query('inventory_items',
            where: 'inventory_id = ?', whereArgs: [_localDraftId],
            orderBy: 'item_order, id');
        if (savedRows.isEmpty) {
          for (var i = 0; i < widget.products.length; i++) {
            final row = widget.products[i];
            final id = _id(row);
            if (id.isEmpty) continue;
            await txn.insert('inventory_items', {
              'inventory_id': _localDraftId,
              'position_id': id,
              'product_name': row['name']?.toString() ?? 'Товар',
              'unit': _unitName(row),
              'calculated_quantity': widget.stockByProductId[id],
              'item_order': i,
              'updated_at': DateTime.now().toIso8601String(),
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
            _quantities[id] = null;
          }
        } else {
          for (final row in savedRows) {
            final id = row['position_id']?.toString() ?? '';
            if (id.isNotEmpty) {
              final raw = row['entered_quantity'];
              _quantities[id] = raw is num ? raw.toDouble() : null;
            }
          }
        }
        final savedIndex = savedSession.isEmpty
            ? 0
            : (savedSession.first['current_index'] as int? ?? 0);
        _index = widget.products.isEmpty
            ? 0
            : savedIndex.clamp(0, widget.products.length - 1).toInt();
      });
      if (!mounted) return;
      setState(() => _initializing = false);
      _load();
    } catch (error) {
      if (!mounted) return;
      setState(() => _initializing = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Не удалось сохранить локальный пересчёт: $error'),
        backgroundColor: Colors.red,
      ));
    }
  }

  Future<void> _persistLocalDraft() async {
    final draftId = _localDraftId;
    if (draftId == null || widget.products.isEmpty) return;
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      for (var i = 0; i < widget.products.length; i++) {
        final row = widget.products[i];
        final id = _id(row);
        if (id.isEmpty) continue;
        final quantity = _quantities[id];
        await txn.update('inventory_items', {
          'entered_quantity': quantity,
          'is_entered': quantity == null ? 0 : 1,
          'sync_status': 'pending',
          'sync_error': null,
          'item_order': i,
          'updated_at': DateTime.now().toIso8601String(),
        }, where: 'inventory_id = ? AND position_id = ?',
            whereArgs: [draftId, id]);
      }
      await txn.update('inventory_sessions', {
        'current_index': _index,
        'status': 'local_draft',
        'store_id': widget.storeId,
        'organization_id': widget.organizationId,
        'description': widget.description,
        'updated_at': DateTime.now().toIso8601String(),
      }, where: 'inventory_id = ?', whereArgs: [draftId]);
    });
  }

  void _scheduleAutoSave() {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(const Duration(milliseconds: 350), () async {
      if (!mounted || _initializing || _creating) return;
      try {
        await _persistLocalDraft();
      } catch (error) {
        if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить пересчёт: $error')),
        );
      }
      }
    });
  }

  void _changed() {
    final text = _controller.text.trim();
    final value = text.isEmpty ? null : double.tryParse(text.replaceAll(',', '.'));
    _quantities[_id(widget.products[_index])] = value != null && value.isFinite && value >= 0 ? value : null;
    setState(() {});
    _scheduleAutoSave();
  }

  bool _save() {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      _quantities[_id(widget.products[_index])] = null;
      return true;
    }
    final value = double.tryParse(text.replaceAll(',', '.'));
    if (value == null || !value.isFinite || value < 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Введи корректное неотрицательное количество.')));
      return false;
    }
    _quantities[_id(widget.products[_index])] = value;
    return true;
  }

  Future<void> _move(int delta) async {
    if (_creating || _initializing || !_save()) return;
    final next = _index + delta;
    if (next < 0 || next >= widget.products.length) return;
    _autoSaveTimer?.cancel();
    try {
      await _persistLocalDraft();
      if (!mounted) return;
      setState(() => _index = next);
      _load();
      await _persistLocalDraft();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить строку товара: $error'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _finish() async {
    if (_creating || _initializing || !_save()) return;
    _autoSaveTimer?.cancel();
    final missing = widget.products.where((row) => _quantities[_id(row)] == null).toList();
    final zeros = <String>{};
    if (missing.isNotEmpty) {
      final result = await showDialog<Set<String>>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Пропущенные товары'),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Отметь галочкой товары, которых фактически нет. Для них будет записан 0. Неотмеченные товары не попадут в инвентаризацию.'),
                  SizedBox(height: 360, child: ListView(
                    shrinkWrap: true,
                    children: [for (final row in missing) CheckboxListTile(
                      dense: true,
                      value: zeros.contains(_id(row)),
                      title: Text(row['name']?.toString() ?? 'Товар'),
                      controlAffinity: ListTileControlAffinity.leading,
                      onChanged: (value) => setDialogState(() {
                        if (value == true) { zeros.add(_id(row)); } else { zeros.remove(_id(row)); }
                      }),
                    )],
                  )),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Назад')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, zeros), child: const Text('Продолжить')),
            ],
          ),
        ),
      );
      if (result == null || !mounted) return;
      for (final id in result) { _quantities[id] = 0; }
    }
    try {
      await _persistLocalDraft();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Не удалось сохранить пересчёт перед отправкой: $error'), backgroundColor: Colors.red,
      ));
      return;
    }
    final included = widget.products.where((row) => _quantities[_id(row)] != null).toList();
    if (included.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Нет пересчитанных товаров. Документ не создан.')));
      return;
    }
    final quantities = <String, double>{for (final row in included) _id(row): _quantities[_id(row)]!};
    if (!mounted) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Создать инвентаризацию?'),
        content: Text('В МойСклад будут отправлены ${included.length} позиций. С нулевым количеством: ${quantities.values.where((value) => value == 0).length}. Документ останется непроведённым.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Создать документ')),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() => _creating = true);
    try {
      final created = await widget.api.createInventoryForProducts(
        storeId: widget.storeId,
        organizationId: widget.organizationId,
        products: included,
        quantitiesByProductId: quantities,
        description: widget.description,
      );
      final db = await DatabaseHelper.instance.database;
      await db.delete('inventory_sessions', where: 'inventory_id = ?', whereArgs: [_localDraftId]);
      if (!mounted) return;
      final name = created['name']?.toString() ?? 'Новая инвентаризация';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Создана непроведённая инвентаризация «$name»: ${included.length} позиций.')));
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не удалось создать инвентаризацию: $error'), backgroundColor: Colors.red));
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  @override
  void initState() {
    super.initState();
    for (final row in widget.products) { _quantities[_id(row)] = null; }
    _initializeLocalDraft();
  }
  @override
  void dispose() {
    _autoSaveTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.products[_index];
    final unit = _unitName(row);
    final filled = _quantities.values.where((value) => value != null).length;
    return Scaffold(
      appBar: AppBar(title: const Text('Пересчёт товаров')),
      body: _initializing
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(child: LayoutBuilder(
              builder: (context, constraints) {
                final keyboardHeight =
                    (constraints.maxHeight * 0.36).clamp(150.0, 250.0).toDouble();
                return Column(children: [
                  Padding(padding: const EdgeInsets.all(12), child: Row(children: [
                    Expanded(child: Text('Товар ${_index + 1} из ${widget.products.length}')),
                    Text('Заполнено: $filled/${widget.products.length}'),
                  ])),
                  Expanded(child: SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    child: Center(child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                      child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
                        SizedBox(
                          width: double.infinity,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              row['name']?.toString() ?? 'Товар',
                              maxLines: 2,
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.headlineMedium,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Единица измерения: $unit',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Остаток на выбранном складе: ${(widget.stockByProductId[_id(row)] ?? 0).toString()} $unit',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                        const SizedBox(height: 18),
                        SizedBox(width: 280, child: TextField(
                          controller: _controller, readOnly: true, textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 30),
                          decoration: InputDecoration(labelText: 'Количество ($unit)', hintText: 'Пусто — пропустить', border: const OutlineInputBorder()),
                        )),
                      ]),
                    )),
                  )),
                  QuantityKeyboard(controller: _controller, enabled: !_creating, onChanged: _changed, height: keyboardHeight),
                  Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: Row(children: [
                    Expanded(child: OutlinedButton(onPressed: _creating || _index == 0 ? null : () => _move(-1), child: const Text('Назад'))),
                    const SizedBox(width: 8),
                    Expanded(child: FilledButton(onPressed: _creating || _index == widget.products.length - 1 ? null : () => _move(1), child: const Text('Далее'))),
                  ])),
                  Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 14), child: SizedBox(width: double.infinity, child: FilledButton.icon(
                    onPressed: _creating || _initializing ? null : _finish,
                    icon: _creating ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cloud_upload_outlined),
                    label: Text(_creating ? 'Создание…' : 'Завершить и создать инвентаризацию'),
                  ))),
                ]);
              },
            )),
    );
  }
}
