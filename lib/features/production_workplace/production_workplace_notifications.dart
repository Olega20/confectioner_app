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

const String _syncTaskName = 'production_sync';
const String _reminderTaskName = 'production_reminder';
const String _periodicSyncTaskUniqueName = 'production-auto-sync-periodic';
const int _pendingNotificationId = 7101;
const int _mismatchNotificationId = 7102;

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
  DateTime? _autoSyncRetryAfter;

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
      await Workmanager().registerPeriodicTask(
        _periodicSyncTaskUniqueName,
        _syncTaskName,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
    } catch (_) {
      // The in-process API monitor remains available if periodic scheduling
      // is temporarily unavailable on a device.
    }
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
    if (_autoSyncRunning) return;
    final retryAfter = _autoSyncRetryAfter;
    if (retryAfter != null && DateTime.now().isBefore(retryAfter)) return;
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
      await repository.saveSetting('production_moysklad_api_status', 'online');
      await repository.saveSetting('production_moysklad_api_last_error', '');
      await repository.saveSetting(
        'production_moysklad_api_checked_at',
        DateTime.now().toUtc().toIso8601String(),
      );

      final records = await repository.getPendingRecords();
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
      final pendingRecords = records.where((record) =>
          (record['items'] as List? ?? const []).any((item) =>
              item is Map &&
              pendingStatuses.contains(item['sync_status']?.toString()))).toList();
      if (pendingRecords.isEmpty) {
        _autoSyncRetryAfter = null;
        return;
      }

      var sent = 0;
      var retryableFailure = false;
      var permanentFailure = false;
      final syncService = ProductionWorkplaceSyncService(repository: repository);
      for (final record in pendingRecords) {
        final recordId = record['id'] as int?;
        if (recordId == null) continue;
        try {
          final result = await syncService.syncRecord(recordId);
          sent += result.sentCount;
          retryableFailure = retryableFailure || result.retryable;
          permanentFailure = permanentFailure ||
              (result.failedCount > 0 && !result.retryable);
        } catch (_) {
          // The persisted record state remains queued for the next attempt.
          retryableFailure = true;
        }
      }
      final remaining = await _pendingItemCount();
      try {
        await _initializeNotifications();
        await showSyncFinished(sent: sent, pending: remaining);
      } catch (_) {
        // Notification failure must not roll back completed API operations.
      }
      _autoSyncRetryAfter = remaining <= 0
          ? null
          : DateTime.now().add(
              retryableFailure
                  ? const Duration(minutes: 3)
                  : permanentFailure
                      ? const Duration(minutes: 15)
                      : const Duration(minutes: 5),
            );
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
      _autoSyncRetryAfter = DateTime.now().add(const Duration(seconds: 45));
    } catch (error) {
      await repository.saveSetting('production_moysklad_api_status', 'unavailable');
      await repository.saveSetting('production_moysklad_api_last_error', error.toString());
      await repository.saveSetting(
        'production_moysklad_api_checked_at',
        DateTime.now().toUtc().toIso8601String(),
      );
      _autoSyncRetryAfter = DateTime.now().add(const Duration(seconds: 45));
    } finally {
      _autoSyncRunning = false;
    }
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
          android: AndroidInitializationSettings('ic_launcher'),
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

  Future<int> _pendingItemCount() async {
    final records = await ProductionWorkplaceRepository().getPendingRecords();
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
    var count = 0;
    for (final record in records) {
      for (final item in (record['items'] as List? ?? const [])) {
        if (item is Map &&
            pendingStatuses.contains(item['sync_status']?.toString())) {
          count++;
        }
      }
    }
    return count;
  }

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
      title: 'Отчёты Леруа',
      body: 'Не синхронизировано позиций (работ и списаний): $pendingCount. Нажмите «Синхронизировать» или откройте календарь.',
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
              'Синхронизировать',
              showsUserInterface: false,
              cancelNotification: false,
            ),
            AndroidNotificationAction(
              'open_calendar',
              'Открыть календарь',
              showsUserInterface: true,
              cancelNotification: true,
            ),
          ],
        ),
      ),
      payload: payload,
    );
  }

  Future<void> showSyncProgress(int completed, int total) async {
    if (!await _notificationsEnabled()) return;
    await _initializeNotifications();
    final progress = total <= 0
        ? 0
        : ((completed / total) * 100).round().clamp(0, 100).toInt();
    await _notifications.show(
      id: _pendingNotificationId,
      title: 'Отчёты Леруа',
      body: 'Синхронизация: $completed из $total позиций обработано.',
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'production_workplace_sync_progress',
          'Ход синхронизации',
          channelDescription: 'Прогресс отправки работ и списаний в МойСклад',
          importance: Importance.low,
          priority: Priority.low,
          onlyAlertOnce: true,
          showProgress: true,
          maxProgress: 100,
          progress: progress,
        ),
      ),
    );
  }

  Future<void> showSyncFinished({
    required int sent,
    required int pending,
  }) async {
    if (!await _notificationsEnabled()) return;
    await _initializeNotifications();
    if (pending > 0) {
      await showPendingNotification(pending, alert: true);
      return;
    }
    await _cancelReminders();
    await _notifications.show(
      id: _pendingNotificationId,
      title: 'Отчёты Леруа',
      body: sent > 0
          ? 'Отправка завершена. Документов передано: $sent. Откройте календарь для сверки количеств.'
          : 'Новых работ для отправки нет. Откройте календарь для проверки статусов.',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'production_workplace_sync',
          'Синхронизация производства',
          channelDescription: 'Состояние передачи работ и списаний в МойСклад',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          autoCancel: true,
        ),
      ),
    );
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

  Future<void> enqueueSyncAll() async {
    await initializeBackgroundTasks();
    await Workmanager().registerOneOffTask(
      'production-sync-from-notification',
      _syncTaskName,
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingWorkPolicy.keep,
    );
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

    if (taskName != _syncTaskName) return true;

    final repository = ProductionWorkplaceRepository();
    try {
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
      final records = await repository.getPendingRecords();
      final pendingRecords = records.where((record) {
        final items = (record['items'] as List? ?? const []);
        return items.any((item) =>
            item is Map &&
            const {
              'local',
              'pending',
              'pending_update',
              'pending_check',
              'sending',
              'checking',
              'error',
              'deleted',
            }.contains(item['sync_status']?.toString()));
      }).toList();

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
      final totalItems = pendingRecords.fold<int>(
        0,
        (total, record) => total +
            (record['items'] as List? ?? const []).where((item) =>
                item is Map &&
                pendingStatuses.contains(item['sync_status']?.toString())).length,
      );
      var completedItems = 0;
      var sent = 0;
      var retryNeeded = false;
      final syncService = ProductionWorkplaceSyncService();
      for (final record in pendingRecords) {
        final recordId = record['id'] as int?;
        final recordPendingItems =
            (record['items'] as List? ?? const []).where((item) =>
                item is Map &&
                pendingStatuses.contains(item['sync_status']?.toString())).length;
        if (recordId != null) {
          try {
            final result = await syncService.syncRecord(recordId);
            sent += result.sentCount;
            // Retry transient API failures and ambiguous-result verification.
            // Permanent validation/auth errors remain visible for user action.
            if (result.retryable ||
                (result.skippedCount > 0 && result.sentCount == 0)) {
              retryNeeded = true;
            }
          } catch (_) {
            // An unexpected failure may have left a record unfinished.
            retryNeeded = true;
          }
        }
        completedItems += recordPendingItems;
        await Workmanager().reportProgress({
          'completed': completedItems,
          'total': totalItems,
        });
        // Keep WorkManager progress available to the OS without showing
        // per-batch notifications. The user receives one final result only.
      }

      final remaining = await notifications._pendingItemCount();
      try {
        await notifications._initializeNotifications();
        await notifications.showSyncFinished(sent: sent, pending: remaining);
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
