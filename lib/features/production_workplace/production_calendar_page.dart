import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'production_workplace_repository.dart';
import 'production_workplace_notifications.dart';
import 'production_record_edit_page.dart';
import 'production_calendar_document_dialog.dart';
import 'production_calendar_week_strip.dart';
import 'production_calendar_record_filter.dart';
import 'production_calendar_status_presenter.dart';
import 'production_calendar_record_details_dialog.dart';
import 'production_calendar_history_list.dart';
import 'production_calendar_day_record_card.dart';
import 'production_calendar_deleted_operation_card.dart';
import 'production_calendar_report_composer.dart';
import 'production_calendar_quantity_format.dart';
import 'production_workplace_sync_service.dart';
import 'production_calendar_sync_coordinator.dart';
import 'production_report_handoff_service.dart';
import 'production_item_sync_status.dart';

class ProductionCalendarPage extends StatefulWidget {
  const ProductionCalendarPage({
    super.key,
    this.initialDate,
    this.initialRecordId,
    this.repository,
    this.syncService,
    this.sendDayReportOnOpen = false,
  });

  final DateTime? initialDate;
  final int? initialRecordId;
  final ProductionWorkplaceRepository? repository;
  final ProductionWorkplaceSyncService? syncService;
  final bool sendDayReportOnOpen;

  @override
  State<ProductionCalendarPage> createState() => _ProductionCalendarPageState();
}

class _ProductionCalendarPageState extends State<ProductionCalendarPage> {
  late final ProductionWorkplaceRepository _repository =
      widget.repository ?? ProductionWorkplaceRepository();
  late final ProductionWorkplaceSyncService _syncService =
      widget.syncService ?? ProductionWorkplaceSyncService(repository: _repository);
  late final ProductionReportHandoffService _reportHandoff =
      ProductionReportHandoffService(repository: _repository);
  DateTime _selectedDate = DateTime.now();
  bool _loading = true;
  int _loadGeneration = 0;
  bool _calendarExpanded = false;
  bool _listMode = false;
  bool _pendingOnly = false;
  final Set<int> _expandedRecordIds = <int>{};
  static const int _historyPageSize = 50;
  final ScrollController _historyScrollController = ScrollController();
  Map<String, dynamic>? _historyCursor;
  bool _historyHasMore = false;
  bool _historyLoadingMore = false;
  int? _highlightedRecordId;
  String? _error;
  List<Map<String, dynamic>> _records = [];
  final Set<int> _syncingRecordIds = <int>{};
  bool _sendingDayReport = false;
  bool _initialRecordOpened = false;
  Timer? _statusRefreshTimer;
  bool _statusRefreshInProgress = false;
  bool _remoteRecoveryStarted = false;

  @override
  void initState() {
    super.initState();
    _selectedDate = widget.initialDate ?? DateTime.now();
    _load().then((_) {
      if (widget.sendDayReportOnOpen && mounted && _loadGeneration == 1 && _error == null) {
        unawaited(_sendDayReport());
      }
    });
    _historyScrollController.addListener(_onHistoryScroll);
    _statusRefreshTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _refreshSyncStatuses(),
    );
  }

  @override
  void dispose() {
    _statusRefreshTimer?.cancel();
    _historyScrollController
      ..removeListener(_onHistoryScroll)
      ..dispose();
    super.dispose();
  }

  Future<void> _resumePendingRemoteOperations() async {
    try {
      final resumed = await _syncService.resumePendingRemoteOperations();
      if (resumed > 0 && mounted) await _load();
    } catch (_) {
      // The durable journal remains intact; a later app launch retries it.
    }
  }

  bool _hasActiveSync(Map<String, dynamic> record) {
    if (ProductionItemSyncStatus.fromStorage(record['sync_status']).isActive) {
      return true;
    }
    return (record['items'] as List? ?? const []).any(
      (item) =>
          item is Map &&
          ProductionItemSyncStatus.fromStorage(item['sync_status']).isActive,
    );
  }

  Future<void> _refreshSyncStatuses() async {
    if (!mounted || _loading || _statusRefreshInProgress) return;
    if (!_records.any(_hasActiveSync)) {
      // No queue state can have changed; keep the cached list and only
      // continue the throttled quantity reconciliation in the background.
      return;
    }
    final generation = _loadGeneration;
    _statusRefreshInProgress = true;
    try {
      final activeRecordIds = _records
          .where(_hasActiveSync)
          .map((record) => record['id'])
          .whereType<int>()
          .toList();
      final latest = _listMode
          ? await _repository.getRecordsByIds(activeRecordIds)
          : await _repository.getRecordsForDate(_dateKey(_selectedDate));
      if (!mounted || generation != _loadGeneration) return;
      final visibleLatest = _listMode
          ? _records.map((record) {
              final refreshed = latest.where(
                (candidate) => candidate['id'] == record['id'],
              );
              return refreshed.isEmpty ? record : refreshed.first;
            }).toList()
          : latest;
      var changed = visibleLatest.length != _records.length;
      if (!changed) {
        for (var i = 0; i < visibleLatest.length; i++) {
          if (visibleLatest[i]['updated_at'] != _records[i]['updated_at'] ||
              visibleLatest[i]['sync_status'] != _records[i]['sync_status']) {
            changed = true;
            break;
          }
          final oldItems = (_records[i]['items'] as List? ?? const []);
          final newItems = (visibleLatest[i]['items'] as List? ?? const []);
          if (oldItems.length != newItems.length) {
            changed = true;
            break;
          }
          for (var j = 0; j < newItems.length; j++) {
            if (oldItems[j] is Map &&
                newItems[j] is Map &&
                (oldItems[j] as Map)['sync_status'] !=
                    (newItems[j] as Map)['sync_status']) {
              changed = true;
              break;
            }
          }
          if (changed) break;
        }
      }
      if (changed && mounted) setState(() => _records = visibleLatest);
    } catch (_) {
      // Keep the current calendar if a local refresh fails.
    } finally {
      _statusRefreshInProgress = false;
    }
  }


  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  String _displayDate(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}.'
      '${date.month.toString().padLeft(2, '0')}.${date.year}';

  void _onHistoryScroll() {
    if (!_listMode || !_historyScrollController.hasClients) return;
    if (_historyScrollController.position.extentAfter < 600) {
      unawaited(_loadMoreHistory());
    }
  }

  Future<void> _loadMoreHistory() async {
    if (!mounted || _loading || !_listMode || _historyLoadingMore || !_historyHasMore) {
      return;
    }
    final generation = _loadGeneration;
    setState(() => _historyLoadingMore = true);
    try {
      final cursor = _historyCursor;
      if (cursor == null) return;
      final page = await _repository.getRecordsPageAfter(
        workDate: cursor['work_date']?.toString() ?? '',
        createdAt: cursor['created_at']?.toString() ?? '',
        id: cursor['id'] as int,
        limit: _historyPageSize,
      );
      if (!mounted || generation != _loadGeneration) return;
      final existingIds = _records.map((record) => record['id']).toSet();
      final additions = page
          .where((record) => !existingIds.contains(record['id']))
          .toList();
      setState(() {
        _records.addAll(additions);
        if (page.isNotEmpty) _historyCursor = page.last;
        _historyHasMore = page.length == _historyPageSize;
      });
    } catch (_) {
      // Preserve already loaded history; pull-to-refresh can retry.
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _historyLoadingMore = false);
      }
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    final generation = ++_loadGeneration;
    final history = _listMode && !_pendingOnly;
    setState(() {
      _loading = true;
      _historyLoadingMore = false;
      _error = null;
    });
    try {
      final rows = _pendingOnly
          ? await _repository.getPendingRecords()
          : history
              ? await _repository.getRecordsPage(offset: 0, limit: _historyPageSize)
              : await _repository.getRecordsForDate(_dateKey(_selectedDate));
      if (!mounted || generation != _loadGeneration) return;
      final records = rows.toList();
      final targetId = widget.initialRecordId;
      if (!_initialRecordOpened && targetId != null) {
        final index = records.indexWhere((row) => row['id'] == targetId);
        if (index >= 0) {
          _initialRecordOpened = true;
          _expandedRecordIds.add(targetId);
          records.insert(0, records.removeAt(index));
          _highlightedRecordId = targetId;
        }
      }
      setState(() {
        _records = records;
        _historyCursor = history && rows.isNotEmpty ? rows.last : null;
        _historyHasMore = history && rows.length == _historyPageSize;
        _loading = false;
      });
      if (!_remoteRecoveryStarted) {
        _remoteRecoveryStarted = true;
        unawaited(_resumePendingRemoteOperations());
      }
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _records = [];
        _historyCursor = null;
        _historyHasMore = false;
        _error = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _deleteRecordLocally(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    if (recordId == null) return;
    final syncWasActive = ProductionWorkplaceSyncService.isAnySyncInProgress;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          syncWasActive ? 'Отправка выполняется, отменить?' : 'Удалить локальную запись?',
        ),
        content: Text(
          syncWasActive
              ? 'Сейчас выполняется отправка в МойСклад. При согласии приложение остановит дальнейшие действия после завершения уже отправленного HTTP-запроса и дождётся освобождения блокировок. Уже принятый МойСклад запрос нельзя отменить на стороне сервера.\n\n'
                    'Будут удалены только локальная запись, её позиции и отчёты. Документы МойСклад останутся без изменений.'
              : 'Будут удалены запись календаря, её позиции и локальные отчёты. '
                    'Документы, уже созданные и подтверждённые в МойСклад, останутся там '
                    'без изменений. Удаление не отправляет запросы в МойСклад.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(syncWasActive ? 'Остановить и удалить локально' : 'Удалить локально'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      if (syncWasActive) {
        await ProductionWorkplaceSyncService.cancelActiveSyncAndWait();
      }
      // The repository repeats the lease check inside the same SQLite
      // transaction as deletion. A background worker or another isolate
      // therefore cannot be bypassed by the UI's in-memory sync flag.
      await _repository.deleteRecordLocally(recordId);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Локальная запись удалена. МойСклад не изменён.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось удалить локальную запись: $error'),
        ),
      );
    }
  }

  String _formatQuantity(Object? quantity, Object? unit) =>
      ProductionCalendarQuantityFormat.formatQuantity(quantity, unit);

  Map<String, dynamic> _decodeConfig(Object? value) =>
      ProductionCalendarQuantityFormat.decodeConfig(value);

  String _statusText(Map<String, dynamic> record) =>
      ProductionCalendarStatusPresenter.statusText(record);

  String _itemSyncText(Map<String, dynamic> item) =>
      ProductionCalendarStatusPresenter.itemSyncText(item);

  Color _itemSyncColor(BuildContext context, Map<String, dynamic> item) =>
      ProductionCalendarStatusPresenter.itemSyncColor(context, item);

  Color _statusColor(BuildContext context, Map<String, dynamic> record) =>
      ProductionCalendarStatusPresenter.statusColor(
        context,
        record,
        status: _statusText(record),
      );

  String _reportText(Map<String, dynamic> record) =>
      ProductionCalendarReportComposer.recordText(
        record,
        selectedDate: _selectedDate,
      );

  Future<String> _dayReportText(List<Map<String, dynamic>> records) async {
    final profile = await _repository.loadProfile();
    return ProductionCalendarReportComposer.dayText(records, profile: profile);
  }

  Future<void> _sendDayReport() async {
    final generation = _loadGeneration;
    final records = _records
        .where((record) => record['record_type'] != 'writeoff')
        .map(
          (record) => {
            ...record,
            'items': (record['items'] as List? ?? const [])
                .whereType<Map>()
                .toList(),
          },
        )
        .where((record) => (record['items'] as List).isNotEmpty)
        .toList();
    if (records.isEmpty || _sendingDayReport) return;

    final message = await _dayReportText(records);
    if (!mounted || generation != _loadGeneration || _sendingDayReport) return;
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
      final references = await _reportHandoff.handoff(
        recordIds: records.map((record) => record['id'] as int).toList(),
        message: message,
      );
      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Отчёт за день передан в приложение'),
          content: const Text(
            'Приложение не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь его отправленным.',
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
        await _reportHandoff.markConfirmedSent(references);
      }
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось подготовить отчёт за день: $error'),
          ),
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
    final references = await _reportHandoff.handoff(
      recordIds: [recordId],
      message: message,
    );
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отчёт передан в приложение'),
        content: const Text(
          'Приложение не может проверить, нажал ли получатель «Отправить». Если ты действительно отправил сообщение, отметь это здесь.',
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
      await _reportHandoff.markConfirmedSent(references);
    }
    await _load();
  }

  Future<void> _syncAllPending() async {
    if (_syncingRecordIds.isNotEmpty) return;
    final records = await _repository.getPendingRecords();
    final recordIds = records
        .map((record) => record['id'] as int?)
        .whereType<int>()
        .toList();
    if (recordIds.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Все работы уже отправлены.')),
        );
      }
      return;
    }
    if (!mounted) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Отправить все работы?'),
        content: Text(
          'Будет обработано записей: ${recordIds.length}. '
          'Отправка выполняется одной общей очередью без параллельных запросов и автоматических повторов. '
          'Если ответ МойСклад потеряется, сервер мог успеть создать документ — ручной повтор может создать дубль.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Отправить'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;

    setState(() => _syncingRecordIds.addAll(recordIds));
    var remaining = 0;
    late final ProductionCalendarSyncSummary summary;
    try {
      summary = await const ProductionCalendarSyncCoordinator().syncRecords(
        recordIds: recordIds,
        syncRecord: _syncService.syncRecord,
      );
    } finally {
      // A failure stops the loop before the remaining callbacks can run.
      if (mounted) setState(() => _syncingRecordIds.removeAll(recordIds));
    }

    try {
      await ProductionWorkplaceNotifications.instance
          .refreshPendingNotification(alert: summary.failedRecordCount > 0);
    } catch (_) {
      // Notification rendering must not change the sync result.
    }
    try {
      remaining = (await _repository.getStatusCounts())['pending_sync'] ?? 0;
    } catch (_) {}

    if (mounted) {
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Отправка завершена. Передано: ${summary.sentCount}. '
            'Записей не удалось отправить: ${summary.failedRecordCount}. Осталось: $remaining.',
          ),
          duration: const Duration(seconds: 6),
        ),
      );
    }
  }

  Future<void> _syncRecord(
    Map<String, dynamic> record, {
    int? itemId,
  }) async {
    final recordId = record['id'] as int?;
    if (recordId == null) return;
    if (ProductionWorkplaceSyncService.isAnySyncInProgress) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Предыдущий документ ещё не отправлен. Дождитесь завершения отправки.',
          ),
        ),
      );
      return;
    }
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(itemId == null ? 'Отправить неотправленные работы?' : 'Отправить эту работу?'),
        content: Text(
          itemId == null
              ? 'Будут отправлены только работы, которые ещё не подтверждены как отправленные. Совместимые документы уйдут пакетным запросом; списания группируются по складу и организации. Успешно отправленные работы повторно не отправляются.'
              : 'Будет отправлена только выбранная работа. Остальные позиции записи не затрагиваются. Если результат предыдущей попытки неясен, приложение сначала проверит его по идентификатору, чтобы не создать дубль.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отправить'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;

    if (!mounted) return;
    setState(() => _syncingRecordIds.add(recordId));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Отправка запущена в фоне. Новую можно начать после её завершения.',
        ),
      ),
    );
    // Intentionally not awaited: navigation away from this page does not cancel
    // the sequential Dart task while the app process remains alive.
    _runSyncInBackground(recordId, itemId: itemId);
  }

  Future<void> _refreshNotification({required bool alert}) async {
    try {
      await ProductionWorkplaceNotifications.instance
          .refreshPendingNotification(alert: alert);
    } catch (_) {
      // A notification failure must not turn a successful send into a retry.
    }
  }

  Future<void> _runSyncInBackground(
    int recordId, {
    int? itemId,
  }) async {
    try {
      final result = itemId == null
          ? await _syncService.syncRecord(recordId)
          : await _syncService.syncRecordItem(recordId, itemId);
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      await _refreshNotification(alert: !result.success);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.message +
                (result.errors.isEmpty
                    ? ''
                    : ' ${result.errors.length} поз. требуют внимания.'),
          ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _syncingRecordIds.remove(recordId));
      await _load();
      await _refreshNotification(alert: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Не удалось завершить отправку. Запись сохранена. Проверь ошибку в журнале перед повторной отправкой.',
          ),
        ),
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

  bool _remoteBusy = false;

  Future<void> _remoteChange(Map<String, dynamic> record, bool delete) async {
    if (_remoteBusy || !mounted) return;
    setState(() => _remoteBusy = true);
    String message;
    try {
      final review = await _syncService.calendarDocuments.prepare(record['id'] as int);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final confirmed = await confirmCalendarChange(context, review, delete: delete);
      if (confirmed != true || !mounted) return;
      message = await _syncService.changeCalendarDocuments(review, delete: delete);
    } catch (error) {
      message = error is FormatException ? error.message : error.toString();
    } finally {
      if (mounted) setState(() => _remoteBusy = false);
    }
    if (!mounted) return;
    await _load();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('МойСклад'),
        scrollable: true,
        content: Text(message),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть'))],
      ),
    );
  }

  Future<void> _showRecord(Map<String, dynamic> record) async {
    final recordId = record['id'] as int?;
    final reports = recordId == null
        ? <Map<String, dynamic>>[]
        : await _repository.getReportsForRecord(recordId);
    if (!mounted) return;
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ProductionCalendarRecordDetailsDialog(
        record: record,
        reports: reports,
        statusText: _statusText(record),
        reportStatusText: _reportStatusText(record),
        formatQuantity: _formatQuantity,
        decodeConfig: _decodeConfig,
        itemSyncText: _itemSyncText,
        itemSyncColor: _itemSyncColor,
        onRemote: _remoteBusy || _hasActiveSync(record) ? null : (delete) {
          Navigator.pop(dialogContext);
          _remoteChange(record, delete);
        },
        onDeleteReport: (reportId) async {
          if (recordId == null) return;
          await _repository.deleteReport(reportId, recordId);
          if (mounted) {
            Navigator.of(context).pop();
            await _load();
          }
        },
        onRetryUnsent: () async {
          Navigator.of(dialogContext).pop();
          await _syncRecord(record);
        },
        onRetryItem: (itemId) async {
          Navigator.of(dialogContext).pop();
          await _syncRecord(record, itemId: itemId);
        },
        onEdit: () async {
          Navigator.of(dialogContext).pop();
          if (!mounted) return;
          final changed = await Navigator.of(context).push<bool>(
            MaterialPageRoute<bool>(
              builder: (_) => ProductionRecordEditPage(record: record),
            ),
          );
          if (changed == true && mounted) await _load();
        },
      ),
    );
  }

  Widget _buildCompactWeek(ColorScheme colors) {
    return ProductionCalendarWeekStrip(
      selectedDate: _selectedDate,
      onDateSelected: (day) async {
        setState(() => _selectedDate = day);
        await _load();
      },
    );
  }

  Widget _buildHistoryList(List<Map<String, dynamic>> records) {
    return ProductionCalendarHistoryList(
      records: records,
      scrollController: _historyScrollController,
      onRefresh: _load,
      statusText: _statusText,
      formatQuantity: ProductionCalendarQuantityFormat.formatQuantity,
      displayDate: _displayDate,
      onRecordTap: _showRecord,
      loadingMore: _historyLoadingMore,
      hasMore: _historyHasMore,
    );
  }

  Future<void> _toggleListMode() async {
    setState(() => _listMode = !_listMode);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final filteredRecords = ProductionCalendarRecordFilter.apply(_records);
    final activeRecords = filteredRecords.activeRecords;
    final deletedItems = filteredRecords.deletedItems;
    return Scaffold(
      appBar: AppBar(
        bottom: _remoteBusy ? const PreferredSize(
          preferredSize: Size.fromHeight(3), child: LinearProgressIndicator(),
        ) : null,
        title: Text(_pendingOnly ? 'Неотправленные задачи' : _listMode ? 'История работ' : 'Календарь цеха'),
        actions: [
          IconButton(
            tooltip: _pendingOnly ? 'Показать все записи' : 'Показать неотправленные задачи',
            onPressed: _loading ? null : () async {
              setState(() {
                _pendingOnly = !_pendingOnly;
                _listMode = _pendingOnly || _listMode;
              });
              await _load();
            },
            icon: Icon(_pendingOnly ? Icons.list_alt_outlined : Icons.pending_actions_outlined),
          ),
          IconButton(
            tooltip: 'Отправить ожидающие работы',
            onPressed: _loading || _syncingRecordIds.isNotEmpty
                ? null
                : _syncAllPending,
            icon: const Icon(Icons.cloud_sync_outlined),
          ),
          IconButton(
            tooltip: _listMode ? 'Показать календарь' : 'Показать список',
            onPressed: _pendingOnly ? null : _toggleListMode,
            icon: Icon(
              _listMode
                  ? Icons.calendar_month_outlined
                  : Icons.view_list_outlined,
            ),
          ),
        ],
      ),
      bottomNavigationBar:
          !_listMode &&
              !_loading &&
              _records.any((record) => record['record_type'] != 'writeoff')
          ? SafeArea(
              minimum: const EdgeInsets.fromLTRB(12, 8, 12, 12),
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
                  label: const Text('Отправить отчёт за день'),
                ),
              ),
            )
          : null,
      body: Column(
        children: [
          if (!_listMode) ...[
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
                tooltip: _calendarExpanded
                    ? 'Свернуть календарь'
                    : 'Развернуть календарь',
                onPressed: () =>
                    setState(() => _calendarExpanded = !_calendarExpanded),
                icon: Icon(
                  _calendarExpanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                ),
              ),
            ),
          ],
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(child: Text(_error!, textAlign: TextAlign.center))
                : _listMode
                ? _buildHistoryList(activeRecords)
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
                      itemCount:
                          activeRecords.length +
                          (deletedItems.isEmpty ? 0 : deletedItems.length + 1),
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        if (index >= activeRecords.length) {
                          if (index == activeRecords.length) {
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(4, 18, 4, 4),
                              child: Text(
                                'Удалённые операции',
                                style: Theme.of(context).textTheme.titleLarge
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            );
                          }
                          final entry =
                              deletedItems[index - activeRecords.length - 1];
                          return ProductionCalendarDeletedOperationCard(
                            record: Map<String, dynamic>.from(
                              entry['record'] as Map,
                            ),
                            item: Map<String, dynamic>.from(
                              entry['item'] as Map,
                            ),
                          );
                        }
                        final record = activeRecords[index];
                        final recordId = record['id'] as int?;
                        return ProductionCalendarDayRecordCard(
                          record: record,
                          highlighted: recordId == _highlightedRecordId,
                          expanded: _expandedRecordIds.contains(recordId),
                          syncing: _syncingRecordIds.contains(recordId),
                          statusText: _statusText(record),
                          statusColor: _statusColor(context, record),
                          onRecordTap: () => _showRecord(record),
                          onToggleExpanded: () => setState(() {
                            if (recordId == null) return;
                            if (_expandedRecordIds.contains(recordId)) {
                              _expandedRecordIds.remove(recordId);
                            } else {
                              _expandedRecordIds.add(recordId);
                            }
                          }),
                          onSync: () => _syncRecord(record),
                          onSendReport: () => _sendReport(record),
                          onRemote: _remoteBusy ? null : (delete) => _remoteChange(record, delete),
                          onEdit: () async {
                            final changed = await Navigator.of(context)
                                .push<bool>(
                                  MaterialPageRoute<bool>(
                                    builder: (_) => ProductionRecordEditPage(
                                      record: record,
                                    ),
                                  ),
                                );
                            if (changed == true && mounted) await _load();
                          },
                          onDelete: () => _deleteRecordLocally(record),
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
