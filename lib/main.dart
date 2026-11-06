import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_theme.dart';
import 'data/database_helper.dart';
import 'features/production_workplace/production_workplace_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DatabaseHelper.instance.database;
  final themeController = AppThemeController();
  await themeController.load();
  runApp(ConfectionerApp(themeController: themeController));
}

class ConfectionerApp extends StatelessWidget {
  const ConfectionerApp({super.key, required this.themeController});

  final AppThemeController themeController;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: themeController,
        builder: (context, _) => MaterialApp(
          title: 'Confectioner',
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
            themeController.style,
            darkMode: themeController.darkMode,
            accentColor: themeController.accentColor,
          ),
          home: ProductionWorkplacePage(themeController: themeController),
        ),
      );
}
