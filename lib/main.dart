import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_navigation.dart';
import 'app_theme.dart';
import 'data/database_helper.dart';
import 'features/production_workplace/production_calendar_page.dart';
import 'features/production_workplace/production_remote_recovery_lifecycle.dart';
import 'features/production_workplace/production_workplace_notifications.dart';
import 'widgets/api_connection_indicator.dart';
import 'features/production_workplace/production_workplace_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DatabaseHelper.instance.database;
  notificationNavigationHandler = _openCalendarFromNotification;
  final themeController = AppThemeController();
  await themeController.load();
  runApp(ConfectionerApp(themeController: themeController));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(_initializePostLaunchServices());
  });
}

Future<void> _initializePostLaunchServices() async {
  final notifications = ProductionWorkplaceNotifications.instance;
  // Ask for Android 13+ notification permission before initializing the
  // notification plugin: initialization can fail if an icon resource is
  // missing, but that must never suppress the system permission prompt.
  try {
    await notifications.requestPermission();
  } catch (error, stackTrace) {
    debugPrint('Notification permission request failed: $error\\n$stackTrace');
  }
  try {
    await notifications.initializeNotifications();
  } catch (error, stackTrace) {
    debugPrint('Notification initialization failed: $error\\n$stackTrace');
  }
  // Background scheduling is independent from notification rendering.
  try {
    await notifications.initializeBackgroundTasks();
  } catch (error, stackTrace) {
    debugPrint('Background task initialization failed: $error\\n$stackTrace');
  }
  try {
    await notifications.schedulePendingReminders(replaceExisting: false);
  } catch (error, stackTrace) {
    debugPrint('Pending reminder scheduling failed: $error\\n$stackTrace');
  }
  // Probe the MoySklad API while the app is alive. Network presence alone
  // never switches the workplace back to online mode.
  notifications.startAutoSyncMonitoring();
  ProductionRemoteRecoveryLifecycle().start();
}

class ConfectionerApp extends StatelessWidget {
  const ConfectionerApp({super.key, required this.themeController});

  final AppThemeController themeController;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: themeController,
        builder: (context, _) => MaterialApp(
          title: 'Рабочее место кондитера',
          navigatorKey: appNavigatorKey,
          debugShowCheckedModeBanner: false,
          themeMode: themeController.darkMode == true ? ThemeMode.dark : ThemeMode.light,
          locale: const Locale('ru', 'RU'),
          supportedLocales: const [Locale('ru', 'RU')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: buildAppTheme(
            darkMode: themeController.darkMode ?? false,
            accentColor: themeController.accentColor,
          ),
          home: ProductionWorkplacePage(themeController: themeController),
          builder: (context, child) => ApiConnectionIndicatorOverlay(
            child: child ?? const SizedBox.shrink(),
          ),
        ),
      );
}

void _openCalendarFromNotification(String? payload) {
  final parts = (payload ?? '').split('|');
  final workDate = parts.length > 1 ? DateTime.tryParse(parts[1]) : null;
  final recordId = parts.length > 2 ? int.tryParse(parts[2]) : null;
  appNavigatorKey.currentState?.push(
    MaterialPageRoute<void>(
      builder: (_) => ProductionCalendarPage(
        initialDate: workDate,
        initialRecordId: recordId,
      ),
    ),
  );
}
