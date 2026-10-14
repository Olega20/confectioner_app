
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../data/database_helper.dart';
import 'catalog_export_service.dart';
import 'catalog_import_service.dart';

class CatalogTransferPage extends StatefulWidget {
  const CatalogTransferPage({super.key});

  @override
  State<CatalogTransferPage> createState() => _CatalogTransferPageState();
}

class _CatalogTransferPageState extends State<CatalogTransferPage> {
  bool _isExporting = false;
  bool _isImporting = false;

  Future<void> _exportCatalog() async {
    setState(() => _isExporting = true);

    try {
      final db = await DatabaseHelper.instance.database;
      final bytes = await CatalogExportService().createExcel(db);

      if (!mounted) return;

      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Сохранить каталог Excel',
        fileName: 'katalog_zakupki.xlsx',
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
        bytes: Uint8List.fromList(bytes),
      );

      if (!mounted) return;

      if (savedPath == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Сохранение отменено.')),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Файл сохранён: $savedPath')),
        );
      }
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ошибка экспорта: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  Future<void> _importCatalog() async {
    setState(() => _isImporting = true);

    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: 'Выберите Excel-файл каталога',
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
        withData: true,
      );

      if (!mounted) return;

      if (result == null || result.files.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Импорт отменён.')),
        );
        return;
      }

      final db = await DatabaseHelper.instance.database;
      final count = await CatalogImportService().importExcel(
        db,
        result.files.single,
      );

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Импортировано строк: $count')),
      );
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ошибка импорта: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isImporting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Импорт и экспорт'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Экспорт каталога',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Сохранить товары, склады и поставщиков в Excel-файл. '
            'Для каждого склада будет отдельная строка товара.',
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: (_isExporting || _isImporting)
                ? null
                : _exportCatalog,
            icon: _isExporting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.file_download_outlined),
            label: Text(
              _isExporting
                  ? 'Подготовка файла...'
                  : 'Экспортировать в Excel',
            ),
          ),
          const Divider(height: 40),
          const Text(
            'Импорт каталога',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Загрузить каталог из Excel-файла по образцу экспорта. '
            'Совпадающие товары будут обновлены, новые — добавлены.',
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: (_isExporting || _isImporting)
                ? null
                : _importCatalog,
            icon: _isImporting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.file_upload_outlined),
            label: Text(
              _isImporting
                  ? 'Импортирование...'
                  : 'Импортировать из Excel',
            ),
          ),
        ],
      ),
    );
  }
}
