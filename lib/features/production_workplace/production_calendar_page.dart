import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'production_workplace_repository.dart';
import 'production_workplace_sync_service.dart';
import 'production_quantity_rules.dart';

class ProductionCalendarPage extends StatefulWidget {
  const ProductionCalendarPage({super.key, this.initialDate});

  final DateTime? initialDate;

  @override
  State<ProductionCalendarPage> createState() => _ProductionCalendarPageState();
}

class _ProductionCalendarPageState extends State<ProductionCalendarPage> {
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final ProductionWorkplaceSyncService _syncService =
      ProductionWorkplaceSyncService();
  DateTime _selectedDate = DateTime.now();
  bool _loading = true;
  bool _calendarExpanded = false;
  String? _error;
  List<Map<String, dynamic>> _records = [];
  final Map<int, List<Map<String, dynamic>>> _currentProcessingProducts = {};
  final Set<int> _syncingRecordIds = <int>{};
  bool _sendingDayReport = false;

  @override
  void initState() {
    super.initState();
    _selectedDate = widget.initialDate ?? DateTime.now();
    _load();
  }

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  String _displayDate(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}.'
      '${date.month.toString().padLeft(2, '0')}.${date.year}';

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _records = await _repository.getRecordsForDate(_dateKey(_selectedDate));
      _currentProcessingProducts.clear();
      final quantityChecks = <Future<void>>[];
      for (final record in _records) {
        if (record['record_type'] != 'processing') continue;
        for (final rawItem in (record['items'] as List? ?? const [])) {
          if (rawItem is! Map) continue;
          final item = Map<String, dynamic>.from(rawItem);
          final itemId = item['id'] as int?;
          if (itemId == null ||
              item['sync_status']?.toString() != 'synced' ||
              (item['moysklad_document_id']?.toString().trim() ?? '').isEmpty) {
            continue;
          }
          quantityChecks.add(() async {
            try {
              _currentProcessingProducts[itemId] =
                  await _syncService.getCurrentProcessingProducts(item);
            } catch (_) {
              // Keep the saved app quantity visible when MoySklad is unavailable.
            }
          }());
        }
      }
      await Future.wait(quantityChecks);
    } catch (error) {
      _error = error.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deleteRecordLocally(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    if (recordId == null || _syncingRecordIds.contains(recordId)) return;
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final hasLinkedDocuments = items.any(
      (item) => (item['moysklad_document_id']?.toString().trim() ?? '').isNotEmpty,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить запись?'),
        content: Text(
          hasLinkedDocuments
              ? 'Запись, локальные отчёты и связанные документы МойСклад будут удалены. '
                  'Проведённые документы сначала будут отменены в МойСклад.'
              : 'Запись и её локальные отчёты будут удалены из приложения.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _syncingRecordIds.add(recordId));
    try {
      await ProductionWorkplaceSyncService().deleteRecordDocuments(recordId);
      await _repository.deleteRecordLocally(recordId);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Запись и связанные документы удалены.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Не удалось полностью удалить запись. Локальная запись сохранена: $error',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _syncingRecordIds.remove(recordId));
    }
  }

  String _formatQuantity(Object? quantity, Object? unit) {
    final value = quantity is num ? quantity.toDouble() : double.tryParse('$quantity') ?? 0;
    final formatted = (value - value.roundToDouble()).abs() < 0.000001
        ? value.round().toString()
        : value.toStringAsFixed(3).replaceFirst(RegExp(r'\.0+$'), '');
    return '$formatted ${unit?.toString() ?? ''}'.trim();
  }

  bool _processingQuantityDiffers(
    Map<String, dynamic> item,
    Map<String, dynamic> remoteProduct,
  ) {
    final config = _decodeConfig(item['config_json']);
    final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
    final appQuantity = ((item['quantity'] as num?)?.toDouble() ?? 0) * multiplier;
    final remoteQuantity =
        (remoteProduct['quantity'] as num?)?.toDouble() ??
            double.tryParse(remoteProduct['quantity']?.toString() ?? '') ??
            0;
    return (appQuantity - remoteQuantity).abs() > 0.000001;
  }
  String _statusText(Map<String, dynamic> record) {
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        (record['items'] as List? ?? const []).any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
    if (hasDeletedOperations) return 'Техоперации в корзине';
    switch (record['sync_status']?.toString()) {
      case 'synced':
        return 'Синхронизировано с МойСклад';
      case 'error':
        return 'Ошибка синхронизации';
      case 'pending':
      case 'local':
        return 'Не синхронизировано';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Локальная запись';
    }
  }

  String _itemSyncText(Map<String, dynamic> item) {
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return 'Проведено в МойСклад';
      case 'error':
        return 'Ошибка отправки';
      case 'deleted':
        return 'Техоперация в корзине';
      case 'pending':
      case 'pending_update':
      case 'local':
        return 'Ожидает отправки';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Ещё не отправлено';
    }
  }

  Color _itemSyncColor(BuildContext context, Map<String, dynamic> item) {
    final colors = Theme.of(context).colorScheme;
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return colors.primary;
      case 'error':
      case 'deleted':
        return colors.error;
      default:
        return colors.onSurfaceVariant;
    }
  }

  Color _statusColor(BuildContext context, Map<String, dynamic> record) {
    final colors = Theme.of(context).colorScheme;
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        (record['items'] as List? ?? const []).any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
    if (hasDeletedOperations) return colors.error;
    switch (record['sync_status']?.toString()) {
      case 'error':
        return colors.error;
      case 'pending':
      case 'local':
        return colors.tertiary;
      default:
        return colors.primary;
    }
  }

  String _reportText(Map<String, dynamic> record) {
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .where((item) => item['sync_status']?.toString() != 'deleted')
        .toList();
    final lines = <String>[
      '${record['employeeRole'] ?? record['employee_role'] ?? 'Сотрудник'} '
          '${record['employeeName'] ?? record['employee_name'] ?? ''}'.trim(),
      'Дата: ${_displayDate(_selectedDate)}',
      '',
    ];
    if (record['record_type'] == 'processing' && items.isNotEmpty) {
      final config = _decodeConfig(items.first['config_json']);
      final sourceQuantity = (config['sourceQuantity'] as num?)?.toDouble() ?? 0;
      lines.add(
        'Исходный продукт: ${config['sourceProductName'] ?? 'Не указан'} — '
        '${_formatQuantity(sourceQuantity, config['sourceUnit'] ?? '')}',
      );
      lines.add('');
    }
    lines.add('Выполнено:');
    for (final item in items) {
      lines.add(
        '• ${item['item_name'] ?? item['moysklad_plan_name'] ?? 'Работа'} — '
        '${_formatQuantity(item['quantity'], item['quantity_unit'])}',
      );
      final config = _decodeConfig(item['config_json']);
      final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
      if ((multiplier - 1).abs() > 0.000001) {
        final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
        lines.add(
          '  В МойСклад: ${_formatQuantity(quantity * multiplier, config['outputUnit'] ?? '')}',
        );
      }
    }
    return lines.join('\n');
  }

  Map<String, dynamic> _decodeConfig(Object? value) {
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  String _dayReportText(List<Map<String, dynamic>> records) {
    final first = records.first;
    final employee = [
      first['employee_role']?.toString().trim() ?? '',
      first['employee_name']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    final date = first['work_date']?.toString() ?? '';
    final lines = <String>[
      'Кондитер: ${employee.isEmpty ? 'Не указан' : employee}',
      'Дата: $date',
      '',
      'Выполнено:',
    ];
    for (final record in records) {
      final items = (record['items'] as List? ?? const [])
          .whereType<Map>()
          .where((item) => item['sync_status']?.toString() != 'deleted');
      for (final raw in items) {
        final item = Map<String, dynamic>.from(raw);
        final name = item['item_name']?.toString().trim().isNotEmpty == true
            ? item['item_name'].toString()
            : item['moysklad_plan_name']?.toString() ?? record['title']?.toString() ?? 'Работа';
        lines.add('• $name — ${_formatQuantity(item['quantity'], item['quantity_unit'])}');
        final config = _decodeConfig(item['config_json']);
        final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
        if ((multiplier - 1).abs() > 0.000001) {
          final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
          lines.add('  В МойСклад: ${_formatQuantity(quantity * multiplier, config['outputUnit'] ?? '')}');
        }
      }
    }
    return lines.join('\n');
  }

  Future<void> _sendDayReport() async {
    final records = _records
        .where((record) => record['record_type'] != 'writeoff')
        .map((record) => {
              ...record,
              'items': (record['items'] as List? ?? const [])
                  .whereType<Map>()
                  .where((item) => item['sync_status']?.toString() != 'deleted')
                  .toList(),
            })
        .where((record) => (record['items'] as List).isNotEmpty)
        .toList();
    if (records.isEmpty || _sendingDayReport) return;

    final message = _dayReportText(records);
    final preview = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт за день'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.ios_share),
            label: const Text('Передать'),
          ),
        ],
      ),
    );
    if (preview != true || !mounted) return;

    setState(() => _sendingDayReport = true);
    try {
      final phone = (await _repository.loadSetting(
                'production_workplace_report_phone',
              ) ??
              '')
          .trim();
      final channel = (await _repository.loadSetting(
                'production_workplace_report_channel',
              ) ??
              'share')
          .trim();
      final reportIds = <({int reportId, int recordId})>[];
      for (final record in records) {
        final recordId = record['id'] as int;
        final reportId = await _repository.saveReport(
          recordId: recordId,
          channel: channel,
          recipient: phone,
          messageText: message,
        );
        reportIds.add((reportId: reportId, recordId: recordId));
      }

      var opened = false;
      try {
        if (channel == 'sms' && phone.isNotEmpty) {
          final uri = Uri(
            scheme: 'sms',
            path: phone,
            queryParameters: {'body': message},
          );
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        } else if (channel == 'telegram' && phone.isNotEmpty) {
          final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
          final uri = Uri.parse(
            'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
            '&text=${Uri.encodeQueryComponent(message)}',
          );
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
          if (!opened) {
            final fallback = Uri.https('t.me', '/share/url', {'text': message});
            opened = await launchUrl(
              fallback,
              mode: LaunchMode.externalApplication,
            );
          }
        }
      } catch (_) {
        opened = false;
      }

      if (!opened) {
        await SharePlus.instance.share(ShareParams(text: message));
      }
      for (final entry in reportIds) {
        await _repository.updateReportStatus(
          reportId: entry.reportId,
          recordId: entry.recordId,
          status: 'handoff_requested',
          handedOff: true,
        );
      }
      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Отчёт за день передан в приложение'),
          content: const Text(
            'LZakup не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь его отправленным.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Пока не отправлен'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Отметить отправленным'),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        for (final entry in reportIds) {
          await _repository.updateReportStatus(
            reportId: entry.reportId,
            recordId: entry.recordId,
            status: 'confirmed_sent',
            confirmedSent: true,
          );
        }
      }
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось подготовить отчёт за день: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingDayReport = false);
    }
  }

  Future<void> _sendReport(Map<String, dynamic> record) async {
    final message = _reportText(record);
    final preview = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Предпросмотр отчёта'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.ios_share),
            label: const Text('Передать'),
          ),
        ],
      ),
    );
    if (preview != true || !mounted) return;

    final recordId = record['id'] as int;
    final phone = (await _repository.loadSetting(
              'production_workplace_report_phone',
            ) ??
            '')
        .trim();
    final channel = (await _repository.loadSetting(
              'production_workplace_report_channel',
            ) ??
            'share')
        .trim();
    final reportId = await _repository.saveReport(
      recordId: recordId,
      channel: channel,
      recipient: phone,
      messageText: message,
    );

    var opened = false;
    try {
      if (channel == 'sms' && phone.isNotEmpty) {
        final uri = Uri(
          scheme: 'sms',
          path: phone,
          queryParameters: {'body': message},
        );
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else if (channel == 'telegram' && phone.isNotEmpty) {
        final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
        final uri = Uri.parse(
          'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
          '&text=${Uri.encodeQueryComponent(message)}',
        );
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!opened) {
          final fallback = Uri.https('t.me', '/share/url', {'text': message});
          opened = await launchUrl(
            fallback,
            mode: LaunchMode.externalApplication,
          );
        }
      }
    } catch (_) {
      opened = false;
    }

    if (!opened) {
      await SharePlus.instance.share(ShareParams(text: message));
    }
    await _repository.updateReportStatus(
      reportId: reportId,
      recordId: recordId,
      status: 'handoff_requested',
      handedOff: true,
    );
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт передан в приложение'),
        content: const Text(
          'LZakup не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь это здесь.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Пока не отправлен'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отметить отправленным'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _repository.updateReportStatus(
        reportId: reportId,
        recordId: recordId,
        status: 'confirmed_sent',
        confirmedSent: true,
      );
    }
    await _load();
  }

  Future<void> _syncRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    if (recordId == null || _syncingRecordIds.contains(recordId)) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Синхронизировать запись?'),
        content: const Text(
          'Списание будет отправлено одним документом, остальные операции — отдельными документами. После отправки документы будут автоматически проведены в МойСклад.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Начать отправку'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;

    setState(() => _syncingRecordIds.add(recordId));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Отправка запущена последовательно. Можно вернуться в календарь позже.'),
      ),
    );
    // Intentionally not awaited: navigation away from this page does not cancel
    // the sequential Dart task while the app process remains alive.
    _runSyncInBackground(recordId);
  }

  Future<void> _runSyncInBackground(int recordId) async {
    try {
      final result = await ProductionWorkplaceSyncService().syncRecord(recordId);
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.message +
                (result.errors.isEmpty ? '' : ' ${result.errors.length} поз. требуют внимания.'),
          ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Синхронизация прервана: $error')),
      );
    }
  }

  String _reportStatusText(Map<String, dynamic> record) {
    switch (record['report_status']?.toString()) {
      case 'prepared':
        return 'Отчёт подготовлен, не передан';
      case 'handoff_requested':
        return 'Отчёт передан в приложение, отправка не подтверждена';
      case 'confirmed_sent':
        return 'Отчёт отмечен отправленным';
      case 'not_sent':
      case 'error':
        return 'Отчёт требует отправки';
      default:
        return 'Отчёт ещё не создавался';
    }
  }

  Future<void> _showRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    final reports = recordId == null
        ? <Map<String, dynamic>>[]
        : await _repository.getReportsForRecord(recordId);
    if (!mounted) return;
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final currentProcessingProducts = <int, List<Map<String, dynamic>>>{};
    final processingQuantityErrors = <int, String>{};
    if (record['record_type'] == 'processing') {
      for (final item in items) {
        final itemId = item['id'] as int?;
        if (itemId == null ||
            item['sync_status']?.toString() != 'synced' ||
            (item['moysklad_document_id']?.toString().trim() ?? '').isEmpty) {
          continue;
        }
        try {
          currentProcessingProducts[itemId] =
              await _syncService.getCurrentProcessingProducts(item);
        } catch (error) {
          processingQuantityErrors[itemId] = error.toString();
        }
      }
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(record['title']?.toString() ?? 'Запись'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${record['employee_role']} ${record['employee_name']}'),
                const SizedBox(height: 8),
                Text('Синхронизация: ${_statusText(record)}'),
                const SizedBox(height: 4),
                Text(_reportStatusText(record)),
                if (reports.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('История отчётов', style: Theme.of(context).textTheme.titleSmall),
                  for (final report in reports)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(report['channel']?.toString() ?? 'Отчёт'),
                      subtitle: Text(
                        '${report['status'] ?? 'без статуса'} • ${report['created_at'] ?? ''}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Удалить отчёт',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          final confirmed = await showDialog<bool>(
                            context: this.context,
                            builder: (dialogContext) => AlertDialog(
                              title: const Text('Удалить отчёт?'),
                              content: const Text('Отчёт будет удалён из локальной истории независимо от того, был ли он уже передан во внешнее приложение.'),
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
                          if (confirmed != true || recordId == null || !mounted) return;
                          await _repository.deleteReport(report['id'] as int, recordId);
                          if (mounted) {
                            Navigator.of(this.context).pop();
                            await _load();
                          }
                        },
                      ),
                    ),
                ],
                const Divider(height: 24),
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.check_circle_outline, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item['item_name']?.toString() ??
                                    item['moysklad_plan_name']?.toString() ??
                                    'Работа',
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              Text(
                                'В приложении: ${_formatQuantity(
                                  (item['quantity'] as num? ?? 0) *
                                      ((_decodeConfig(item['config_json'])['piecesPerWhole'] as num?)?.toDouble() ?? 1),
                                  _decodeConfig(item['config_json'])['outputUnit'] ?? item['quantity_unit'],
                                )}',
                              ),
                              if (item['id'] is int &&
                                  currentProcessingProducts.containsKey(item['id']) &&
                                  currentProcessingProducts[item['id']]!.isEmpty)
                                const Padding(
                                  padding: EdgeInsets.only(top: 3),
                                  child: Text('В МойСклад не найдены выходные позиции.'),
                                ),
                              if (item['id'] is int &&
                                  currentProcessingProducts.containsKey(item['id'])) ...[
                                for (final remoteProduct
                                    in currentProcessingProducts[item['id']]!)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Text(
                                      'Текущее количество в МойСклад: '
                                      '${((remoteProduct['assortment'] as Map?)?['name'] ?? 'Продукция')}: '
                                      '${_formatQuantity(
                                        remoteProduct['quantity'],
                                        ((remoteProduct['assortment'] as Map?)?['uom'] as Map?)?['name'] ??
                                            _decodeConfig(item['config_json'])['outputUnit'] ??
                                            item['quantity_unit'],
                                      )}',
                                      style: TextStyle(
                                        color: _processingQuantityDiffers(item, remoteProduct)
                                            ? Theme.of(context).colorScheme.error
                                            : Theme.of(context).colorScheme.tertiary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ],
                              if (item['id'] is int &&
                                  processingQuantityErrors.containsKey(item['id']))
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    'Не удалось проверить количество в МойСклад: '
                                    '${processingQuantityErrors[item['id']]}',
                                    style: TextStyle(
                                      color: Theme.of(context).colorScheme.error,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 3),
                              Text(
                                _itemSyncText(item),
                                style: TextStyle(
                                  color: _itemSyncColor(context, item),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              Navigator.pop(context);
              if (!mounted) return;
              final changed = await Navigator.of(this.context).push<bool>(
                MaterialPageRoute<bool>(
                  builder: (_) => ProductionRecordEditPage(record: record),
                ),
              );
              if (changed == true && mounted) await _load();
            },
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Изменить'),
          ),
        ],
      ),
    );
  }


  Widget _buildCompactWeek(ColorScheme colors) {
    final monday = _selectedDate.subtract(
      Duration(days: _selectedDate.weekday - DateTime.monday),
    );
    const weekdays = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
    return Material(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        child: Row(
          children: [
            for (var index = 0; index < 7; index++)
              Expanded(
                child: Builder(
                  builder: (context) {
                    final day = monday.add(Duration(days: index));
                    final selected = _dateKey(day) == _dateKey(_selectedDate);
                    final today = _dateKey(day) == _dateKey(DateTime.now());
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        setState(() => _selectedDate = day);
                        await _load();
                      },
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        decoration: BoxDecoration(
                          color: selected ? colors.primaryContainer : null,
                          borderRadius: BorderRadius.circular(12),
                          border: today && !selected
                              ? Border.all(color: colors.primary)
                              : null,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(weekdays[index], style: Theme.of(context).textTheme.labelSmall),
                            const SizedBox(height: 3),
                            Text(
                              '${day.day}',
                              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                                color: selected ? colors.onPrimaryContainer : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final activeRecords = <Map<String, dynamic>>[];
    final deletedItems = <Map<String, dynamic>>[];
    for (final sourceRecord in _records) {
      final activeItems = <Map<String, dynamic>>[];
      var hasDeletedOperations = false;
      for (final rawItem in (sourceRecord['items'] as List? ?? const [])) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        if (item['sync_status']?.toString() == 'deleted') {
          hasDeletedOperations = true;
          deletedItems.add({'record': sourceRecord, 'item': item});
        } else {
          activeItems.add(item);
        }
      }
      if (activeItems.isNotEmpty) {
        activeRecords.add({
          ...sourceRecord,
          'items': activeItems,
          'has_deleted_operations': hasDeletedOperations,
        });
      }
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Календарь цеха'),
      ),
      body: Column(
        children: [
          AnimatedSize(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: _calendarExpanded
                ? Card(
                    margin: EdgeInsets.zero,
                    child: CalendarDatePicker(
                      initialDate: _selectedDate,
                      firstDate: DateTime(DateTime.now().year - 3),
                      lastDate: DateTime(DateTime.now().year + 3),
                      onDateChanged: (date) async {
                        setState(() => _selectedDate = date);
                        await _load();
                      },
                    ),
                  )
                : _buildCompactWeek(colors),
          ),
          Align(
            alignment: Alignment.center,
            child: IconButton(
              tooltip: _calendarExpanded ? 'Свернуть календарь' : 'Развернуть календарь',
              onPressed: () => setState(() => _calendarExpanded = !_calendarExpanded),
              icon: Icon(_calendarExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down),
            ),
          ),
          if (!_loading &&
              _records.any((record) => record['record_type'] != 'writeoff'))
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _sendingDayReport ? null : _sendDayReport,
                  icon: _sendingDayReport
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_outlined),
                  label: const Text('Отправить работы за день'),
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!, textAlign: TextAlign.center))
                    : activeRecords.isEmpty && deletedItems.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(28),
                              child: Text(
                                'На эту дату записей пока нет.\n'
                                'Можно добавить ручную работу или заполнить сохранённый список.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.separated(
                              padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                              itemCount: activeRecords.length +
                                  (deletedItems.isEmpty ? 0 : deletedItems.length + 1),
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, index) {
                                if (index >= activeRecords.length) {
                                  if (index == activeRecords.length) {
                                    return Padding(
                                      padding: const EdgeInsets.fromLTRB(4, 18, 4, 4),
                                      child: Text(
                                        'Удалённые',
                                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    );
                                  }
                                  final entry = deletedItems[index - activeRecords.length - 1];
                                  final record = Map<String, dynamic>.from(entry['record'] as Map);
                                  final item = Map<String, dynamic>.from(entry['item'] as Map);
                                  return Card(
                                    child: ListTile(
                                      leading: Icon(Icons.delete_outline, color: colors.error),
                                      title: Text(
                                        item['item_name']?.toString() ??
                                            item['moysklad_plan_name']?.toString() ??
                                            'Техоперация',
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                      subtitle: Text(
                                        '${_formatQuantity(item['quantity'], item['quantity_unit'])} • '
                                        '${record['employee_role'] ?? ''} ${record['employee_name'] ?? ''}',
                                      ),
                                      trailing: Text(
                                        'В корзине',
                                        style: TextStyle(
                                          color: colors.error,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                final record = activeRecords[index];
                                final items = (record['items'] as List? ?? const [])
                                    .whereType<Map>()
                                    .map((item) => Map<String, dynamic>.from(item))
                                    .toList();
                                return Card(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                                    child: Column(
                                      children: [
                                        ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          leading: CircleAvatar(
                                            child: Icon(
                                              record['record_type'] == 'writeoff'
                                                  ? Icons.remove_circle_outline
                                                  : record['record_type'] == 'manual'
                                                      ? Icons.edit_note
                                                      : Icons.precision_manufacturing_outlined,
                                            ),
                                          ),
                                          title: Text(
                                            record['title']?.toString() ?? 'Работа',
                                            style: const TextStyle(fontWeight: FontWeight.w700),
                                          ),
                                          subtitle: Text(
                                            '${record['employee_role']} ${record['employee_name']}\n'
                                            '${items.length} поз. • ${_statusText(record)}',
                                          ),
                                          isThreeLine: true,
                                          onTap: () => _showRecord(record),
                                        ),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: Wrap(
                                            spacing: 8,
                                            children: [
                                              for (final item in items.take(3))
                                                Builder(
                                                  builder: (context) {
                                                    final remoteProducts = item['id'] is int
                                                        ? (_currentProcessingProducts[item['id']] ??
                                                            const <Map<String, dynamic>>[])
                                                        : const <Map<String, dynamic>>[];
                                                    final config = _decodeConfig(item['config_json']);
                                                    final appQuantity = record['record_type'] == 'processing'
                                                        ? (item['quantity'] as num? ?? 0) *
                                                            ((config['piecesPerWhole'] as num?) ?? 1)
                                                        : item['quantity'];
                                                    final appUnit = record['record_type'] == 'processing'
                                                        ? config['outputUnit'] ?? item['quantity_unit']
                                                        : item['quantity_unit'];
                                                    return ActionChip(
                                                      label: Column(
                                                        mainAxisSize: MainAxisSize.min,
                                                        crossAxisAlignment: CrossAxisAlignment.start,
                                                        children: [
                                                          Text(
                                                            '${item['item_name'] ?? 'Работа'}: ${_formatQuantity(appQuantity, appUnit)} • ${_itemSyncText(item)}',
                                                          ),
                                                          for (final remoteProduct in remoteProducts)
                                                            Text(
                                                              'В МойСклад: ${((remoteProduct['assortment'] as Map?)?['name'] ?? 'Продукция')}: '
                                                              '${_formatQuantity(
                                                                remoteProduct['quantity'],
                                                                ((remoteProduct['assortment'] as Map?)?['uom'] as Map?)?['name'] ??
                                                                    item['quantity_unit'],
                                                              )}',
                                                              style: TextStyle(
                                                                color: _processingQuantityDiffers(item, remoteProduct)
                                                                    ? Theme.of(context).colorScheme.error
                                                                    : Theme.of(context).colorScheme.tertiary,
                                                                fontSize: 11,
                                                                fontWeight: FontWeight.w600,
                                                              ),
                                                            ),
                                                        ],
                                                      ),
                                                      onPressed: () => _showRecord(record),
                                                    );
                                                  },
                                                ),
                                              if (items.length > 3)
                                                Chip(label: Text('+${items.length - 3}')),
                                            ],
                                          ),
                                        ),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: Text(
                                            _statusText(record),
                                            style: TextStyle(
                                              color: _statusColor(context, record),
                                              fontWeight: FontWeight.w600,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          alignment: WrapAlignment.start,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          spacing: 0,
                                          runSpacing: 0,
                                          children: [
                                            if (_syncingRecordIds.contains(record['id']))
                                              const Padding(
                                                padding: EdgeInsets.symmetric(horizontal: 8),
                                                child: SizedBox(
                                                  width: 18,
                                                  height: 18,
                                                  child: CircularProgressIndicator(strokeWidth: 2),
                                                ),
                                              )
                                            else if (items.any((item) => const {
                                              'local',
                                              'pending',
                                              'pending_update',
                                              'error',
                                            }.contains(item['sync_status']?.toString())))
                                              TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                                  minimumSize: const Size(0, 36),
                                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                  visualDensity: VisualDensity.compact,
                                                ),
                                                onPressed: () => _syncRecord(record),
                                                icon: const Icon(Icons.cloud_upload_outlined, size: 17),
                                                label: const Text('Синхронизировать', style: TextStyle(fontSize: 12)),
                                              ),
                                            if (record['record_type'] != 'writeoff')
                                              TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                                  minimumSize: const Size(0, 36),
                                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                  visualDensity: VisualDensity.compact,
                                                ),
                                                onPressed: () => _sendReport(record),
                                                icon: const Icon(Icons.send_outlined, size: 17),
                                                label: const Text('Отчёт', style: TextStyle(fontSize: 12)),
                                              ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                              tooltip: 'Редактировать запись и документы МойСклад',
                                              onPressed: _syncingRecordIds.contains(record['id'])
                                                  ? null
                                                  : () async {
                                                      final changed = await Navigator.of(context).push<bool>(
                                                        MaterialPageRoute<bool>(
                                                          builder: (_) => ProductionRecordEditPage(record: record),
                                                        ),
                                                      );
                                                      if (changed == true && mounted) await _load();
                                                    },
                                              icon: const Icon(Icons.edit_outlined),
                                            ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                              tooltip: 'Удалить запись и связанные документы',
                                              onPressed: _syncingRecordIds.contains(record['id'])
                                                  ? null
                                                  : () => _deleteRecordLocally(record),
                                              icon: const Icon(Icons.delete_outline),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                              ),
                            ),
                          ),
        ],
      ),
    );
  }
}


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
  final TextEditingController _sourceQuantityController = TextEditingController();
  final List<TextEditingController> _quantityControllers = [];
  final List<Map<String, dynamic>> _items = [];
  DateTime _workDate = DateTime.now();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _titleController.text = widget.record['title']?.toString() ?? '';
    _workDate = DateTime.tryParse(
          widget.record['work_date']?.toString() ?? '',
        ) ??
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
      _sourceQuantityController.text = config['sourceQuantity']?.toString() ?? '';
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
    final name = item['item_name']?.toString() ??
        item['moysklad_plan_name']?.toString() ?? 'позицию';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить позицию?'),
        content: Text(
          'Будет удалена только «$name». Остальные позиции записи сохранятся. '
          'Если позиция уже отправлена в МойСклад, соответствующая позиция документа также будет удалена.',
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
    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      await _syncService.deleteRecordItemDocument(recordId: recordId, item: item);
      await _repository.deleteRecordItemLocally(
        item['id'] as int,
        recordId,
      );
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Позиция удалена.')),
      );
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

  Future<void> _save() async {
    if (_saving) return;
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('В записи должна остаться хотя бы одна позиция.')),
      );
      return;
    }
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Укажи название записи.')),
      );
      return;
    }
    final quantities = <double>[];
    for (var index = 0; index < _items.length; index++) {
      final quantity = double.tryParse(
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
        ? (double.tryParse(_sourceQuantityController.text.trim().replaceAll(',', '.')) ?? 0)
        : 0.0;
    final firstConfig = _items.isEmpty
        ? <String, dynamic>{}
        : _decodeConfig(_items.first['config_json']);
    if (isProcessing) {
      final validation = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: sourceQuantity,
        inputUnit: firstConfig['sourceUnit']?.toString() ?? 'кг',
        maxTotalOutputPerInput:
            (firstConfig['maxTotalOutputPerInput'] as num?)?.toDouble(),
        outputs: [
          for (var index = 0; index < _items.length; index++)
            ProcessingOutputQuantity(
              name: _items[index]['item_name']?.toString() ?? 'Выход',
              quantity: quantities[index] *
                  (((_decodeConfig(_items[index]['config_json'])['piecesPerWhole']) as num?)?.toDouble() ?? 1),
              unit: _decodeConfig(_items[index]['config_json'])['outputUnit']?.toString() ??
                  _items[index]['quantity_unit']?.toString() ??
                  '',
            ),
        ],
      );
      if (!validation.isValid) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(validation.message)),
        );
        return;
      }
    }

    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      await _repository.updateRecord(
        recordId: recordId,
        workDate: _dateKey(_workDate),
        title: title,
      );
      var hasMoySkladItems = false;
      for (var index = 0; index < _items.length; index++) {
        final item = _items[index];
        final config = _decodeConfig(item['config_json']);
        if (isProcessing) config['sourceQuantity'] = sourceQuantity;
        final needsMoySklad = config['needsMoySklad'] != false &&
            item['item_type'] != 'manual';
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

      if (!mounted) return;
      if (hasMoySkladItems) {
        final send = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('Обновить МойСклад?'),
            content: const Text(
              'Изменения сохранены в календаре. После подтверждения приложение обновит связанные документы, а для позиций без документа создаст новые проведённые документы. Повторных документов для уже связанных позиций создавать не будет.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Позже'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Обновить документы'),
              ),
            ],
          ),
        );
        if (send == true && mounted) {
          final result = await _syncService.syncRecord(recordId);
          if (mounted) {
            await showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                title: Text(result.success ? 'Обновление завершено' : 'Есть ошибки'),
                content: Text(result.message +
                    (result.errors.isEmpty
                        ? ''
                        : '\n\n${result.errors.join('\n')}')),
                actions: [
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('ОК'),
                  ),
                ],
              ),
            );
          }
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
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => FocusScope.of(context).nextFocus(),
              decoration: InputDecoration(
                labelText: 'Количество исходного продукта',
                suffixText: _items.isEmpty
                    ? ''
                    : _decodeConfig(_items.first['config_json'])['sourceUnit']?.toString() ?? 'кг',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            'Позиции',
            style: Theme.of(context).textTheme.titleLarge,
          ),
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
                                _items[index]['moysklad_plan_name']?.toString() ??
                                'Работа',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Удалить эту позицию',
                          visualDensity: VisualDensity.compact,
                          onPressed: _saving ? null : () => _deleteItem(index),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _quantityControllers[index],
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                      decoration: InputDecoration(
                        labelText: 'Количество',
                        suffixText:
                            _items[index]['quantity_unit']?.toString() ?? '',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    if ((_items[index]['moysklad_document_id']?.toString() ?? '')
                        .isNotEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          'Связанный документ МойСклад будет обновлён после подтверждения.',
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
), '');
    return '$formatted ${unit?.toString() ?? ''}'.trim();
  }

  bool _processingQuantityDiffers(
    Map<String, dynamic> item,
    Map<String, dynamic> remoteProduct,
  ) {
    final config = _decodeConfig(item['config_json']);
    final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
    final appQuantity = ((item['quantity'] as num?)?.toDouble() ?? 0) * multiplier;
    final remoteQuantity =
        (remoteProduct['quantity'] as num?)?.toDouble() ??
            double.tryParse(remoteProduct['quantity']?.toString() ?? '') ??
            0;
    return (appQuantity - remoteQuantity).abs() > 0.000001;
  }

  String _statusText(Map<String, dynamic> record) {
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        (record['items'] as List? ?? const []).any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
    if (hasDeletedOperations) return 'Техоперации в корзине';
    switch (record['sync_status']?.toString()) {
      case 'synced':
        return 'Синхронизировано с МойСклад';
      case 'error':
        return 'Ошибка синхронизации';
      case 'pending':
      case 'local':
        return 'Не синхронизировано';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Локальная запись';
    }
  }

  String _itemSyncText(Map<String, dynamic> item) {
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return 'Проведено в МойСклад';
      case 'error':
        return 'Ошибка отправки';
      case 'deleted':
        return 'Техоперация в корзине';
      case 'pending':
      case 'pending_update':
      case 'local':
        return 'Ожидает отправки';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Ещё не отправлено';
    }
  }

  Color _itemSyncColor(BuildContext context, Map<String, dynamic> item) {
    final colors = Theme.of(context).colorScheme;
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return colors.primary;
      case 'error':
      case 'deleted':
        return colors.error;
      default:
        return colors.onSurfaceVariant;
    }
  }

  Color _statusColor(BuildContext context, Map<String, dynamic> record) {
    final colors = Theme.of(context).colorScheme;
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        (record['items'] as List? ?? const []).any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
    if (hasDeletedOperations) return colors.error;
    switch (record['sync_status']?.toString()) {
      case 'error':
        return colors.error;
      case 'pending':
      case 'local':
        return colors.tertiary;
      default:
        return colors.primary;
    }
  }

  String _reportText(Map<String, dynamic> record) {
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .where((item) => item['sync_status']?.toString() != 'deleted')
        .toList();
    final lines = <String>[
      '${record['employeeRole'] ?? record['employee_role'] ?? 'Сотрудник'} '
          '${record['employeeName'] ?? record['employee_name'] ?? ''}'.trim(),
      'Дата: ${_displayDate(_selectedDate)}',
      '',
    ];
    if (record['record_type'] == 'processing' && items.isNotEmpty) {
      final config = _decodeConfig(items.first['config_json']);
      final sourceQuantity = (config['sourceQuantity'] as num?)?.toDouble() ?? 0;
      lines.add(
        'Исходный продукт: ${config['sourceProductName'] ?? 'Не указан'} — '
        '${_formatQuantity(sourceQuantity, config['sourceUnit'] ?? '')}',
      );
      lines.add('');
    }
    lines.add('Выполнено:');
    for (final item in items) {
      lines.add(
        '• ${item['item_name'] ?? item['moysklad_plan_name'] ?? 'Работа'} — '
        '${_formatQuantity(item['quantity'], item['quantity_unit'])}',
      );
      final config = _decodeConfig(item['config_json']);
      final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
      if ((multiplier - 1).abs() > 0.000001) {
        final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
        lines.add(
          '  В МойСклад: ${_formatQuantity(quantity * multiplier, config['outputUnit'] ?? '')}',
        );
      }
    }
    return lines.join('\n');
  }

  Map<String, dynamic> _decodeConfig(Object? value) {
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  String _dayReportText(List<Map<String, dynamic>> records) {
    final first = records.first;
    final employee = [
      first['employee_role']?.toString().trim() ?? '',
      first['employee_name']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    final date = first['work_date']?.toString() ?? '';
    final lines = <String>[
      'Кондитер: ${employee.isEmpty ? 'Не указан' : employee}',
      'Дата: $date',
      '',
      'Выполнено:',
    ];
    for (final record in records) {
      final items = (record['items'] as List? ?? const [])
          .whereType<Map>()
          .where((item) => item['sync_status']?.toString() != 'deleted');
      for (final raw in items) {
        final item = Map<String, dynamic>.from(raw);
        final name = item['item_name']?.toString().trim().isNotEmpty == true
            ? item['item_name'].toString()
            : item['moysklad_plan_name']?.toString() ?? record['title']?.toString() ?? 'Работа';
        lines.add('• $name — ${_formatQuantity(item['quantity'], item['quantity_unit'])}');
        final config = _decodeConfig(item['config_json']);
        final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
        if ((multiplier - 1).abs() > 0.000001) {
          final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
          lines.add('  В МойСклад: ${_formatQuantity(quantity * multiplier, config['outputUnit'] ?? '')}');
        }
      }
    }
    return lines.join('\n');
  }

  Future<void> _sendDayReport() async {
    final records = _records
        .where((record) => record['record_type'] != 'writeoff')
        .map((record) => {
              ...record,
              'items': (record['items'] as List? ?? const [])
                  .whereType<Map>()
                  .where((item) => item['sync_status']?.toString() != 'deleted')
                  .toList(),
            })
        .where((record) => (record['items'] as List).isNotEmpty)
        .toList();
    if (records.isEmpty || _sendingDayReport) return;

    final message = _dayReportText(records);
    final preview = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт за день'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.ios_share),
            label: const Text('Передать'),
          ),
        ],
      ),
    );
    if (preview != true || !mounted) return;

    setState(() => _sendingDayReport = true);
    try {
      final phone = (await _repository.loadSetting(
                'production_workplace_report_phone',
              ) ??
              '')
          .trim();
      final channel = (await _repository.loadSetting(
                'production_workplace_report_channel',
              ) ??
              'share')
          .trim();
      final reportIds = <({int reportId, int recordId})>[];
      for (final record in records) {
        final recordId = record['id'] as int;
        final reportId = await _repository.saveReport(
          recordId: recordId,
          channel: channel,
          recipient: phone,
          messageText: message,
        );
        reportIds.add((reportId: reportId, recordId: recordId));
      }

      var opened = false;
      try {
        if (channel == 'sms' && phone.isNotEmpty) {
          final uri = Uri(
            scheme: 'sms',
            path: phone,
            queryParameters: {'body': message},
          );
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        } else if (channel == 'telegram' && phone.isNotEmpty) {
          final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
          final uri = Uri.parse(
            'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
            '&text=${Uri.encodeQueryComponent(message)}',
          );
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
          if (!opened) {
            final fallback = Uri.https('t.me', '/share/url', {'text': message});
            opened = await launchUrl(
              fallback,
              mode: LaunchMode.externalApplication,
            );
          }
        }
      } catch (_) {
        opened = false;
      }

      if (!opened) {
        await SharePlus.instance.share(ShareParams(text: message));
      }
      for (final entry in reportIds) {
        await _repository.updateReportStatus(
          reportId: entry.reportId,
          recordId: entry.recordId,
          status: 'handoff_requested',
          handedOff: true,
        );
      }
      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Отчёт за день передан в приложение'),
          content: const Text(
            'LZakup не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь его отправленным.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Пока не отправлен'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Отметить отправленным'),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        for (final entry in reportIds) {
          await _repository.updateReportStatus(
            reportId: entry.reportId,
            recordId: entry.recordId,
            status: 'confirmed_sent',
            confirmedSent: true,
          );
        }
      }
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось подготовить отчёт за день: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingDayReport = false);
    }
  }

  Future<void> _sendReport(Map<String, dynamic> record) async {
    final message = _reportText(record);
    final preview = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Предпросмотр отчёта'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.ios_share),
            label: const Text('Передать'),
          ),
        ],
      ),
    );
    if (preview != true || !mounted) return;

    final recordId = record['id'] as int;
    final phone = (await _repository.loadSetting(
              'production_workplace_report_phone',
            ) ??
            '')
        .trim();
    final channel = (await _repository.loadSetting(
              'production_workplace_report_channel',
            ) ??
            'share')
        .trim();
    final reportId = await _repository.saveReport(
      recordId: recordId,
      channel: channel,
      recipient: phone,
      messageText: message,
    );

    var opened = false;
    try {
      if (channel == 'sms' && phone.isNotEmpty) {
        final uri = Uri(
          scheme: 'sms',
          path: phone,
          queryParameters: {'body': message},
        );
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else if (channel == 'telegram' && phone.isNotEmpty) {
        final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
        final uri = Uri.parse(
          'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
          '&text=${Uri.encodeQueryComponent(message)}',
        );
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!opened) {
          final fallback = Uri.https('t.me', '/share/url', {'text': message});
          opened = await launchUrl(
            fallback,
            mode: LaunchMode.externalApplication,
          );
        }
      }
    } catch (_) {
      opened = false;
    }

    if (!opened) {
      await SharePlus.instance.share(ShareParams(text: message));
    }
    await _repository.updateReportStatus(
      reportId: reportId,
      recordId: recordId,
      status: 'handoff_requested',
      handedOff: true,
    );
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт передан в приложение'),
        content: const Text(
          'LZakup не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь это здесь.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Пока не отправлен'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отметить отправленным'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _repository.updateReportStatus(
        reportId: reportId,
        recordId: recordId,
        status: 'confirmed_sent',
        confirmedSent: true,
      );
    }
    await _load();
  }

  Future<void> _syncRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    if (recordId == null || _syncingRecordIds.contains(recordId)) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Синхронизировать запись?'),
        content: const Text(
          'Списание будет отправлено одним документом, остальные операции — отдельными документами. После отправки документы будут автоматически проведены в МойСклад.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Начать отправку'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;

    setState(() => _syncingRecordIds.add(recordId));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Отправка запущена последовательно. Можно вернуться в календарь позже.'),
      ),
    );
    // Intentionally not awaited: navigation away from this page does not cancel
    // the sequential Dart task while the app process remains alive.
    _runSyncInBackground(recordId);
  }

  Future<void> _runSyncInBackground(int recordId) async {
    try {
      final result = await ProductionWorkplaceSyncService().syncRecord(recordId);
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.message +
                (result.errors.isEmpty ? '' : ' ${result.errors.length} поз. требуют внимания.'),
          ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Синхронизация прервана: $error')),
      );
    }
  }

  String _reportStatusText(Map<String, dynamic> record) {
    switch (record['report_status']?.toString()) {
      case 'prepared':
        return 'Отчёт подготовлен, не передан';
      case 'handoff_requested':
        return 'Отчёт передан в приложение, отправка не подтверждена';
      case 'confirmed_sent':
        return 'Отчёт отмечен отправленным';
      case 'not_sent':
      case 'error':
        return 'Отчёт требует отправки';
      default:
        return 'Отчёт ещё не создавался';
    }
  }

  Future<void> _showRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    final reports = recordId == null
        ? <Map<String, dynamic>>[]
        : await _repository.getReportsForRecord(recordId);
    if (!mounted) return;
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final currentProcessingProducts = <int, List<Map<String, dynamic>>>{};
    final processingQuantityErrors = <int, String>{};
    if (record['record_type'] == 'processing') {
      for (final item in items) {
        final itemId = item['id'] as int?;
        if (itemId == null ||
            item['sync_status']?.toString() != 'synced' ||
            (item['moysklad_document_id']?.toString().trim() ?? '').isEmpty) {
          continue;
        }
        try {
          currentProcessingProducts[itemId] =
              await _syncService.getCurrentProcessingProducts(item);
        } catch (error) {
          processingQuantityErrors[itemId] = error.toString();
        }
      }
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(record['title']?.toString() ?? 'Запись'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${record['employee_role']} ${record['employee_name']}'),
                const SizedBox(height: 8),
                Text('Синхронизация: ${_statusText(record)}'),
                const SizedBox(height: 4),
                Text(_reportStatusText(record)),
                if (reports.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('История отчётов', style: Theme.of(context).textTheme.titleSmall),
                  for (final report in reports)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(report['channel']?.toString() ?? 'Отчёт'),
                      subtitle: Text(
                        '${report['status'] ?? 'без статуса'} • ${report['created_at'] ?? ''}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Удалить отчёт',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          final confirmed = await showDialog<bool>(
                            context: this.context,
                            builder: (dialogContext) => AlertDialog(
                              title: const Text('Удалить отчёт?'),
                              content: const Text('Отчёт будет удалён из локальной истории независимо от того, был ли он уже передан во внешнее приложение.'),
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
                          if (confirmed != true || recordId == null || !mounted) return;
                          await _repository.deleteReport(report['id'] as int, recordId);
                          if (mounted) {
                            Navigator.of(this.context).pop();
                            await _load();
                          }
                        },
                      ),
                    ),
                ],
                const Divider(height: 24),
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.check_circle_outline, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item['item_name']?.toString() ??
                                    item['moysklad_plan_name']?.toString() ??
                                    'Работа',
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              Text(
                                'В приложении: ${_formatQuantity(
                                  (item['quantity'] as num? ?? 0) *
                                      ((_decodeConfig(item['config_json'])['piecesPerWhole'] as num?)?.toDouble() ?? 1),
                                  ((_decodeConfig(item['config_json'])['piecesPerWhole'] as num?)?.toDouble() ?? 1) == 1
                                      ? item['quantity_unit']
                                      : _decodeConfig(item['config_json'])['outputUnit'] ?? item['quantity_unit'],
                                )}',
                              ),
                              if (item['id'] is int &&
                                  currentProcessingProducts.containsKey(item['id'])) ...[
                                for (final remoteProduct
                                    in currentProcessingProducts[item['id']]!)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Text(
                                      'Текущее количество в МойСклад: '
                                      '${((remoteProduct['assortment'] as Map?)?['name'] ?? 'Продукция')}: '
                                      '${_formatQuantity(
                                        remoteProduct['quantity'],
                                        ((remoteProduct['assortment'] as Map?)?['uom'] as Map?)?['name'] ??
                                            _decodeConfig(item['config_json'])['outputUnit'] ??
                                            item['quantity_unit'],
                                      )}',
                                      style: TextStyle(
                                        color: Theme.of(context).colorScheme.tertiary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ],
                              if (item['id'] is int &&
                                  processingQuantityErrors.containsKey(item['id']))
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    'Не удалось проверить количество в МойСклад: '
                                    '${processingQuantityErrors[item['id']]}',
                                    style: TextStyle(
                                      color: Theme.of(context).colorScheme.error,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 3),
                              Text(
                                _itemSyncText(item),
                                style: TextStyle(
                                  color: _itemSyncColor(context, item),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              Navigator.pop(context);
              if (!mounted) return;
              final changed = await Navigator.of(this.context).push<bool>(
                MaterialPageRoute<bool>(
                  builder: (_) => ProductionRecordEditPage(record: record),
                ),
              );
              if (changed == true && mounted) await _load();
            },
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Изменить'),
          ),
        ],
      ),
    );
  }


  Widget _buildCompactWeek(ColorScheme colors) {
    final monday = _selectedDate.subtract(
      Duration(days: _selectedDate.weekday - DateTime.monday),
    );
    const weekdays = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
    return Material(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        child: Row(
          children: [
            for (var index = 0; index < 7; index++)
              Expanded(
                child: Builder(
                  builder: (context) {
                    final day = monday.add(Duration(days: index));
                    final selected = _dateKey(day) == _dateKey(_selectedDate);
                    final today = _dateKey(day) == _dateKey(DateTime.now());
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        setState(() => _selectedDate = day);
                        await _load();
                      },
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        decoration: BoxDecoration(
                          color: selected ? colors.primaryContainer : null,
                          borderRadius: BorderRadius.circular(12),
                          border: today && !selected
                              ? Border.all(color: colors.primary)
                              : null,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(weekdays[index], style: Theme.of(context).textTheme.labelSmall),
                            const SizedBox(height: 3),
                            Text(
                              '${day.day}',
                              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                                color: selected ? colors.onPrimaryContainer : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final activeRecords = <Map<String, dynamic>>[];
    final deletedItems = <Map<String, dynamic>>[];
    for (final sourceRecord in _records) {
      final activeItems = <Map<String, dynamic>>[];
      var hasDeletedOperations = false;
      for (final rawItem in (sourceRecord['items'] as List? ?? const [])) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        if (item['sync_status']?.toString() == 'deleted') {
          hasDeletedOperations = true;
          deletedItems.add({'record': sourceRecord, 'item': item});
        } else {
          activeItems.add(item);
        }
      }
      if (activeItems.isNotEmpty) {
        activeRecords.add({
          ...sourceRecord,
          'items': activeItems,
          'has_deleted_operations': hasDeletedOperations,
        });
      }
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Календарь цеха'),
      ),
      body: Column(
        children: [
          AnimatedSize(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: _calendarExpanded
                ? Card(
                    margin: EdgeInsets.zero,
                    child: CalendarDatePicker(
                      initialDate: _selectedDate,
                      firstDate: DateTime(DateTime.now().year - 3),
                      lastDate: DateTime(DateTime.now().year + 3),
                      onDateChanged: (date) async {
                        setState(() => _selectedDate = date);
                        await _load();
                      },
                    ),
                  )
                : _buildCompactWeek(colors),
          ),
          Align(
            alignment: Alignment.center,
            child: IconButton(
              tooltip: _calendarExpanded ? 'Свернуть календарь' : 'Развернуть календарь',
              onPressed: () => setState(() => _calendarExpanded = !_calendarExpanded),
              icon: Icon(_calendarExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down),
            ),
          ),
          if (!_loading &&
              _records.any((record) => record['record_type'] != 'writeoff'))
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _sendingDayReport ? null : _sendDayReport,
                  icon: _sendingDayReport
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_outlined),
                  label: const Text('Отправить работы за день'),
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!, textAlign: TextAlign.center))
                    : activeRecords.isEmpty && deletedItems.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(28),
                              child: Text(
                                'На эту дату записей пока нет.\n'
                                'Можно добавить ручную работу или заполнить сохранённый список.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.separated(
                              padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                              itemCount: activeRecords.length +
                                  (deletedItems.isEmpty ? 0 : deletedItems.length + 1),
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, index) {
                                if (index >= activeRecords.length) {
                                  if (index == activeRecords.length) {
                                    return Padding(
                                      padding: const EdgeInsets.fromLTRB(4, 18, 4, 4),
                                      child: Text(
                                        'Удалённые',
                                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    );
                                  }
                                  final entry = deletedItems[index - activeRecords.length - 1];
                                  final record = Map<String, dynamic>.from(entry['record'] as Map);
                                  final item = Map<String, dynamic>.from(entry['item'] as Map);
                                  return Card(
                                    child: ListTile(
                                      leading: Icon(Icons.delete_outline, color: colors.error),
                                      title: Text(
                                        item['item_name']?.toString() ??
                                            item['moysklad_plan_name']?.toString() ??
                                            'Техоперация',
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                      subtitle: Text(
                                        '${_formatQuantity(item['quantity'], item['quantity_unit'])} • '
                                        '${record['employee_role'] ?? ''} ${record['employee_name'] ?? ''}',
                                      ),
                                      trailing: Text(
                                        'В корзине',
                                        style: TextStyle(
                                          color: colors.error,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                final record = activeRecords[index];
                                final items = (record['items'] as List? ?? const [])
                                    .whereType<Map>()
                                    .map((item) => Map<String, dynamic>.from(item))
                                    .toList();
                                return Card(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                                    child: Column(
                                      children: [
                                        ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          leading: CircleAvatar(
                                            child: Icon(
                                              record['record_type'] == 'writeoff'
                                                  ? Icons.remove_circle_outline
                                                  : record['record_type'] == 'manual'
                                                      ? Icons.edit_note
                                                      : Icons.precision_manufacturing_outlined,
                                            ),
                                          ),
                                          title: Text(
                                            record['title']?.toString() ?? 'Работа',
                                            style: const TextStyle(fontWeight: FontWeight.w700),
                                          ),
                                          subtitle: Text(
                                            '${record['employee_role']} ${record['employee_name']}\n'
                                            '${items.length} поз. • ${_statusText(record)}',
                                          ),
                                          isThreeLine: true,
                                          onTap: () => _showRecord(record),
                                        ),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: Wrap(
                                            spacing: 8,
                                            children: [
                                              for (final item in items.take(3))
                                                ActionChip(
                                                  label: Text(
                                                    '${item['item_name'] ?? 'Работа'}: ${_formatQuantity(item['quantity'], item['quantity_unit'])} • ${_itemSyncText(item)}',
                                                  ),
                                                  onPressed: () => _showRecord(record),
                                                ),
                                              if (items.length > 3)
                                                Chip(label: Text('+${items.length - 3}')),
                                            ],
                                          ),
                                        ),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: Text(
                                            _statusText(record),
                                            style: TextStyle(
                                              color: _statusColor(context, record),
                                              fontWeight: FontWeight.w600,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          alignment: WrapAlignment.start,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          spacing: 0,
                                          runSpacing: 0,
                                          children: [
                                            if (_syncingRecordIds.contains(record['id']))
                                              const Padding(
                                                padding: EdgeInsets.symmetric(horizontal: 8),
                                                child: SizedBox(
                                                  width: 18,
                                                  height: 18,
                                                  child: CircularProgressIndicator(strokeWidth: 2),
                                                ),
                                              )
                                            else if (items.any((item) => const {
                                              'local',
                                              'pending',
                                              'pending_update',
                                              'error',
                                            }.contains(item['sync_status']?.toString())))
                                              TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                                  minimumSize: const Size(0, 36),
                                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                  visualDensity: VisualDensity.compact,
                                                ),
                                                onPressed: () => _syncRecord(record),
                                                icon: const Icon(Icons.cloud_upload_outlined, size: 17),
                                                label: const Text('Синхронизировать', style: TextStyle(fontSize: 12)),
                                              ),
                                            if (record['record_type'] != 'writeoff')
                                              TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                                  minimumSize: const Size(0, 36),
                                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                  visualDensity: VisualDensity.compact,
                                                ),
                                                onPressed: () => _sendReport(record),
                                                icon: const Icon(Icons.send_outlined, size: 17),
                                                label: const Text('Отчёт', style: TextStyle(fontSize: 12)),
                                              ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                              tooltip: 'Редактировать запись и документы МойСклад',
                                              onPressed: _syncingRecordIds.contains(record['id'])
                                                  ? null
                                                  : () async {
                                                      final changed = await Navigator.of(context).push<bool>(
                                                        MaterialPageRoute<bool>(
                                                          builder: (_) => ProductionRecordEditPage(record: record),
                                                        ),
                                                      );
                                                      if (changed == true && mounted) await _load();
                                                    },
                                              icon: const Icon(Icons.edit_outlined),
                                            ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                              tooltip: 'Удалить запись и связанные документы',
                                              onPressed: _syncingRecordIds.contains(record['id'])
                                                  ? null
                                                  : () => _deleteRecordLocally(record),
                                              icon: const Icon(Icons.delete_outline),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                              ),
                            ),
                          ),
        ],
      ),
    );
  }
}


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
  final TextEditingController _sourceQuantityController = TextEditingController();
  final List<TextEditingController> _quantityControllers = [];
  final List<Map<String, dynamic>> _items = [];
  DateTime _workDate = DateTime.now();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _titleController.text = widget.record['title']?.toString() ?? '';
    _workDate = DateTime.tryParse(
          widget.record['work_date']?.toString() ?? '',
        ) ??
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
      _sourceQuantityController.text = config['sourceQuantity']?.toString() ?? '';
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
    final name = item['item_name']?.toString() ??
        item['moysklad_plan_name']?.toString() ?? 'позицию';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить позицию?'),
        content: Text(
          'Будет удалена только «$name». Остальные позиции записи сохранятся. '
          'Если позиция уже отправлена в МойСклад, соответствующая позиция документа также будет удалена.',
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
    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      await _syncService.deleteRecordItemDocument(recordId: recordId, item: item);
      await _repository.deleteRecordItemLocally(
        item['id'] as int,
        recordId,
      );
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Позиция удалена.')),
      );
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

  Future<void> _save() async {
    if (_saving) return;
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('В записи должна остаться хотя бы одна позиция.')),
      );
      return;
    }
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Укажи название записи.')),
      );
      return;
    }
    final quantities = <double>[];
    for (var index = 0; index < _items.length; index++) {
      final quantity = double.tryParse(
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
        ? (double.tryParse(_sourceQuantityController.text.trim().replaceAll(',', '.')) ?? 0)
        : 0.0;
    final firstConfig = _items.isEmpty
        ? <String, dynamic>{}
        : _decodeConfig(_items.first['config_json']);
    if (isProcessing) {
      final validation = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: sourceQuantity,
        inputUnit: firstConfig['sourceUnit']?.toString() ?? 'кг',
        maxTotalOutputPerInput:
            (firstConfig['maxTotalOutputPerInput'] as num?)?.toDouble(),
        outputs: [
          for (var index = 0; index < _items.length; index++)
            ProcessingOutputQuantity(
              name: _items[index]['item_name']?.toString() ?? 'Выход',
              quantity: quantities[index] *
                  (((_decodeConfig(_items[index]['config_json'])['piecesPerWhole']) as num?)?.toDouble() ?? 1),
              unit: _decodeConfig(_items[index]['config_json'])['outputUnit']?.toString() ??
                  _items[index]['quantity_unit']?.toString() ??
                  '',
            ),
        ],
      );
      if (!validation.isValid) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(validation.message)),
        );
        return;
      }
    }

    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      await _repository.updateRecord(
        recordId: recordId,
        workDate: _dateKey(_workDate),
        title: title,
      );
      var hasMoySkladItems = false;
      for (var index = 0; index < _items.length; index++) {
        final item = _items[index];
        final config = _decodeConfig(item['config_json']);
        if (isProcessing) config['sourceQuantity'] = sourceQuantity;
        final needsMoySklad = config['needsMoySklad'] != false &&
            item['item_type'] != 'manual';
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

      if (!mounted) return;
      if (hasMoySkladItems) {
        final send = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('Обновить МойСклад?'),
            content: const Text(
              'Изменения сохранены в календаре. После подтверждения приложение обновит связанные документы, а для позиций без документа создаст новые проведённые документы. Повторных документов для уже связанных позиций создавать не будет.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Позже'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Обновить документы'),
              ),
            ],
          ),
        );
        if (send == true && mounted) {
          final result = await _syncService.syncRecord(recordId);
          if (mounted) {
            await showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                title: Text(result.success ? 'Обновление завершено' : 'Есть ошибки'),
                content: Text(result.message +
                    (result.errors.isEmpty
                        ? ''
                        : '\n\n${result.errors.join('\n')}')),
                actions: [
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('ОК'),
                  ),
                ],
              ),
            );
          }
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
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => FocusScope.of(context).nextFocus(),
              decoration: InputDecoration(
                labelText: 'Количество исходного продукта',
                suffixText: _items.isEmpty
                    ? ''
                    : _decodeConfig(_items.first['config_json'])['sourceUnit']?.toString() ?? 'кг',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            'Позиции',
            style: Theme.of(context).textTheme.titleLarge,
          ),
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
                                _items[index]['moysklad_plan_name']?.toString() ??
                                'Работа',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Удалить эту позицию',
                          visualDensity: VisualDensity.compact,
                          onPressed: _saving ? null : () => _deleteItem(index),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _quantityControllers[index],
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                      decoration: InputDecoration(
                        labelText: 'Количество',
                        suffixText:
                            _items[index]['quantity_unit']?.toString() ?? '',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    if ((_items[index]['moysklad_document_id']?.toString() ?? '')
                        .isNotEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          'Связанный документ МойСклад будет обновлён после подтверждения.',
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
), '');
    return '$formatted ${unit?.toString() ?? ''}'.trim();
  }

  bool _processingQuantityDiffers(
    Map<String, dynamic> item,
    Map<String, dynamic> remoteProduct,
  ) {
    final config = _decodeConfig(item['config_json']);
    final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
    final appQuantity = ((item['quantity'] as num?)?.toDouble() ?? 0) * multiplier;
    final remoteQuantity =
        (remoteProduct['quantity'] as num?)?.toDouble() ??
            double.tryParse(remoteProduct['quantity']?.toString() ?? '') ??
            0;
    return (appQuantity - remoteQuantity).abs() > 0.000001;
  }
  String _statusText(Map<String, dynamic> record) {
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        (record['items'] as List? ?? const []).any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
    if (hasDeletedOperations) return 'Техоперации в корзине';
    switch (record['sync_status']?.toString()) {
      case 'synced':
        return 'Синхронизировано с МойСклад';
      case 'error':
        return 'Ошибка синхронизации';
      case 'pending':
      case 'local':
        return 'Не синхронизировано';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Локальная запись';
    }
  }

  String _itemSyncText(Map<String, dynamic> item) {
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return 'Проведено в МойСклад';
      case 'error':
        return 'Ошибка отправки';
      case 'deleted':
        return 'Техоперация в корзине';
      case 'pending':
      case 'pending_update':
      case 'local':
        return 'Ожидает отправки';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Ещё не отправлено';
    }
  }

  Color _itemSyncColor(BuildContext context, Map<String, dynamic> item) {
    final colors = Theme.of(context).colorScheme;
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return colors.primary;
      case 'error':
      case 'deleted':
        return colors.error;
      default:
        return colors.onSurfaceVariant;
    }
  }

  Color _statusColor(BuildContext context, Map<String, dynamic> record) {
    final colors = Theme.of(context).colorScheme;
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        (record['items'] as List? ?? const []).any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
    if (hasDeletedOperations) return colors.error;
    switch (record['sync_status']?.toString()) {
      case 'error':
        return colors.error;
      case 'pending':
      case 'local':
        return colors.tertiary;
      default:
        return colors.primary;
    }
  }

  String _reportText(Map<String, dynamic> record) {
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .where((item) => item['sync_status']?.toString() != 'deleted')
        .toList();
    final lines = <String>[
      '${record['employeeRole'] ?? record['employee_role'] ?? 'Сотрудник'} '
          '${record['employeeName'] ?? record['employee_name'] ?? ''}'.trim(),
      'Дата: ${_displayDate(_selectedDate)}',
      '',
    ];
    if (record['record_type'] == 'processing' && items.isNotEmpty) {
      final config = _decodeConfig(items.first['config_json']);
      final sourceQuantity = (config['sourceQuantity'] as num?)?.toDouble() ?? 0;
      lines.add(
        'Исходный продукт: ${config['sourceProductName'] ?? 'Не указан'} — '
        '${_formatQuantity(sourceQuantity, config['sourceUnit'] ?? '')}',
      );
      lines.add('');
    }
    lines.add('Выполнено:');
    for (final item in items) {
      lines.add(
        '• ${item['item_name'] ?? item['moysklad_plan_name'] ?? 'Работа'} — '
        '${_formatQuantity(item['quantity'], item['quantity_unit'])}',
      );
      final config = _decodeConfig(item['config_json']);
      final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
      if ((multiplier - 1).abs() > 0.000001) {
        final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
        lines.add(
          '  В МойСклад: ${_formatQuantity(quantity * multiplier, config['outputUnit'] ?? '')}',
        );
      }
    }
    return lines.join('\n');
  }

  Map<String, dynamic> _decodeConfig(Object? value) {
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  String _dayReportText(List<Map<String, dynamic>> records) {
    final first = records.first;
    final employee = [
      first['employee_role']?.toString().trim() ?? '',
      first['employee_name']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    final date = first['work_date']?.toString() ?? '';
    final lines = <String>[
      'Кондитер: ${employee.isEmpty ? 'Не указан' : employee}',
      'Дата: $date',
      '',
      'Выполнено:',
    ];
    for (final record in records) {
      final items = (record['items'] as List? ?? const [])
          .whereType<Map>()
          .where((item) => item['sync_status']?.toString() != 'deleted');
      for (final raw in items) {
        final item = Map<String, dynamic>.from(raw);
        final name = item['item_name']?.toString().trim().isNotEmpty == true
            ? item['item_name'].toString()
            : item['moysklad_plan_name']?.toString() ?? record['title']?.toString() ?? 'Работа';
        lines.add('• $name — ${_formatQuantity(item['quantity'], item['quantity_unit'])}');
        final config = _decodeConfig(item['config_json']);
        final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
        if ((multiplier - 1).abs() > 0.000001) {
          final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
          lines.add('  В МойСклад: ${_formatQuantity(quantity * multiplier, config['outputUnit'] ?? '')}');
        }
      }
    }
    return lines.join('\n');
  }

  Future<void> _sendDayReport() async {
    final records = _records
        .where((record) => record['record_type'] != 'writeoff')
        .map((record) => {
              ...record,
              'items': (record['items'] as List? ?? const [])
                  .whereType<Map>()
                  .where((item) => item['sync_status']?.toString() != 'deleted')
                  .toList(),
            })
        .where((record) => (record['items'] as List).isNotEmpty)
        .toList();
    if (records.isEmpty || _sendingDayReport) return;

    final message = _dayReportText(records);
    final preview = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт за день'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.ios_share),
            label: const Text('Передать'),
          ),
        ],
      ),
    );
    if (preview != true || !mounted) return;

    setState(() => _sendingDayReport = true);
    try {
      final phone = (await _repository.loadSetting(
                'production_workplace_report_phone',
              ) ??
              '')
          .trim();
      final channel = (await _repository.loadSetting(
                'production_workplace_report_channel',
              ) ??
              'share')
          .trim();
      final reportIds = <({int reportId, int recordId})>[];
      for (final record in records) {
        final recordId = record['id'] as int;
        final reportId = await _repository.saveReport(
          recordId: recordId,
          channel: channel,
          recipient: phone,
          messageText: message,
        );
        reportIds.add((reportId: reportId, recordId: recordId));
      }

      var opened = false;
      try {
        if (channel == 'sms' && phone.isNotEmpty) {
          final uri = Uri(
            scheme: 'sms',
            path: phone,
            queryParameters: {'body': message},
          );
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        } else if (channel == 'telegram' && phone.isNotEmpty) {
          final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
          final uri = Uri.parse(
            'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
            '&text=${Uri.encodeQueryComponent(message)}',
          );
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
          if (!opened) {
            final fallback = Uri.https('t.me', '/share/url', {'text': message});
            opened = await launchUrl(
              fallback,
              mode: LaunchMode.externalApplication,
            );
          }
        }
      } catch (_) {
        opened = false;
      }

      if (!opened) {
        await SharePlus.instance.share(ShareParams(text: message));
      }
      for (final entry in reportIds) {
        await _repository.updateReportStatus(
          reportId: entry.reportId,
          recordId: entry.recordId,
          status: 'handoff_requested',
          handedOff: true,
        );
      }
      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Отчёт за день передан в приложение'),
          content: const Text(
            'LZakup не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь его отправленным.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Пока не отправлен'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Отметить отправленным'),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        for (final entry in reportIds) {
          await _repository.updateReportStatus(
            reportId: entry.reportId,
            recordId: entry.recordId,
            status: 'confirmed_sent',
            confirmedSent: true,
          );
        }
      }
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось подготовить отчёт за день: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingDayReport = false);
    }
  }

  Future<void> _sendReport(Map<String, dynamic> record) async {
    final message = _reportText(record);
    final preview = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Предпросмотр отчёта'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.ios_share),
            label: const Text('Передать'),
          ),
        ],
      ),
    );
    if (preview != true || !mounted) return;

    final recordId = record['id'] as int;
    final phone = (await _repository.loadSetting(
              'production_workplace_report_phone',
            ) ??
            '')
        .trim();
    final channel = (await _repository.loadSetting(
              'production_workplace_report_channel',
            ) ??
            'share')
        .trim();
    final reportId = await _repository.saveReport(
      recordId: recordId,
      channel: channel,
      recipient: phone,
      messageText: message,
    );

    var opened = false;
    try {
      if (channel == 'sms' && phone.isNotEmpty) {
        final uri = Uri(
          scheme: 'sms',
          path: phone,
          queryParameters: {'body': message},
        );
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else if (channel == 'telegram' && phone.isNotEmpty) {
        final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
        final uri = Uri.parse(
          'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
          '&text=${Uri.encodeQueryComponent(message)}',
        );
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!opened) {
          final fallback = Uri.https('t.me', '/share/url', {'text': message});
          opened = await launchUrl(
            fallback,
            mode: LaunchMode.externalApplication,
          );
        }
      }
    } catch (_) {
      opened = false;
    }

    if (!opened) {
      await SharePlus.instance.share(ShareParams(text: message));
    }
    await _repository.updateReportStatus(
      reportId: reportId,
      recordId: recordId,
      status: 'handoff_requested',
      handedOff: true,
    );
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт передан в приложение'),
        content: const Text(
          'LZakup не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь это здесь.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Пока не отправлен'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отметить отправленным'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _repository.updateReportStatus(
        reportId: reportId,
        recordId: recordId,
        status: 'confirmed_sent',
        confirmedSent: true,
      );
    }
    await _load();
  }

  Future<void> _syncRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    if (recordId == null || _syncingRecordIds.contains(recordId)) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Синхронизировать запись?'),
        content: const Text(
          'Списание будет отправлено одним документом, остальные операции — отдельными документами. После отправки документы будут автоматически проведены в МойСклад.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Начать отправку'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;

    setState(() => _syncingRecordIds.add(recordId));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Отправка запущена последовательно. Можно вернуться в календарь позже.'),
      ),
    );
    // Intentionally not awaited: navigation away from this page does not cancel
    // the sequential Dart task while the app process remains alive.
    _runSyncInBackground(recordId);
  }

  Future<void> _runSyncInBackground(int recordId) async {
    try {
      final result = await ProductionWorkplaceSyncService().syncRecord(recordId);
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.message +
                (result.errors.isEmpty ? '' : ' ${result.errors.length} поз. требуют внимания.'),
          ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Синхронизация прервана: $error')),
      );
    }
  }

  String _reportStatusText(Map<String, dynamic> record) {
    switch (record['report_status']?.toString()) {
      case 'prepared':
        return 'Отчёт подготовлен, не передан';
      case 'handoff_requested':
        return 'Отчёт передан в приложение, отправка не подтверждена';
      case 'confirmed_sent':
        return 'Отчёт отмечен отправленным';
      case 'not_sent':
      case 'error':
        return 'Отчёт требует отправки';
      default:
        return 'Отчёт ещё не создавался';
    }
  }

  Future<void> _showRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    final reports = recordId == null
        ? <Map<String, dynamic>>[]
        : await _repository.getReportsForRecord(recordId);
    if (!mounted) return;
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final currentProcessingProducts = <int, List<Map<String, dynamic>>>{};
    final processingQuantityErrors = <int, String>{};
    if (record['record_type'] == 'processing') {
      for (final item in items) {
        final itemId = item['id'] as int?;
        if (itemId == null ||
            item['sync_status']?.toString() != 'synced' ||
            (item['moysklad_document_id']?.toString().trim() ?? '').isEmpty) {
          continue;
        }
        try {
          currentProcessingProducts[itemId] =
              await _syncService.getCurrentProcessingProducts(item);
        } catch (error) {
          processingQuantityErrors[itemId] = error.toString();
        }
      }
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(record['title']?.toString() ?? 'Запись'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${record['employee_role']} ${record['employee_name']}'),
                const SizedBox(height: 8),
                Text('Синхронизация: ${_statusText(record)}'),
                const SizedBox(height: 4),
                Text(_reportStatusText(record)),
                if (reports.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('История отчётов', style: Theme.of(context).textTheme.titleSmall),
                  for (final report in reports)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(report['channel']?.toString() ?? 'Отчёт'),
                      subtitle: Text(
                        '${report['status'] ?? 'без статуса'} • ${report['created_at'] ?? ''}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Удалить отчёт',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          final confirmed = await showDialog<bool>(
                            context: this.context,
                            builder: (dialogContext) => AlertDialog(
                              title: const Text('Удалить отчёт?'),
                              content: const Text('Отчёт будет удалён из локальной истории независимо от того, был ли он уже передан во внешнее приложение.'),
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
                          if (confirmed != true || recordId == null || !mounted) return;
                          await _repository.deleteReport(report['id'] as int, recordId);
                          if (mounted) {
                            Navigator.of(this.context).pop();
                            await _load();
                          }
                        },
                      ),
                    ),
                ],
                const Divider(height: 24),
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.check_circle_outline, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item['item_name']?.toString() ??
                                    item['moysklad_plan_name']?.toString() ??
                                    'Работа',
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              Text(
                                'В приложении: ${_formatQuantity(
                                  (item['quantity'] as num? ?? 0) *
                                      ((_decodeConfig(item['config_json'])['piecesPerWhole'] as num?)?.toDouble() ?? 1),
                                  _decodeConfig(item['config_json'])['outputUnit'] ?? item['quantity_unit'],
                                )}',
                              ),
                              if (item['id'] is int &&
                                  currentProcessingProducts.containsKey(item['id']) &&
                                  currentProcessingProducts[item['id']]!.isEmpty)
                                const Padding(
                                  padding: EdgeInsets.only(top: 3),
                                  child: Text('В МойСклад не найдены выходные позиции.'),
                                ),
                              if (item['id'] is int &&
                                  currentProcessingProducts.containsKey(item['id'])) ...[
                                for (final remoteProduct
                                    in currentProcessingProducts[item['id']]!)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Text(
                                      'Текущее количество в МойСклад: '
                                      '${((remoteProduct['assortment'] as Map?)?['name'] ?? 'Продукция')}: '
                                      '${_formatQuantity(
                                        remoteProduct['quantity'],
                                        ((remoteProduct['assortment'] as Map?)?['uom'] as Map?)?['name'] ??
                                            _decodeConfig(item['config_json'])['outputUnit'] ??
                                            item['quantity_unit'],
                                      )}',
                                      style: TextStyle(
                                        color: _processingQuantityDiffers(item, remoteProduct)
                                            ? Theme.of(context).colorScheme.error
                                            : Theme.of(context).colorScheme.tertiary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ],
                              if (item['id'] is int &&
                                  processingQuantityErrors.containsKey(item['id']))
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    'Не удалось проверить количество в МойСклад: '
                                    '${processingQuantityErrors[item['id']]}',
                                    style: TextStyle(
                                      color: Theme.of(context).colorScheme.error,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 3),
                              Text(
                                _itemSyncText(item),
                                style: TextStyle(
                                  color: _itemSyncColor(context, item),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              Navigator.pop(context);
              if (!mounted) return;
              final changed = await Navigator.of(this.context).push<bool>(
                MaterialPageRoute<bool>(
                  builder: (_) => ProductionRecordEditPage(record: record),
                ),
              );
              if (changed == true && mounted) await _load();
            },
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Изменить'),
          ),
        ],
      ),
    );
  }


  Widget _buildCompactWeek(ColorScheme colors) {
    final monday = _selectedDate.subtract(
      Duration(days: _selectedDate.weekday - DateTime.monday),
    );
    const weekdays = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
    return Material(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        child: Row(
          children: [
            for (var index = 0; index < 7; index++)
              Expanded(
                child: Builder(
                  builder: (context) {
                    final day = monday.add(Duration(days: index));
                    final selected = _dateKey(day) == _dateKey(_selectedDate);
                    final today = _dateKey(day) == _dateKey(DateTime.now());
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        setState(() => _selectedDate = day);
                        await _load();
                      },
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        decoration: BoxDecoration(
                          color: selected ? colors.primaryContainer : null,
                          borderRadius: BorderRadius.circular(12),
                          border: today && !selected
                              ? Border.all(color: colors.primary)
                              : null,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(weekdays[index], style: Theme.of(context).textTheme.labelSmall),
                            const SizedBox(height: 3),
                            Text(
                              '${day.day}',
                              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                                color: selected ? colors.onPrimaryContainer : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final activeRecords = <Map<String, dynamic>>[];
    final deletedItems = <Map<String, dynamic>>[];
    for (final sourceRecord in _records) {
      final activeItems = <Map<String, dynamic>>[];
      var hasDeletedOperations = false;
      for (final rawItem in (sourceRecord['items'] as List? ?? const [])) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        if (item['sync_status']?.toString() == 'deleted') {
          hasDeletedOperations = true;
          deletedItems.add({'record': sourceRecord, 'item': item});
        } else {
          activeItems.add(item);
        }
      }
      if (activeItems.isNotEmpty) {
        activeRecords.add({
          ...sourceRecord,
          'items': activeItems,
          'has_deleted_operations': hasDeletedOperations,
        });
      }
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Календарь цеха'),
      ),
      body: Column(
        children: [
          AnimatedSize(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: _calendarExpanded
                ? Card(
                    margin: EdgeInsets.zero,
                    child: CalendarDatePicker(
                      initialDate: _selectedDate,
                      firstDate: DateTime(DateTime.now().year - 3),
                      lastDate: DateTime(DateTime.now().year + 3),
                      onDateChanged: (date) async {
                        setState(() => _selectedDate = date);
                        await _load();
                      },
                    ),
                  )
                : _buildCompactWeek(colors),
          ),
          Align(
            alignment: Alignment.center,
            child: IconButton(
              tooltip: _calendarExpanded ? 'Свернуть календарь' : 'Развернуть календарь',
              onPressed: () => setState(() => _calendarExpanded = !_calendarExpanded),
              icon: Icon(_calendarExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down),
            ),
          ),
          if (!_loading &&
              _records.any((record) => record['record_type'] != 'writeoff'))
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _sendingDayReport ? null : _sendDayReport,
                  icon: _sendingDayReport
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_outlined),
                  label: const Text('Отправить работы за день'),
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!, textAlign: TextAlign.center))
                    : activeRecords.isEmpty && deletedItems.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(28),
                              child: Text(
                                'На эту дату записей пока нет.\n'
                                'Можно добавить ручную работу или заполнить сохранённый список.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.separated(
                              padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                              itemCount: activeRecords.length +
                                  (deletedItems.isEmpty ? 0 : deletedItems.length + 1),
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, index) {
                                if (index >= activeRecords.length) {
                                  if (index == activeRecords.length) {
                                    return Padding(
                                      padding: const EdgeInsets.fromLTRB(4, 18, 4, 4),
                                      child: Text(
                                        'Удалённые',
                                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    );
                                  }
                                  final entry = deletedItems[index - activeRecords.length - 1];
                                  final record = Map<String, dynamic>.from(entry['record'] as Map);
                                  final item = Map<String, dynamic>.from(entry['item'] as Map);
                                  return Card(
                                    child: ListTile(
                                      leading: Icon(Icons.delete_outline, color: colors.error),
                                      title: Text(
                                        item['item_name']?.toString() ??
                                            item['moysklad_plan_name']?.toString() ??
                                            'Техоперация',
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                      subtitle: Text(
                                        '${_formatQuantity(item['quantity'], item['quantity_unit'])} • '
                                        '${record['employee_role'] ?? ''} ${record['employee_name'] ?? ''}',
                                      ),
                                      trailing: Text(
                                        'В корзине',
                                        style: TextStyle(
                                          color: colors.error,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                final record = activeRecords[index];
                                final items = (record['items'] as List? ?? const [])
                                    .whereType<Map>()
                                    .map((item) => Map<String, dynamic>.from(item))
                                    .toList();
                                return Card(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                                    child: Column(
                                      children: [
                                        ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          leading: CircleAvatar(
                                            child: Icon(
                                              record['record_type'] == 'writeoff'
                                                  ? Icons.remove_circle_outline
                                                  : record['record_type'] == 'manual'
                                                      ? Icons.edit_note
                                                      : Icons.precision_manufacturing_outlined,
                                            ),
                                          ),
                                          title: Text(
                                            record['title']?.toString() ?? 'Работа',
                                            style: const TextStyle(fontWeight: FontWeight.w700),
                                          ),
                                          subtitle: Text(
                                            '${record['employee_role']} ${record['employee_name']}\n'
                                            '${items.length} поз. • ${_statusText(record)}',
                                          ),
                                          isThreeLine: true,
                                          onTap: () => _showRecord(record),
                                        ),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: Wrap(
                                            spacing: 8,
                                            children: [
                                              for (final item in items.take(3))
                                                ActionChip(
                                                  label: Text(
                                                    '${item['item_name'] ?? 'Работа'}: ${_formatQuantity(item['quantity'], item['quantity_unit'])} • ${_itemSyncText(item)}',
                                                  ),
                                                  onPressed: () => _showRecord(record),
                                                ),
                                              if (items.length > 3)
                                                Chip(label: Text('+${items.length - 3}')),
                                            ],
                                          ),
                                        ),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: Text(
                                            _statusText(record),
                                            style: TextStyle(
                                              color: _statusColor(context, record),
                                              fontWeight: FontWeight.w600,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          alignment: WrapAlignment.start,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          spacing: 0,
                                          runSpacing: 0,
                                          children: [
                                            if (_syncingRecordIds.contains(record['id']))
                                              const Padding(
                                                padding: EdgeInsets.symmetric(horizontal: 8),
                                                child: SizedBox(
                                                  width: 18,
                                                  height: 18,
                                                  child: CircularProgressIndicator(strokeWidth: 2),
                                                ),
                                              )
                                            else if (items.any((item) => const {
                                              'local',
                                              'pending',
                                              'pending_update',
                                              'error',
                                            }.contains(item['sync_status']?.toString())))
                                              TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                                  minimumSize: const Size(0, 36),
                                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                  visualDensity: VisualDensity.compact,
                                                ),
                                                onPressed: () => _syncRecord(record),
                                                icon: const Icon(Icons.cloud_upload_outlined, size: 17),
                                                label: const Text('Синхронизировать', style: TextStyle(fontSize: 12)),
                                              ),
                                            if (record['record_type'] != 'writeoff')
                                              TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                                  minimumSize: const Size(0, 36),
                                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                  visualDensity: VisualDensity.compact,
                                                ),
                                                onPressed: () => _sendReport(record),
                                                icon: const Icon(Icons.send_outlined, size: 17),
                                                label: const Text('Отчёт', style: TextStyle(fontSize: 12)),
                                              ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                              tooltip: 'Редактировать запись и документы МойСклад',
                                              onPressed: _syncingRecordIds.contains(record['id'])
                                                  ? null
                                                  : () async {
                                                      final changed = await Navigator.of(context).push<bool>(
                                                        MaterialPageRoute<bool>(
                                                          builder: (_) => ProductionRecordEditPage(record: record),
                                                        ),
                                                      );
                                                      if (changed == true && mounted) await _load();
                                                    },
                                              icon: const Icon(Icons.edit_outlined),
                                            ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                              tooltip: 'Удалить запись и связанные документы',
                                              onPressed: _syncingRecordIds.contains(record['id'])
                                                  ? null
                                                  : () => _deleteRecordLocally(record),
                                              icon: const Icon(Icons.delete_outline),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                              ),
                            ),
                          ),
        ],
      ),
    );
  }
}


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
  final TextEditingController _sourceQuantityController = TextEditingController();
  final List<TextEditingController> _quantityControllers = [];
  final List<Map<String, dynamic>> _items = [];
  DateTime _workDate = DateTime.now();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _titleController.text = widget.record['title']?.toString() ?? '';
    _workDate = DateTime.tryParse(
          widget.record['work_date']?.toString() ?? '',
        ) ??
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
      _sourceQuantityController.text = config['sourceQuantity']?.toString() ?? '';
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
    final name = item['item_name']?.toString() ??
        item['moysklad_plan_name']?.toString() ?? 'позицию';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить позицию?'),
        content: Text(
          'Будет удалена только «$name». Остальные позиции записи сохранятся. '
          'Если позиция уже отправлена в МойСклад, соответствующая позиция документа также будет удалена.',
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
    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      await _syncService.deleteRecordItemDocument(recordId: recordId, item: item);
      await _repository.deleteRecordItemLocally(
        item['id'] as int,
        recordId,
      );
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Позиция удалена.')),
      );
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

  Future<void> _save() async {
    if (_saving) return;
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('В записи должна остаться хотя бы одна позиция.')),
      );
      return;
    }
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Укажи название записи.')),
      );
      return;
    }
    final quantities = <double>[];
    for (var index = 0; index < _items.length; index++) {
      final quantity = double.tryParse(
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
        ? (double.tryParse(_sourceQuantityController.text.trim().replaceAll(',', '.')) ?? 0)
        : 0.0;
    final firstConfig = _items.isEmpty
        ? <String, dynamic>{}
        : _decodeConfig(_items.first['config_json']);
    if (isProcessing) {
      final validation = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: sourceQuantity,
        inputUnit: firstConfig['sourceUnit']?.toString() ?? 'кг',
        maxTotalOutputPerInput:
            (firstConfig['maxTotalOutputPerInput'] as num?)?.toDouble(),
        outputs: [
          for (var index = 0; index < _items.length; index++)
            ProcessingOutputQuantity(
              name: _items[index]['item_name']?.toString() ?? 'Выход',
              quantity: quantities[index] *
                  (((_decodeConfig(_items[index]['config_json'])['piecesPerWhole']) as num?)?.toDouble() ?? 1),
              unit: _decodeConfig(_items[index]['config_json'])['outputUnit']?.toString() ??
                  _items[index]['quantity_unit']?.toString() ??
                  '',
            ),
        ],
      );
      if (!validation.isValid) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(validation.message)),
        );
        return;
      }
    }

    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      await _repository.updateRecord(
        recordId: recordId,
        workDate: _dateKey(_workDate),
        title: title,
      );
      var hasMoySkladItems = false;
      for (var index = 0; index < _items.length; index++) {
        final item = _items[index];
        final config = _decodeConfig(item['config_json']);
        if (isProcessing) config['sourceQuantity'] = sourceQuantity;
        final needsMoySklad = config['needsMoySklad'] != false &&
            item['item_type'] != 'manual';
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

      if (!mounted) return;
      if (hasMoySkladItems) {
        final send = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('Обновить МойСклад?'),
            content: const Text(
              'Изменения сохранены в календаре. После подтверждения приложение обновит связанные документы, а для позиций без документа создаст новые проведённые документы. Повторных документов для уже связанных позиций создавать не будет.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Позже'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Обновить документы'),
              ),
            ],
          ),
        );
        if (send == true && mounted) {
          final result = await _syncService.syncRecord(recordId);
          if (mounted) {
            await showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                title: Text(result.success ? 'Обновление завершено' : 'Есть ошибки'),
                content: Text(result.message +
                    (result.errors.isEmpty
                        ? ''
                        : '\n\n${result.errors.join('\n')}')),
                actions: [
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('ОК'),
                  ),
                ],
              ),
            );
          }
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
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => FocusScope.of(context).nextFocus(),
              decoration: InputDecoration(
                labelText: 'Количество исходного продукта',
                suffixText: _items.isEmpty
                    ? ''
                    : _decodeConfig(_items.first['config_json'])['sourceUnit']?.toString() ?? 'кг',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            'Позиции',
            style: Theme.of(context).textTheme.titleLarge,
          ),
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
                                _items[index]['moysklad_plan_name']?.toString() ??
                                'Работа',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Удалить эту позицию',
                          visualDensity: VisualDensity.compact,
                          onPressed: _saving ? null : () => _deleteItem(index),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _quantityControllers[index],
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                      decoration: InputDecoration(
                        labelText: 'Количество',
                        suffixText:
                            _items[index]['quantity_unit']?.toString() ?? '',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    if ((_items[index]['moysklad_document_id']?.toString() ?? '')
                        .isNotEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          'Связанный документ МойСклад будет обновлён после подтверждения.',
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
), '');
    return '$formatted ${unit?.toString() ?? ''}'.trim();
  }

  bool _processingQuantityDiffers(
    Map<String, dynamic> item,
    Map<String, dynamic> remoteProduct,
  ) {
    final config = _decodeConfig(item['config_json']);
    final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
    final appQuantity = ((item['quantity'] as num?)?.toDouble() ?? 0) * multiplier;
    final remoteQuantity =
        (remoteProduct['quantity'] as num?)?.toDouble() ??
            double.tryParse(remoteProduct['quantity']?.toString() ?? '') ??
            0;
    return (appQuantity - remoteQuantity).abs() > 0.000001;
  }

  String _statusText(Map<String, dynamic> record) {
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        (record['items'] as List? ?? const []).any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
    if (hasDeletedOperations) return 'Техоперации в корзине';
    switch (record['sync_status']?.toString()) {
      case 'synced':
        return 'Синхронизировано с МойСклад';
      case 'error':
        return 'Ошибка синхронизации';
      case 'pending':
      case 'local':
        return 'Не синхронизировано';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Локальная запись';
    }
  }

  String _itemSyncText(Map<String, dynamic> item) {
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return 'Проведено в МойСклад';
      case 'error':
        return 'Ошибка отправки';
      case 'deleted':
        return 'Техоперация в корзине';
      case 'pending':
      case 'pending_update':
      case 'local':
        return 'Ожидает отправки';
      case 'not_required':
        return 'Без документа МойСклад';
      default:
        return 'Ещё не отправлено';
    }
  }

  Color _itemSyncColor(BuildContext context, Map<String, dynamic> item) {
    final colors = Theme.of(context).colorScheme;
    switch (item['sync_status']?.toString()) {
      case 'synced':
        return colors.primary;
      case 'error':
      case 'deleted':
        return colors.error;
      default:
        return colors.onSurfaceVariant;
    }
  }

  Color _statusColor(BuildContext context, Map<String, dynamic> record) {
    final colors = Theme.of(context).colorScheme;
    final hasDeletedOperations = record['has_deleted_operations'] == true ||
        (record['items'] as List? ?? const []).any(
          (item) => item is Map && item['sync_status']?.toString() == 'deleted',
        );
    if (hasDeletedOperations) return colors.error;
    switch (record['sync_status']?.toString()) {
      case 'error':
        return colors.error;
      case 'pending':
      case 'local':
        return colors.tertiary;
      default:
        return colors.primary;
    }
  }

  String _reportText(Map<String, dynamic> record) {
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .where((item) => item['sync_status']?.toString() != 'deleted')
        .toList();
    final lines = <String>[
      '${record['employeeRole'] ?? record['employee_role'] ?? 'Сотрудник'} '
          '${record['employeeName'] ?? record['employee_name'] ?? ''}'.trim(),
      'Дата: ${_displayDate(_selectedDate)}',
      '',
    ];
    if (record['record_type'] == 'processing' && items.isNotEmpty) {
      final config = _decodeConfig(items.first['config_json']);
      final sourceQuantity = (config['sourceQuantity'] as num?)?.toDouble() ?? 0;
      lines.add(
        'Исходный продукт: ${config['sourceProductName'] ?? 'Не указан'} — '
        '${_formatQuantity(sourceQuantity, config['sourceUnit'] ?? '')}',
      );
      lines.add('');
    }
    lines.add('Выполнено:');
    for (final item in items) {
      lines.add(
        '• ${item['item_name'] ?? item['moysklad_plan_name'] ?? 'Работа'} — '
        '${_formatQuantity(item['quantity'], item['quantity_unit'])}',
      );
      final config = _decodeConfig(item['config_json']);
      final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
      if ((multiplier - 1).abs() > 0.000001) {
        final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
        lines.add(
          '  В МойСклад: ${_formatQuantity(quantity * multiplier, config['outputUnit'] ?? '')}',
        );
      }
    }
    return lines.join('\n');
  }

  Map<String, dynamic> _decodeConfig(Object? value) {
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  String _dayReportText(List<Map<String, dynamic>> records) {
    final first = records.first;
    final employee = [
      first['employee_role']?.toString().trim() ?? '',
      first['employee_name']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    final date = first['work_date']?.toString() ?? '';
    final lines = <String>[
      'Кондитер: ${employee.isEmpty ? 'Не указан' : employee}',
      'Дата: $date',
      '',
      'Выполнено:',
    ];
    for (final record in records) {
      final items = (record['items'] as List? ?? const [])
          .whereType<Map>()
          .where((item) => item['sync_status']?.toString() != 'deleted');
      for (final raw in items) {
        final item = Map<String, dynamic>.from(raw);
        final name = item['item_name']?.toString().trim().isNotEmpty == true
            ? item['item_name'].toString()
            : item['moysklad_plan_name']?.toString() ?? record['title']?.toString() ?? 'Работа';
        lines.add('• $name — ${_formatQuantity(item['quantity'], item['quantity_unit'])}');
        final config = _decodeConfig(item['config_json']);
        final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
        if ((multiplier - 1).abs() > 0.000001) {
          final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
          lines.add('  В МойСклад: ${_formatQuantity(quantity * multiplier, config['outputUnit'] ?? '')}');
        }
      }
    }
    return lines.join('\n');
  }

  Future<void> _sendDayReport() async {
    final records = _records
        .where((record) => record['record_type'] != 'writeoff')
        .map((record) => {
              ...record,
              'items': (record['items'] as List? ?? const [])
                  .whereType<Map>()
                  .where((item) => item['sync_status']?.toString() != 'deleted')
                  .toList(),
            })
        .where((record) => (record['items'] as List).isNotEmpty)
        .toList();
    if (records.isEmpty || _sendingDayReport) return;

    final message = _dayReportText(records);
    final preview = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт за день'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.ios_share),
            label: const Text('Передать'),
          ),
        ],
      ),
    );
    if (preview != true || !mounted) return;

    setState(() => _sendingDayReport = true);
    try {
      final phone = (await _repository.loadSetting(
                'production_workplace_report_phone',
              ) ??
              '')
          .trim();
      final channel = (await _repository.loadSetting(
                'production_workplace_report_channel',
              ) ??
              'share')
          .trim();
      final reportIds = <({int reportId, int recordId})>[];
      for (final record in records) {
        final recordId = record['id'] as int;
        final reportId = await _repository.saveReport(
          recordId: recordId,
          channel: channel,
          recipient: phone,
          messageText: message,
        );
        reportIds.add((reportId: reportId, recordId: recordId));
      }

      var opened = false;
      try {
        if (channel == 'sms' && phone.isNotEmpty) {
          final uri = Uri(
            scheme: 'sms',
            path: phone,
            queryParameters: {'body': message},
          );
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        } else if (channel == 'telegram' && phone.isNotEmpty) {
          final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
          final uri = Uri.parse(
            'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
            '&text=${Uri.encodeQueryComponent(message)}',
          );
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
          if (!opened) {
            final fallback = Uri.https('t.me', '/share/url', {'text': message});
            opened = await launchUrl(
              fallback,
              mode: LaunchMode.externalApplication,
            );
          }
        }
      } catch (_) {
        opened = false;
      }

      if (!opened) {
        await SharePlus.instance.share(ShareParams(text: message));
      }
      for (final entry in reportIds) {
        await _repository.updateReportStatus(
          reportId: entry.reportId,
          recordId: entry.recordId,
          status: 'handoff_requested',
          handedOff: true,
        );
      }
      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Отчёт за день передан в приложение'),
          content: const Text(
            'LZakup не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь его отправленным.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Пока не отправлен'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Отметить отправленным'),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        for (final entry in reportIds) {
          await _repository.updateReportStatus(
            reportId: entry.reportId,
            recordId: entry.recordId,
            status: 'confirmed_sent',
            confirmedSent: true,
          );
        }
      }
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось подготовить отчёт за день: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingDayReport = false);
    }
  }

  Future<void> _sendReport(Map<String, dynamic> record) async {
    final message = _reportText(record);
    final preview = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Предпросмотр отчёта'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.ios_share),
            label: const Text('Передать'),
          ),
        ],
      ),
    );
    if (preview != true || !mounted) return;

    final recordId = record['id'] as int;
    final phone = (await _repository.loadSetting(
              'production_workplace_report_phone',
            ) ??
            '')
        .trim();
    final channel = (await _repository.loadSetting(
              'production_workplace_report_channel',
            ) ??
            'share')
        .trim();
    final reportId = await _repository.saveReport(
      recordId: recordId,
      channel: channel,
      recipient: phone,
      messageText: message,
    );

    var opened = false;
    try {
      if (channel == 'sms' && phone.isNotEmpty) {
        final uri = Uri(
          scheme: 'sms',
          path: phone,
          queryParameters: {'body': message},
        );
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else if (channel == 'telegram' && phone.isNotEmpty) {
        final normalizedPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '');
        final uri = Uri.parse(
          'tg://resolve?phone=${Uri.encodeQueryComponent(normalizedPhone)}'
          '&text=${Uri.encodeQueryComponent(message)}',
        );
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!opened) {
          final fallback = Uri.https('t.me', '/share/url', {'text': message});
          opened = await launchUrl(
            fallback,
            mode: LaunchMode.externalApplication,
          );
        }
      }
    } catch (_) {
      opened = false;
    }

    if (!opened) {
      await SharePlus.instance.share(ShareParams(text: message));
    }
    await _repository.updateReportStatus(
      reportId: reportId,
      recordId: recordId,
      status: 'handoff_requested',
      handedOff: true,
    );
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт передан в приложение'),
        content: const Text(
          'LZakup не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь это здесь.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Пока не отправлен'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отметить отправленным'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _repository.updateReportStatus(
        reportId: reportId,
        recordId: recordId,
        status: 'confirmed_sent',
        confirmedSent: true,
      );
    }
    await _load();
  }

  Future<void> _syncRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    if (recordId == null || _syncingRecordIds.contains(recordId)) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Синхронизировать запись?'),
        content: const Text(
          'Списание будет отправлено одним документом, остальные операции — отдельными документами. После отправки документы будут автоматически проведены в МойСклад.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Начать отправку'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;

    setState(() => _syncingRecordIds.add(recordId));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Отправка запущена последовательно. Можно вернуться в календарь позже.'),
      ),
    );
    // Intentionally not awaited: navigation away from this page does not cancel
    // the sequential Dart task while the app process remains alive.
    _runSyncInBackground(recordId);
  }

  Future<void> _runSyncInBackground(int recordId) async {
    try {
      final result = await ProductionWorkplaceSyncService().syncRecord(recordId);
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.message +
                (result.errors.isEmpty ? '' : ' ${result.errors.length} поз. требуют внимания.'),
          ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Синхронизация прервана: $error')),
      );
    }
  }

  String _reportStatusText(Map<String, dynamic> record) {
    switch (record['report_status']?.toString()) {
      case 'prepared':
        return 'Отчёт подготовлен, не передан';
      case 'handoff_requested':
        return 'Отчёт передан в приложение, отправка не подтверждена';
      case 'confirmed_sent':
        return 'Отчёт отмечен отправленным';
      case 'not_sent':
      case 'error':
        return 'Отчёт требует отправки';
      default:
        return 'Отчёт ещё не создавался';
    }
  }

  Future<void> _showRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    final reports = recordId == null
        ? <Map<String, dynamic>>[]
        : await _repository.getReportsForRecord(recordId);
    if (!mounted) return;
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final currentProcessingProducts = <int, List<Map<String, dynamic>>>{};
    final processingQuantityErrors = <int, String>{};
    if (record['record_type'] == 'processing') {
      for (final item in items) {
        final itemId = item['id'] as int?;
        if (itemId == null ||
            item['sync_status']?.toString() != 'synced' ||
            (item['moysklad_document_id']?.toString().trim() ?? '').isEmpty) {
          continue;
        }
        try {
          currentProcessingProducts[itemId] =
              await _syncService.getCurrentProcessingProducts(item);
        } catch (error) {
          processingQuantityErrors[itemId] = error.toString();
        }
      }
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(record['title']?.toString() ?? 'Запись'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${record['employee_role']} ${record['employee_name']}'),
                const SizedBox(height: 8),
                Text('Синхронизация: ${_statusText(record)}'),
                const SizedBox(height: 4),
                Text(_reportStatusText(record)),
                if (reports.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('История отчётов', style: Theme.of(context).textTheme.titleSmall),
                  for (final report in reports)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(report['channel']?.toString() ?? 'Отчёт'),
                      subtitle: Text(
                        '${report['status'] ?? 'без статуса'} • ${report['created_at'] ?? ''}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Удалить отчёт',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          final confirmed = await showDialog<bool>(
                            context: this.context,
                            builder: (dialogContext) => AlertDialog(
                              title: const Text('Удалить отчёт?'),
                              content: const Text('Отчёт будет удалён из локальной истории независимо от того, был ли он уже передан во внешнее приложение.'),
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
                          if (confirmed != true || recordId == null || !mounted) return;
                          await _repository.deleteReport(report['id'] as int, recordId);
                          if (mounted) {
                            Navigator.of(this.context).pop();
                            await _load();
                          }
                        },
                      ),
                    ),
                ],
                const Divider(height: 24),
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.check_circle_outline, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item['item_name']?.toString() ??
                                    item['moysklad_plan_name']?.toString() ??
                                    'Работа',
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              Text(
                                'В приложении: ${_formatQuantity(
                                  (item['quantity'] as num? ?? 0) *
                                      ((_decodeConfig(item['config_json'])['piecesPerWhole'] as num?)?.toDouble() ?? 1),
                                  ((_decodeConfig(item['config_json'])['piecesPerWhole'] as num?)?.toDouble() ?? 1) == 1
                                      ? item['quantity_unit']
                                      : _decodeConfig(item['config_json'])['outputUnit'] ?? item['quantity_unit'],
                                )}',
                              ),
                              if (item['id'] is int &&
                                  currentProcessingProducts.containsKey(item['id'])) ...[
                                for (final remoteProduct
                                    in currentProcessingProducts[item['id']]!)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Text(
                                      'Текущее количество в МойСклад: '
                                      '${((remoteProduct['assortment'] as Map?)?['name'] ?? 'Продукция')}: '
                                      '${_formatQuantity(
                                        remoteProduct['quantity'],
                                        ((remoteProduct['assortment'] as Map?)?['uom'] as Map?)?['name'] ??
                                            _decodeConfig(item['config_json'])['outputUnit'] ??
                                            item['quantity_unit'],
                                      )}',
                                      style: TextStyle(
                                        color: Theme.of(context).colorScheme.tertiary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ],
                              if (item['id'] is int &&
                                  processingQuantityErrors.containsKey(item['id']))
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    'Не удалось проверить количество в МойСклад: '
                                    '${processingQuantityErrors[item['id']]}',
                                    style: TextStyle(
                                      color: Theme.of(context).colorScheme.error,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 3),
                              Text(
                                _itemSyncText(item),
                                style: TextStyle(
                                  color: _itemSyncColor(context, item),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              Navigator.pop(context);
              if (!mounted) return;
              final changed = await Navigator.of(this.context).push<bool>(
                MaterialPageRoute<bool>(
                  builder: (_) => ProductionRecordEditPage(record: record),
                ),
              );
              if (changed == true && mounted) await _load();
            },
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Изменить'),
          ),
        ],
      ),
    );
  }


  Widget _buildCompactWeek(ColorScheme colors) {
    final monday = _selectedDate.subtract(
      Duration(days: _selectedDate.weekday - DateTime.monday),
    );
    const weekdays = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
    return Material(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        child: Row(
          children: [
            for (var index = 0; index < 7; index++)
              Expanded(
                child: Builder(
                  builder: (context) {
                    final day = monday.add(Duration(days: index));
                    final selected = _dateKey(day) == _dateKey(_selectedDate);
                    final today = _dateKey(day) == _dateKey(DateTime.now());
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        setState(() => _selectedDate = day);
                        await _load();
                      },
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        decoration: BoxDecoration(
                          color: selected ? colors.primaryContainer : null,
                          borderRadius: BorderRadius.circular(12),
                          border: today && !selected
                              ? Border.all(color: colors.primary)
                              : null,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(weekdays[index], style: Theme.of(context).textTheme.labelSmall),
                            const SizedBox(height: 3),
                            Text(
                              '${day.day}',
                              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                                color: selected ? colors.onPrimaryContainer : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final activeRecords = <Map<String, dynamic>>[];
    final deletedItems = <Map<String, dynamic>>[];
    for (final sourceRecord in _records) {
      final activeItems = <Map<String, dynamic>>[];
      var hasDeletedOperations = false;
      for (final rawItem in (sourceRecord['items'] as List? ?? const [])) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        if (item['sync_status']?.toString() == 'deleted') {
          hasDeletedOperations = true;
          deletedItems.add({'record': sourceRecord, 'item': item});
        } else {
          activeItems.add(item);
        }
      }
      if (activeItems.isNotEmpty) {
        activeRecords.add({
          ...sourceRecord,
          'items': activeItems,
          'has_deleted_operations': hasDeletedOperations,
        });
      }
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Календарь цеха'),
      ),
      body: Column(
        children: [
          AnimatedSize(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: _calendarExpanded
                ? Card(
                    margin: EdgeInsets.zero,
                    child: CalendarDatePicker(
                      initialDate: _selectedDate,
                      firstDate: DateTime(DateTime.now().year - 3),
                      lastDate: DateTime(DateTime.now().year + 3),
                      onDateChanged: (date) async {
                        setState(() => _selectedDate = date);
                        await _load();
                      },
                    ),
                  )
                : _buildCompactWeek(colors),
          ),
          Align(
            alignment: Alignment.center,
            child: IconButton(
              tooltip: _calendarExpanded ? 'Свернуть календарь' : 'Развернуть календарь',
              onPressed: () => setState(() => _calendarExpanded = !_calendarExpanded),
              icon: Icon(_calendarExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down),
            ),
          ),
          if (!_loading &&
              _records.any((record) => record['record_type'] != 'writeoff'))
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _sendingDayReport ? null : _sendDayReport,
                  icon: _sendingDayReport
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_outlined),
                  label: const Text('Отправить работы за день'),
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!, textAlign: TextAlign.center))
                    : activeRecords.isEmpty && deletedItems.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(28),
                              child: Text(
                                'На эту дату записей пока нет.\n'
                                'Можно добавить ручную работу или заполнить сохранённый список.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.separated(
                              padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                              itemCount: activeRecords.length +
                                  (deletedItems.isEmpty ? 0 : deletedItems.length + 1),
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, index) {
                                if (index >= activeRecords.length) {
                                  if (index == activeRecords.length) {
                                    return Padding(
                                      padding: const EdgeInsets.fromLTRB(4, 18, 4, 4),
                                      child: Text(
                                        'Удалённые',
                                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    );
                                  }
                                  final entry = deletedItems[index - activeRecords.length - 1];
                                  final record = Map<String, dynamic>.from(entry['record'] as Map);
                                  final item = Map<String, dynamic>.from(entry['item'] as Map);
                                  return Card(
                                    child: ListTile(
                                      leading: Icon(Icons.delete_outline, color: colors.error),
                                      title: Text(
                                        item['item_name']?.toString() ??
                                            item['moysklad_plan_name']?.toString() ??
                                            'Техоперация',
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                      subtitle: Text(
                                        '${_formatQuantity(item['quantity'], item['quantity_unit'])} • '
                                        '${record['employee_role'] ?? ''} ${record['employee_name'] ?? ''}',
                                      ),
                                      trailing: Text(
                                        'В корзине',
                                        style: TextStyle(
                                          color: colors.error,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                final record = activeRecords[index];
                                final items = (record['items'] as List? ?? const [])
                                    .whereType<Map>()
                                    .map((item) => Map<String, dynamic>.from(item))
                                    .toList();
                                return Card(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                                    child: Column(
                                      children: [
                                        ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          leading: CircleAvatar(
                                            child: Icon(
                                              record['record_type'] == 'writeoff'
                                                  ? Icons.remove_circle_outline
                                                  : record['record_type'] == 'manual'
                                                      ? Icons.edit_note
                                                      : Icons.precision_manufacturing_outlined,
                                            ),
                                          ),
                                          title: Text(
                                            record['title']?.toString() ?? 'Работа',
                                            style: const TextStyle(fontWeight: FontWeight.w700),
                                          ),
                                          subtitle: Text(
                                            '${record['employee_role']} ${record['employee_name']}\n'
                                            '${items.length} поз. • ${_statusText(record)}',
                                          ),
                                          isThreeLine: true,
                                          onTap: () => _showRecord(record),
                                        ),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: Wrap(
                                            spacing: 8,
                                            children: [
                                              for (final item in items.take(3))
                                                ActionChip(
                                                  label: Text(
                                                    '${item['item_name'] ?? 'Работа'}: ${_formatQuantity(item['quantity'], item['quantity_unit'])} • ${_itemSyncText(item)}',
                                                  ),
                                                  onPressed: () => _showRecord(record),
                                                ),
                                              if (items.length > 3)
                                                Chip(label: Text('+${items.length - 3}')),
                                            ],
                                          ),
                                        ),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: Text(
                                            _statusText(record),
                                            style: TextStyle(
                                              color: _statusColor(context, record),
                                              fontWeight: FontWeight.w600,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          alignment: WrapAlignment.start,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          spacing: 0,
                                          runSpacing: 0,
                                          children: [
                                            if (_syncingRecordIds.contains(record['id']))
                                              const Padding(
                                                padding: EdgeInsets.symmetric(horizontal: 8),
                                                child: SizedBox(
                                                  width: 18,
                                                  height: 18,
                                                  child: CircularProgressIndicator(strokeWidth: 2),
                                                ),
                                              )
                                            else if (items.any((item) => const {
                                              'local',
                                              'pending',
                                              'pending_update',
                                              'error',
                                            }.contains(item['sync_status']?.toString())))
                                              TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                                  minimumSize: const Size(0, 36),
                                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                  visualDensity: VisualDensity.compact,
                                                ),
                                                onPressed: () => _syncRecord(record),
                                                icon: const Icon(Icons.cloud_upload_outlined, size: 17),
                                                label: const Text('Синхронизировать', style: TextStyle(fontSize: 12)),
                                              ),
                                            if (record['record_type'] != 'writeoff')
                                              TextButton.icon(
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                                  minimumSize: const Size(0, 36),
                                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                  visualDensity: VisualDensity.compact,
                                                ),
                                                onPressed: () => _sendReport(record),
                                                icon: const Icon(Icons.send_outlined, size: 17),
                                                label: const Text('Отчёт', style: TextStyle(fontSize: 12)),
                                              ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                              tooltip: 'Редактировать запись и документы МойСклад',
                                              onPressed: _syncingRecordIds.contains(record['id'])
                                                  ? null
                                                  : () async {
                                                      final changed = await Navigator.of(context).push<bool>(
                                                        MaterialPageRoute<bool>(
                                                          builder: (_) => ProductionRecordEditPage(record: record),
                                                        ),
                                                      );
                                                      if (changed == true && mounted) await _load();
                                                    },
                                              icon: const Icon(Icons.edit_outlined),
                                            ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                              tooltip: 'Удалить запись и связанные документы',
                                              onPressed: _syncingRecordIds.contains(record['id'])
                                                  ? null
                                                  : () => _deleteRecordLocally(record),
                                              icon: const Icon(Icons.delete_outline),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                              ),
                            ),
                          ),
        ],
      ),
    );
  }
}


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
  final TextEditingController _sourceQuantityController = TextEditingController();
  final List<TextEditingController> _quantityControllers = [];
  final List<Map<String, dynamic>> _items = [];
  DateTime _workDate = DateTime.now();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _titleController.text = widget.record['title']?.toString() ?? '';
    _workDate = DateTime.tryParse(
          widget.record['work_date']?.toString() ?? '',
        ) ??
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
      _sourceQuantityController.text = config['sourceQuantity']?.toString() ?? '';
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
    final name = item['item_name']?.toString() ??
        item['moysklad_plan_name']?.toString() ?? 'позицию';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить позицию?'),
        content: Text(
          'Будет удалена только «$name». Остальные позиции записи сохранятся. '
          'Если позиция уже отправлена в МойСклад, соответствующая позиция документа также будет удалена.',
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
    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      await _syncService.deleteRecordItemDocument(recordId: recordId, item: item);
      await _repository.deleteRecordItemLocally(
        item['id'] as int,
        recordId,
      );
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Позиция удалена.')),
      );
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

  Future<void> _save() async {
    if (_saving) return;
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('В записи должна остаться хотя бы одна позиция.')),
      );
      return;
    }
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Укажи название записи.')),
      );
      return;
    }
    final quantities = <double>[];
    for (var index = 0; index < _items.length; index++) {
      final quantity = double.tryParse(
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
        ? (double.tryParse(_sourceQuantityController.text.trim().replaceAll(',', '.')) ?? 0)
        : 0.0;
    final firstConfig = _items.isEmpty
        ? <String, dynamic>{}
        : _decodeConfig(_items.first['config_json']);
    if (isProcessing) {
      final validation = ProductionQuantityRules.validateProcessingOutputs(
        inputQuantity: sourceQuantity,
        inputUnit: firstConfig['sourceUnit']?.toString() ?? 'кг',
        maxTotalOutputPerInput:
            (firstConfig['maxTotalOutputPerInput'] as num?)?.toDouble(),
        outputs: [
          for (var index = 0; index < _items.length; index++)
            ProcessingOutputQuantity(
              name: _items[index]['item_name']?.toString() ?? 'Выход',
              quantity: quantities[index] *
                  (((_decodeConfig(_items[index]['config_json'])['piecesPerWhole']) as num?)?.toDouble() ?? 1),
              unit: _decodeConfig(_items[index]['config_json'])['outputUnit']?.toString() ??
                  _items[index]['quantity_unit']?.toString() ??
                  '',
            ),
        ],
      );
      if (!validation.isValid) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(validation.message)),
        );
        return;
      }
    }

    setState(() => _saving = true);
    try {
      final recordId = widget.record['id'] as int;
      await _repository.updateRecord(
        recordId: recordId,
        workDate: _dateKey(_workDate),
        title: title,
      );
      var hasMoySkladItems = false;
      for (var index = 0; index < _items.length; index++) {
        final item = _items[index];
        final config = _decodeConfig(item['config_json']);
        if (isProcessing) config['sourceQuantity'] = sourceQuantity;
        final needsMoySklad = config['needsMoySklad'] != false &&
            item['item_type'] != 'manual';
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

      if (!mounted) return;
      if (hasMoySkladItems) {
        final send = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('Обновить МойСклад?'),
            content: const Text(
              'Изменения сохранены в календаре. После подтверждения приложение обновит связанные документы, а для позиций без документа создаст новые проведённые документы. Повторных документов для уже связанных позиций создавать не будет.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Позже'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Обновить документы'),
              ),
            ],
          ),
        );
        if (send == true && mounted) {
          final result = await _syncService.syncRecord(recordId);
          if (mounted) {
            await showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                title: Text(result.success ? 'Обновление завершено' : 'Есть ошибки'),
                content: Text(result.message +
                    (result.errors.isEmpty
                        ? ''
                        : '\n\n${result.errors.join('\n')}')),
                actions: [
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('ОК'),
                  ),
                ],
              ),
            );
          }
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
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => FocusScope.of(context).nextFocus(),
              decoration: InputDecoration(
                labelText: 'Количество исходного продукта',
                suffixText: _items.isEmpty
                    ? ''
                    : _decodeConfig(_items.first['config_json'])['sourceUnit']?.toString() ?? 'кг',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            'Позиции',
            style: Theme.of(context).textTheme.titleLarge,
          ),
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
                                _items[index]['moysklad_plan_name']?.toString() ??
                                'Работа',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Удалить эту позицию',
                          visualDensity: VisualDensity.compact,
                          onPressed: _saving ? null : () => _deleteItem(index),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _quantityControllers[index],
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                      decoration: InputDecoration(
                        labelText: 'Количество',
                        suffixText:
                            _items[index]['quantity_unit']?.toString() ?? '',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    if ((_items[index]['moysklad_document_id']?.toString() ?? '')
                        .isNotEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          'Связанный документ МойСклад будет обновлён после подтверждения.',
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
