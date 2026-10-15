import 'package:flutter/material.dart';

import 'data/database_helper.dart';
import 'features/catalog/catalog_transfer_page.dart';
import 'features/products/products_page.dart';
import 'features/purchases/completed_purchases_page.dart';
import 'features/purchases/delivery_calendar_page.dart';
import 'features/purchases/purchase_start_page.dart';
import 'features/suppliers/suppliers_page.dart';
import 'features/warehouses/warehouses_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DatabaseHelper.instance.database;
  runApp(const ZakupkiApp());
}

class ZakupkiApp extends StatelessWidget {
  const ZakupkiApp({super.key});

  static const _seedColor = Color(0xFF087E78);

  ThemeData _buildTheme(Brightness brightness) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: _seedColor,
      brightness: brightness,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: brightness == Brightness.light
          ? const Color(0xFFF5F7F7)
          : const Color(0xFF101817),
      appBarTheme: AppBarTheme(
        backgroundColor: brightness == Brightness.light
            ? const Color(0xFFF5F7F7)
            : const Color(0xFF101817),
        foregroundColor: colorScheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: colorScheme.onSurface,
          fontSize: 21,
          fontWeight: FontWeight.w700,
        ),
      ),
      cardTheme: CardThemeData(
        color: brightness == Brightness.light
            ? Colors.white
            : const Color(0xFF1B2422),
        elevation: 0,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.55),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: brightness == Brightness.light
            ? Colors.white
            : const Color(0xFF1B2422),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colorScheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colorScheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colorScheme.primary, width: 1.6),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 52),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
        ),
      ),
      listTileTheme: const ListTileThemeData(
        minVerticalPadding: 12,
        contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      ),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Закупки',
        debugShowCheckedModeBanner: false,
        themeMode: ThemeMode.system,
        theme: _buildTheme(Brightness.light),
        darkTheme: _buildTheme(Brightness.dark),
        home: const HomePage(),
      );
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  void openSection(BuildContext context, String title) {
    if (title == 'Закупка' || title == 'Заказ') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PurchaseStartPage(operationType: title),
        ),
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
    final isDark = theme.brightness == Brightness.dark;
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
            const Text('Закупки'),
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
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: isDark
                          ? const [Color(0xFF164D49), Color(0xFF203A38)]
                          : const [Color(0xFF087E78), Color(0xFF145D63)],
                    ),
                    borderRadius: BorderRadius.circular(28),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(30),
                        ),
                        child: const Text(
                          'УПРАВЛЕНИЕ ЗАКУПКАМИ',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            letterSpacing: 1.1,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        'Всё для закупок —\nв одном месте',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 27,
                          height: 1.12,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Товары, склады, поставщики и история операций.',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.86),
                          fontSize: 14,
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: () => openSection(context, 'Закупка'),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: const Color(0xFF075D58),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 14,
                          ),
                        ),
                        icon: const Icon(Icons.add_shopping_cart_rounded),
                        label: const Text('Начать закупку'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                const _DeliverySummaryCard(),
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
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: sections.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    mainAxisExtent: 156,
                  ),
                  itemBuilder: (context, index) {
                    final section = sections[index];

                    return _SectionCard(
                      section: section,
                      onTap: () => openSection(context, section.title),
                    );
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DeliverySummaryCard extends StatelessWidget {
  const _DeliverySummaryCard();

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final date = '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    return FutureBuilder<int>(
      future: DatabaseHelper.instance.database.then((db) async {
        final rows = await db.rawQuery('''SELECT COUNT(*) AS total FROM purchase_items pi INNER JOIN purchases p ON p.id = pi.purchase_id WHERE p.status = 'completed' AND pi.delivery_date = ? AND pi.is_received = 0''', [date]);
        return (rows.first['total'] as int?) ?? 0;
      }),
      builder: (context, snapshot) {
        final count = snapshot.data ?? 0;
        final theme = Theme.of(context);
        return Card(
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DeliveryCalendarPage())),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Container(width: 48, height: 48, decoration: BoxDecoration(color: theme.colorScheme.primaryContainer, borderRadius: BorderRadius.circular(16)), child: Icon(Icons.calendar_month_rounded, color: theme.colorScheme.onPrimaryContainer)),
                  const SizedBox(width: 14),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Календарь поставок', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 3),
                    Text(snapshot.connectionState == ConnectionState.waiting ? 'Загрузка…' : count == 0 ? 'Сегодня поставок не ожидается' : 'Сегодня ожидается строк: $count', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  ])),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
            ),
          ),
        );
      },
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
  });

  final _HomeSection section;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: section.accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      section.icon,
                      color: section.accent,
                      size: 23,
                    ),
                  ),
                  const Spacer(),
                  Icon(
                    Icons.arrow_outward_rounded,
                    size: 17,
                    color: theme.colorScheme.onSurfaceVariant,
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
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ),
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
