import 'package:flutter/material.dart';

import 'production_workplace_repository.dart';
import 'production_workplace_sync_service.dart';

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
      if (!mounted) return;
      setState(() {
        _counts = counts;
        _journals = journals;
        _pendingDeletions = pendingDeletions;
        _syncIssues = syncIssues;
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Повтор восстановления не выполнен: $error')),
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
                    child: Column(
                      children: [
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
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _retrying || _loading ? null : _retryRecovery,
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
                          subtitle: Text([
                            'Запись #${issue['record_id']}: ${issue['record_title'] ?? ''}',
                            'Статус: ${issue['sync_status'] ?? 'unknown'}',
                            if (issue['sync_error']?.toString().trim().isNotEmpty == true)
                              issue['sync_error'].toString(),
                            if (issue['work_date'] != null)
                              'Дата: ${issue['work_date']}',
                          ].join(' · ')),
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
