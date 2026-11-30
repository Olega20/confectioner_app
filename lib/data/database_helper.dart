import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

/// SQLite storage owned only by the confectioner application.
///
/// The database deliberately contains no purchasing, supplier, warehouse
/// catalogue, inventory, or legacy purchasing tables.
class DatabaseHelper {
  DatabaseHelper._() : _databasePathOverride = null;

  DatabaseHelper.forTesting({required String databasePath})
      : _databasePathOverride = databasePath;

  static final DatabaseHelper instance = DatabaseHelper._();

  final String? _databasePathOverride;
  Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;

    final path = _databasePathOverride ??
        join(await getDatabasesPath(), 'confectioner.db');

    _database = await openDatabase(
      path,
      version: 13,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        await _createTables(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            'ALTER TABLE production_records ADD COLUMN original_work_date TEXT',
          );
          await db.execute(
            "UPDATE production_records SET original_work_date = work_date WHERE original_work_date IS NULL OR original_work_date = ''",
          );
        }
        if (oldVersion < 3) {
          await db.execute('''
            CREATE TABLE production_sync_locks (
              record_id INTEGER PRIMARY KEY,
              acquired_at TEXT NOT NULL,
              FOREIGN KEY (record_id) REFERENCES production_records(id)
                ON DELETE CASCADE
            )
          ''');
          await db.execute(
            'CREATE INDEX idx_production_records_original_work_date ON production_records(original_work_date, record_type)',
          );
        }
        if (oldVersion < 4) {
          await db.execute(
            "ALTER TABLE production_sync_locks ADD COLUMN owner_token TEXT NOT NULL DEFAULT ''",
          );
        }
        if (oldVersion < 5) {
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_production_record_items_sync_status ON production_record_items(sync_status, record_id)',
          );
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_production_reports_status ON production_reports(status, record_id)',
          );
        }

        if (oldVersion < 6) {
          await db.execute(
            'ALTER TABLE production_sync_locks RENAME TO production_sync_locks_v5',
          );
          await db.execute('''
            CREATE TABLE production_sync_locks (
              record_id INTEGER NOT NULL,
              sync_scope TEXT NOT NULL DEFAULT 'all',
              acquired_at TEXT NOT NULL,
              owner_token TEXT NOT NULL DEFAULT '',
              PRIMARY KEY (record_id, sync_scope),
              FOREIGN KEY (record_id) REFERENCES production_records(id)
                ON DELETE CASCADE
            )
          ''');
          await db.execute('''
            INSERT INTO production_sync_locks
              (record_id, sync_scope, acquired_at, owner_token)
            SELECT record_id, 'all', acquired_at, owner_token
            FROM production_sync_locks_v5
          ''');
          await db.execute('DROP TABLE production_sync_locks_v5');
          await db.execute(
            'CREATE INDEX idx_production_sync_locks_scope ON production_sync_locks(sync_scope, acquired_at)',
          );
        }
        if (oldVersion < 7) {
          await db.execute(
            'CREATE INDEX idx_production_record_items_scope_sync ON production_record_items(sync_status, item_type, record_id)',
          );
        }
        if (oldVersion < 8) {
          await db.execute(
            'CREATE INDEX idx_production_records_calendar_order ON production_records(work_date DESC, created_at DESC, id DESC)',
          );
          await db.execute(
            'CREATE INDEX idx_production_record_items_plan_lookup ON production_record_items(moysklad_plan_id, item_type, record_id)',
          );
        }
        if (oldVersion < 9) {
          await db.execute(
            "ALTER TABLE production_records ADD COLUMN deletion_state TEXT NOT NULL DEFAULT 'active'",
          );
        }
        if (oldVersion < 11) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS production_global_sync_lock (
              id INTEGER PRIMARY KEY CHECK (id = 1),
              acquired_at TEXT NOT NULL,
              owner_token TEXT NOT NULL
            )
          ''');


        }
        if (oldVersion < 13) {
          // Older supported database versions did not all persist the same
          // status/error columns. Normalize legacy transient states only
          // when the corresponding columns exist.
          const interruptedMessage =
              'Предыдущая отправка прервалась. Проверь МойСклад перед повтором.';
          final itemColumns = await _tableColumns(db, 'production_record_items');
          if (itemColumns.contains('sync_status')) {
            if (itemColumns.contains('sync_error')) {
              await db.execute(
                "UPDATE production_record_items SET sync_status = 'error', "
                "sync_error = COALESCE(NULLIF(sync_error, ''), ?) "
                "WHERE sync_status IN ('sending', 'checking', 'pending_check')",
                [interruptedMessage],
              );
            } else {
              await db.execute(
                "UPDATE production_record_items SET sync_status = 'error' "
                "WHERE sync_status IN ('sending', 'checking', 'pending_check')",
              );
            }
          }

          final recordColumns = await _tableColumns(db, 'production_records');
          if (recordColumns.contains('sync_status')) {
            if (recordColumns.contains('sync_error')) {
              await db.execute(
                "UPDATE production_records SET sync_status = 'error', "
                "sync_error = COALESCE(NULLIF(sync_error, ''), ?) "
                "WHERE sync_status IN ('sending', 'checking', 'pending_check')",
                [interruptedMessage],
              );
            } else {
              await db.execute(
                "UPDATE production_records SET sync_status = 'error' "
                "WHERE sync_status IN ('sending', 'checking', 'pending_check')",
              );
            }
          }
        }
        if (oldVersion < 10) {
          final recordColumns = await _tableColumns(db, 'production_records');
          if (!recordColumns.contains('sync_uuid')) {
            await db.execute(
              "ALTER TABLE production_records ADD COLUMN sync_uuid TEXT NOT NULL DEFAULT ''",
            );
          }
          final itemTable = await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'production_record_items'",
          );
          if (itemTable.isNotEmpty) {
            final itemColumns =
                await _tableColumns(db, 'production_record_items');
            if (!itemColumns.contains('sync_uuid')) {
              await db.execute(
                "ALTER TABLE production_record_items ADD COLUMN sync_uuid TEXT NOT NULL DEFAULT ''",
              );
            }
            await db.execute(
              "CREATE UNIQUE INDEX IF NOT EXISTS idx_production_record_items_sync_uuid ON production_record_items(sync_uuid) WHERE sync_uuid <> ''",
            );
          }
          await db.execute(
            "CREATE UNIQUE INDEX IF NOT EXISTS idx_production_records_sync_uuid ON production_records(sync_uuid) WHERE sync_uuid <> ''",
          );
        }
      },
    );
    return _database!;
  }

  Future<Set<String>> _tableColumns(
    DatabaseExecutor db,
    String table,
  ) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.map((row) => row['name'].toString()).toSet();
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }

  Future<void> _createTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE app_settings (
        setting_key TEXT PRIMARY KEY,
        setting_value TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE production_templates (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL COLLATE NOCASE,
        template_type TEXT NOT NULL DEFAULT 'production',
        description TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX idx_production_templates_name_type
      ON production_templates(name, template_type)
    ''');

    await db.execute('''
      CREATE TABLE production_template_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        template_id INTEGER NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        item_type TEXT NOT NULL DEFAULT 'production',
        moysklad_plan_id TEXT,
        moysklad_plan_name TEXT NOT NULL DEFAULT '',
        item_name TEXT NOT NULL DEFAULT '',
        products_store_id TEXT,
        products_store_name TEXT NOT NULL DEFAULT '',
        materials_store_id TEXT,
        materials_store_name TEXT NOT NULL DEFAULT '',
        quantity_multiplier REAL NOT NULL DEFAULT 1,
        default_quantity REAL NOT NULL DEFAULT 0,
        quantity_unit TEXT NOT NULL DEFAULT '',
        source_product_id TEXT,
        source_product_name TEXT NOT NULL DEFAULT '',
        source_unit TEXT NOT NULL DEFAULT '',
        config_json TEXT NOT NULL DEFAULT '{}',
        FOREIGN KEY (template_id) REFERENCES production_templates(id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE INDEX idx_production_template_items_template
      ON production_template_items(template_id, sort_order)
    ''');

    await db.execute('''
      CREATE TABLE production_records (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        work_date TEXT NOT NULL,
        original_work_date TEXT NOT NULL,
        record_type TEXT NOT NULL DEFAULT 'production',
        title TEXT NOT NULL DEFAULT '',
        employee_name TEXT NOT NULL DEFAULT '',
        employee_role TEXT NOT NULL DEFAULT '',
        sync_status TEXT NOT NULL DEFAULT 'local',
        report_status TEXT NOT NULL DEFAULT 'not_requested',
        moysklad_document_id TEXT,
        moysklad_document_href TEXT,
        sync_error TEXT,
        deletion_state TEXT NOT NULL DEFAULT 'active',
        sync_uuid TEXT NOT NULL DEFAULT '',
        payload_json TEXT NOT NULL DEFAULT '{}',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX idx_production_records_work_date
      ON production_records(work_date DESC, id DESC)
    ''');
    await db.execute('''
      CREATE INDEX idx_production_records_calendar_order
      ON production_records(work_date DESC, created_at DESC, id DESC)
    ''');
    await db.execute('''
      CREATE INDEX idx_production_records_original_work_date
      ON production_records(original_work_date, record_type)
    ''');
    await db.execute('''
      CREATE INDEX idx_production_records_sync
      ON production_records(sync_status, work_date)
    ''');

    await db.execute('''
      CREATE TABLE production_record_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        record_id INTEGER NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        item_type TEXT NOT NULL DEFAULT 'production',
        item_name TEXT NOT NULL DEFAULT '',
        moysklad_plan_id TEXT,
        moysklad_plan_name TEXT NOT NULL DEFAULT '',
        quantity REAL NOT NULL DEFAULT 0,
        quantity_unit TEXT NOT NULL DEFAULT '',
        source_product_id TEXT,
        source_product_name TEXT NOT NULL DEFAULT '',
        source_quantity REAL,
        source_unit TEXT NOT NULL DEFAULT '',
        outputs_json TEXT NOT NULL DEFAULT '[]',
        moysklad_document_id TEXT,
        moysklad_document_href TEXT,
        sync_status TEXT NOT NULL DEFAULT 'local',
        sync_error TEXT,
        sync_uuid TEXT NOT NULL DEFAULT '',
        config_json TEXT NOT NULL DEFAULT '{}',
        FOREIGN KEY (record_id) REFERENCES production_records(id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE INDEX idx_production_record_items_record
      ON production_record_items(record_id, sort_order)
    ''');
    await db.execute('''
      CREATE INDEX idx_production_record_items_sync_status
      ON production_record_items(sync_status, record_id)
    ''');
    await db.execute('''
      CREATE INDEX idx_production_record_items_scope_sync
      ON production_record_items(sync_status, item_type, record_id)
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX idx_production_records_sync_uuid
      ON production_records(sync_uuid) WHERE sync_uuid <> ''
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX idx_production_record_items_sync_uuid
      ON production_record_items(sync_uuid) WHERE sync_uuid <> ''
    ''');
    await db.execute('''
      CREATE INDEX idx_production_record_items_plan_lookup
      ON production_record_items(moysklad_plan_id, item_type, record_id)
    ''');

    await db.execute('''
      CREATE TABLE production_sync_locks (
        record_id INTEGER NOT NULL,
        sync_scope TEXT NOT NULL DEFAULT 'all',
        acquired_at TEXT NOT NULL,
        owner_token TEXT NOT NULL DEFAULT '',
        PRIMARY KEY (record_id, sync_scope),
        FOREIGN KEY (record_id) REFERENCES production_records(id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_production_sync_locks_scope ON production_sync_locks(sync_scope, acquired_at)',
    );
    await db.execute('''
      CREATE TABLE production_global_sync_lock (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        acquired_at TEXT NOT NULL,
        owner_token TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE production_reports (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        record_id INTEGER NOT NULL,
        channel TEXT NOT NULL DEFAULT 'share',
        recipient TEXT NOT NULL DEFAULT '',
        message_text TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'prepared',
        created_at TEXT NOT NULL,
        handed_off_at TEXT,
        confirmed_sent_at TEXT,
        last_error TEXT,
        FOREIGN KEY (record_id) REFERENCES production_records(id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE INDEX idx_production_reports_record
      ON production_reports(record_id, created_at DESC)
    ''');
    await db.execute('''
      CREATE INDEX idx_production_reports_status
      ON production_reports(status, record_id)
    ''');

    await db.execute('''
      CREATE TABLE moysklad_api_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        created_at TEXT NOT NULL,
        method TEXT NOT NULL,
        path TEXT NOT NULL,
        status_code INTEGER,
        request_body TEXT,
        response_body TEXT,
        error TEXT
      )
    ''');
    await db.execute('''
      CREATE INDEX idx_moysklad_api_logs_created_at
      ON moysklad_api_logs(id DESC)
    ''');
  }
}
