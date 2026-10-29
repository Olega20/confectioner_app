
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

class DatabaseHelper {
  DatabaseHelper._() : _databasePathOverride = null;

  /// Creates an isolated database helper for automated tests.
  /// The caller supplies a test-only path (for example, an in-memory SQLite DB).
  DatabaseHelper.forTesting({required String databasePath})
      : _databasePathOverride = databasePath;

  static final DatabaseHelper instance = DatabaseHelper._();

  final String? _databasePathOverride;
  Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;

    final path = _databasePathOverride ??
        join(await getDatabasesPath(), 'zakupki.db');

    _database = await openDatabase(
      path,
      version: 25,
      onConfigure: (db) async {
        // SQLite disables foreign-key enforcement by default. Enable it for
        // every connection so ON DELETE CASCADE/SET NULL work consistently.
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        await _createTables(db);
        await _createPurchaseTables(db);
        await _createAppSettingsTable(db);
        await _createInventoryTables(db);
        await _createSlotPlacementTables(db);
        await _createMoySkladProductLocationsTable(db);
        await _createMoySkladProductWarehouseLocationsTable(db);
        await _createMoySkladHiddenProductsTable(db);
        await _createMoySkladApiLogsTable(db);
        await _createProductionWorkplaceTables(db);
        await db.insert('app_info', {'id': 1, 'schema_version': 25}, conflictAlgorithm: ConflictAlgorithm.replace);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _createTables(db);
        }

        if (oldVersion < 3) {
          await _createProductWarehouseSuppliersTable(db);
        }

        if (oldVersion < 4) {
          await _createPurchaseTables(db);
        }

        if (oldVersion < 5) {
          final columns = await db.rawQuery(
            'PRAGMA table_info(purchases)',
          );
          final hasOperationType = columns.any(
            (column) => column['name'] == 'operation_type',
          );

          if (!hasOperationType) {
            await db.execute('''
              ALTER TABLE purchases
              ADD COLUMN operation_type TEXT NOT NULL
              DEFAULT 'Закупка'
            ''');
          }
        }

        if (oldVersion < 6) {
          final columns = await db.rawQuery(
            'PRAGMA table_info(suppliers)',
          );
          final hasPaymentMethod = columns.any(
            (column) => column['name'] == 'payment_method',
          );

          if (!hasPaymentMethod) {
            await db.execute('''
              ALTER TABLE suppliers
              ADD COLUMN payment_method TEXT NOT NULL
              DEFAULT 'Наличный расчёт'
            ''');
          }

          await db.insert(
            'app_info',
            {'id': 1, 'schema_version': 7},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        if (oldVersion < 7) {
          await _createStorageLocationsTable(db);

          final productColumns = await db.rawQuery(
            'PRAGMA table_info(products)',
          );
          final hasTransferEnabled = productColumns.any(
            (column) => column['name'] == 'transfer_enabled',
          );

          if (!hasTransferEnabled) {
            await db.execute('''
              ALTER TABLE products
              ADD COLUMN transfer_enabled INTEGER NOT NULL DEFAULT 0
            ''');
          }

          final productWarehouseColumns = await db.rawQuery(
            'PRAGMA table_info(product_warehouses)',
          );
          final hasStorageLocation = productWarehouseColumns.any(
            (column) => column['name'] == 'storage_location_id',
          );

          if (!hasStorageLocation) {
            await db.execute('''
              ALTER TABLE product_warehouses
              ADD COLUMN storage_location_id INTEGER
              REFERENCES storage_locations(id) ON DELETE SET NULL
            ''');
          }

          await db.insert(
            'app_info',
            {'id': 1, 'schema_version': 7},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        if (oldVersion < 8) {
          final supplierColumns = await db.rawQuery('PRAGMA table_info(suppliers)');
          if (!supplierColumns.any((column) => column['name'] == 'delivery_days')) {
            await db.execute("ALTER TABLE suppliers ADD COLUMN delivery_days TEXT NOT NULL DEFAULT ''");
          }
          final itemColumns = await db.rawQuery('PRAGMA table_info(purchase_items)');
          if (!itemColumns.any((column) => column['name'] == 'delivery_date')) {
            await db.execute('ALTER TABLE purchase_items ADD COLUMN delivery_date TEXT');
          }
          if (!itemColumns.any((column) => column['name'] == 'is_received')) {
            await db.execute('ALTER TABLE purchase_items ADD COLUMN is_received INTEGER NOT NULL DEFAULT 0');
          }
          await db.execute('''UPDATE purchase_items SET delivery_date = date((SELECT completed_at FROM purchases WHERE purchases.id = purchase_items.purchase_id), '+1 day') WHERE delivery_date IS NULL AND purchase_id IN (SELECT id FROM purchases WHERE status = 'completed' AND completed_at IS NOT NULL)''');
          await db.insert('app_info', {'id': 1, 'schema_version': 10}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 9) {
          final purchaseWarehouseColumns = await db.rawQuery('PRAGMA table_info(purchase_warehouses)');
          if (!purchaseWarehouseColumns.any((column) => column['name'] == 'storage_location_id')) {
            await db.execute('ALTER TABLE purchase_warehouses ADD COLUMN storage_location_id INTEGER');
          }
          if (!purchaseWarehouseColumns.any((column) => column['name'] == 'storage_location_name')) {
            await db.execute("ALTER TABLE purchase_warehouses ADD COLUMN storage_location_name TEXT NOT NULL DEFAULT ''");
          }
          final itemColumns = await db.rawQuery('PRAGMA table_info(purchase_items)');
          if (!itemColumns.any((column) => column['name'] == 'storage_location_id')) {
            await db.execute('ALTER TABLE purchase_items ADD COLUMN storage_location_id INTEGER');
          }
          if (!itemColumns.any((column) => column['name'] == 'storage_location_name')) {
            await db.execute("ALTER TABLE purchase_items ADD COLUMN storage_location_name TEXT NOT NULL DEFAULT ''");
          }
          await db.insert('app_info', {'id': 1, 'schema_version': 9}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 10) {
          final supplierColumns = await db.rawQuery('PRAGMA table_info(suppliers)');
          if (!supplierColumns.any((column) => column['name'] == 'phone')) {
            await db.execute("ALTER TABLE suppliers ADD COLUMN phone TEXT NOT NULL DEFAULT ''");
          }
          if (!supplierColumns.any((column) => column['name'] == 'preferred_channel')) {
            await db.execute("ALTER TABLE suppliers ADD COLUMN preferred_channel TEXT NOT NULL DEFAULT 'Поделиться'");
          }
          if (!supplierColumns.any((column) => column['name'] == 'message_template')) {
            await db.execute("ALTER TABLE suppliers ADD COLUMN message_template TEXT NOT NULL DEFAULT 'Здравствуйте! {items}'");
          }
          final productColumns = await db.rawQuery('PRAGMA table_info(products)');
          if (!productColumns.any((column) => column['name'] == 'default_unit')) {
            await db.execute("ALTER TABLE products ADD COLUMN default_unit TEXT NOT NULL DEFAULT 'шт'");
          }
          await db.execute('''
            CREATE TABLE IF NOT EXISTS custom_units (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              name TEXT NOT NULL COLLATE NOCASE UNIQUE
            )
          ''');
          await db.insert('app_info', {'id': 1, 'schema_version': 10},
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 11) {
          await _createSupplierRequestStatusTable(db);
        }
        if (oldVersion < 12) {
          await _createAppSettingsTable(db);
        }
        if (oldVersion < 13) {
          final purchaseColumns = await db.rawQuery('PRAGMA table_info(purchases)');
          if (!purchaseColumns.any((column) => column['name'] == 'requested_delivery_date')) {
            await db.execute('ALTER TABLE purchases ADD COLUMN requested_delivery_date TEXT');
          }
        }
        if (oldVersion < 14) {
          // A purchase can select multiple storage locations within one physical
          // warehouse. The previous primary key (purchase_id, warehouse_id)
          // prevented saving that valid selection.
          await db.execute('''
            CREATE TABLE purchase_warehouses_new (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              purchase_id INTEGER NOT NULL,
              warehouse_id INTEGER NOT NULL,
              warehouse_name TEXT NOT NULL,
              warehouse_order INTEGER NOT NULL,
              storage_location_id INTEGER,
              storage_location_name TEXT NOT NULL DEFAULT '',
              FOREIGN KEY (purchase_id) REFERENCES purchases(id)
                ON DELETE CASCADE
            )
          ''');
          await db.execute('''
            INSERT INTO purchase_warehouses_new (
              purchase_id, warehouse_id, warehouse_name, warehouse_order,
              storage_location_id, storage_location_name
            )
            SELECT purchase_id, warehouse_id, warehouse_name, warehouse_order,
                   storage_location_id, storage_location_name
            FROM purchase_warehouses
          ''');
          await db.execute('DROP TABLE purchase_warehouses');
          await db.execute('ALTER TABLE purchase_warehouses_new RENAME TO purchase_warehouses');
          await db.execute('''
            CREATE UNIQUE INDEX idx_purchase_warehouses_location_selection
            ON purchase_warehouses(purchase_id, warehouse_id, storage_location_id)
            WHERE storage_location_id IS NOT NULL
          ''');
          await db.execute('''
            CREATE UNIQUE INDEX idx_purchase_warehouses_whole_selection
            ON purchase_warehouses(purchase_id, warehouse_id)
            WHERE storage_location_id IS NULL
          ''');
          await db.insert('app_info', {'id': 1, 'schema_version': 14}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 15) {
          await _createInventoryTables(db);
          await db.insert('app_info', {'id': 1, 'schema_version': 15}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 16) {
          await _createSlotPlacementTables(db);
          await db.insert('app_info', {'id': 1, 'schema_version': 16}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 17) {
          await _createProductionWorkplaceTables(db);
          final itemColumns = await db.rawQuery('PRAGMA table_info(production_template_items)');
          if (!itemColumns.any((column) => column['name'] == 'default_quantity')) {
            await db.execute('ALTER TABLE production_template_items ADD COLUMN default_quantity REAL NOT NULL DEFAULT 0');
          }
          await db.insert('app_info', {'id': 1, 'schema_version': 17}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 18) {
          final requestColumns = await db.rawQuery(
            'PRAGMA table_info(supplier_request_status)',
          );
          if (!requestColumns.any((column) => column['name'] == 'status')) {
            // Existing rows meant “sent”; preserve that meaning on upgrade.
            await db.execute(
              "ALTER TABLE supplier_request_status ADD COLUMN status TEXT NOT NULL DEFAULT 'sent'",
            );
          }
          await db.insert(
            'app_info',
            {'id': 1, 'schema_version': 18},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        if (oldVersion < 19) {
          // Ensure slot-placement storage exists for databases created before
          // this feature's table was included in the installed schema.
          await _createSlotPlacementTables(db);
          await db.insert(
            'app_info',
            {'id': 1, 'schema_version': 19},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        if (oldVersion < 20) {
          await _createMoySkladApiLogsTable(db);
          await db.insert(
            'app_info',
            {'id': 1, 'schema_version': 20},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        if (oldVersion < 21) {
          final inventoryColumns = await db.rawQuery('PRAGMA table_info(inventory_items)');
          if (!inventoryColumns.any((column) => column['name'] == 'slot_id')) {
            await db.execute('ALTER TABLE inventory_items ADD COLUMN slot_id TEXT');
          }
          if (!inventoryColumns.any((column) => column['name'] == 'slot_name')) {
            await db.execute('ALTER TABLE inventory_items ADD COLUMN slot_name TEXT');
          }
          if (!inventoryColumns.any((column) => column['name'] == 'zone_id')) {
            await db.execute('ALTER TABLE inventory_items ADD COLUMN zone_id TEXT');
          }
          if (!inventoryColumns.any((column) => column['name'] == 'zone_name')) {
            await db.execute('ALTER TABLE inventory_items ADD COLUMN zone_name TEXT');
          }
          await db.insert('app_info', {'id': 1, 'schema_version': 21}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 22) {
          await _createMoySkladProductLocationsTable(db);
          await db.insert('app_info', {'id': 1, 'schema_version': 22}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 23) {
          await _createMoySkladProductWarehouseLocationsTable(db);
          await db.insert('app_info', {'id': 1, 'schema_version': 23}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 24) {
          await _createMoySkladHiddenProductsTable(db);
          await db.insert('app_info', {'id': 1, 'schema_version': 24}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (oldVersion < 25) {
          final sessionColumns = await db.rawQuery('PRAGMA table_info(inventory_sessions)');
          if (!sessionColumns.any((column) => column['name'] == 'store_id')) {
            await db.execute('ALTER TABLE inventory_sessions ADD COLUMN store_id TEXT');
          }
          if (!sessionColumns.any((column) => column['name'] == 'organization_id')) {
            await db.execute('ALTER TABLE inventory_sessions ADD COLUMN organization_id TEXT');
          }
          if (!sessionColumns.any((column) => column['name'] == 'description')) {
            await db.execute("ALTER TABLE inventory_sessions ADD COLUMN description TEXT NOT NULL DEFAULT ''");
          }
          await db.insert('app_info', {'id': 1, 'schema_version': 25}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      },
    );

    return _database!;
  }

  /// Closes this helper's connection. Intended for isolated test instances.
  Future<void> close() async {
    final openedDatabase = _database;
    _database = null;
    if (openedDatabase != null) await openedDatabase.close();
  }

  Future<void> _createTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_info (
        id INTEGER PRIMARY KEY,
        schema_version INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS warehouses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL COLLATE NOCASE UNIQUE
      )
    ''');

    await _createStorageLocationsTable(db);
    await db.execute('''
      CREATE TABLE IF NOT EXISTS custom_units (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL COLLATE NOCASE UNIQUE
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS suppliers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL COLLATE NOCASE UNIQUE,
        payment_method TEXT NOT NULL
          DEFAULT 'Наличный расчёт',
        delivery_days TEXT NOT NULL DEFAULT '',
        phone TEXT NOT NULL DEFAULT '',
        preferred_channel TEXT NOT NULL DEFAULT 'Поделиться',
        message_template TEXT NOT NULL DEFAULT 'Здравствуйте! {items}'
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS products (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        purchase_enabled INTEGER NOT NULL DEFAULT 0,
        order_enabled INTEGER NOT NULL DEFAULT 0,
        transfer_enabled INTEGER NOT NULL DEFAULT 0,
        default_unit TEXT NOT NULL DEFAULT 'шт'
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_warehouses (
        product_id INTEGER NOT NULL,
        warehouse_id INTEGER NOT NULL,
        storage_location_id INTEGER,
        PRIMARY KEY (product_id, warehouse_id),
        FOREIGN KEY (product_id) REFERENCES products(id)
          ON DELETE CASCADE,
        FOREIGN KEY (warehouse_id) REFERENCES warehouses(id)
          ON DELETE CASCADE,
        FOREIGN KEY (storage_location_id) REFERENCES storage_locations(id)
          ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_suppliers (
        product_id INTEGER NOT NULL,
        supplier_id INTEGER NOT NULL,
        is_primary INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (product_id, supplier_id),
        FOREIGN KEY (product_id) REFERENCES products(id)
          ON DELETE CASCADE,
        FOREIGN KEY (supplier_id) REFERENCES suppliers(id)
          ON DELETE CASCADE
      )
    ''');

    await _createProductWarehouseSuppliersTable(db);

    await db.insert(
      'app_info',
      {'id': 1, 'schema_version': 10},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> _createStorageLocationsTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS storage_locations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        warehouse_id INTEGER NOT NULL,
        name TEXT NOT NULL COLLATE NOCASE,
        UNIQUE (warehouse_id, name),
        FOREIGN KEY (warehouse_id) REFERENCES warehouses(id)
          ON DELETE CASCADE
      )
    ''');
  }

  Future<void> _createProductWarehouseSuppliersTable(
    DatabaseExecutor db,
  ) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_warehouse_suppliers (
        product_id INTEGER NOT NULL,
        warehouse_id INTEGER NOT NULL,
        supplier_id INTEGER NOT NULL,
        is_primary INTEGER NOT NULL DEFAULT 0,
        alternative_order INTEGER,
        PRIMARY KEY (
          product_id,
          warehouse_id,
          supplier_id
        ),
        FOREIGN KEY (product_id) REFERENCES products(id)
          ON DELETE CASCADE,
        FOREIGN KEY (warehouse_id) REFERENCES warehouses(id)
          ON DELETE CASCADE,
        FOREIGN KEY (supplier_id) REFERENCES suppliers(id)
          ON DELETE CASCADE
      )
    ''');
  }

  Future<void> _createAppSettingsTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        setting_key TEXT PRIMARY KEY,
        setting_value TEXT NOT NULL
      )
    ''');
  }

  Future<void> _createSupplierRequestStatusTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS supplier_request_status (
        delivery_date TEXT NOT NULL,
        supplier_name TEXT NOT NULL COLLATE NOCASE,
        channel TEXT NOT NULL,
        sent_at TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'sent',
        PRIMARY KEY (delivery_date, supplier_name)
      )
    ''');
  }

  Future<void> _createPurchaseTables(DatabaseExecutor db) async {
    await _createSupplierRequestStatusTable(db);
    await db.execute('''
      CREATE TABLE IF NOT EXISTS purchases (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        status TEXT NOT NULL DEFAULT 'draft',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        completed_at TEXT,
        current_warehouse_index INTEGER NOT NULL DEFAULT 0,
        current_product_index INTEGER NOT NULL DEFAULT 0,
        operation_type TEXT NOT NULL DEFAULT 'Закупка',
        requested_delivery_date TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS purchase_warehouses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        purchase_id INTEGER NOT NULL,
        warehouse_id INTEGER NOT NULL,
        warehouse_name TEXT NOT NULL,
        warehouse_order INTEGER NOT NULL,
        storage_location_id INTEGER,
        storage_location_name TEXT NOT NULL DEFAULT '',
        FOREIGN KEY (purchase_id) REFERENCES purchases(id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_purchase_warehouses_location_selection
      ON purchase_warehouses(purchase_id, warehouse_id, storage_location_id)
      WHERE storage_location_id IS NOT NULL
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_purchase_warehouses_whole_selection
      ON purchase_warehouses(purchase_id, warehouse_id)
      WHERE storage_location_id IS NULL
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS purchase_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        purchase_id INTEGER NOT NULL,
        product_id INTEGER,
        warehouse_id INTEGER NOT NULL,
        product_name TEXT NOT NULL,
        warehouse_name TEXT NOT NULL,
        storage_location_id INTEGER,
        storage_location_name TEXT NOT NULL DEFAULT '',
        supplier_name TEXT,
        quantity REAL,
        unit TEXT NOT NULL DEFAULT 'шт',
        item_order INTEGER NOT NULL DEFAULT 0,
        delivery_date TEXT,
        is_received INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (purchase_id) REFERENCES purchases(id)
          ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_purchases_status
      ON purchases(status)
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_purchase_items_purchase
      ON purchase_items(purchase_id, item_order)
    ''');
  }

  /// Tables owned by the isolated production-workplace module.
  /// Templates are kept separate from dated records so editing a template
  /// never rewrites the employee's historical work.
  Future<void> _createProductionWorkplaceTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS production_templates (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL COLLATE NOCASE,
        template_type TEXT NOT NULL DEFAULT 'production',
        description TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_production_templates_name_type
      ON production_templates(name, template_type)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS production_template_items (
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
      CREATE INDEX IF NOT EXISTS idx_production_template_items_template
      ON production_template_items(template_id, sort_order)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS production_records (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        work_date TEXT NOT NULL,
        record_type TEXT NOT NULL DEFAULT 'production',
        title TEXT NOT NULL DEFAULT '',
        employee_name TEXT NOT NULL DEFAULT '',
        employee_role TEXT NOT NULL DEFAULT '',
        sync_status TEXT NOT NULL DEFAULT 'local',
        report_status TEXT NOT NULL DEFAULT 'not_requested',
        moysklad_document_id TEXT,
        moysklad_document_href TEXT,
        sync_error TEXT,
        payload_json TEXT NOT NULL DEFAULT '{}',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_production_records_work_date
      ON production_records(work_date DESC, id DESC)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_production_records_sync
      ON production_records(sync_status, work_date)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS production_record_items (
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
        config_json TEXT NOT NULL DEFAULT '{}',
        FOREIGN KEY (record_id) REFERENCES production_records(id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_production_record_items_record
      ON production_record_items(record_id, sort_order)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS production_reports (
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
      CREATE INDEX IF NOT EXISTS idx_production_reports_record
      ON production_reports(record_id, created_at DESC)
    ''');
  }

  Future<void> _createInventoryTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS inventory_sessions (
        inventory_id TEXT PRIMARY KEY,
        inventory_name TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'draft',
        current_index INTEGER NOT NULL DEFAULT 0,
        store_id TEXT,
        organization_id TEXT,
        description TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS inventory_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        inventory_id TEXT NOT NULL,
        position_id TEXT NOT NULL,
        product_name TEXT NOT NULL,
        unit TEXT NOT NULL DEFAULT 'шт',
        calculated_quantity REAL,
        slot_id TEXT,
        slot_name TEXT,
        zone_id TEXT,
        zone_name TEXT,
        entered_quantity REAL,
        is_entered INTEGER NOT NULL DEFAULT 0,
        sync_status TEXT NOT NULL DEFAULT 'pending',
        sync_error TEXT,
        item_order INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT NOT NULL,
        UNIQUE(inventory_id, position_id),
        FOREIGN KEY (inventory_id) REFERENCES inventory_sessions(inventory_id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_inventory_items_session
      ON inventory_items(inventory_id, item_order, id)
    ''');
  }


  Future<void> _createSlotPlacementTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS moysklad_slot_placement_lines (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        store_id TEXT NOT NULL,
        store_name TEXT NOT NULL,
        assortment_id TEXT NOT NULL,
        assortment_name TEXT NOT NULL,
        assortment_href TEXT NOT NULL,
        assortment_type TEXT NOT NULL,
        slot_id TEXT,
        slot_name TEXT,
        slot_href TEXT,
        baseline_slot_quantity REAL,
        quantity REAL NOT NULL,
        status TEXT NOT NULL DEFAULT 'draft',
        movement_id TEXT,
        movement_name TEXT,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_moysklad_slot_placement_store_status
      ON moysklad_slot_placement_lines(store_id, status, id)
    ''');
  }

  Future<void> _createMoySkladProductLocationsTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS moysklad_product_locations (
        product_id TEXT PRIMARY KEY,
        product_name TEXT NOT NULL,
        warehouse_id INTEGER NOT NULL,
        warehouse_name TEXT NOT NULL,
        storage_location_id INTEGER,
        storage_location_name TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_moysklad_product_locations_location
      ON moysklad_product_locations(warehouse_id, storage_location_id)
    ''');
  }

  Future<void> _createMoySkladProductWarehouseLocationsTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS moysklad_product_warehouse_locations (
        product_id TEXT NOT NULL,
        product_name TEXT NOT NULL,
        warehouse_id INTEGER NOT NULL,
        warehouse_name TEXT NOT NULL,
        storage_location_id INTEGER,
        storage_location_name TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL,
        PRIMARY KEY (product_id, warehouse_id)
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_moysklad_product_warehouse_locations_location
      ON moysklad_product_warehouse_locations(warehouse_id, storage_location_id)
    ''');
    // Preserve the single-warehouse assignments saved by earlier app versions.
    await db.execute('''
      INSERT OR IGNORE INTO moysklad_product_warehouse_locations
        (product_id, product_name, warehouse_id, warehouse_name,
         storage_location_id, storage_location_name, updated_at)
      SELECT product_id, product_name, warehouse_id, warehouse_name,
             storage_location_id, storage_location_name, updated_at
      FROM moysklad_product_locations
    ''');
  }

  Future<void> _createMoySkladHiddenProductsTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS moysklad_hidden_products (
        product_id TEXT PRIMARY KEY,
        product_name TEXT NOT NULL DEFAULT '',
        hidden_at TEXT NOT NULL
      )
    ''');
  }

  Future<void> _createMoySkladApiLogsTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS moysklad_api_logs (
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
      CREATE INDEX IF NOT EXISTS idx_moysklad_api_logs_created_at
      ON moysklad_api_logs(id DESC)
    ''');
  }

}
