import 'package:flutter/material.dart';

import '../../app_theme.dart';
import '../production_workplace/production_workplace_page.dart';
import '../moysklad/moysklad_settings_page.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.themeController});

  final AppThemeController themeController;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Настройки')),
      body: AnimatedBuilder(
        animation: themeController,
        builder: (context, _) => ListView(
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
            Text(
              '4 архитектуры интерфейса и 10 стилей. Выбор меняет компоновку главной, плотность списков, размеры элементов и формы карточек; оформление применяется сразу и сохраняется на устройстве.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 20),
            for (final style in AppStyle.values) ...[
              _StyleOption(
                style: style,
                selected: themeController.style == style,
                onTap: () => themeController.setStyle(style),
              ),
              const SizedBox(height: 10),
            ],
            const SizedBox(height: 12),
            Card(
              child: ListTile(
                leading: const Icon(Icons.cloud_sync_outlined),
                title: const Text('Подключение МойСклад'),
                subtitle: const Text(
                  'Токен API и организация по умолчанию для LZakup',
                ),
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
                subtitle: const Text(
                  'Отдельный пилотный раздел для производства и списаний',
                ),
                trailing: const Icon(Icons.arrow_forward_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ProductionWorkplacePage(themeController: themeController),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded, color: colors.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Каждая архитектура задаёт собственную компоновку, а входящие в неё стили меняют палитру, формы, плотность и размеры элементов. Данные закупок, контактов и отметок отправки не затрагиваются.',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StyleOption extends StatelessWidget {
  const _StyleOption({
    required this.style,
    required this.selected,
    required this.onTap,
  });

  final AppStyle style;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = switch (style) {
      AppStyle.graphite => const Color(0xFF27C9B7),
      AppStyle.clean => const Color(0xFF3563E9),
      AppStyle.soft => const Color(0xFFE97845),
      AppStyle.ocean => const Color(0xFF087EAB),
      AppStyle.forest => const Color(0xFF397653),
      AppStyle.sunset => const Color(0xFFD85F45),
      AppStyle.lavender => const Color(0xFF8B69C6),
      AppStyle.midnight => const Color(0xFF8DA7FF),
      AppStyle.mono => const Color(0xFF424750),
      AppStyle.compact => const Color(0xFF168477),
    };
    final background = switch (style) {
      AppStyle.graphite => const Color(0xFF101720),
      AppStyle.clean => const Color(0xFFF4F6FA),
      AppStyle.soft => const Color(0xFFF8F2E9),
      AppStyle.ocean => const Color(0xFFEAF4F8),
      AppStyle.forest => const Color(0xFFEEF4EC),
      AppStyle.sunset => const Color(0xFFFFF1E9),
      AppStyle.lavender => const Color(0xFFF4F0FA),
      AppStyle.midnight => const Color(0xFF0D1020),
      AppStyle.mono => const Color(0xFFF1F2F3),
      AppStyle.compact => const Color(0xFFF5F8F7),
    };
    final previewCard = switch (style) {
      AppStyle.graphite => const Color(0xFF1B2633),
      AppStyle.midnight => const Color(0xFF191E32),
      _ => Colors.white,
    };
    final radius = switch (style) {
      AppStyle.graphite || AppStyle.midnight => 9.0,
      AppStyle.clean || AppStyle.forest => 14.0,
      AppStyle.soft => 20.0,
      AppStyle.ocean => 16.0,
      AppStyle.sunset || AppStyle.lavender => 19.0,
      AppStyle.mono || AppStyle.compact => 7.0,
    };

    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(radius + 4),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                width: 76,
                height: 88,
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: background,
                  borderRadius: BorderRadius.circular(radius),
                ),
                child: Column(
                  children: [
                    Container(
                      height: style == AppStyle.compact ? 8 : 11,
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(radius / 2),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Expanded(
                      child: Row(
                        children: [
                          Expanded(
                            child: Container(
                              decoration: BoxDecoration(
                                color: previewCard,
                                borderRadius: BorderRadius.circular(radius / 2),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Container(
                              decoration: BoxDecoration(
                                color: previewCard,
                                borderRadius: BorderRadius.circular(radius / 2),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 5),
                    Container(
                      height: style == AppStyle.compact ? 5 : 7,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(radius / 2),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(style.icon, size: 18, color: colors.primary),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            style.title,
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Архитектура: ${style.architectureTitle}',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: colors.primary,
                            fontWeight: FontWeight.w800,
                          ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      style.subtitle,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                    ),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        for (final color in [background, accent, previewCard]) ...[
                          Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: colors.outlineVariant,
                                width: 0.7,
                              ),
                            ),
                          ),
                          const SizedBox(width: 5),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                color: selected ? colors.primary : colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
