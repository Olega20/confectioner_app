import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/database_backup_service.dart';
import 'production_configuration_transfer.dart';

/// Owns platform file-picker and serialization details for settings exports.
class ProductionSettingsFileTransferService {
  ProductionSettingsFileTransferService({
    DatabaseBackupService? databaseBackup,
    ProductionConfigurationTransfer? configurationTransfer,
  })  : _databaseBackup = databaseBackup ?? DatabaseBackupService(),
        _configurationTransfer =
            configurationTransfer ?? ProductionConfigurationTransfer();

  final DatabaseBackupService _databaseBackup;
  final ProductionConfigurationTransfer _configurationTransfer;

  Future<int?> exportDatabaseBackup() async {
    final snapshot = await _databaseBackup.createBackupFile();
    try {
      final byteCount = await snapshot.length();
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(snapshot.path, mimeType: 'application/vnd.sqlite3')],
          subject: 'Резервная копия базы данных',
          text: 'Резервная копия рабочего места кондитера.',
        ),
      );
      return byteCount;
    } finally {
      await _databaseBackup.deleteBackupFile(snapshot);
    }
  }

  Future<File?> pickDatabaseBackup() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['db'],
      withData: false,
    );
    if (picked == null || picked.files.isEmpty) return null;
    final path = picked.files.single.path;
    if (path == null || path.trim().isEmpty) {
      throw const FormatException('Не удалось получить путь к файлу резервной копии.');
    }
    final file = File(path);
    if (!await file.exists() || await file.length() == 0) {
      throw const FormatException('Не удалось прочитать файл резервной копии.');
    }
    return file;
  }

  Future<void> restoreDatabaseBackup(File file) =>
      _databaseBackup.restoreBackupFile(file);

  Future<Map<String, dynamic>?> exportConfiguration() async {
    final data = await _configurationTransfer.createExport();
    final bytes = Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(data)),
    );
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final savedPath = await FilePicker.platform.saveFile(
      dialogTitle: 'Сохранить конфигурацию рабочего места',
      fileName: 'confectioner_config_$stamp.json',
      type: FileType.custom,
      allowedExtensions: ['json'],
      bytes: bytes,
    );
    return savedPath == null ? null : data;
  }

  Future<Map<String, dynamic>?> pickConfiguration() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return null;
    final bytes = picked.files.single.bytes;
    if (bytes == null) {
      throw const FormatException('Не удалось прочитать выбранный файл.');
    }
    return _configurationTransfer.validateImport(utf8.decode(bytes));
  }

  Future<void> importConfiguration(Map<String, dynamic> data) =>
      _configurationTransfer.importConfiguration(data);
}
