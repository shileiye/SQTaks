import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/address_book.dart';
import '../models/contact.dart';
import '../models/schedule_item.dart';
import '../sync/calendar_relay.dart';

/// 本地唯一事实源：业务数据、日历图层、同步账户与全部配置统一存放于同一 SQLite 库。
/// 账户密码只存安全存储的引用键 secret_ref，绝不落库。
class AppDatabase {
  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();
  Database? _db;

  static const int schemaVersion = 13;

  /// 内置日历清单（首装仅保留必要结构；ID 被代码兜底引用，不可更改）。
  static const List<Map<String, Object?>> builtinCalendars = [
    {'id': 'local_work', 'name': '我的日程', 'color_hex': '#2563EB', 'kind': 'event'},
    {'id': 'tasks_work', 'name': '我的任务', 'color_hex': '#16806A', 'kind': 'task'},
    {'id': 'local_birthday', 'name': '生日与纪念日', 'color_hex': '#B45373', 'kind': 'event'},
  ];

  /// v0.0.8：旧版本首次启动写入过的演示数据识别清单（v7 迁移仅清理可确认的演示记录）。
  static const List<(String calendarId, String title)> demoItemSignatures = [
    ('local_work', '周会 · 产品迭代'),
    ('local_work', 'Synology 同步方案评审'),
    ('local_work', '晨间需求梳理'),
    ('local_personal', '牙科复查'),
    ('local_personal', '晚餐 · 与林蔚'),
    ('local_personal', '健身 · 力量训练'),
    ('local_family', '家庭采购'),
    ('local_reading', '神奇日程 UI 走查'),
    ('local_reading', '阅读日'),
    ('tasks_work', '完成 Synology Calendar 同步向导'),
    ('tasks_work', '整理同步冲突日志'),
    ('tasks_work', '补充 PAD 布局断点测试'),
    ('tasks_personal', '家庭采购清单核对'),
    ('tasks_personal', '整理年度账单'),
  ];

  static const List<String> demoCalendarIds = [
    'local_personal',
    'local_family',
    'local_reading',
    'tasks_personal',
  ];

  Future<Database> get database async {
    final existing = _db;
    if (existing != null && existing.isOpen) return existing;
    _db = await _open();
    return _db!;
  }

  Future<Database> _open() async {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    final dir = await getApplicationSupportDirectory();
    await Directory(dir.path).create(recursive: true);
    final path = p.join(dir.path, 'magic_schedule.db');
    return openDatabase(
      path,
      version: schemaVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
        await db.execute('PRAGMA journal_mode = WAL');
        await db.execute('PRAGMA synchronous = NORMAL');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE items (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            uid TEXT NOT NULL UNIQUE,
            kind TEXT NOT NULL CHECK(kind IN ('event','task')),
            title TEXT NOT NULL,
            description TEXT DEFAULT '',
            location TEXT DEFAULT '',
            calendar_id TEXT NOT NULL,
            start_at INTEGER,
            end_at INTEGER,
            due_at INTEGER,
            all_day INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'todo',
            priority INTEGER NOT NULL DEFAULT 0,
            rrule TEXT,
            parent_uid TEXT,
            sort_order INTEGER NOT NULL DEFAULT 0,
            color_hex TEXT,
            version INTEGER NOT NULL DEFAULT 1,
            deleted INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
          )
        ''');
        await db.execute('CREATE INDEX idx_items_time ON items(kind, deleted, start_at, due_at)');
        await db.execute('CREATE INDEX idx_items_cal ON items(calendar_id, deleted)');
        await db.execute('CREATE INDEX idx_items_due ON items(kind, deleted, due_at)');
        await db.execute('''
          CREATE TABLE calendars (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            alias TEXT,
            color_hex TEXT NOT NULL,
            kind TEXT NOT NULL,
            source_type TEXT NOT NULL,
            source_account TEXT,
            external_url TEXT,
            visible INTEGER NOT NULL DEFAULT 1,
            sync_enabled INTEGER NOT NULL DEFAULT 1,
            ctag TEXT,
            last_synced_at INTEGER,
            sort_order INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE alarms (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            item_uid TEXT NOT NULL,
            trigger_minutes INTEGER NOT NULL,
            action TEXT NOT NULL DEFAULT 'notification',
            delivered_at INTEGER
          )
        ''');
        await db.execute('CREATE INDEX idx_alarms_uid ON alarms(item_uid)');
        await db.execute('''
          CREATE TABLE sync_accounts (
            id TEXT PRIMARY KEY,
            protocol TEXT NOT NULL,
            provider TEXT,
            display_name TEXT NOT NULL,
            base_url TEXT,
            username TEXT,
            secret_ref TEXT NOT NULL,
            enabled INTEGER NOT NULL DEFAULT 1,
            allow_self_signed INTEGER NOT NULL DEFAULT 1,
            last_sync_at INTEGER,
            last_error TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE sync_state (
            account_id TEXT NOT NULL,
            item_uid TEXT NOT NULL,
            remote_etag TEXT,
            remote_href TEXT,
            local_hash TEXT,
            last_synced_at INTEGER,
            conflict_payload TEXT,
            PRIMARY KEY(account_id, item_uid)
          )
        ''');
        await db.execute('CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
        // v0.1.0：同步状态单一真相源（前台、后台 isolate、SyncAdapter 共享）
        await _createSyncStatusTable(db);
        await _createContactTables(db);
        await _createConflictReviewTable(db);
        await _seedDefaults(db);
      },
      onUpgrade: (db, oldV, newV) async {
        if (oldV < 2) {
          await db.execute('ALTER TABLE sync_accounts ADD COLUMN allow_self_signed INTEGER NOT NULL DEFAULT 1');
          await db.execute('ALTER TABLE sync_state ADD COLUMN remote_href TEXT');
        }
        if (oldV < 3) {
          await _createContactTables(db);
          // v0.0.3：联系人同步生成的生日/纪念日专用日历（整开关与统一颜色，不污染主日历）
          await db.insert('calendars', {
            'id': 'local_birthday',
            'name': '生日与纪念日',
            'color_hex': '#B45373',
            'kind': 'event',
            'source_type': 'local',
            'visible': 1,
            'sync_enabled': 1,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
        if (oldV < 4) {
          // v0.0.4：系统通讯录绑定 ID，避免手机系统通讯录与本地/CardDAV 重复
          await db.execute('ALTER TABLE contacts ADD COLUMN native_id TEXT');
          await db.execute('ALTER TABLE contacts ADD COLUMN native_sync_hash TEXT');
        }
        if (oldV < 5) {
          // v0.0.5：日历清单别名、通讯录（地址簿）与联系人多通讯录归属、按地址簿维度的 CardDAV 同步状态
          await db.execute('ALTER TABLE calendars ADD COLUMN alias TEXT');
          await _createAddressBookTables(db);
          await db.execute('ALTER TABLE contact_sync_state RENAME TO contact_sync_state_v4');
          await _createContactSyncStateTable(db);
          await db.insert('settings', {'key': 'auto_sync_enabled', 'value': '1'},
              conflictAlgorithm: ConflictAlgorithm.ignore);
          await _migrateV5Data(db);
        }
        if (oldV < 6) {
          // v0.0.6 → v0.0.7：日历清单与通讯录支持长按拖动排序，按升级前展示顺序初始化 sort_order
          // 注意：v4→v6 直升时 address_books 由 v5 步骤新建且已带 sort_order 列，需先判重
          if (!await _hasColumn(db, 'calendars', 'sort_order')) {
            await db.execute('ALTER TABLE calendars ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0');
          }
          if (!await _hasColumn(db, 'address_books', 'sort_order')) {
            await db.execute('ALTER TABLE address_books ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0');
          }
          await _migrateV6Order(db);
        }
        if (oldV < 7) {
          // v0.0.8：发布前清理测试/演示数据，只保留必要数据结构（仅删可确认的演示记录）
          await migrateV7CleanDemoData(db);
        }
        if (oldV < 8) {
          // v0.1.0：统一同步状态表（跨进程共享最近阶段、进度与逐源结果）
          await _createSyncStatusTable(db);
        }
        if (oldV < 9) {
          // v0.1.2：联系人动态字段扩展（部门 + 地址/网址/社交工具/任意自定义字段）
          if (!await _hasColumn(db, 'contacts', 'department')) {
            await db.execute("ALTER TABLE contacts ADD COLUMN department TEXT DEFAULT ''");
          }
          if (!await _hasColumn(db, 'contacts', 'extra_fields')) {
            await db.execute("ALTER TABLE contacts ADD COLUMN extra_fields TEXT DEFAULT '[]'");
          }
        }
        if (oldV < 10) {
          // v0.1.3：中间名、头像；移除旧版单地址字段（迁移为结构化 ADR 动态字段）
          if (!await _hasColumn(db, 'contacts', 'middle_name')) {
            await db.execute("ALTER TABLE contacts ADD COLUMN middle_name TEXT DEFAULT ''");
          }
          if (!await _hasColumn(db, 'contacts', 'avatar')) {
            await db.execute("ALTER TABLE contacts ADD COLUMN avatar TEXT DEFAULT ''");
          }
          await _migrateLegacyAddressToAdr(db);
        }
        if (oldV < 11) {
          // v0.2.0：双向对等冲突审阅队列（系统与远端同时修改时交用户裁决，不自动覆盖）
          await _createConflictReviewTable(db);
        }
        if (oldV < 12) {
          // v0.3.3：系统通讯录（其他账号）同步缓存绑定信息：来源 raw contact 与系统账号
          for (final col in ['native_raw_id', 'native_account_name', 'native_account_type']) {
            if (!await _hasColumn(db, 'contacts', col)) {
              await db.execute('ALTER TABLE contacts ADD COLUMN $col TEXT');
            }
          }
        }
        if (oldV < 13) {
          // v0.3.4：移除遗留的「本地通讯录」「系统通讯录」占位通讯录；
          // 真实落点为 CardDAV 远程通讯录与按系统账号分建的 sysacc_* 缓存通讯录。
          await _migrateV13RemoveLegacyBooks(db);
        }
      },
    );
  }

  /// v0.3.4：移除历史内置占位通讯录（local_default / system_default）及其联系人归属，
  /// 不删除任何联系人正文；联系人仍可由 CardDAV / sysacc_* / 用户自建本地清单归属。
  static Future<void> _migrateV13RemoveLegacyBooks(Database db) async {
    final legacy = [AddressBook.localDefaultId, AddressBook.systemDefaultId];
    await db.transaction((txn) async {
      for (final id in legacy) {
        await txn.delete('contact_books', where: 'book_id = ?', whereArgs: [id]);
        await txn.delete('contact_sync_state', where: 'book_id = ?', whereArgs: [id]);
        await txn.delete('address_books', where: 'id = ?', whereArgs: [id]);
      }
    });
  }

  static Future<void> _createAddressBookTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS address_books (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        alias TEXT,
        color_hex TEXT NOT NULL DEFAULT '#2563EB',
        kind TEXT NOT NULL DEFAULT 'local',
        account_id TEXT,
        url TEXT,
        read_only INTEGER NOT NULL DEFAULT 0,
        enabled INTEGER NOT NULL DEFAULT 1,
        last_synced_at INTEGER,
        created_at INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS contact_books (
        contact_uid TEXT NOT NULL,
        book_id TEXT NOT NULL,
        PRIMARY KEY(contact_uid, book_id)
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_contact_books_book ON contact_books(book_id)');
  }

  static Future<void> _createContactSyncStateTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS contact_sync_state (
        account_id TEXT NOT NULL,
        book_id TEXT NOT NULL DEFAULT '',
        contact_uid TEXT NOT NULL,
        remote_etag TEXT,
        remote_href TEXT,
        last_synced_at INTEGER,
        conflict_payload TEXT,
        PRIMARY KEY(account_id, book_id, contact_uid)
      )
    ''');
  }

  /// v4 → v5 数据迁移：建立默认通讯录、绑定历史联系人归属、按地址簿拆分 CardDAV 同步状态。
  static Future<void> _migrateV5Data(Database db) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('address_books', {
      'id': AddressBook.localDefaultId,
      'name': '本地通讯录',
      'alias': null,
      'color_hex': '#2563EB',
      'kind': 'local',
      'enabled': 1,
      'created_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await db.insert('address_books', {
      'id': AddressBook.systemDefaultId,
      'name': '系统通讯录',
      'alias': null,
      'color_hex': '#16806A',
      'kind': 'system',
      'enabled': 1,
      'created_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);

    // 历史联系人均存在于本地；绑定过系统通讯录的额外标记系统归属
    await db.execute(
        "INSERT OR IGNORE INTO contact_books(contact_uid, book_id) SELECT uid, '${AddressBook.localDefaultId}' FROM contacts");
    await db.execute(
        "INSERT OR IGNORE INTO contact_books(contact_uid, book_id) SELECT uid, '${AddressBook.systemDefaultId}' FROM contacts WHERE native_id IS NOT NULL AND native_id != ''");

    // 为每个 CardDAV 账户建立其配置地址对应的地址簿，并迁移旧同步状态与联系人归属
    final accounts = await db.query('sync_accounts', where: 'protocol = ?', whereArgs: ['carddav']);
    final palette = ['#7C3AED', '#C2790A', '#B45373', '#0E7490', '#2563EB'];
    var colorIdx = 0;
    final stateRows = await db.query('contact_sync_state_v4');
    final statesByAccount = <String, List<Map<String, Object?>>>{};
    for (final r in stateRows) {
      statesByAccount.putIfAbsent(r['account_id'] as String, () => []).add(r);
    }
    for (final acc in accounts) {
      final accountId = acc['id'] as String;
      final url = (acc['base_url'] as String? ?? '').trim();
      if (url.isEmpty) continue;
      final bookId = AddressBook.remoteIdFor(accountId, url);
      await db.insert('address_books', {
        'id': bookId,
        'name': '${acc['display_name'] ?? 'CardDAV'}',
        'alias': null,
        'color_hex': palette[colorIdx++ % palette.length],
        'kind': 'carddav',
        'account_id': accountId,
        'url': url,
        'read_only': 0,
        'enabled': 1,
        'last_synced_at': acc['last_sync_at'],
        'created_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      // 旧版本会将本地非演示联系人推送到该 CardDAV 地址簿，迁移时保留这一归属
      await db.execute(
          "INSERT OR IGNORE INTO contact_books(contact_uid, book_id) SELECT uid, ? FROM contacts WHERE deleted = 0 AND uid NOT LIKE 'demo_contact_%'",
          [bookId]);
      for (final st in statesByAccount[accountId] ?? const <Map<String, Object?>>[]) {
        await db.insert('contact_sync_state', {
          'account_id': accountId,
          'book_id': bookId,
          'contact_uid': st['contact_uid'],
          'remote_etag': st['remote_etag'],
          'remote_href': st['remote_href'],
          'last_synced_at': st['last_synced_at'],
          'conflict_payload': st['conflict_payload'],
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    }
    // 非 CardDAV 账户（或地址为空的）历史记录保留空 book_id
    for (final r in stateRows) {
      final accId = r['account_id'] as String;
      final hasBook = await db.query('contact_sync_state',
          columns: ['contact_uid'],
          where: 'account_id = ? AND contact_uid = ?',
          whereArgs: [accId, r['contact_uid']],
          limit: 1);
      if (hasBook.isEmpty) {
        await db.insert('contact_sync_state', {
          'account_id': accId,
          'book_id': '',
          'contact_uid': r['contact_uid'],
          'remote_etag': r['remote_etag'],
          'remote_href': r['remote_href'],
          'last_synced_at': r['last_synced_at'],
          'conflict_payload': r['conflict_payload'],
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    }
    await db.execute('DROP TABLE contact_sync_state_v4');
    // 历史数据中 PRE 版本没有 auto_sync_enabled 配置；默认开启
    final rows = await db.query('settings', where: 'key = ?', whereArgs: ['auto_sync_enabled']);
    if (rows.isEmpty) {
      await db.insert('settings', {'key': 'auto_sync_enabled', 'value': '1'});
    }
  }

  /// v0.1.3：旧版单地址兼容字段迁移到结构化 ADR 动态字段，保留历史地址数据。
  static Future<void> _migrateLegacyAddressToAdr(Database db) async {
    final hasAddr = await _hasColumn(db, 'contacts', 'address');
    if (!hasAddr) return;
    final hasExtra = await _hasColumn(db, 'contacts', 'extra_fields');
    final rows = await db.query('contacts', columns: [
      'id',
      'address',
      if (hasExtra) 'extra_fields',
    ]);
    for (final r in rows) {
      final addr = (r['address'] as String? ?? '').trim();
      if (addr.isEmpty) continue;
      final rawExtra = (r['extra_fields'] as String? ?? '[]');
      List<dynamic> list;
      try {
        final decoded = jsonDecode(rawExtra);
        list = decoded is List ? List<dynamic>.from(decoded) : <dynamic>[];
      } catch (_) {
        list = <dynamic>[];
      }
      final hasAdr = list.any((e) =>
          e is Map && (e['k'] ?? e['key'] ?? '').toString().trim().toUpperCase() == 'ADR');
      if (!hasAdr) {
        list.add({
          'k': 'ADR',
          'v': addr,
          'c': ['', '', addr, '', '', '', ''],
          't': 'home',
        });
      }
      await db.update(
        'contacts',
        {'extra_fields': jsonEncode(list), 'address': ''},
        where: 'id = ?',
        whereArgs: [r['id']],
      );
    }
  }

  static Future<bool> _hasColumn(Database db, String table, String column) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.any((r) => r['name'] == column);
  }

  /// v6 迁移：把升级前的展示顺序固化为 sort_order（间隔 10，便于后续插入排序）。
  static Future<void> _migrateV6Order(Database db) async {
    final cals = await db.query('calendars', columns: ['id'], orderBy: 'kind, id');
    for (var i = 0; i < cals.length; i++) {
      await db.update('calendars', {'sort_order': i * 10},
          where: 'id = ?', whereArgs: [cals[i]['id']]);
    }
    final books = await db.query('address_books', columns: ['id'],
        orderBy: "CASE kind WHEN 'local' THEN 0 WHEN 'system' THEN 1 ELSE 2 END, id");
    for (var i = 0; i < books.length; i++) {
      await db.update('address_books', {'sort_order': i * 10},
          where: 'id = ?', whereArgs: [books[i]['id']]);
    }
  }

  static Future<void> _createContactTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS contacts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        uid TEXT NOT NULL UNIQUE,
        display_name TEXT NOT NULL,
        given_name TEXT DEFAULT '',
        middle_name TEXT DEFAULT '',
        family_name TEXT DEFAULT '',
        nickname TEXT DEFAULT '',
        phones TEXT DEFAULT '[]',
        emails TEXT DEFAULT '[]',
        company TEXT DEFAULT '',
        department TEXT DEFAULT '',
        title TEXT DEFAULT '',
        address TEXT DEFAULT '',
        avatar TEXT DEFAULT '',
        note TEXT DEFAULT '',
        birthday TEXT,
        events TEXT DEFAULT '[]',
        extra_fields TEXT DEFAULT '[]',
        sync_birthday INTEGER NOT NULL DEFAULT 1,
        sync_events INTEGER NOT NULL DEFAULT 1,
        version INTEGER NOT NULL DEFAULT 1,
        deleted INTEGER NOT NULL DEFAULT 0,
        native_id TEXT,
        native_sync_hash TEXT,
        native_raw_id TEXT,
        native_account_name TEXT,
        native_account_type TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_contacts_name ON contacts(deleted, display_name)');
    await _createAddressBookTables(db);
    await _createContactSyncStateTable(db);
  }

  static Future<void> _seedDefaults(Database db) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    // v0.0.8：发布前清空测试数据，首装仅保留必要数据结构（内置日历 / 默认通讯录 / 默认设置），
    // 不写入任何示例日程、任务、提醒或联系人。
    for (final c in builtinCalendars) {
      await db.insert('calendars', {
        'id': c['id'],
        'name': c['name'],
        'color_hex': c['color_hex'],
        'kind': c['kind'],
        'source_type': 'local',
        'visible': 1,
        'sync_enabled': 1,
      });
    }
    final settings = <String, String>{
      'theme_id': 'clear_sky',
      'brightness': 'system', // system | light | dark
      'week_start': '1',
      'default_view': 'week',
      'sync_interval_minutes': '15',
      'background_enabled': '1',
      'notifications_enabled': '1',
      'lockscreen_detail': 'full', // full | private
      'close_to_tray': '1',
      'auto_sync_enabled': '1',
      'auto_update_check': '1',
      'update_prefer_mirrors': '1',
      'sync_mode': 'realtime', // realtime | scheduled
      'autostart': '0',
      'background_service': '0',
      'work_start_hour': '8',
      'work_end_hour': '18',
      'last_open_at': '$now',
    };
    for (final e in settings.entries) {
      await db.insert('settings', {'key': e.key, 'value': e.value});
    }
    // v0.3.4：不再创建「本地通讯录」「系统通讯录」占位通讯录；
    // 通讯录清单由 CardDAV 远程通讯录、sysacc_* 系统分账号缓存与用户自建本地清单组成。
  }

  /// v6 → v7：清理旧版本默认写入的演示数据（仅删可确认属于演示的记录，绝不动用户数据）。
  /// - 演示联系人：uid 前缀 demo_contact_；
  /// - 演示日程/任务：标题 + 所属演示清单同时命中识别清单；
  /// - 演示日历：清理后为空才删除，仍被用户使用则保留；
  /// - 演示标记：settings.seeded_demo。
  static Future<void> migrateV7CleanDemoData(Database db) async {
    await db.transaction((txn) async {
      final demoContacts = await txn.query('contacts',
          columns: ['uid'], where: "uid LIKE 'demo_contact_%'");
      for (final row in demoContacts) {
        final uid = row['uid'] as String;
        await txn.delete('contact_books', where: 'contact_uid = ?', whereArgs: [uid]);
        await txn.delete('contact_sync_state', where: 'contact_uid = ?', whereArgs: [uid]);
        await txn.delete('contacts', where: 'uid = ?', whereArgs: [uid]);
      }
      for (final sig in demoItemSignatures) {
        final rows = await txn.query('items',
            columns: ['uid'], where: 'title = ? AND calendar_id = ?', whereArgs: [sig.$2, sig.$1]);
        for (final r in rows) {
          final uid = r['uid'] as String;
          await txn.delete('alarms', where: 'item_uid = ?', whereArgs: [uid]);
          await txn.delete('sync_state', where: 'item_uid = ?', whereArgs: [uid]);
          await txn.delete('items', where: 'uid = ?', whereArgs: [uid]);
        }
      }
      for (final id in demoCalendarIds) {
        final leftRows = await txn.rawQuery(
            'SELECT COUNT(*) AS n FROM items WHERE calendar_id = ?', [id]);
        final left = (leftRows.isEmpty ? 0 : (leftRows.first['n'] as num? ?? 0)).toInt();
        if (left == 0) {
          await txn.delete('calendars', where: 'id = ?', whereArgs: [id]);
        }
      }
      await txn.delete('settings', where: 'key = ?', whereArgs: ['seeded_demo']);
    });
  }
  // ---------- 配置 ----------
  Future<String> getSetting(String key, String fallback) async {
    final db = await database;
    final rows = await db.query('settings', where: 'key = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? fallback : rows.first['value'] as String;
  }

  Future<void> setSetting(String key, String value) async {
    final db = await database;
    await db.insert('settings', {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Map<String, String>> allSettings() async {
    final db = await database;
    final rows = await db.query('settings');
    return {for (final r in rows) r['key'] as String: r['value'] as String};
  }

  // ---------- 日历 / 清单 ----------
  Future<List<Map<String, Object?>>> getCalendars({String? kind}) async {
    final db = await database;
    if (kind == null) return db.query('calendars', orderBy: 'sort_order, kind, id');
    return db.query('calendars', where: 'kind = ?', whereArgs: [kind], orderBy: 'sort_order, id');
  }

  Future<void> upsertCalendar(Map<String, Object?> cal) async {
    final db = await database;
    await db.insert('calendars', cal, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> setCalendarVisible(String id, bool visible) async {
    final db = await database;
    await db.update('calendars', {'visible': visible ? 1 : 0}, where: 'id = ?', whereArgs: [id]);
  }

  /// v0.3.0：已禁用同步的日历分类（日程/任务）ID 集合；禁用的分类不拉取、不推送、不镜像到系统。
  /// 未在 calendars 表中登记的未知分类按「默认启用」处理，避免历史/孤立条目被误判为停用。
  Future<Set<String>> getDisabledCalendarIds() async {
    final db = await database;
    final rows = await db.query('calendars', columns: ['id'], where: 'sync_enabled = 0');
    return rows.map((r) => r['id'] as String).toSet();
  }

  /// v0.3.0：启用/禁用某个日历分类的同步（仅本地配置，不影响远端集合与缓存数据）。
  Future<void> setCalendarSyncEnabled(String id, bool enabled) async {
    final db = await database;
    await db.update('calendars', {'sync_enabled': enabled ? 1 : 0},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<Map<String, Object?>?> getCalendar(String id) async {
    final db = await database;
    final rows = await db.query('calendars', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> updateCalendarFields(String id, Map<String, Object?> fields) async {
    final db = await database;
    await db.update('calendars', fields, where: 'id = ?', whereArgs: [id]);
  }

  Future<int> nextCalendarSortOrder() async {
    final db = await database;
    final rows = await db.rawQuery('SELECT MAX(sort_order) AS m FROM calendars');
    final max = rows.isEmpty ? null : rows.first['m'] as int?;
    return (max ?? -10) + 10;
  }

  /// 按传入顺序重排日历清单（sort_order 间隔 10）。
  Future<void> reorderCalendars(List<String> orderedIds) async {
    final db = await database;
    await db.transaction((txn) async {
      for (var i = 0; i < orderedIds.length; i++) {
        await txn.update('calendars', {'sort_order': i * 10},
            where: 'id = ?', whereArgs: [orderedIds[i]]);
      }
    });
  }

  Future<void> deleteCalendar(String id, {bool deleteItems = true}) async {
    final db = await database;
    await db.transaction((txn) async {
      if (deleteItems) {
        final now = DateTime.now().toUtc().millisecondsSinceEpoch;
        final rows = await txn.query('items',
            columns: ['uid'], where: 'calendar_id = ? AND deleted = 0', whereArgs: [id]);
        for (final r in rows) {
          final uid = r['uid'] as String;
          await txn.update('items', {'deleted': 1, 'updated_at': now},
              where: 'uid = ?', whereArgs: [uid]);
          await txn.delete('sync_state', where: 'item_uid = ?', whereArgs: [uid]);
        }
        await txn.delete('alarms',
            where: 'item_uid IN (SELECT uid FROM items WHERE calendar_id = ?)', whereArgs: [id]);
      }
      await txn.delete('calendars', where: 'id = ?', whereArgs: [id]);
    });
  }

  Future<void> markCalendarSynced(String id, {int? at}) async {
    final db = await database;
    await db.update('calendars', {'last_synced_at': at ?? DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?', whereArgs: [id]);
  }

  // ---------- 条目 CRUD ----------
  Future<List<ScheduleItem>> getItems({
    DateTime? from,
    DateTime? to,
    List<String>? calendarIds,
    ItemKind? kind,
    bool includeDeleted = false,
  }) async {
    final db = await database;
    final clauses = <String>[];
    final args = <Object?>[];
    if (!includeDeleted) clauses.add('deleted = 0');
    if (kind != null) {
      clauses.add('kind = ?');
      args.add(kind.value);
    }
    if (calendarIds != null && calendarIds.isNotEmpty) {
      clauses.add('calendar_id IN (${List.filled(calendarIds.length, '?').join(',')})');
      args.addAll(calendarIds);
    }
    if (from != null) {
      clauses.add('(COALESCE(start_at, due_at, created_at) >= ? OR end_at >= ?)');
      args.add(from.millisecondsSinceEpoch);
      args.add(from.millisecondsSinceEpoch);
    }
    if (to != null) {
      clauses.add('COALESCE(start_at, due_at, created_at) <= ?');
      args.add(to.millisecondsSinceEpoch);
    }
    final where = clauses.isEmpty ? null : clauses.join(' AND ');
    final rows = await db.query('items',
        where: where,
        whereArgs: args.isEmpty ? null : args,
        orderBy: 'COALESCE(start_at, due_at, created_at) ASC');
    final items = rows.map(ScheduleItem.fromMap).toList();
    if (items.isEmpty) return items;
    // v0.0.9：分批查询提醒（SQLite 绑定变量上限 999，条目多时一次 IN 会失败）
    final alarmMap = <String, List<int>>{};
    const chunkSize = 400;
    for (var start = 0; start < items.length; start += chunkSize) {
      final end = start + chunkSize > items.length ? items.length : start + chunkSize;
      final uids = [for (var i = start; i < end; i++) items[i].uid];
      final alarmRows = await db.query('alarms',
          where: 'item_uid IN (${List.filled(uids.length, '?').join(',')})',
          whereArgs: uids);
      for (final r in alarmRows) {
        alarmMap.putIfAbsent(r['item_uid'] as String, () => []).add(r['trigger_minutes'] as int);
      }
    }
    return items.map((i) => i.copyWith(alarmMinutes: alarmMap[i.uid] ?? const [])).toList();
  }

  Future<ScheduleItem?> getItemByUid(String uid) async {
    final db = await database;
    final rows = await db.query('items', where: 'uid = ?', whereArgs: [uid], limit: 1);
    if (rows.isEmpty) return null;
    final item = ScheduleItem.fromMap(rows.first);
    final alarms = await getAlarms(uid);
    return item.copyWith(alarmMinutes: alarms);
  }

  Future<List<int>> getAlarms(String uid) async {
    final db = await database;
    final rows = await db.query('alarms', where: 'item_uid = ?', whereArgs: [uid]);
    return rows.map((r) => r['trigger_minutes'] as int).toList();
  }

  Future<void> saveItem(ScheduleItem item, {bool bumpVersion = true}) async {
    final db = await database;
    final toSave = bumpVersion
        ? item.copyWith(version: item.version + 1, updatedAt: DateTime.now().toUtc())
        : item;
    await db.transaction((txn) async {
      await txn.insert('items', toSave.toMap(), conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.delete('alarms', where: 'item_uid = ?', whereArgs: [toSave.uid]);
      for (final m in toSave.alarmMinutes) {
        await txn.insert('alarms', {'item_uid': toSave.uid, 'trigger_minutes': m});
      }
    });
  }

  Future<void> deleteItem(String uid, {bool hard = false}) async {
    final db = await database;
    if (hard) {
      await db.transaction((txn) async {
        await txn.delete('items', where: 'uid = ?', whereArgs: [uid]);
        await txn.delete('alarms', where: 'item_uid = ?', whereArgs: [uid]);
      });
    } else {
      final existing = await getItemByUid(uid);
      if (existing == null) return;
      await saveItem(existing.copyWith(
        deleted: true,
        version: existing.version + 1,
        updatedAt: DateTime.now().toUtc(),
      ), bumpVersion: false);
    }
  }

  Future<void> toggleDone(ScheduleItem item) async {
    final next = item.status == ItemStatus.done ? ItemStatus.todo : ItemStatus.done;
    await saveItem(item.copyWith(status: next));
  }

  /// v0.3.8：清理已同步完成删除的日程/任务墓碑。
  /// 仅硬删除「软删除且已无任何同步状态（含任务投影前缀状态）且不在待裁决冲突中」的条目，
  /// 避免删除传播未完成时误清，导致对端残留条目在下次同步时被误复活。
  Future<int> purgeDeletedItems() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT i.uid AS uid FROM items i
      WHERE i.deleted = 1
        AND NOT EXISTS (
          SELECT 1 FROM sync_state s
          WHERE s.item_uid = i.uid OR s.item_uid = '$kCalendarTaskProjectionPrefix' || i.uid
        )
        AND NOT EXISTS (
          SELECT 1 FROM conflict_reviews c
          WHERE c.entity = 'item' AND c.uid = i.uid AND c.resolved = 0
        )
    ''');
    if (rows.isEmpty) return 0;
    final uids = rows.map((r) => r['uid'] as String).toList();
    await db.transaction((txn) async {
      for (final uid in uids) {
        await txn.delete('items', where: 'uid = ?', whereArgs: [uid]);
        await txn.delete('alarms', where: 'item_uid = ?', whereArgs: [uid]);
      }
    });
    return uids.length;
  }

  /// 测试与设置页可重置演示数据。
  Future<void> clearAllItems() async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('items');
      await txn.delete('alarms');
      await txn.delete('sync_state');
    });
  }

  // ---------- 同步账户 / 状态 ----------
  Future<List<Map<String, Object?>>> getSyncAccounts() async {
    final db = await database;
    return db.query('sync_accounts', orderBy: 'display_name');
  }

  Future<void> upsertSyncAccount(Map<String, Object?> account) async {
    final db = await database;
    await db.insert('sync_accounts', account, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> setSyncAccountError(String id, String? error) async {
    final db = await database;
    await db.update('sync_accounts', {'last_error': error},
        where: 'id = ?', whereArgs: [id]);
  }

  /// 仅修改同步源的本机显示名称，不改动地址、账号与密钥。
  Future<void> updateSyncAccountName(String id, String displayName) async {
    final db = await database;
    await db.update('sync_accounts', {'display_name': displayName},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deleteSyncAccount(String id) async {
    final db = await database;
    final books = await db.query('address_books',
        columns: ['id'], where: 'account_id = ?', whereArgs: [id]);
    await db.transaction((txn) async {
      for (final b in books) {
        final bookId = b['id'] as String;
        await txn.delete('contact_books', where: 'book_id = ?', whereArgs: [bookId]);
        await txn.delete('contact_sync_state', where: 'book_id = ?', whereArgs: [bookId]);
        await txn.delete('address_books', where: 'id = ?', whereArgs: [bookId]);
      }
      await txn.delete('sync_accounts', where: 'id = ?', whereArgs: [id]);
      await txn.delete('sync_state', where: 'account_id = ?', whereArgs: [id]);
      await txn.delete('contact_sync_state', where: 'account_id = ?', whereArgs: [id]);
    });
  }

  Future<List<Map<String, Object?>>> getSyncStates(String accountId) async {
    final db = await database;
    return db.query('sync_state', where: 'account_id = ?', whereArgs: [accountId]);
  }

  /// v0.3.4：全部同步状态（缓存对账与无效缓存清理用）。
  Future<List<Map<String, Object?>>> getAllSyncStates() async {
    final db = await database;
    return db.query('sync_state');
  }

  /// v0.3.4：全部联系人同步状态（缓存对账与无效缓存清理用）。
  Future<List<Map<String, Object?>>> getAllContactSyncStates() async {
    final db = await database;
    return db.query('contact_sync_state');
  }

  Future<void> upsertSyncState(Map<String, Object?> state) async {
    final db = await database;
    await db.insert('sync_state', state, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> deleteSyncState(String accountId, String itemUid) async {
    final db = await database;
    await db.delete('sync_state', where: 'account_id = ? AND item_uid = ?', whereArgs: [accountId, itemUid]);
  }

  // ---------- 冲突审阅队列（v0.2.0） ----------
  static Future<void> _createConflictReviewTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS conflict_reviews (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        uid TEXT NOT NULL,
        entity TEXT NOT NULL CHECK(entity IN ('item','contact')),
        account_id TEXT NOT NULL,
        remote_href TEXT,
        remote_etag TEXT,
        local_json TEXT NOT NULL,
        remote_json TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        resolved INTEGER NOT NULL DEFAULT 0,
        resolution TEXT
      )
    ''');
    await db.execute('CREATE INDEX idx_conflict_pending ON conflict_reviews(resolved, created_at)');
  }

  /// 入队一条待裁决差异。同一 (uid, remote_etag) 不重复入队。
  Future<bool> enqueueConflict({
    required String uid,
    required String entity,
    required String accountId,
    required Object local,
    required Object remote,
    String? remoteHref,
    String? remoteEtag,
  }) async {
    final db = await database;
    final existing = await db.query(
      'conflict_reviews',
      where: 'uid = ? AND entity = ? AND remote_etag = ? AND resolved = 0',
      whereArgs: [uid, entity, remoteEtag ?? ''],
      limit: 1,
    );
    if (existing.isNotEmpty) return false;
    await db.insert('conflict_reviews', {
      'uid': uid,
      'entity': entity,
      'account_id': accountId,
      'remote_href': remoteHref,
      'remote_etag': remoteEtag,
      'local_json': jsonEncode(local),
      'remote_json': jsonEncode(remote),
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'resolved': 0,
    });
    return true;
  }

  Future<List<Map<String, Object?>>> getPendingConflicts() async {
    final db = await database;
    return db.query('conflict_reviews', where: 'resolved = 0', orderBy: 'created_at ASC');
  }

  Future<void> resolveConflict(int id, String resolution) async {
    final db = await database;
    await db.update('conflict_reviews', {'resolved': 1, 'resolution': resolution},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<void> resolveAllConflicts(String resolution) async {
    final db = await database;
    await db.update('conflict_reviews', {'resolved': 1, 'resolution': resolution},
        where: 'resolved = 0');
  }

  // ---------- 统一同步状态（v0.1.0） ----------
  static Future<void> _createSyncStatusTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_status (
        key TEXT PRIMARY KEY,
        revision INTEGER NOT NULL DEFAULT 0,
        payload TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
  }

  Future<Map<String, Object?>?> getSyncStatusRow() async {
    final db = await database;
    final rows = await db.query('sync_status', where: 'key = ?', whereArgs: ['global'], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> saveSyncStatusRow(int revision, String payload) async {
    final db = await database;
    await db.insert('sync_status', {
      'key': 'global',
      'revision': revision,
      'payload': payload,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 记录最近一次成功同步时间（失败时保留原成功时间，仅更新错误信息）。
  Future<void> markSyncAccountSuccess(String id, {int? at}) async {
    final db = await database;
    await db.update(
      'sync_accounts',
      {'last_sync_at': at ?? DateTime.now().millisecondsSinceEpoch, 'last_error': null},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // ---------- 通讯录（地址簿） ----------
  Future<List<Map<String, Object?>>> getAddressBooks() async {
    final db = await database;
    return db.query('address_books', orderBy: 'sort_order, id');
  }

  Future<Map<String, Object?>?> getAddressBook(String id) async {
    final db = await database;
    final rows = await db.query('address_books', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> upsertAddressBook(Map<String, Object?> book) async {
    final db = await database;
    await db.insert('address_books', book, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> updateAddressBookFields(String id, Map<String, Object?> fields) async {
    final db = await database;
    await db.update('address_books', fields, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> setAddressBookAlias(String id, String alias) async {
    final trimmed = alias.trim();
    await updateAddressBookFields(id, {'alias': trimmed.isEmpty ? null : trimmed});
  }

  Future<int> nextAddressBookSortOrder() async {
    final db = await database;
    final rows = await db.rawQuery('SELECT MAX(sort_order) AS m FROM address_books');
    final max = rows.isEmpty ? null : rows.first['m'] as int?;
    return (max ?? -10) + 10;
  }

  /// 远程通讯录启用/禁用（仅本地同步配置，不影响远端数据）。
  Future<void> setAddressBookEnabled(String id, bool enabled) async {
    await updateAddressBookFields(id, {'enabled': enabled ? 1 : 0});
  }

  /// 重命名本地通讯录（直接修改其名称）。
  Future<bool> renameLocalAddressBook(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    final book = await getAddressBook(id);
    if (book == null || book['kind'] != 'local') return false;
    await updateAddressBookFields(id, {'name': trimmed});
    return true;
  }

  Future<bool> recolorAddressBook(String id, String colorHex) async {
    final book = await getAddressBook(id);
    if (book == null || book['kind'] != 'local') return false;
    await updateAddressBookFields(id, {'color_hex': colorHex});
    return true;
  }

  /// 按传入顺序重排通讯录。
  Future<void> reorderAddressBooks(List<String> orderedIds) async {
    final db = await database;
    await db.transaction((txn) async {
      for (var i = 0; i < orderedIds.length; i++) {
        await txn.update('address_books', {'sort_order': i * 10},
            where: 'id = ?', whereArgs: [orderedIds[i]]);
      }
    });
  }

  /// 删除本地通讯录：仅解除归属、不删除联系人；不再回落到任何占位通讯录。
  /// 系统缓存与远程通讯录不可在此删除。
  Future<bool> deleteAddressBook(String id) async {
    final db = await database;
    final book = await getAddressBook(id);
    if (book == null || book['kind'] != 'local') return false;
    await db.transaction((txn) async {
      await txn.delete('contact_books', where: 'book_id = ?', whereArgs: [id]);
      await txn.delete('contact_sync_state', where: 'book_id = ?', whereArgs: [id]);
      await txn.delete('address_books', where: 'id = ?', whereArgs: [id]);
    });
    return true;
  }

  /// 当前启用的通讯录 ID 集合。
  Future<Set<String>> getEnabledAddressBookIds() async {
    final db = await database;
    final rows = await db.query('address_books', columns: ['id'],
        where: 'enabled = 1');
    return rows.map((r) => r['id'] as String).toSet();
  }

  Future<Map<String, List<String>>> getContactBooksMap() async {
    final db = await database;
    final rows = await db.query('contact_books');
    final map = <String, List<String>>{};
    for (final r in rows) {
      map.putIfAbsent(r['contact_uid'] as String, () => []).add(r['book_id'] as String);
    }
    return map;
  }

  Future<List<String>> getContactBookIds(String uid) async {
    final db = await database;
    final rows = await db.query('contact_books',
        columns: ['book_id'], where: 'contact_uid = ?', whereArgs: [uid]);
    return rows.map((r) => r['book_id'] as String).toList();
  }

  Future<void> addContactToBook(String uid, String bookId) async {
    final db = await database;
    await db.insert('contact_books', {'contact_uid': uid, 'book_id': bookId},
        conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<void> addContactsToBooks(Iterable<String> uids, Iterable<String> bookIds) async {
    final db = await database;
    await db.transaction((txn) async {
      for (final uid in uids) {
        for (final bookId in bookIds) {
          await txn.insert('contact_books', {'contact_uid': uid, 'book_id': bookId},
              conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      }
    });
  }

  Future<void> removeContactFromBook(String uid, String bookId) async {
    final db = await database;
    await db.delete('contact_books',
        where: 'contact_uid = ? AND book_id = ?', whereArgs: [uid, bookId]);
  }

  Future<void> setContactBooks(String uid, Iterable<String> bookIds) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('contact_books', where: 'contact_uid = ?', whereArgs: [uid]);
      for (final bookId in bookIds.toSet()) {
        await txn.insert('contact_books', {'contact_uid': uid, 'book_id': bookId},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
  }

  /// 某通讯录下的联系人 UID（可按是否包含已删除联系人过滤）。
  Future<List<String>> getContactUidsByBook(String bookId, {bool includeDeleted = false}) async {
    final db = await database;
    if (includeDeleted) {
      final rows = await db.query('contact_books',
          columns: ['contact_uid'], where: 'book_id = ?', whereArgs: [bookId]);
      return rows.map((r) => r['contact_uid'] as String).toList();
    }
    final rows = await db.rawQuery(
        'SELECT cb.contact_uid FROM contact_books cb INNER JOIN contacts c ON c.uid = cb.contact_uid '
        'WHERE cb.book_id = ? AND c.deleted = 0',
        [bookId]);
    return rows.map((r) => r['contact_uid'] as String).toList();
  }

  // ---------- 联系人 ----------
  Future<List<Contact>> getContacts({bool includeDeleted = false}) async {
    final db = await database;
    final rows = await db.query('contacts',
        where: includeDeleted ? null : 'deleted = 0',
        orderBy: 'display_name COLLATE NOCASE ASC');
    final books = await getContactBooksMap();
    return rows
        .map((r) => Contact.fromMap(r, bookIds: books[r['uid'] as String] ?? const []))
        .toList();
  }

  Future<Contact?> getContactByUid(String uid) async {
    final db = await database;
    final rows = await db.query('contacts', where: 'uid = ?', whereArgs: [uid], limit: 1);
    if (rows.isEmpty) return null;
    return Contact.fromMap(rows.first, bookIds: await getContactBookIds(uid));
  }

  Future<void> saveContact(Contact contact, {bool bumpVersion = true}) async {
    final db = await database;
    final toSave = bumpVersion
        ? contact.copyWith(
            version: contact.version + 1,
            updatedAt: DateTime.now().toUtc(),
          )
        : contact;
    await db.insert('contacts', toSave.toMap(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 仅记录系统通讯录绑定 ID，不改动联系人版本/更新时间，避免触发无意义的远端推送。
  Future<void> updateContactNativeId(String uid, String? nativeId) async {
    final db = await database;
    await db.update('contacts', {'native_id': nativeId},
        where: 'uid = ?', whereArgs: [uid]);
  }

  /// 记录系统通讯录绑定元数据（不修改版本/更新时间，不触发远端推送）。
  Future<void> updateContactNativeMeta(String uid,
      {String? nativeId,
      bool clearNativeId = false,
      String? nativeSyncHash,
      bool clearNativeSyncHash = false}) async {
    final db = await database;
    final fields = <String, Object?>{};
    if (clearNativeId) {
      fields['native_id'] = null;
    } else if (nativeId != null) {
      fields['native_id'] = nativeId;
    }
    if (clearNativeSyncHash) {
      fields['native_sync_hash'] = null;
    } else if (nativeSyncHash != null) {
      fields['native_sync_hash'] = nativeSyncHash;
    }
    if (fields.isEmpty) return;
    await db.update('contacts', fields, where: 'uid = ?', whereArgs: [uid]);
  }

  /// v0.3.3：记录系统通讯录（其他账号）缓存对应的 raw contact 与来源账号，不改动版本/更新时间。
  Future<void> updateContactSystemCacheMeta(String uid, {
    required String rawContactId,
    required String accountName,
    required String accountType,
  }) async {
    final db = await database;
    await db.update('contacts', {
      'native_raw_id': rawContactId,
      'native_account_name': accountName,
      'native_account_type': accountType,
    }, where: 'uid = ?', whereArgs: [uid]);
  }

  Future<void> deleteContact(String uid, {bool hard = false}) async {
    final db = await database;
    if (hard) {
      await db.transaction((txn) async {
        await txn.delete('contacts', where: 'uid = ?', whereArgs: [uid]);
        await txn.delete('contact_books', where: 'contact_uid = ?', whereArgs: [uid]);
        await txn.delete('contact_sync_state', where: 'contact_uid = ?', whereArgs: [uid]);
      });
      return;
    }
    final existing = await getContactByUid(uid);
    if (existing == null) return;
    await saveContact(existing.copyWith(
      deleted: true,
      version: existing.version + 1,
      updatedAt: DateTime.now().toUtc(),
    ), bumpVersion: false);
  }

  Future<void> clearAllContacts() async {
    final db = await database;
    await db.delete('contacts');
    await db.delete('contact_books');
    await db.delete('contact_sync_state');
  }

  Future<List<Map<String, Object?>>> getContactSyncStates(String accountId,
      {String? bookId}) async {
    final db = await database;
    if (bookId != null) {
      return db.query('contact_sync_state',
          where: 'account_id = ? AND book_id = ?', whereArgs: [accountId, bookId]);
    }
    return db.query('contact_sync_state', where: 'account_id = ?', whereArgs: [accountId]);
  }

  Future<Map<String, Object?>?> getContactSyncState(
      String accountId, String bookId, String contactUid) async {
    final db = await database;
    final rows = await db.query('contact_sync_state',
        where: 'account_id = ? AND book_id = ? AND contact_uid = ?',
        whereArgs: [accountId, bookId, contactUid],
        limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> upsertContactSyncState(Map<String, Object?> state) async {
    final db = await database;
    final row = Map<String, Object?>.from(state);
    row.putIfAbsent('book_id', () => '');
    await db.insert('contact_sync_state', row, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> deleteContactSyncState(String accountId, String contactUid,
      {String? bookId}) async {
    final db = await database;
    if (bookId != null) {
      await db.delete('contact_sync_state',
          where: 'account_id = ? AND book_id = ? AND contact_uid = ?',
          whereArgs: [accountId, bookId, contactUid]);
      return;
    }
    await db.delete('contact_sync_state',
        where: 'account_id = ? AND contact_uid = ?', whereArgs: [accountId, contactUid]);
  }

  Future<void> deleteContactSyncStatesForBook(String accountId, String bookId) async {
    final db = await database;
    await db.delete('contact_sync_state',
        where: 'account_id = ? AND book_id = ?', whereArgs: [accountId, bookId]);
  }
}
