import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_theme.dart';
import 'data/database_helper.dart';
import 'features/catalog/catalog_transfer_page.dart';
import 'features/products/products_page.dart';
import 'features/purchases/completed_purchases_page.dart';
import 'features/purchases/delivery_calendar_page.dart';
import 'features/purchases/home_week_calendar.dart';
import 'features/purchases/purchase_start_page.dart';
import 'features/suppliers/suppliers_page.dart';
import 'features/warehouses/warehouses_page.dart';
import 'features/settings/settings_page.dart';
import 'features/moysklad/slot_placement_page.dart';
import 'features/moysklad/moysklad_products_page.dart';
import 'features/moysklad/inventory_list_page.dart';
import 'features/production_workplace/production_workplace_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DatabaseHelper.instance.database;
  final themeController = AppThemeController();
  await themeController.load();
  runApp(ZakupkiApp(themeController: themeController));
}

class ZakupkiApp extends StatelessWidget {
  const ZakupkiApp({super.key, required this.themeController});

  final AppThemeController themeController;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: themeController,
        builder: (context, _) => MaterialApp(
          title: 'LZakup',
          debugShowCheckedModeBanner: false,
          themeMode: ThemeMode.light,
          locale: const Locale('ru', 'RU'),
          supportedLocales: const [Locale('ru', 'RU')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: buildAppTheme(themeController.style),
          home: HomePage(themeController: themeController),
        ),
      );
}

class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.themeController});

  final AppThemeController themeController;

  void openSection(BuildContext context, String title) {
    if (title == 'Закупка' || title == 'Заказ') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PurchaseStartPage(operationType: title),
        ),
      );
      return;
    }

    if (title == 'Просмотр инвентаризаций') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const InventoryListPage()),
      );
      return;
    }

    if (title == 'Товары из МойСклад') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const MoySkladProductsPage()),
      );
      return;
    }

    if (title == 'Размещение по ячейкам') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const SlotPlacementPage()),
      );
      return;
    }

    if (title == 'Импорт и экспорт') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const CatalogTransferPage(),
        ),
      );
      return;
    }

    if (title == 'Список складов') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const WarehousesPage(),
        ),
      );
      return;
    }

    if (title == 'Список товаров') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const ProductsPage(),
        ),
      );
      return;
    }

    if (title == 'Список поставщиков') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const SuppliersPage(),
        ),
      );
      return;
    }

    if (title == 'Перемещение') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const PurchaseStartPage(operationType: 'Перемещение'),
        ),
      );
      return;
    }

    if (title == 'Календарь поставок') {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DeliveryCalendarPage()));
      return;
    }

    if (title == 'Рабочее место сотрудника цеха') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const ProductionWorkplacePage(),
        ),
      );
      return;
    }

    if (title == 'Настройки') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SettingsPage(themeController: themeController),
        ),
      );
      return;
    }

    if (title == 'Завершённые закупки') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const CompletedPurchasesPage(),
        ),
      );
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlaceholderPage(title: title),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final architecture = themeController.style.architecture;
    final sections = <_HomeSection>[
      const _HomeSection(
        title: 'Закупка',
        subtitle: 'Собрать список покупок',
        icon: Icons.shopping_cart_outlined,
        accent: Color(0xFF087E78),
      ),
      const _HomeSection(
        title: 'Заказ',
        subtitle: 'Подготовить заказ',
        icon: Icons.assignment_outlined,
        accent: Color(0xFF5274C8),
      ),
      const _HomeSection(
        title: 'Просмотр инвентаризаций',
        subtitle: 'Все номера и ID документов МойСклад',
        icon: Icons.list_alt_rounded,
        accent: Color(0xFF3F7C59),
      ),
      const _HomeSection(
        title: 'Товары из МойСклад',
        subtitle: 'Назначить локальные места хранения и фильтровать по группам',
        icon: Icons.inventory_2_outlined,
        accent: Color(0xFFB7791F),
      ),
      const _HomeSection(
        title: 'Размещение по ячейкам',
        subtitle: 'Распределить остатки по ячейкам МойСклад',
        icon: Icons.add_location_alt_outlined,
        accent: Color(0xFF0B7A75),
      ),
      const _HomeSection(
        title: 'Перемещение',
        subtitle: 'Сформировать задание по складу',
        icon: Icons.swap_horiz_rounded,
        accent: Color(0xFF0F8B8D),
      ),
      const _HomeSection(
        title: 'Список товаров',
        subtitle: 'Каталог и поставщики',
        icon: Icons.inventory_2_outlined,
        accent: Color(0xFFB7791F),
      ),
      const _HomeSection(
        title: 'Список складов',
        subtitle: 'Места хранения',
        icon: Icons.warehouse_outlined,
        accent: Color(0xFF8B5CC7),
      ),
      const _HomeSection(
        title: 'Список поставщиков',
        subtitle: 'Контакты и связи',
        icon: Icons.local_shipping_outlined,
        accent: Color(0xFF2878A8),
      ),
      const _HomeSection(
        title: 'Завершённые закупки',
        subtitle: 'История операций',
        icon: Icons.history_rounded,
        accent: Color(0xFF4D8A5B),
      ),
      const _HomeSection(
        title: 'Импорт и экспорт',
        subtitle: 'Перенос и выгрузка данных',
        icon: Icons.import_export_rounded,
        accent: Color(0xFFB65C77),
      ),
      const _HomeSection(
        title: 'Настройки',
        subtitle: 'Параметры приложения',
        icon: Icons.tune_rounded,
        accent: Color(0xFF687782),
      ),
      const _HomeSection(
        title: 'Рабочее место сотрудника цеха',
        subtitle: 'Производство, списания и отчёты',
        icon: Icons.precision_manufacturing_outlined,
        accent: Color(0xFF3E7B64),
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(
                Icons.shopping_basket_rounded,
                color: colorScheme.onPrimaryContainer,
                size: 22,
              ),
            ),
            const SizedBox(width: 11),
            const Text('LZakup'),
          ],
        ),
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final horizontalPadding = constraints.maxWidth >= 700 ? 28.0 : 18.0;
            final columns = constraints.maxWidth >= 760 ? 3 : 2;

            return ListView(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                12,
                horizontalPadding,
                28,
              ),
              children: [
                const HomeWeekCalendar(),
                const SizedBox(height: 28),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Text(
                        'Рабочие разделы',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                    ),
                    Text(
                      '${sections.length} разделов',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (architecture == AppArchitecture.operational)
                  Column(
                    children: [
                      for (final section in sections) ...[
                        _SectionCard(
                          section: section,
                          wide: true,
                          dense: true,
                          onTap: () => openSection(context, section.title),
                        ),
                        const SizedBox(height: 6),
                      ],
                    ],
                  )
                else if (architecture == AppArchitecture.cards)
                  Column(
                    children: [
                      for (final section in sections) ...[
                        _SectionCard(
                          section: section,
                          wide: true,
                          onTap: () => openSection(context, section.title),
                        ),
                        const SizedBox(height: 12),
                      ],
                    ],
                  )
                else if (architecture == AppArchitecture.dashboard)
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: sections.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      crossAxisSpacing: 12,
                      mainAxisSpacing: 12,
                      mainAxisExtent: 158,
                    ),
                    itemBuilder: (context, index) {
                      final section = sections[index];
                      return _SectionCard(
                        section: section,
                        onTap: () => openSection(context, section.title),
                      );
                    },
                  )
                else
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      for (final section in sections)
                        SizedBox(
                          width: (constraints.maxWidth - horizontalPadding * 2 - 12) / 2,
                          height: 178,
                          child: _SectionCard(
                            section: section,
                            onTap: () => openSection(context, section.title),
                          ),
                        ),
                    ],
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _HomeSection {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accent;

  const _HomeSection({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accent,
  });
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.section,
    required this.onTap,
    this.wide = false,
    this.dense = false,
  });

  final _HomeSection section;
  final VoidCallback onTap;
  final bool wide;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Card(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(dense ? 8 : (wide ? 17 : 15)),
          child: wide
              ? Row(
                  children: [
                    _SectionIcon(section: section),
                    SizedBox(width: dense ? 9 : 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            section.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            section.subtitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(Icons.arrow_forward_rounded, color: colors.primary),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _SectionIcon(section: section),
                        const Spacer(),
                        Icon(
                          Icons.arrow_outward_rounded,
                          size: 17,
                          color: colors.onSurfaceVariant,
                        ),
                      ],
                    ),
                    const Spacer(),
                    Text(
                      section.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      section.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(fontSize: 11),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _SectionIcon extends StatelessWidget {
  const _SectionIcon({required this.section});

  final _HomeSection section;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context);
    final compact = style.inputDecorationTheme.isDense == true;
    final roundness = style.cardTheme.shape is RoundedRectangleBorder
        ? (style.cardTheme.shape as RoundedRectangleBorder).borderRadius
        : BorderRadius.circular(14);
    return Container(
      width: compact ? 36 : 42,
      height: compact ? 36 : 42,
      decoration: BoxDecoration(
        color: section.accent.withValues(alpha: 0.12),
        borderRadius: roundness,
      ),
      child: Icon(section.icon, color: section.accent, size: compact ? 20 : 23),
    );
  }
}

class PlaceholderPage extends StatelessWidget {
  const PlaceholderPage({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Раздел\n\nБудет реализован следующим этапом.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
}
