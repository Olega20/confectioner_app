import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_navigation.dart';
import 'app_theme.dart';
import 'data/database_helper.dart';
import 'features/production_workplace/production_calendar_page.dart';
import 'features/production_workplace/production_workplace_notifications.dart';
import 'features/production_workplace/production_workplace_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DatabaseHelper.instance.database;
  notificationNavigationHandler = _openCalendarFromNotification;
  await ProductionWorkplaceNotifications.instance.initialize();
  final themeController = AppThemeController();
  await themeController.load();
  runApp(ConfectionerApp(themeController: themeController));
  unawaited(
    ProductionWorkplaceNotifications.instance.schedulePendingReminders(
      replaceExisting: false,
    ),
  );
}

class ConfectionerApp extends StatelessWidget {
  const ConfectionerApp({super.key, required this.themeController});

  final AppThemeController themeController;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: themeController,
        builder: (context, _) => MaterialApp(
          title: 'Отчёты Леруа',
          navigatorKey: appNavigatorKey,
          debugShowCheckedModeBanner: false,
          themeMode: ThemeMode.light,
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
