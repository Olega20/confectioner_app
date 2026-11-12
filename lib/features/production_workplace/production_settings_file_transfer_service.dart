import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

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
    final bytes = await _databaseBackup.createBackupBytes();
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_'
        '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    final savedPath = await FilePicker.platform.saveFile(
      dialogTitle: 'Сохранить резервную копию базы данных',
      fileName: 'confectioner_backup_$stamp.db',
      type: FileType.custom,
      allowedExtensions: ['db'],
      bytes: bytes,
    );
    return savedPath == null ? null : bytes.length;
  }

  Future<Uint8List?> pickDatabaseBackup() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['db'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return null;
    final bytes = picked.files.single.bytes;
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException('Не удалось прочитать файл резервной копии.');
    }
    return bytes;
  }

  Future<void> restoreDatabaseBackup(Uint8List bytes) =>
      _databaseBackup.restoreBackupBytes(bytes);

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
