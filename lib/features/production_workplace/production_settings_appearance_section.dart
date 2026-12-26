import 'package:material_ui/material_ui.dart';

import '../../app_theme.dart';
import 'production_hue_color_wheel.dart';

class ProductionSettingsAppearanceSection extends StatelessWidget {
  const ProductionSettingsAppearanceSection({
    super.key,
    required this.themeController,
  });

  final AppThemeController themeController;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
                  animation: themeController,
                  builder: (context, _) {
                    final controller = themeController;
                    final dark = controller.darkMode ?? false;
                    final accent = controller.accentColor ??
                        Theme.of(context).colorScheme.primary;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Внешний вид приложения',
                          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Настройки сохраняются на этом телефоне и применяются сразу.',
                        ),
                        const SizedBox(height: 12),
                        Card(
                          child: SwitchListTile(
                            secondary: Icon(dark ? Icons.dark_mode : Icons.light_mode),
                            title: const Text('Тёмная тема'),
                            subtitle: Text(dark ? 'Включена' : 'Выключена'),
                            value: dark,
                            onChanged: controller.setDarkMode,
                          ),
                        ),
                        const SizedBox(height: 8),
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
                                  'Выбери цвет кнопок, выделений и основных элементов.',
                                ),
                                const SizedBox(height: 12),
                                Center(
                                  child: HueColorWheel(
                                    color: accent,
                                    onChanged: controller.setAccentColor,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    CircleAvatar(
                                      radius: 13,
                                      backgroundColor: accent,
                                    ),
                                    const SizedBox(width: 10),
                                    Text('#${accent.toARGB32().toRadixString(16).substring(2).toUpperCase()}'),
                                    TextButton(
                                      onPressed: controller.resetAccentColor,
                                      child: const Text('Сбросить'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                      ],
                    );
                  },
                );
  }
}
