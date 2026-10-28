import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  List<Map<String, Object?>> _allItems = [];
  List<Map<String, Object?>> _items = [];
  String? _selectedZoneId;
  String? _selectedSlotId;
  int _index = 0;
  bool _loading = true;
  bool _saving = false;
  String? _loadError;
  String? _operationError;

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

  String _idOf(Object? value) {
    if (value is! Map) return '';
    final id = value['id']?.toString();
    if (id != null && id.isNotEmpty) return id;
    final href = (value['meta'] as Map?)?['href']?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  String? _nameOf(Object? value) {
    if (value is! Map) return null;
    final name = value['name']?.toString().trim();
    return name == null || name.isEmpty ? null : name;
  }

  String? _unitName(Object? value) {
    if (value is String) {
      final name = value.trim();
      return name.isEmpty ? null : name;
    }
    if (value is Map) {
      final name = value['name']?.toString().trim();
      if (name != null && name.isNotEmpty) return name;
    }
    return null;
  }

  Future<void> _loadItems() async {
    try {
      final db = await DatabaseHelper.instance.database;
      final remote = await _api.getInventoryPositions(widget.inventoryId).timeout(const Duration(seconds: 30));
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
          // В ответах API единица может прийти строкой или раскрытым объектом.
          final positionUomName = _unitName(row['uom']);
          final assortmentUomName =
              _unitName((row['assortment'] as Map?)?['uom']);
          final unit = positionUomName ??
              assortmentUomName ??
              'Ед. изм. не указана';
          final calculated = (row['calculatedQuantity'] as num?)?.toDouble();
          final slot = row['slot'] as Map?;
          final zone = slot?['zone'] as Map?;
          final slotId = _idOf(slot);
          final slotName = _nameOf(slot);
          final zoneId = _idOf(zone);
          final zoneName = _nameOf(zone);
          await txn.insert(
            'inventory_items',
            {
              'inventory_id': widget.inventoryId,
              'position_id': positionId,
              'product_name': productName,
              'unit': unit,
              'calculated_quantity': calculated,
              'slot_id': slotId.isEmpty ? null : slotId,
              'slot_name': slotName,
              'zone_id': zoneId.isEmpty ? null : zoneId,
              'zone_name': zoneName,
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
              'slot_id': slotId.isEmpty ? null : slotId,
              'slot_name': slotName,
              'zone_id': zoneId.isEmpty ? null : zoneId,
              'zone_name': zoneName,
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
            setState(() => _loadError = 'Нет связи с МойСклад. Ошибка: $error\nИспользуются сохранённые позиции; отправка потребует соединения.');
          }
          return;
        }
      } catch (_) {}
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = error.toString();
          _operationError = 'Не удалось загрузить позиции инвентаризации:\n$error';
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
    _allItems = rows.map((row) => Map<String, Object?>.from(row)).toList();
    final zones = _availableZones();
    if (_selectedZoneId != null &&
        !zones.any((row) => row['id'] == _selectedZoneId)) {
      _selectedZoneId = null;
    }
    final slots = _availableSlots();
    if (_selectedSlotId != null &&
        !slots.any((row) => row['id'] == _selectedSlotId)) {
      _selectedSlotId = null;
    }
    _applyFilters(savedIndex: savedIndex);
    setState(() {
      _loading = false;
      if (_allItems.isEmpty) {
        _loadError = 'В документе нет позиций для ввода.';
      } else if (_items.isEmpty) {
        _loadError = 'В выбранной зоне или ячейке нет позиций.';
      }
    });
    if (_items.isNotEmpty) await _loadCurrentQuantity();
  }

  List<Map<String, String>> _availableZones() {
    final byId = <String, String>{};
    for (final item in _allItems) {
      final id = item['zone_id']?.toString() ?? '', name = item['zone_name']?.toString() ?? '';
      if (id.isNotEmpty && name.isNotEmpty) byId[id] = name;
    }
    final result = byId.entries.map((e) => <String, String>{'id': e.key, 'name': e.value}).toList();
    result.sort((a, b) => a['name']!.toLowerCase().compareTo(b['name']!.toLowerCase()));
    return result;
  }

  List<Map<String, String>> _availableSlots() {
    final byId = <String, String>{};
    for (final item in _allItems) {
      final zoneId = item['zone_id']?.toString() ?? '';
      if (_selectedZoneId != null && zoneId != _selectedZoneId) continue;
      final id = item['slot_id']?.toString() ?? '', name = item['slot_name']?.toString() ?? '';
      if (id.isNotEmpty && name.isNotEmpty) byId[id] = name;
    }
    final result = byId.entries.map((e) => <String, String>{'id': e.key, 'name': e.value}).toList();
    result.sort((a, b) => a['name']!.toLowerCase().compareTo(b['name']!.toLowerCase()));
    return result;
  }

  void _applyFilters({int savedIndex = 0}) {
    _items = _allItems.where((item) {
      final zoneId = item['zone_id']?.toString() ?? '', slotId = item['slot_id']?.toString() ?? '';
      if (_selectedZoneId != null && zoneId != _selectedZoneId) return false;
      if (_selectedSlotId != null && slotId != _selectedSlotId) return false;
      return true;
    }).toList();
    _index = _items.isEmpty ? 0 : savedIndex.clamp(0, _items.length - 1).toInt();
  }

  Future<void> _changeFilters({String? zoneId, String? slotId, bool changeZone = false}) async {
    if (_saving) return;
    _autoSaveTimer?.cancel();
    final text = _quantityController.text.trim();
    if (text.isNotEmpty && double.tryParse(text.replaceAll(',', '.')) == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Сначала вычисли выражение кнопкой =.')));
      return;
    }
    await _saveCurrent();
    if (!mounted) return;
    setState(() {
      if (changeZone) { _selectedZoneId = zoneId; _selectedSlotId = null; }
      else { _selectedSlotId = slotId; }
      _applyFilters();
      _loadError = _items.isEmpty ? 'В выбранной зоне или ячейке нет позиций.' : null;
    });
    await _loadCurrentQuantity();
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
    // Пустое поле остаётся незаполненным до финального решения пользователя.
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
    setState(() { _saving = true; _operationError = null; });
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
      final scopeIds = _items.map((item) => item['position_id']?.toString()).toSet();
      final rows = (await db.query('inventory_items', where: 'inventory_id = ?', whereArgs: [widget.inventoryId], orderBy: 'item_order, id'))
          .where((row) => scopeIds.contains(row['position_id']?.toString())).toList();
      if (!mounted) return;
      // Не трогаем позиции за пределами выбранной зоны/ячейки.
      final missingRows = rows.where((row) => row['is_entered'] != 1).toList();
      final zeroIds = await showDialog<Set<String>>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          final selectedForZero = <String>{};
          return StatefulBuilder(
            builder: (context, setDialogState) => AlertDialog(
              title: const Text('Пустые строки инвентаризации'),
              content: SizedBox(
                width: double.maxFinite,
                height: MediaQuery.of(context).size.height * 0.55,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Пустых строк: ${missingRows.length}. Отметь галочкой позиции, которые нужно оставить в инвентаризации с количеством 0. Строки без галочки будут удалены из документа МойСклад.',
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: missingRows.isEmpty
                          ? const Center(child: Text('Пустых строк нет.'))
                          : ListView.builder(
                              itemCount: missingRows.length,
                              itemBuilder: (context, index) {
                                final row = missingRows[index];
                                final positionId = row['position_id']?.toString() ?? '';
                                return CheckboxListTile(
                                  value: selectedForZero.contains(positionId),
                                  controlAffinity: ListTileControlAffinity.leading,
                                  title: Text(row['product_name']?.toString() ?? 'Номенклатура'),
                                  subtitle: Text(
                                    '${row['unit'] ?? ''} · не заполнено',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  onChanged: positionId.isEmpty
                                      ? null
                                      : (checked) => setDialogState(() {
                                          if (checked == true) {
                                            selectedForZero.add(positionId);
                                          } else {
                                            selectedForZero.remove(positionId);
                                          }
                                        }),
                                );
                              },
                            ),
                    ),
                    const SizedBox(height: 8),
                    Text('Отмечено для обнуления: ${selectedForZero.length}'),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    dialogContext,
                    Set<String>.from(selectedForZero),
                  ),
                  child: const Text('Продолжить'),
                ),
              ],
            ),
          );
        },
      );
      if (zeroIds == null || !mounted) return;

      final deleteFailedIds = <String>{};
      var deleted = 0;
      var failed = 0;

      // Сначала удаляем отмеченные позиции в самом МойСклад. При ошибке не
      // превращаем такую позицию в ноль: это было бы неожиданным действием.
      for (final row in missingRows) {
        final positionId = row['position_id']?.toString() ?? '';
        if (zeroIds.contains(positionId)) continue;
        try {
          await _api.deleteInventoryPosition(
            inventoryId: widget.inventoryId,
            positionId: positionId,
          ).timeout(const Duration(seconds: 30));
          await db.delete(
            'inventory_items',
            where: 'inventory_id = ? AND position_id = ?',
            whereArgs: [widget.inventoryId, positionId],
          );
          _items.removeWhere((item) => item['position_id']?.toString() == positionId);
          _allItems.removeWhere((item) => item['position_id']?.toString() == positionId);
          deleted++;
        } catch (error) {
          failed++;
          _operationError = 'Ошибка удаления позиции ${row['product_name'] ?? positionId}:\n$error';
          deleteFailedIds.add(positionId);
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

      if (_items.isEmpty) {
        _index = 0;
      } else {
        _index = _index.clamp(0, _items.length - 1).toInt();
      }

      // Все незаполненные и не отмеченные для удаления позиции считаем нулевыми.
      for (final row in missingRows) {
        final positionId = row['position_id']?.toString() ?? '';
        if (positionId.isEmpty ||
            !zeroIds.contains(positionId) ||
            deleteFailedIds.contains(positionId)) {
          continue;
        }
        await db.update(
          'inventory_items',
          {
            'entered_quantity': 0,
            'is_entered': 1,
            'sync_status': 'pending',
            'sync_error': null,
            'updated_at': DateTime.now().toIso8601String(),
          },
          where: 'inventory_id = ? AND position_id = ?',
          whereArgs: [widget.inventoryId, positionId],
        );
        final localIndex = _items.indexWhere(
          (item) => item['position_id']?.toString() == positionId,
        );
        if (localIndex >= 0) {
          _items[localIndex]['entered_quantity'] = 0;
          _items[localIndex]['is_entered'] = 1;
          _items[localIndex]['sync_status'] = 'pending';
          _items[localIndex]['sync_error'] = null;
        }
      }

      final rowsToSend = (await db.query('inventory_items', where: 'inventory_id = ?', whereArgs: [widget.inventoryId], orderBy: 'item_order, id'))
          .where((row) => scopeIds.contains(row['position_id']?.toString()) && !deleteFailedIds.contains(row['position_id']?.toString())).toList();

      var success = 0;
      final pendingRows = rowsToSend.where((row) => row['sync_status'] != 'sent').toList();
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
          ).timeout(const Duration(seconds: 30));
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
          _operationError = 'Ошибка отправки позиции ${row['product_name'] ?? positionId}:\n$error';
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
      // Удаление строк может сдвинуть текущий индекс; при частичной ошибке
      // перечитываем количество для фактически выбранной позиции.
      if (failed > 0 && _items.isNotEmpty) {
        await _loadCurrentQuantity();
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(failed == 0 ? 'Отправлено' : 'Отправлено не полностью'),
          content: Text('Обновлено позиций: $success. Удалено строк: $deleted. Ошибок: $failed. ${failed == 0 ? '' : 'Неудачные позиции отмечены и могут быть отправлены повторно.'}'),
          actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('ОК'))],
        ),
      );
      if (failed == 0 && mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        setState(() => _operationError = 'Не удалось отправить инвентаризацию:\n$error');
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
              ? Column(
                  children: [
                    if (_operationError != null || _loadError != null)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Material(
                          color: Theme.of(context).colorScheme.errorContainer,
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: SelectableText(_operationError ?? _loadError!)),
                                IconButton(
                                  tooltip: 'Копировать текст ошибки',
                                  onPressed: () async {
                                    final messenger = ScaffoldMessenger.of(context);
                                    final text = _operationError ?? _loadError!;
                                    await Clipboard.setData(ClipboardData(text: text));
                                    if (!mounted) return;
                                    messenger.showSnackBar(const SnackBar(content: Text('Текст ошибки скопирован.')));
                                  },
                                  icon: const Icon(Icons.copy),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    Expanded(child: Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_loadError ?? 'Нет позиций', textAlign: TextAlign.center)))),
                  ],
                )
              : Column(
                  children: [
                    if (_operationError != null || _loadError != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                        child: Material(
                          color: Theme.of(context).colorScheme.errorContainer,
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Padding(padding: EdgeInsets.only(top: 2, right: 8), child: Icon(Icons.error_outline)),
                                Expanded(child: SelectableText(_operationError ?? _loadError!)),
                                IconButton(
                                  tooltip: 'Копировать текст ошибки',
                                  onPressed: () async {
                                    final messenger = ScaffoldMessenger.of(context);
                                    final text = _operationError ?? _loadError!;
                                    await Clipboard.setData(ClipboardData(text: text));
                                    if (!mounted) return;
                                    messenger.showSnackBar(const SnackBar(content: Text('Текст ошибки скопирован.')));
                                  },
                                  icon: const Icon(Icons.copy),
                                ),
                                IconButton(
                                  tooltip: 'Скрыть сообщение',
                                  onPressed: () => setState(() { _operationError = null; if (_loadError != null && !_loadError!.startsWith('Нет связи с МойСклад')) _loadError = null; }),
                                  icon: const Icon(Icons.close),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (_allItems.any((row) => (row['slot_id']?.toString() ?? '').isNotEmpty))
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                        child: Column(children: [
                          DropdownButtonFormField<String?>(
                            initialValue: _selectedZoneId,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'Зона', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
                            items: [
                              const DropdownMenuItem<String?>(value: null, child: Text('Все зоны')),
                              ..._availableZones().map((zone) => DropdownMenuItem<String?>(value: zone['id'], child: Text(zone['name']!, overflow: TextOverflow.ellipsis))),
                            ],
                            onChanged: _saving ? null : (value) => _changeFilters(zoneId: value, changeZone: true),
                          ),
                          const SizedBox(height: 8),
                          DropdownButtonFormField<String?>(
                            initialValue: _selectedSlotId,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'Ячейка', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
                            items: [
                              const DropdownMenuItem<String?>(value: null, child: Text('Все ячейки')),
                              ..._availableSlots().map((slot) => DropdownMenuItem<String?>(value: slot['id'], child: Text(slot['name']!, overflow: TextOverflow.ellipsis))),
                            ],
                            onChanged: _saving ? null : (value) => _changeFilters(slotId: value),
                          ),
                        ]),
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
                            if (current?['calculated_quantity'] != null)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Text('Учётный остаток: ${current!['calculated_quantity']} ${current['unit'] ?? ''}'),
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

