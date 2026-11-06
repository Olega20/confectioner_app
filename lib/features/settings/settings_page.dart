import 'package:flutter/material.dart';

import '../../app_theme.dart';
import '../production_workplace/production_workplace_page.dart';
import '../production_workplace/production_workplace_settings_page.dart';
import '../moysklad/moysklad_settings_page.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.themeController});

  final AppThemeController themeController;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Настройки')),
      body: AnimatedBuilder(
        animation: themeController,
        builder: (context, _) {
          final controller = themeController;
          final dark = controller.darkMode ?? false;
          final accent = controller.accentColor ??
              Theme.of(context).colorScheme.primary;
          return ListView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              Text(
                'Внешний вид',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                    ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Настройки оформления сохраняются на этом устройстве и применяются сразу.',
              ),
              const SizedBox(height: 14),
              Card(
                child: SwitchListTile(
                  secondary: Icon(dark ? Icons.dark_mode : Icons.light_mode),
                  title: const Text('Тёмная тема'),
                  subtitle: Text(dark ? 'Включена' : 'Выключена'),
                  value: dark,
                  onChanged: controller.setDarkMode,
                ),
              ),
              const SizedBox(height: 10),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Акцентный цвет',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Цвет кнопок, выделений и основных элементов приложения.',
                      ),
                      const SizedBox(height: 12),
                      Center(
                        child: HueColorWheel(
                          color: accent,
                          onChanged: controller.setAccentColor,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          CircleAvatar(radius: 13, backgroundColor: accent),
                          const SizedBox(width: 10),
                          Text(
                            '#${accent.toARGB32().toRadixString(16).substring(2).toUpperCase()}',
                          ),
                          const Spacer(),
                          TextButton(
                            onPressed: controller.resetAccentColor,
                            child: const Text('Сбросить цвет'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.cloud_sync_outlined),
                  title: const Text('Подключение МойСклад'),
                  subtitle: const Text('Токен API и организация по умолчанию'),
                  trailing: const Icon(Icons.arrow_forward_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const MoySkladSettingsPage(),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.precision_manufacturing_outlined),
                  title: const Text('Рабочее место сотрудника цеха'),
                  subtitle: const Text('Производство, списания и выдача товаров'),
                  trailing: const Icon(Icons.arrow_forward_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ProductionWorkplacePage(
                        themeController: themeController,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
