import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'production_quantity_rules.dart';
import 'production_workplace_notifications.dart';
import 'production_workplace_repository.dart';
import 'production_workplace_sync_payload_builder.dart';
import 'production_workplace_sync_service.dart';

class ProductionRecordEditPage extends StatefulWidget {
  const ProductionRecordEditPage({super.key, required this.record});

  final Map<String, dynamic> record;

  @override
  State<ProductionRecordEditPage> createState() =>
      _ProductionRecordEditPageState();
}

class _ProductionRecordEditPageState extends State<ProductionRecordEditPage> {
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final ProductionWorkplaceSyncService _syncService =
      ProductionWorkplaceSyncService();
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _sourceQuantityController =
      TextEditingController();
  final List<TextEditingController> _quantityControllers = [];
  final List<Map<String, dynamic>> _items = [];
  DateTime _workDate = DateTime.now();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _titleController.text = widget.record['title']?.toString() ?? '';
    _workDate =
        DateTime.tryParse(widget.record['work_date']?.toString() ?? '') ??
        DateTime.now();
    for (final raw in (widget.record['items'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);
      _items.add(item);
      final quantity = item['quantity'] is num
          ? (item['quantity'] as num).toString()
          : item['quantity']?.toString() ?? '';
      _quantityControllers.add(TextEditingController(text: quantity));
    }
    if (widget.record['record_type'] == 'processing' && _items.isNotEmpty) {
      final config = _decodeConfig(_items.first['config_json']);
      _sourceQuantityController.text =
          config['sourceQuantity']?.toString() ?? '';
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _sourceQuantityController.dispose();
    for (final controller in _quantityControllers) {
      controller.dispose();
    }
    super.dispose();
  }

  String _text(Object? value) => value?.toString().trim() ?? '';

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  Future<void> _chooseDate() async {
    final now = DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: _workDate,
      firstDate: DateTime(now.year - 3),
      lastDate: DateTime(now.year + 3),
      helpText: 'Дата работ',
    );
    if (selected != null && mounted) setState(() => _workDate = selected);
  }

  Map<String, dynamic> _decodeConfig(Object? value) {
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> _deleteItem(int index) async {
    if (_saving || index < 0 || index >= _items.length) return;
    final item = _items[index];
    final name =
        item['item_name']?.toString() ??
        item['moysklad_plan_name']?.toString() ??
        'позицию';
    final syncWasActive = ProductionWorkplaceSyncService.isAnySyncInProgress;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(syncWasActive ? 'Отправка выполняется, отменить?' : 'Удалить позицию?'),
        content: Text(
          syncWasActive
              ? 'Сейчас выполняется отправка в МойСклад. При согласии приложение остановит дальнейшие действия после завершения уже отправленного HTTP-запроса и дождётся освобождения блокировок. Уже принятый запрос нельзя отменить на стороне сервера.\n\n'
                    'Будет удалена только локальная позиция «$name». Документ в МойСклад останется без изменений.'
              : 'Будет удалена только локальная позиция «$name». Остальные позиции записи сохранятся. Документы МойСклад останутся без изменений.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(syncWasActive ? 'Остановить и удалить локально' : 'Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      if (syncWasActive) {
        await ProductionWorkplaceSyncService.cancelActiveSyncAndWait();
      }
      await _syncService.deleteRecordItemDocument(
        recordId: recordId,
        item: item,
      );
      await _repository.deleteRecordItemLocally(item['id'] as int, recordId);
      _quantityControllers[index].dispose();
      if (!mounted) return;
      setState(() {
        _items.removeAt(index);
        _quantityControllers.removeAt(index);
      });
      if (_items.isEmpty) {
        Navigator.pop(context, true);
        return;
      }
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Позиция удалена.')));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить позицию: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _syncSavedRecord(int recordId) async {
    try {
      await _syncService.syncRecord(recordId);
    } catch (_) {
      // The local record remains pending and can be sent manually from the calendar.
    }
    try {
      await ProductionWorkplaceNotifications.instance
          .refreshPendingNotification();
    } catch (_) {}
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('В записи должна остаться хотя бы одна позиция.'),
        ),
      );
      return;
    }
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Укажи название записи.')));
      return;
    }
    final quantities = <double>[];
    for (var index = 0; index < _items.length; index++) {
      final quantity =
          double.tryParse(
            _quantityControllers[index].text.trim().replaceAll(',', '.'),
          ) ??
          0;
      if (!quantity.isFinite || quantity <= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Количество в позиции «${_items[index]['item_name']}» должно быть больше нуля.',
            ),
          ),
        );
        return;
      }
      quantities.add(quantity);
    }

    final isProcessing = widget.record['record_type'] == 'processing';
    final sourceQuantity = isProcessing
        ? (double.tryParse(
                _sourceQuantityController.text.trim().replaceAll(',', '.'),
              ) ??
              0)
        : 0.0;
    final firstConfig = _items.isEmpty
        ? <String, dynamic>{}
        : _decodeConfig(_items.first['config_json']);
    if (isProcessing) {
      final validation = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: sourceQuantity,
        inputUnit: firstConfig['sourceUnit']?.toString() ?? 'кг',
        maxTotalOutputPerInput: (firstConfig['maxTotalOutputPerInput'] as num?)
            ?.toDouble(),
        outputs: [
          for (var index = 0; index < _items.length; index++)
            ProcessingOutputQuantity(
              name: _items[index]['item_name']?.toString() ?? 'Выход',
              quantity:
                  quantities[index] *
                  (((_decodeConfig(
                                _items[index]['config_json'],
                              )['piecesPerWhole'])
                              as num?)
                          ?.toDouble() ??
                      1),
              unit:
                  _decodeConfig(
                    _items[index]['config_json'],
                  )['outputUnit']?.toString() ??
                  _items[index]['quantity_unit']?.toString() ??
                  '',
            ),
        ],
      );
      if (!validation.isValid) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(validation.message)));
        return;
      }
    }

    setState(() => _saving = true);
    final recordId = widget.record['id'] as int;
    final editLockOwner =
        'record-edit-$recordId-${DateTime.now().microsecondsSinceEpoch}';
    var editLockAcquired = false;
    try {
      editLockAcquired = await _repository.tryAcquireSyncLock(
        recordId,
        ownerToken: editLockOwner,
        syncScope: 'all',
      );
      if (!editLockAcquired) {
        throw StateError(
          'Эта работа сейчас синхронизируется. Дождись завершения и повтори редактирование.',
        );
      }
      await _repository.updateRecord(
        recordId: recordId,
        workDate: _dateKey(_workDate),
        title: title,
      );
      var hasMoySkladItems = false;
      final defaultOrganizationId =
          (await _repository.loadSetting(
            'production_workplace_default_organization_id',
          ))?.toString() ??
          '';
      for (var index = 0; index < _items.length; index++) {
        final item = _items[index];
        final config = _decodeConfig(item['config_json']);
        if (isProcessing) config['sourceQuantity'] = sourceQuantity;
        if (item['item_type'] == 'writeoff' &&
            config['needsMoySklad'] != false &&
            config['_writeoffSnapshot'] is Map) {
          final previousSnapshot = config['_writeoffSnapshot'];
          var snapshotOrganizationId = defaultOrganizationId;
          if (_text(config['organizationId']).isEmpty &&
              previousSnapshot is Map) {
            final organizationHref =
                previousSnapshot['organizationHref']?.toString() ?? '';
            final parts = organizationHref
                .split('/')
                .where((part) => part.isNotEmpty)
                .toList();
            snapshotOrganizationId = parts.isEmpty ? '' : parts.last;
          }
          config['_writeoffSnapshot'] =
              ProductionWorkplaceSyncPayloadBuilder.buildWriteoffSnapshot(
                item: {...item, 'quantity': quantities[index]},
                config: config,
                defaultOrganizationId: snapshotOrganizationId,
              );
        }
        final needsMoySklad =
            config['needsMoySklad'] != false && item['item_type'] != 'manual';
        final hasLinkedDocument =
            (item['moysklad_document_id']?.toString() ?? '').isNotEmpty;
        final status = !needsMoySklad
            ? 'not_required'
            : hasLinkedDocument
            ? 'pending_update'
            : 'local';
        if (needsMoySklad) hasMoySkladItems = true;
        await _repository.updateRecordItem(
          itemId: item['id'] as int,
          quantity: quantities[index],
          quantityUnit: item['quantity_unit']?.toString() ?? '',
          config: config,
          syncStatus: status,
        );
      }
      await _repository.updateRecordSyncStatus(
        recordId: recordId,
        status: hasMoySkladItems ? 'pending' : 'not_required',
      );
      await _repository.releaseSyncLock(
        recordId,
        editLockOwner,
        syncScope: 'all',
      );
      editLockAcquired = false;

      if (!mounted) return;
      if (hasMoySkladItems) {
        final send = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('Сохранить изменения?'),
            content: const Text(
              'Изменения сохранены локально. «Отправить сейчас» выполнит ручную отправку. '
              '«Позже» оставит запись в календаре без фоновой отправки.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Позже'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Отправить сейчас'),
              ),
            ],
          ),
        );
        // Keep pending-work reminders in sync without creating a send task.
        unawaited(
          ProductionWorkplaceNotifications.instance
              .schedulePendingReminders()
              .catchError((Object _) {}),
        );
        if (send == true && mounted) {
          // Save first, return to the calendar immediately, and perform the
          // network operation independently from the editor route lifecycle.
          unawaited(_syncSavedRecord(recordId));
        }
      }
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось изменить запись: $error')),
        );
      }
    } finally {
      if (editLockAcquired) {
        try {
          await _repository.releaseSyncLock(
            recordId,
            editLockOwner,
            syncScope: 'all',
          );
        } catch (_) {}
      }
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Редактирование записи')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _titleController,
            decoration: const InputDecoration(
              labelText: 'Название записи',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          Card(
            child: ListTile(
              leading: const Icon(Icons.calendar_month_outlined),
              title: Text(_dateKey(_workDate)),
              subtitle: const Text('Дата работ'),
              trailing: const Icon(Icons.edit_calendar_outlined),
              onTap: _chooseDate,
            ),
          ),
          if (widget.record['record_type'] == 'processing') ...[
            const SizedBox(height: 12),
            TextField(
              controller: _sourceQuantityController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => FocusScope.of(context).nextFocus(),
              decoration: InputDecoration(
                labelText: 'Количество исходного продукта',
                suffixText: _items.isEmpty
                    ? ''
                    : _decodeConfig(
                            _items.first['config_json'],
                          )['sourceUnit']?.toString() ??
                          'кг',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text('Позиции', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          for (var index = 0; index < _items.length; index++)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              _items[index]['item_name']?.toString() ??
                                  _items[index]['moysklad_plan_name']
                                      ?.toString() ??
                                  'Работа',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Удалить эту позицию',
                            visualDensity: VisualDensity.compact,
                            onPressed: _saving
                                ? null
                                : () => _deleteItem(index),
                            icon: const Icon(Icons.delete_outline),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _quantityControllers[index],
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        textInputAction: TextInputAction.next,
                        onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                        decoration: InputDecoration(
                          labelText: 'Количество',
                          suffixText:
                              _items[index]['quantity_unit']?.toString() ?? '',
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      if ((_items[index]['moysklad_document_id']?.toString() ??
                              '')
                          .isNotEmpty)
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: Text(
                            'Связанные данные будут обновлены после отправки.',
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_outlined),
            label: Text(_saving ? 'Сохранение…' : 'Сохранить изменения'),
          ),
        ],
      ),
    );
  }
}
