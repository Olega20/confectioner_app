import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../../data/database_helper.dart';
import '../purchases/quantity_keyboard.dart';
import 'moysklad_api_client.dart';

class InventoryEntryPage extends StatefulWidget {
  const InventoryEntryPage({
    super.key,
    required this.inventoryId,
    required this.inventoryName,
  });

  final String inventoryId;
  final String inventoryName;

  @override
  State<InventoryEntryPage> createState() => _InventoryEntryPageState();
}

class _InventoryEntryPageState extends State<InventoryEntryPage> {
  final _api = MoySkladApiClient();
  final _quantityController = TextEditingController();
  Timer? _autoSaveTimer;
  List<Map<String, Object?>> _items = [];
  int _index = 0;
  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadItems());
  }

  @override
  void dispose() {
    _autoSaveTimer?.cancel();
    _quantityController.dispose();
    super.dispose();
  }

  String _positionId(Map<String, dynamic> row) {
    final id = row['id']?.toString();
    if (id != null && id.isNotEmpty) return id;
    final href = (row['meta'] as Map?)?['href']?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  Future<void> _loadItems() async {
    try {
      final db = await DatabaseHelper.instance.database;
      final remote = await _api.getInventoryPositions(widget.inventoryId);
      final unitNamesById = <String, String>{};
      if (remote.any((row) {
        final positionUnit = row['uom'];
        final assortmentUnit = (row['assortment'] as Map?)?['uom'];
        return (positionUnit is! Map || (positionUnit['name']?.toString().trim().isEmpty ?? true)) &&
            (assortmentUnit is! Map || (assortmentUnit['name']?.toString().trim().isEmpty ?? true));
      })) {
        try {
          for (final unitRow in await _api.getUnitsOfMeasure()) {
            final directId = unitRow['id']?.toString().trim() ?? '';
            final href = (unitRow['meta'] as Map?)?['href']?.toString() ?? '';
            final parts = href.split('/').where((part) => part.isNotEmpty).toList();
            final id = directId.isNotEmpty ? directId : (parts.isEmpty ? '' : parts.last);
            final name = unitRow['name']?.toString().trim() ?? '';
            if (id.isNotEmpty && name.isNotEmpty) unitNamesById[id] = name;
          }
        } catch (_) {
          // Keep loading inventory positions even if the unit catalog is unavailable.
        }
      }
      await db.transaction((txn) async {
        await txn.insert(
          'inventory_sessions',
          {
            'inventory_id': widget.inventoryId,
            'inventory_name': widget.inventoryName,
            'status': 'draft',
            'updated_at': DateTime.now().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        for (var i = 0; i < remote.length; i++) {
          final row = remote[i];
          final positionId = _positionId(row);
          if (positionId.isEmpty) continue;
          final assortment = row['assortment'] as Map?;
          final productName = assortment?['name']?.toString() ??
              row['name']?.toString() ??
              'Номенклатура';
          final positionUnit = row['uom'];
          final assortmentUnit = assortment?['uom'];
          String unit = '';
          for (final unitCandidate in [positionUnit, assortmentUnit]) {
            if (unitCandidate is! Map) continue;
            final candidateName = unitCandidate['name']?.toString().trim() ?? '';
            if (candidateName.isNotEmpty) {
              unit = candidateName;
              break;
            }
            final href = (unitCandidate['meta'] as Map?)?['href']?.toString() ?? '';
            final parts = href.split('/').where((part) => part.isNotEmpty).toList();
            final unitId = unitCandidate['id']?.toString() ?? (parts.isEmpty ? '' : parts.last);
            final resolved = unitNamesById[unitId];
            if (resolved != null && resolved.isNotEmpty) {
              unit = resolved;
              break;
            }
          }
          if (unit.isEmpty) unit = 'шт';
          final rawCalculated = row['calculatedQuantity'];
          final calculated = rawCalculated is num
              ? rawCalculated.toDouble()
              : double.tryParse(rawCalculated?.toString() ?? '');
          await txn.insert(
            'inventory_items',
            {
              'inventory_id': widget.inventoryId,
              'position_id': positionId,
              'product_name': productName,
              'unit': unit,
              'calculated_quantity': calculated,
              'item_order': i,
              'updated_at': DateTime.now().toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
          await txn.update(
            'inventory_items',
            {
              'product_name': productName,
              'unit': unit,
              'calculated_quantity': calculated,
              'updated_at': DateTime.now().toIso8601String(),
            },
            where: 'inventory_id = ? AND position_id = ?',
            whereArgs: [widget.inventoryId, positionId],
          );
        }
      });
      await _readLocalItems(db);
    } catch (error) {
      try {
        final db = await DatabaseHelper.instance.database;
        final cached = await db.query(
          'inventory_items',
          where: 'inventory_id = ?',
          whereArgs: [widget.inventoryId],
          orderBy: 'item_order, id',
        );
        if (cached.isNotEmpty) {
          await _readLocalItems(db);
          if (mounted) {
            setState(() => _loadError = 'Нет связи с МойСклад. Используются сохранённые позиции; отправка потребует соединения.');
          }
          return;
        }
      } catch (_) {}
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = error.toString();
        });
      }
    }
  }

  Future<void> _readLocalItems(Database db) async {
    final rows = await db.query(
      'inventory_items',
      where: 'inventory_id = ?',
      whereArgs: [widget.inventoryId],
      orderBy: 'item_order, id',
    );
    final sessions = await db.query(
      'inventory_sessions',
      columns: ['current_index'],
      where: 'inventory_id = ?',
      whereArgs: [widget.inventoryId],
      limit: 1,
    );
    final savedIndex = sessions.isEmpty
        ? 0
        : (sessions.first['current_index'] as int? ?? 0);
    if (!mounted) return;
    setState(() {
      _items = rows;
      _index = rows.isEmpty ? 0 : savedIndex.clamp(0, rows.length - 1).toInt();
      _loading = false;
      if (_items.isEmpty) _loadError = 'В документе нет позиций для ввода.';
    });
    if (_items.isNotEmpty) await _loadCurrentQuantity();
  }

  Future<void> _loadCurrentQuantity() async {
    if (_items.isEmpty) return;
    final db = await DatabaseHelper.instance.database;
    final current = _items[_index];
    final rows = await db.query(
      'inventory_items',
      where: 'inventory_id = ? AND position_id = ?',
      whereArgs: [widget.inventoryId, current['position_id']],
      limit: 1,
    );
    if (!mounted) return;
    final quantity = rows.isNotEmpty && rows.first['is_entered'] == 1
        ? rows.first['entered_quantity']?.toString() ?? ''
        : '';
    setState(() => _quantityController.text = quantity);
  }

  Future<bool> _saveCurrent() async {
    if (_items.isEmpty) return false;
    final text = _quantityController.text.trim();
    final quantity = text.isEmpty ? null : double.tryParse(text.replaceAll(',', '.'));
    final db = await DatabaseHelper.instance.database;
    final current = _items[_index];
    if (text.isNotEmpty && (quantity == null || !quantity.isFinite || quantity < 0)) {
      await db.update(
        'inventory_items',
        {
          'entered_quantity': null,
          'is_entered': 0,
          'sync_status': 'pending',
          'sync_error': null,
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'inventory_id = ? AND position_id = ?',
        whereArgs: [widget.inventoryId, current['position_id']],
      );
      current['entered_quantity'] = null;
      current['is_entered'] = 0;
      current['sync_status'] = 'pending';
      return false;
    }
    await db.update(
      'inventory_items',
      {
        'entered_quantity': quantity,
        'is_entered': text.isEmpty ? 0 : 1,
        'sync_status': 'pending',
        'sync_error': null,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'inventory_id = ? AND position_id = ?',
      whereArgs: [widget.inventoryId, current['position_id']],
    );
    current['entered_quantity'] = quantity;
    current['is_entered'] = text.isEmpty ? 0 : 1;
    current['sync_status'] = 'pending';
    await db.update(
      'inventory_sessions',
      {
        'current_index': _index,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'inventory_id = ?',
      whereArgs: [widget.inventoryId],
    );
    return true;
  }

  void _scheduleAutoSave() {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(const Duration(milliseconds: 350), () async {
      if (!mounted || _saving) return;
      final text = _quantityController.text.trim();
      if (text.isNotEmpty &&
          double.tryParse(text.replaceAll(',', '.')) == null) {
        return;
      }
      try {
        await _saveCurrent();
        if (mounted) setState(() {});
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Не удалось сохранить количество: $error')),
          );
        }
      }
    });
  }

  Future<void> _moveTo(int index) async {
    if (_saving || index < 0 || index >= _items.length) return;
    _autoSaveTimer?.cancel();
    setState(() => _saving = true);
    try {
      final text = _quantityController.text.trim();
      if (text.isNotEmpty &&
          double.tryParse(text.replaceAll(',', '.')) == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Сначала вычисли выражение кнопкой =.')),
        );
        return;
      }
      final saved = await _saveCurrent();
      if (!saved || !mounted) return;
      setState(() => _index = index);
      await _loadCurrentQuantity();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _submit() async {
    if (_saving || _items.isEmpty) return;
    _autoSaveTimer?.cancel();
    setState(() => _saving = true);
    try {
      final text = _quantityController.text.trim();
      if (text.isNotEmpty &&
          double.tryParse(text.replaceAll(',', '.')) == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Сначала вычисли выражение кнопкой =.')),
        );
        return;
      }
      final saved = await _saveCurrent();
      if (!mounted) return;
      if (!saved) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Введи корректное неотрицательное количество.')),
        );
        return;
      }
      final db = await DatabaseHelper.instance.database;
      final rows = await db.query(
        'inventory_items',
        where: 'inventory_id = ?',
        whereArgs: [widget.inventoryId],
        orderBy: 'item_order, id',
      );
      if (!mounted) return;
      final missing = rows.where((row) => row['is_entered'] != 1).length;
      if (missing > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Заполни все позиции. Осталось: $missing.')),
        );
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Отправить инвентаризацию?'),
          content: Text('В МойСклад будут отправлены количества для ${rows.length} позиций документа «${widget.inventoryName}».'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Отправить')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      var success = 0;
      var failed = 0;
      final pendingRows = rows.where((row) => row['sync_status'] != 'sent').toList();
      for (final row in pendingRows) {
        final positionId = row['position_id']?.toString() ?? '';
        final quantity = (row['entered_quantity'] as num?)?.toDouble();
        if (positionId.isEmpty || quantity == null) {
          failed++;
          continue;
        }
        try {
          await _api.updateInventoryPosition(
            inventoryId: widget.inventoryId,
            positionId: positionId,
            quantity: quantity,
          );
          success++;
          await db.update(
            'inventory_items',
            {'sync_status': 'sent', 'sync_error': null},
            where: 'inventory_id = ? AND position_id = ?',
            whereArgs: [widget.inventoryId, positionId],
          );
          final localIndex = _items.indexWhere(
            (item) => item['position_id']?.toString() == positionId,
          );
          if (localIndex >= 0) {
            _items[localIndex]['sync_status'] = 'sent';
            _items[localIndex]['sync_error'] = null;
          }
        } catch (error) {
          failed++;
          await db.update(
            'inventory_items',
            {'sync_status': 'error', 'sync_error': error.toString()},
            where: 'inventory_id = ? AND position_id = ?',
            whereArgs: [widget.inventoryId, positionId],
          );
          final localIndex = _items.indexWhere(
            (item) => item['position_id']?.toString() == positionId,
          );
          if (localIndex >= 0) {
            _items[localIndex]['sync_status'] = 'error';
            _items[localIndex]['sync_error'] = error.toString();
          }
        }
      }
      await db.update(
        'inventory_sessions',
        {
          'status': failed == 0 ? 'sent' : 'partial_error',
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'inventory_id = ?',
        whereArgs: [widget.inventoryId],
      );
      if (!mounted) return;
      setState(() {});
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(failed == 0 ? 'Отправлено' : 'Отправлено не полностью'),
          content: Text('Успешно: $success. Ошибок: $failed. ${failed == 0 ? '' : 'Неудачные позиции отмечены и могут быть отправлены повторно.'}'),
          actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('ОК'))],
        ),
      );
      if (failed == 0 && mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось отправить инвентаризацию: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = _items.isEmpty ? null : _items[_index];
    final enteredCount = _items.where((row) => row['is_entered'] == 1).length;
    final name = current?['product_name']?.toString() ?? '';
    final nameSize = name.length > 150 ? 11.0 : name.length > 100 ? 13.0 : name.length > 70 ? 16.0 : name.length > 40 ? 19.0 : 24.0;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.inventoryName, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Список позиций',
            onPressed: _items.isEmpty ? null : _showPositions,
            icon: const Icon(Icons.list_alt_rounded),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_loadError ?? 'Нет позиций', textAlign: TextAlign.center)))
              : Column(
                  children: [
                    if (_loadError != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        child: Text(_loadError!, style: Theme.of(context).textTheme.bodySmall),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                      child: Row(
                        children: [
                          Expanded(child: Text('Позиция ${_index + 1} из ${_items.length}', style: Theme.of(context).textTheme.labelLarge)),
                          Text('Заполнено: $enteredCount/${_items.length}', style: Theme.of(context).textTheme.labelLarge),
                        ],
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                        child: Column(
                          children: [
                            SizedBox(
                              height: 72,
                              child: Center(
                                child: Text(
                                  name,
                                  textAlign: TextAlign.center,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontSize: nameSize),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text('Единица измерения: ${current?['unit'] ?? 'шт'}'),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                'Остаток на выбранном складе: ${current?['calculated_quantity'] ?? 'нет данных'} ${current?['unit'] ?? ''}',
                                textAlign: TextAlign.center,
                              ),
                            ),
                            TextField(
                              controller: _quantityController,
                              readOnly: true,
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 30),
                              decoration: InputDecoration(
                                labelText: 'Фактическое количество (${current?['unit'] ?? 'шт'})',
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    QuantityKeyboard(
                      controller: _quantityController,
                      enabled: !_saving,
                      onChanged: _scheduleAutoSave,
                      height: 276,
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _saving || _index == 0 ? null : () => _moveTo(_index - 1),
                              child: const Text('Назад'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton(
                              onPressed: _saving || _index == _items.length - 1 ? null : () => _moveTo(_index + 1),
                              child: const Text('Далее'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _saving ? null : _submit,
                          icon: const Icon(Icons.cloud_upload_outlined),
                          label: Text(_saving ? 'Отправка…' : 'Отправить в МойСклад ($enteredCount/${_items.length})'),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }

  Future<void> _showPositions() async {
    final selected = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.75,
          child: ListView.builder(
            itemCount: _items.length,
            itemBuilder: (context, index) {
              final item = _items[index];
              final entered = item['is_entered'] == 1;
              final syncStatus = item['sync_status']?.toString() ?? 'pending';
              final subtitle = syncStatus == 'error'
                  ? 'Ошибка отправки: ${item['sync_error'] ?? 'неизвестная ошибка'}'
                  : syncStatus == 'sent'
                      ? 'Отправлено: ${item['entered_quantity']} ${item['unit'] ?? ''}'
                      : entered
                          ? 'Введено: ${item['entered_quantity']} ${item['unit'] ?? ''}'
                          : 'Не заполнено';
              final icon = syncStatus == 'error'
                  ? Icons.error_outline
                  : syncStatus == 'sent'
                      ? Icons.cloud_done_outlined
                      : entered
                          ? Icons.check_circle_outline
                          : Icons.circle_outlined;
              return ListTile(
                title: Text(item['product_name']?.toString() ?? ''),
                subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
                trailing: Icon(icon),
                onTap: () => Navigator.pop(context, index),
              );
            },
          ),
        ),
      ),
    );
    if (selected != null && mounted) await _moveTo(selected);
  }
}

