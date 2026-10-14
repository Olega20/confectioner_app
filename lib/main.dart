
import 'package:flutter/material.dart';

import 'data/database_helper.dart';
import 'features/warehouses/warehouses_page.dart';
import 'features/products/products_page.dart';
import 'features/suppliers/suppliers_page.dart';
import 'features/catalog/catalog_transfer_page.dart';
import 'features/purchases/purchase_start_page.dart';
import 'features/purchases/completed_purchases_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DatabaseHelper.instance.database;
  runApp(const ZakupkiApp());
}

class ZakupkiApp extends StatelessWidget {
  const ZakupkiApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Закупки',
        debugShowCheckedModeBanner: false,
        themeMode: ThemeMode.system,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          useMaterial3: true,
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.teal,
            brightness: Brightness.dark,
          ),
          useMaterial3: true,
        ),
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
    final sections = <({String title, IconData icon})>[
      (title: 'Закупка', icon: Icons.shopping_cart_outlined),
      (title: 'Заказ', icon: Icons.assignment_outlined),
      (title: 'Список товаров', icon: Icons.inventory_2_outlined),
      (title: 'Список складов', icon: Icons.warehouse_outlined),
      (title: 'Список поставщиков', icon: Icons.local_shipping_outlined),
      (title: 'Завершённые закупки', icon: Icons.history),
      (title: 'Настройки', icon: Icons.settings_outlined),
      (title: 'Импорт и экспорт', icon: Icons.import_export),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Закупки'),
        centerTitle: true,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const SizedBox(height: 8),
            Icon(
              Icons.shopping_basket_outlined,
              size: 64,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              'Главное меню',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 24),
            for (final section in sections) ...[
              Card(
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  minVerticalPadding: 14,
                  leading: Icon(section.icon, size: 28),
                  title: Text(
                    section.title,
                    style: const TextStyle(fontSize: 17),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => openSection(context, section.title),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ],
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
              'Раздел\n\n'
              'Будет реализован следующим этапом.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
}
