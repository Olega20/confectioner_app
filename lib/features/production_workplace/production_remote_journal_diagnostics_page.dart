import 'dart:convert';

import 'package:flutter/material.dart';

import 'production_workplace_repository.dart';
import 'production_workplace_sync_service.dart';
import 'production_sync_error_catalog.dart';

/// Read-only view of durable local recovery markers, with an explicit retry.
class ProductionRemoteJournalDiagnosticsPage extends StatefulWidget {
  const ProductionRemoteJournalDiagnosticsPage({
    super.key,
    this.repository,
    this.syncService,
  });

  final ProductionWorkplaceRepository? repository;
  final ProductionWorkplaceSyncService? syncService;

  @override
  State<ProductionRemoteJournalDiagnosticsPage> createState() =>
      _ProductionRemoteJournalDiagnosticsPageState();
}

class _ProductionRemoteJournalDiagnosticsPageState
    extends State<ProductionRemoteJournalDiagnosticsPage> {
  late final ProductionWorkplaceRepository _repository =
      widget.repository ?? ProductionWorkplaceRepository();
  late final ProductionWorkplaceSyncService _syncService =
      widget.syncService ?? ProductionWorkplaceSyncService();

  bool _loading = true;
  bool _retrying = false;
  bool _syncStopped = false;
  bool _productionAutoPaused = false;
  bool _writeoffAutoPaused = false;
  String? _error;
  Map<String, int> _counts = const {};
  List<Map<String, dynamic>> _journals = const [];
  List<int> _pendingDeletions = const [];
  List<Map<String, dynamic>> _syncIssues = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      // Read SQLite diagnostics sequentially. These reads share one
      // database connection and do not benefit from concurrent dispatch;
      // sequential access also avoids starving widget-test/Ffi executors.
      final counts = await _repository.getStatusCounts();
      final journals = await _repository.getPendingRemoteOperationJournals();
      final pendingDeletions = await _repository.getPendingRecordDeletions();
      final syncIssues = await _repository.getSyncIssues();
      final syncStopped = await _repository.isSyncEmergencyStopped();
      final productionAutoPaused =
          await _repository.isAutomaticSyncPaused('production');
      final writeoffAutoPaused =
          await _repository.isAutomaticSyncPaused('writeoff');
      if (!mounted) return;
      setState(() {
        _counts = counts;
        _journals = journals;
        _pendingDeletions = pendingDeletions;
        _syncIssues = syncIssues;
        _syncStopped = syncStopped;
        _productionAutoPaused = productionAutoPaused;
        _writeoffAutoPaused = writeoffAutoPaused;
        _error = null;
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

  Future<void> _stopAllSync() async {
    await _repository.stopAllSync();
    if (!mounted) return;
    setState(() => _syncStopped = true);
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Все новые отправки остановлены. Текущему запросу может потребоваться завершиться или перейти в проверку.'),
      ),
    );
  }

  Future<void> _resumeAfterReview() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Возобновить отправки?'),
        content: const Text(
          'Подтверди, что проверил незавершённые документы в МойСклад. '
          'Позиции с неопределённым результатом не будут автоматически отправлены повторно.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Возобновить'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _repository.resumeSyncAfterReview();
    if (!mounted) return;
    setState(() => _syncStopped = false);
    await _load();
  }

  Future<void> _resumeAutomaticQueuesAfterReview() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Возобновить автоматические очереди?'),
        content: const Text(
          'Подтверди, что проверил операции с ошибками и неопределённым результатом. '
          'Они не будут отправлены повторно автоматически, пока не будут исправлены или проверены вручную.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Возобновить'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _repository.resumeAllAutomaticSync();
    if (!mounted) return;
    await _load();
  }

  Future<void> _retryRecovery() async {
    if (_retrying) return;
    setState(() => _retrying = true);
    try {
      final recovered = await _syncService.resumePendingRemoteOperations();
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            recovered > 0
                ? 'Восстановлено операций: $recovered.'
                : 'Завершённых операций не найдено. Незавершённые маркеры сохранены.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      final diagnostic = ProductionSyncError.classify(
        error,
        stage: 'recovery',
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${diagnostic.title}: ${diagnostic.message} Код: ${diagnostic.code}',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  String _journalTitle(Map<String, dynamic> journal) {
    if (journal['invalid'] == true) return 'Повреждённая запись журнала';
    final action = journal['action']?.toString() ??
        journal['operation']?.toString() ??
        'Удалённая операция';
    return action.replaceAll('_', ' ');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Локальный журнал операций'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            onPressed: _loading || _retrying ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_error != null)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.error_outline),
                        title: const Text('Не удалось прочитать журнал'),
                        subtitle: Text(_error!),
                      ),
                    ),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              _syncStopped ? Icons.pause_circle_filled : Icons.sync,
                              color: _syncStopped ? Theme.of(context).colorScheme.error : null,
                            ),
                            title: Text(_syncStopped
                                ? 'Все отправки остановлены'
                                : 'Синхронизация разрешена'),
                            subtitle: Text(_syncStopped
                                ? 'Ручные и фоновые отправки заблокированы'
                                : 'Ручная и фоновая синхронизация работают по правилам очереди'),
                          ),
                          if (_syncStopped)
                            FilledButton.icon(
                              onPressed: _loading || _retrying ? null : _resumeAfterReview,
                              icon: const Icon(Icons.play_arrow),
                              label: const Text('Возобновить после проверки'),
                            )
                          else
                            OutlinedButton.icon(
                              onPressed: _loading || _retrying ? null : _stopAllSync,
                              icon: const Icon(Icons.stop_circle_outlined),
                              label: const Text('Остановить все отправки'),
                            ),
                          if (_productionAutoPaused || _writeoffAutoPaused) ...[
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.pause_circle_outline),
                              title: const Text('Автоматические очереди приостановлены'),
                              subtitle: Text([
                                if (_productionAutoPaused) 'Производство',
                                if (_writeoffAutoPaused) 'Списания',
                              ].join(' · ')),
                            ),
                            OutlinedButton.icon(
                              onPressed: _loading || _retrying || _syncStopped
                                  ? null
                                  : _resumeAutomaticQueuesAfterReview,
                              icon: const Icon(Icons.play_arrow),
                              label: const Text('Возобновить автоматические очереди'),
                            ),
                          ],
                          const Divider(),
                          ListTile(
                            title: const Text('Ожидают синхронизации'),
                            trailing: Text('${_counts['pending_sync'] ?? 0}'),
                          ),
                          ListTile(
                            title: const Text('Отчёты требуют внимания'),
                            trailing: Text('${_counts['pending_reports'] ?? 0}'),
                          ),
                          ListTile(
                            title: const Text('Удаления записей не завершены'),
                            trailing: Text('${_pendingDeletions.length}'),
                          ),
                          ListTile(
                            title: const Text('Позиции с ошибками/проверкой'),
                            trailing: Text('${_syncIssues.length}'),
                          ),
                          ListTile(
                            title: const Text('Маркеры удалённых операций'),
                            trailing: Text('${_journals.length}'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _retrying || _loading || _syncStopped ? null : _retryRecovery,
                    icon: _retrying
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.restart_alt),
                    label: Text(_retrying ? 'Восстановление…' : 'Повторить восстановление'),
                  ),
                  const SizedBox(height: 20),
                  Text('Ошибки синхронизации',
                      style: Theme.of(context).textTheme.titleMedium),
                  if (_syncIssues.isEmpty)
                    const ListTile(
                      leading: Icon(Icons.check_circle_outline),
                      title: Text('Нет позиций с ошибками'),
                    )
                  else
                    for (final issue in _syncIssues)
                      Card(
                        child: ListTile(
                          leading: const Icon(Icons.error_outline),
                          title: Text(
                            issue['item_name']?.toString().isNotEmpty == true
                                ? issue['item_name'].toString()
                                : 'Позиция #${issue['item_id']}',
                          ),
                          subtitle: Builder(
                            builder: (context) {
                              final raw = issue['sync_error']?.toString() ?? '';
                              final diagnostic = ProductionSyncError.classify(
                                raw,
                                stage: issue['item_type']?.toString() ?? 'sync',
                              );
                              Map<String, dynamic> config = {};
                              try {
                                final decoded = jsonDecode(
                                  issue['config_json']?.toString() ?? '{}',
                                );
                                if (decoded is Map) {
                                  config = Map<String, dynamic>.from(decoded);
                                }
                              } catch (_) {}
                              final warehouse = (config['productsStoreName'] ??
                                      config['productsStoreId'] ??
                                      'не указан')
                                  .toString();
                              final stage = issue['item_type'] == 'writeoff'
                                  ? 'Списание'
                                  : 'Производство';
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Запись #${issue['record_id']}: ${issue['record_title'] ?? ''}'),
                                  Text('Операция: $stage · склад: $warehouse'),
                                  Text('Статус: ${issue['sync_status'] ?? 'unknown'}'),
                                  Text('${diagnostic.title}: ${diagnostic.message}'),
                                  Text('Код: ${diagnostic.code}'),
                                  if (issue['work_date'] != null)
                                    Text('Дата: ${issue['work_date']}'),
                                  if (raw.isNotEmpty)
                                    ExpansionTile(
                                      tilePadding: EdgeInsets.zero,
                                      title: const Text('Технические подробности'),
                                      children: [
                                        SelectableText(raw),
                                      ],
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                  const SizedBox(height: 20),
                  Text('Незавершённые удаления',
                      style: Theme.of(context).textTheme.titleMedium),
                  if (_pendingDeletions.isEmpty)
                    const ListTile(
                      leading: Icon(Icons.check_circle_outline),
                      title: Text('Нет незавершённых удалений'),
                    )
                  else
                    for (final id in _pendingDeletions)
                      ListTile(
                        leading: const Icon(Icons.delete_outline),
                        title: Text('Запись #$id'),
                        subtitle: const Text(
                          'Удаление будет повторено после подтверждения удалённой стороны.',
                        ),
                      ),
                  const SizedBox(height: 20),
                  Text('Журнал удалённых операций',
                      style: Theme.of(context).textTheme.titleMedium),
                  if (_journals.isEmpty)
                    const ListTile(
                      leading: Icon(Icons.check_circle_outline),
                      title: Text('Нет незавершённых операций'),
                    )
                  else
                    for (final journal in _journals)
                      Card(
                        child: ListTile(
                          leading: Icon(
                            journal['invalid'] == true
                                ? Icons.warning_amber_outlined
                                : Icons.pending_actions,
                          ),
                          title: Text(_journalTitle(journal)),
                          subtitle: Text([
                            if (journal['record_id'] != null)
                              'Запись #${journal['record_id']}',
                            if (journal['item_id'] != null)
                              'Позиция #${journal['item_id']}',
                            if (journal['phase'] != null)
                              'Этап: ${journal['phase']}',
                            if (journal['updated_at'] != null)
                              'Обновлено: ${journal['updated_at']}',
                            if (journal['journal_key'] != null)
                              'Ключ: ${journal['journal_key']}',
                          ].join(' · ')),
                        ),
                      ),
                  const SizedBox(height: 12),
                  const Text(
                    'Журнал хранится локально. Если API недоступен или токен отклонён, '
                    'маркеры не удаляются: повторите восстановление после устранения причины.',
                  ),
                ],
              ),
            ),
    );
  }
}
