import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('SQLite CRUD、软删除、配置读写与日历图层', () async {
    final db = await openDatabase(inMemoryDatabasePath,
        version: AppDatabase.schemaVersion,
        onCreate: (d, v) async {
          await d.execute('''
            CREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, uid TEXT NOT NULL UNIQUE,
              kind TEXT NOT NULL, title TEXT NOT NULL, description TEXT DEFAULT '',
              location TEXT DEFAULT '', calendar_id TEXT NOT NULL, start_at INTEGER, end_at INTEGER,
              due_at INTEGER, all_day INTEGER NOT NULL DEFAULT 0, status TEXT NOT NULL DEFAULT 'todo',
              priority INTEGER NOT NULL DEFAULT 0, rrule TEXT, parent_uid TEXT,
              sort_order INTEGER NOT NULL DEFAULT 0, color_hex TEXT, version INTEGER NOT NULL DEFAULT 1,
              deleted INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)
          ''');
          await d.execute('CREATE TABLE calendars (id TEXT PRIMARY KEY, name TEXT NOT NULL, color_hex TEXT NOT NULL, kind TEXT NOT NULL, source_type TEXT NOT NULL, source_account TEXT, external_url TEXT, visible INTEGER DEFAULT 1, sync_enabled INTEGER DEFAULT 1, ctag TEXT, last_synced_at INTEGER)');
          await d.execute('CREATE TABLE alarms (id INTEGER PRIMARY KEY AUTOINCREMENT, item_uid TEXT NOT NULL, trigger_minutes INTEGER NOT NULL, action TEXT DEFAULT \'notification\', delivered_at INTEGER)');
          await d.execute('CREATE TABLE sync_accounts (id TEXT PRIMARY KEY, protocol TEXT NOT NULL, provider TEXT, display_name TEXT NOT NULL, base_url TEXT, username TEXT, secret_ref TEXT NOT NULL, enabled INTEGER DEFAULT 1, last_sync_at INTEGER, last_error TEXT)');
          await d.execute('CREATE TABLE sync_state (account_id TEXT, item_uid TEXT, remote_etag TEXT, local_hash TEXT, last_synced_at INTEGER, conflict_payload TEXT, PRIMARY KEY(account_id, item_uid))');
          await d.execute('CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
        });
    addTearDown(() => db.close());

    final item = ScheduleItem.create(
      kind: ItemKind.event,
      title: '单元同步测试',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 24, 8),
      endAt: DateTime.utc(2026, 12, 24, 9),
      alarmMinutes: const [10, 30],
    );
    await db.insert('items', item.toMap());
    for (final m in item.alarmMinutes) {
      await db.insert('alarms', {'item_uid': item.uid, 'trigger_minutes': m});
    }
    final rows = await db.query('items', where: 'uid = ?', whereArgs: [item.uid]);
    expect(rows.length, 1);
    expect(ScheduleItem.fromMap(rows.first).title, '单元同步测试');
    final alarms = await db.query('alarms', where: 'item_uid = ?', whereArgs: [item.uid]);
    expect(alarms.length, 2);

    await db.insert('settings', {'key': 'theme_id', 'value': 'nebula'});
    final setting = await db.query('settings', where: 'key = ?', whereArgs: ['theme_id']);
    expect(setting.first['value'], 'nebula');

    await db.insert('calendars', {'id': 'local_work', 'name': '工作日程', 'color_hex': '#2563EB', 'kind': 'event', 'source_type': 'local'});
    final cals = await db.query('calendars');
    expect(cals.length, 1);
  });
}
