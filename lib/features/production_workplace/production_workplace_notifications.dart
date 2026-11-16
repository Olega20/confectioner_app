import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:workmanager/workmanager.dart';

import '../../app_navigation.dart';
import '../../data/database_helper.dart';
import 'production_workplace_repository.dart';
import 'production_workplace_sync_service.dart';
import '../moysklad/moysklad_api_client.dart';

const String _syncTaskName = 'production_sync'; // Legacy combined task.
const String _productionSyncTaskName = 'production_sync_production';
const String _writeoffSyncTaskName = 'production_sync_writeoff';
const String _reminderTaskName = 'production_reminder';
const String _periodicSyncTaskUniqueName = 'production-auto-sync-periodic';
const String _productionPeriodicTaskUniqueName = 'production-auto-sync-production';
const String _writeoffPeriodicTaskUniqueName = 'production-auto-sync-writeoff';
const int _pendingNotificationId = 7101;
const int _mismatchNotificationId = 7102;
const int _productionSyncNotificationId = 7103;
const int _writeoffSyncNotificationId = 7104;

class ProductionWorkplaceNotifications {
  ProductionWorkplaceNotifications._();

  static final ProductionWorkplaceNotifications instance =
      ProductionWorkplaceNotifications._();

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  bool _notificationsInitialized = false;
  bool _workmanagerInitialized = false;
  Timer? _autoSyncTimer;
  bool _autoSyncRunning = false;
  bool _queueStoppedOnFailure = false;
  DateTime? _apiRetryAfter;
  final Map<String, DateTime?> _queueRetryAfter = <String, DateTime?>{};

  Future<bool> _shouldShowFailureNotification(
    ProductionWorkplaceRepository repository,
  ) async {
    final raw = await repository.loadSetting(
      'production_sync_last_failure_notification_at',
    );
    final previous = DateTime.tryParse(raw ?? '');
    if (previous != null &&
        DateTime.now().difference(previous) < const Duration(minutes: 60)) {
      return false;
    }
    await repository.saveSetting(
      'production_sync_last_failure_notification_at',
      DateTime.now().toUtc().toIso8601String(),
    );
    return true;
  }

  Future<bool> _notificationsEnabled() async =>
      (await ProductionWorkplaceRepository().loadSetting(
            'production_notifications_enabled',
          ) ??
          'true') !=
      'false';

  Future<void> initialize() async {
    await initializeNotifications();
    await initializeBackgroundTasks();
  }

  Future<void> initializeNotifications() => _initializeNotifications();

  Future<void> initializeBackgroundTasks() async {
    if (!_workmanagerInitialized) {
      await Workmanager().initialize(productionWorkmanagerDispatcher);
      _workmanagerInitialized = true;
    }
    // Android may defer background work while the app is closed. A periodic
    // network-constrained worker is the durable fallback; it still probes the
    // MoySklad API before touching either local queue.
    try {
      await Workmanager().cancelByUniqueName(_periodicSyncTaskUniqueName);
    } catch (_) {}
    // Register separately: failure to schedule one queue must not suppress
    // the periodic worker of the other queue.
    try {
      await Workmanager().registerPeriodicTask(
        _productionPeriodicTaskUniqueName,
        _productionSyncTaskName,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
    } catch (_) {}
    try {
      await Workmanager().registerPeriodicTask(
        _writeoffPeriodicTaskUniqueName,
        _writeoffSyncTaskName,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
    } catch (_) {}
  }

  void startAutoSyncMonitoring() {
    if (_autoSyncTimer != null) return;
    _autoSyncTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => unawaited(_probeMoySkladAndSync()),
    );
    unawaited(_probeMoySkladAndSync());
  }

  Future<void> _probeMoySkladAndSync() async {
    final gateRepository = ProductionWorkplaceRepository();
    if (await gateRepository.isSyncEmergencyStopped()) return;
    if (_autoSyncRunning) return;
    final apiRetryAfter = _apiRetryAfter;
    if (apiRetryAfter != null && DateTime.now().isBefore(apiRetryAfter)) return;
    _autoSyncRunning = true;
    final repository = ProductionWorkplaceRepository();
    try {
      final api = MoySkladApiClient();
      if (!await api.isConfigured) {
        await repository.saveSetting(
          'production_moysklad_api_status',
          'not_configured',
        );
        await repository.saveSetting('production_moysklad_api_last_error', '');
        await repository.saveSetting(
          'production_moysklad_api_checked_at',
          DateTime.now().toUtc().toIso8601String(),
        );
        return;
      }
      await api.checkConnection();
      _apiRetryAfter = null;
      await repository.saveSetting('production_moysklad_api_status', 'online');
      await repository.saveSetting('production_moysklad_api_last_error', '');
      await repository.saveSetting(
        'production_moysklad_api_checked_at',
        DateTime.now().toUtc().toIso8601String(),
      );

      _queueStoppedOnFailure = false;
      var sent = await _syncForegroundQueue(repository, 'production');
      if (!_queueStoppedOnFailure &&
          !await repository.isSyncEmergencyStopped()) {
        sent += await _syncForegroundQueue(repository, 'writeoff');
      }
      final remaining = await _pendingItemCount();
      try {
        await _initializeNotifications();
        if (sent > 0) {
          await showSyncFinished(sent: sent, pending: remaining);
        } else if (_queueStoppedOnFailure &&
            remaining > 0 &&
            await _notificationsEnabled() &&
            await _shouldShowFailureNotification(repository)) {
          await showPendingNotification(remaining, alert: true);
        }
      } catch (_) {
        // Notification failure must not roll back completed API operations.
      }
      if (remaining <= 0) _queueRetryAfter.clear();
    } on MoySkladApiException catch (error) {
      final status = error.statusCode == 401 || error.statusCode == 403
          ? 'auth_error'
          : error.statusCode != null && error.statusCode! >= 500
              ? 'service_unavailable'
              : 'unavailable';
      await repository.saveSetting('production_moysklad_api_status', status);
      await repository.saveSetting('production_moysklad_api_last_error', error.message);
      await repository.saveSetting(
        'production_moysklad_api_checked_at',
        DateTime.now().toUtc().toIso8601String(),
      );
      _apiRetryAfter = DateTime.now().add(const Duration(seconds: 45));
    } catch (error) {
      await repository.saveSetting('production_moysklad_api_status', 'unavailable');
      await repository.saveSetting('production_moysklad_api_last_error', error.toString());
      await repository.saveSetting(
        'production_moysklad_api_checked_at',
        DateTime.now().toUtc().toIso8601String(),
      );
      _apiRetryAfter = DateTime.now().add(const Duration(seconds: 45));
    } finally {
      _autoSyncRunning = false;
    }
  }

  Future<int> _syncForegroundQueue(
    ProductionWorkplaceRepository repository,
    String scope,
  ) async {
    _queueStoppedOnFailure = false;
    if (await repository.isSyncEmergencyStopped() ||
        await repository.isAutomaticSyncPaused(scope)) {
      _queueStoppedOnFailure = true;
      return 0;
    }
    final retryAfter = _queueRetryAfter[scope];
    if (retryAfter != null && DateTime.now().isBefore(retryAfter)) return 0;

    var sent = 0;
    var retryableFailure = false;
    var permanentFailure = false;
    // The scopes run sequentially; the first failed record stops this batch
    // before the next scope can start.
    final service = ProductionWorkplaceSyncService(repository: repository);
    try {
      final records = await repository.getPendingRecords(syncScope: scope);
      for (final record in records) {
        if (await repository.isSyncEmergencyStopped()) break;
        final recordId = record['id'] as int?;
        if (recordId == null) continue;
        try {
          final result = scope == 'writeoff'
              ? await service.syncWriteoffRecord(recordId, automatic: true)
              : await service.syncProductionRecord(recordId, automatic: true);
          sent += result.sentCount;
          retryableFailure = retryableFailure ||
              result.retryable ||
              (result.skippedCount > 0 && result.sentCount == 0);
          permanentFailure = permanentFailure ||
              (result.failedCount > 0 && !result.retryable);
          if (!result.success || result.emergencyStopped) {
            _queueStoppedOnFailure = true;
            break;
          }
        } catch (_) {
          retryableFailure = true;
          _queueStoppedOnFailure = true;
          break;
        }
      }
    } catch (_) {
      retryableFailure = true;
      _queueStoppedOnFailure = true;
    }

    var scopePending = 0;
    try {
      scopePending = await _pendingItemCount(syncScope: scope);
    } catch (_) {
      retryableFailure = true;
      scopePending = 1;
    }
    _queueRetryAfter[scope] = scopePending == 0
        ? null
        : DateTime.now().add(
            retryableFailure
                ? const Duration(minutes: 3)
                : permanentFailure
                    ? const Duration(minutes: 15)
                    : const Duration(minutes: 5),
          );
    return sent;
  }

  Future<void> _initializeNotifications() async {
    if (_notificationsInitialized) return;
    try {
      await _notifications.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_stat_notification'),
        ),
        onDidReceiveNotificationResponse: _onNotificationResponse,
        onDidReceiveBackgroundNotificationResponse:
            productionNotificationTapBackground,
      );
    } on PlatformException catch (error) {
      if (error.code != 'invalid_icon') rethrow;

      // A fallback keeps notifications functional on devices/builds where
      // Android did not package the dedicated status-bar drawable.
      await _notifications.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_stat_notification_fallback'),
        ),
        onDidReceiveNotificationResponse: _onNotificationResponse,
        onDidReceiveBackgroundNotificationResponse:
            productionNotificationTapBackground,
      );
    }
    _notificationsInitialized = true;
    final launchDetails = await _notifications.getNotificationAppLaunchDetails();
    if (launchDetails?.didNotificationLaunchApp == true) {
      final payload = launchDetails?.notificationResponse?.payload;
      if (payload?.startsWith('open_calendar') == true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _openCalendarFromPayload(payload);
        });
      }
    }
  }

  void _openCalendarFromPayload(String? payload) {
    notificationNavigationHandler?.call(payload);
  }

  Future<void> requestPermission() async {
    final enabled = await ProductionWorkplaceRepository().loadSetting(
      'production_notifications_enabled',
    );
    if (enabled == 'false') return;
    // Android can show the runtime permission prompt without initializing
    // notification channels or resolving the small-icon resource first.
    // Requesting permission here must not be blocked by an icon/init failure.
    final android = _notifications.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await android?.requestNotificationsPermission();
    await _initializeNotifications();
  }

  void _onNotificationResponse(NotificationResponse response) {
    if (response.actionId == 'sync_all') {
      unawaited(enqueueSyncAll());
      return;
    }
    if (response.actionId == 'open_calendar' ||
        response.payload?.startsWith('open_calendar') == true ||
        response.actionId == null) {
      _openCalendarFromPayload(response.payload);
    }
  }

  Future<void> schedulePendingReminders({
    bool requestPermission = false,
    bool replaceExisting = true,
  }) async {
    final repository = ProductionWorkplaceRepository();
    final enabled =
        (await repository.loadSetting('production_notifications_enabled') ??
                'true') !=
            'false';
    if (!enabled) {
      await _cancelReminders();
      if (_notificationsInitialized) {
        await _notifications.cancelAll();
      }
      return;
    }

    // Request permission before resolving the notification icon. A missing
    // drawable must not suppress Android's POST_NOTIFICATIONS dialog.
    if (requestPermission) await this.requestPermission();
    await initializeNotifications();
    await initializeBackgroundTasks();
    final pendingCount = await _pendingItemCount();
    if (pendingCount == 0) {
      await _cancelReminders();
      await _notifications.cancel(id: _pendingNotificationId);
      return;
    }
    await showPendingNotification(pendingCount);

    final firstMinutes = int.tryParse(
          await repository.loadSetting(
                'production_notification_first_delay_minutes',
              ) ??
              '15',
        ) ??
        15;
    final repeatMinutes = int.tryParse(
          await repository.loadSetting(
                'production_notification_repeat_delay_minutes',
              ) ??
              '120',
        ) ??
        120;

    if (firstMinutes > 0) {
      await Workmanager().registerOneOffTask(
        'production-reminder-first',
        _reminderTaskName,
        initialDelay: Duration(minutes: firstMinutes),
        existingWorkPolicy: replaceExisting
            ? ExistingWorkPolicy.replace
            : ExistingWorkPolicy.keep,
      );
    } else {
      await Workmanager().cancelByUniqueName('production-reminder-first');
    }

    if (repeatMinutes > 0) {
      await Workmanager().registerOneOffTask(
        'production-reminder-repeat',
        _reminderTaskName,
        initialDelay: Duration(minutes: repeatMinutes),
        existingWorkPolicy: replaceExisting
            ? ExistingWorkPolicy.replace
            : ExistingWorkPolicy.keep,
      );
    } else {
      await Workmanager().cancelByUniqueName('production-reminder-repeat');
    }
  }

  Future<void> _cancelReminders() async {
    try {
      await Workmanager().cancelByUniqueName('production-reminder-first');
      await Workmanager().cancelByUniqueName('production-reminder-repeat');
    } catch (_) {}
  }

  Future<int> _pendingItemCount({String syncScope = 'all'}) =>
      ProductionWorkplaceRepository().getPendingItemCount(syncScope: syncScope);

  Future<void> refreshPendingNotification({bool alert = false}) async {
    if (!await _notificationsEnabled()) {
      if (_notificationsInitialized) {
        await _notifications.cancel(id: _pendingNotificationId);
      }
      return;
    }
    await _initializeNotifications();
    final pendingCount = await _pendingItemCount();
    if (pendingCount == 0) {
      await _notifications.cancel(id: _pendingNotificationId);
      await _cancelReminders();
      return;
    }
    await showPendingNotification(pendingCount, alert: alert);
  }

  Future<void> showPendingNotification(
    int pendingCount, {
    bool alert = false,
  }) async {
    if (!await _notificationsEnabled()) return;
    await _initializeNotifications();
    if (pendingCount <= 0) return;
    final records = await ProductionWorkplaceRepository().getPendingRecords();

    // Newly created operations need time to complete their multi-step
    // MoySklad create/lookup/verify/post workflow. Never warn about pending
    // work during the first five minutes after the newest pending record.
    DateTime? newestPendingCreation;
    for (final record in records) {
      final createdAt = DateTime.tryParse(record['created_at']?.toString() ?? '');
      if (createdAt != null &&
          (newestPendingCreation == null ||
              createdAt.isAfter(newestPendingCreation))) {
        newestPendingCreation = createdAt;
      }
    }
    if (newestPendingCreation != null &&
        DateTime.now().difference(newestPendingCreation) <
            const Duration(minutes: 5)) {
      await _notifications.cancel(id: _pendingNotificationId);
      return;
    }

    const pendingStatuses = {
      'local',
      'pending',
      'pending_update',
      'pending_check',
      'sending',
      'checking',
      'error',
      'deleted',
    };
    Map<String, dynamic>? firstPendingRecord;
    for (final record in records) {
      final items = (record['items'] as List? ?? const []);
      if (items.any((item) =>
          item is Map &&
          pendingStatuses.contains(item['sync_status']?.toString()))) {
        firstPendingRecord = record;
        break;
      }
    }
    final payload = firstPendingRecord == null
        ? 'open_calendar'
        : 'open_calendar|${firstPendingRecord['original_work_date'] ?? firstPendingRecord['work_date']}|${firstPendingRecord['id']}';
    await _notifications.show(
      id: _pendingNotificationId,
      title: 'Отправка завершена',
      body: 'Остались работы, которые пока не удалось отправить ($pendingCount). Приложение повторит попытку автоматически.',
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          alert
              ? 'production_workplace_sync'
              : 'production_workplace_sync_silent',
          alert ? 'Напоминания о синхронизации' : 'Ожидающие работы',
          channelDescription: 'Работы и списания, не переданные в МойСклад',
          importance: alert ? Importance.high : Importance.low,
          priority: alert ? Priority.high : Priority.low,
          onlyAlertOnce: !alert,
          ongoing: false,
          autoCancel: false,
          actions: [
            AndroidNotificationAction(
              'sync_all',
              'Повторить отправку',
              showsUserInterface: false,
              cancelNotification: false,
            ),
            AndroidNotificationAction(
              'open_calendar',
              'Открыть записи',
              showsUserInterface: true,
              cancelNotification: true,
            ),
          ],
        ),
      ),
      payload: payload,
    );
  }

  Future<void> showSyncFinished({
    required int sent,
    required int pending,
    int? totalPending,
    String? scope,
  }) async {
    if (!await _notificationsEnabled()) return;
    await _initializeNotifications();
    if (pending > 0) {
      await showPendingNotification(totalPending ?? pending, alert: true);
      return;
    }
    if ((totalPending ?? pending) <= 0) {
      await _cancelReminders();
      if (sent <= 0) return;
    }
    final notificationId = switch (scope) {
      'production' => _productionSyncNotificationId,
      'writeoff' => _writeoffSyncNotificationId,
      _ => _pendingNotificationId,
    };
    final title = switch (scope) {
      'production' => 'Производство отправлено',
      'writeoff' => 'Списания отправлены',
      _ => 'Синхронизация завершена',
    };
    final subject = switch (scope) {
      'production' => 'операций производства',
      'writeoff' => 'списаний',
      _ => 'операций',
    };
    await _notifications.show(
      id: notificationId,
      title: title,
      body: sent > 0
          ? 'Передано: $sent $subject.'
          : 'Новых операций для отправки нет.',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'production_workplace_sync',
          'Синхронизация производства',
          channelDescription: 'Состояние передачи техопераций и списаний в МойСклад',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          autoCancel: true,
        ),
      ),
    );
    if (totalPending != null && totalPending > 0) {
      await showPendingNotification(totalPending, alert: true);
    }
  }

  Future<void> showMismatchNotification({
    required String itemName,
    required String expected,
    required String actual,
    required String workDate,
    required int recordId,
    int notificationId = _mismatchNotificationId,
  }) async {
    final repository = ProductionWorkplaceRepository();
    final notificationsEnabled =
        await repository.loadSetting('production_notifications_enabled');
    final mismatchEnabled =
        await repository.loadSetting('production_notification_mismatch_enabled');
    if (notificationsEnabled == 'false' || mismatchEnabled == 'false') return;
    await _initializeNotifications();
    await _notifications.show(
      id: notificationId,
      title: 'Отчёты Леруа — расхождение',
      body: '$itemName: в приложении $expected, в МойСклад $actual.',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'production_workplace_mismatch',
          'Расхождения с МойСклад',
          channelDescription: 'Предупреждения о несовпадающих количествах',
          importance: Importance.high,
          priority: Priority.high,
          actions: [
            AndroidNotificationAction(
              'open_calendar',
              'Открыть календарь',
              showsUserInterface: true,
            ),
          ],
        ),
      ),
      payload: 'open_calendar|$workDate|$recordId',
    );
  }

  Future<void> clearMismatchNotification(int itemId) async {
    await _initializeNotifications();
    await _notifications.cancel(id: _mismatchNotificationId + itemId);
  }

  Future<void> enqueueSyncScope(String scope) async {
    if (scope != 'production' && scope != 'writeoff') {
      throw ArgumentError.value(scope, 'scope', 'Expected production or writeoff');
    }
    if (await ProductionWorkplaceRepository().isSyncEmergencyStopped()) return;
    await initializeBackgroundTasks();
    final isWriteoff = scope == 'writeoff';
    try {
      await Workmanager().registerOneOffTask(
        'production-sync-from-entry-$scope',
        isWriteoff ? _writeoffSyncTaskName : _productionSyncTaskName,
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingWorkPolicy.keep,
      );
    } catch (_) {}
  }

  Future<void> enqueueSyncAll() async {
    if (await ProductionWorkplaceRepository().isSyncEmergencyStopped()) return;
    await initializeBackgroundTasks();
    try {
      await Workmanager().registerOneOffTask(
        'production-sync-from-notification',
        _productionSyncTaskName,
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingWorkPolicy.keep,
      );
    } catch (_) {}
    try {
      await Workmanager().registerOneOffTask(
        'writeoff-sync-from-notification',
        _writeoffSyncTaskName,
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingWorkPolicy.keep,
      );
    } catch (_) {}
  }
}

@pragma('vm:entry-point')
void productionNotificationTapBackground(NotificationResponse response) {
  WidgetsFlutterBinding.ensureInitialized();
  ui.DartPluginRegistrant.ensureInitialized();
  if (response.actionId == 'sync_all') {
    unawaited(ProductionWorkplaceNotifications.instance.enqueueSyncAll());
  }
}

@pragma('vm:entry-point')
void productionWorkmanagerDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    ui.DartPluginRegistrant.ensureInitialized();
    await DatabaseHelper.instance.database;

    final notifications = ProductionWorkplaceNotifications.instance;

    if (taskName == _reminderTaskName) {
      try {
        await notifications._initializeNotifications();
        await notifications.refreshPendingNotification(alert: true);
      } catch (_) {
        // A reminder rendering problem must not crash unrelated work.
      }
      return true;
    }

    if (taskName != _syncTaskName &&
        taskName != _productionSyncTaskName &&
        taskName != _writeoffSyncTaskName) {
      return true;
    }
    final syncScopes = taskName == _productionSyncTaskName
        ? const ['production']
        : taskName == _writeoffSyncTaskName
            ? const ['writeoff']
            : const ['production', 'writeoff'];

    final repository = ProductionWorkplaceRepository();
    try {
      // A durable emergency stop gates every worker, including jobs already
      // queued by WorkManager before the stop was activated.
      if (await repository.isSyncEmergencyStopped()) return true;
      // A Wi-Fi/mobile connection is not enough: only the MoySklad API
      // health check decides whether this app is online.
      try {
        final api = MoySkladApiClient();
        if (!await api.isConfigured) {
          await repository.saveSetting(
            'production_moysklad_api_status',
            'not_configured',
          );
          await repository.saveSetting('production_moysklad_api_last_error', '');
          await repository.saveSetting(
            'production_moysklad_api_checked_at',
            DateTime.now().toUtc().toIso8601String(),
          );
          await notifications.refreshPendingNotification();
          // No token is a configuration state, not a transient network
          // failure. The periodic task will check again after configuration.
          return true;
        }
        await api.checkConnection();
        await repository.saveSetting(
          'production_moysklad_api_status',
          'online',
        );
        await repository.saveSetting('production_moysklad_api_last_error', '');
        await repository.saveSetting(
          'production_moysklad_api_checked_at',
          DateTime.now().toUtc().toIso8601String(),
        );
      } on MoySkladApiException catch (error) {
        final status = error.statusCode == 401 || error.statusCode == 403
            ? 'auth_error'
            : error.statusCode != null && error.statusCode! >= 500
                ? 'service_unavailable'
                : 'unavailable';
        await repository.saveSetting('production_moysklad_api_status', status);
        await repository.saveSetting(
          'production_moysklad_api_last_error',
          error.message,
        );
        await repository.saveSetting(
          'production_moysklad_api_checked_at',
          DateTime.now().toUtc().toIso8601String(),
        );
        await notifications.refreshPendingNotification();
        return false;
      }
      var sent = 0;
      var retryNeeded = false;
      var queueStopped = false;
      final syncService = ProductionWorkplaceSyncService();
      for (final scope in syncScopes) {
        if (await repository.isAutomaticSyncPaused(scope)) {
          queueStopped = true;
          break;
        }
        try {
          final pendingRecords =
              await repository.getPendingRecords(syncScope: scope);
          for (final record in pendingRecords) {
            if (await repository.isSyncEmergencyStopped()) break;
            final recordId = record['id'] as int?;
            if (recordId == null) continue;
            try {
              final result = scope == 'writeoff'
                  ? await syncService.syncWriteoffRecord(recordId, automatic: true)
                  : await syncService.syncProductionRecord(recordId, automatic: true);
              sent += result.sentCount;
              if (result.retryable ||
                  (result.skippedCount > 0 && result.sentCount == 0)) {
                retryNeeded = true;
              }
              if (!result.success || result.emergencyStopped) {
                retryNeeded = result.retryable && !result.emergencyStopped;
                queueStopped = true;
                break;
              }
            } catch (_) {
              retryNeeded = true;
              queueStopped = true;
              break;
            }
          }
        } catch (_) {
          retryNeeded = true;
          queueStopped = true;
        }
        if (queueStopped) break;
      }

      final notificationScope =
          syncScopes.length == 1 ? syncScopes.single : null;
      final remaining = await notifications._pendingItemCount(
        syncScope: notificationScope ?? 'all',
      );
      final totalPending = notificationScope == null
          ? remaining
          : await notifications._pendingItemCount();
      try {
        await notifications._initializeNotifications();
        if (sent > 0) {
          await notifications.showSyncFinished(
            sent: sent,
            pending: remaining,
            totalPending: totalPending,
            scope: notificationScope,
          );
        } else if (retryNeeded &&
            remaining > 0 &&
            await notifications._notificationsEnabled() &&
            await notifications._shouldShowFailureNotification(repository)) {
          await notifications.showPendingNotification(remaining, alert: true);
        }
      } catch (_) {
        // Keep the successful sync result even if Android cannot show it.
      }
      return !retryNeeded;
    } catch (error) {
      try {
        await repository.saveSetting('production_moysklad_api_status', 'unavailable');
        await repository.saveSetting(
          'production_moysklad_api_last_error',
          error.toString(),
        );
        await repository.saveSetting(
          'production_moysklad_api_checked_at',
          DateTime.now().toUtc().toIso8601String(),
        );
        await notifications.refreshPendingNotification();
      } catch (_) {}
      return false;
    }
  });
}
