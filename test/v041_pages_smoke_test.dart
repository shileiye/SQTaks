import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/contact_type_mapping.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/update_controller.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/features/contacts/contacts_view.dart';
import 'package:magic_schedule/features/more/more_page.dart';
import 'package:magic_schedule/features/schedule/schedule_page.dart';
import 'package:magic_schedule/features/tasks/tasks_view.dart';

class _StaticSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => const {};
}

class _NoopUpdate extends UpdateController {
  @override
  UpdateState build() => const UpdateState();
}

const _calendars = [
  {'id': 'local_work', 'kind': 'event', 'sync_enabled': 1, 'visible': 1, 'name': '我的日程', 'color_hex': '#2E7D6B'},
  {'id': 'tasks_work', 'kind': 'task', 'sync_enabled': 1, 'visible': 1, 'name': '我的任务', 'color_hex': '#B8862D'},
];

final _books = [
  {'id': 'book1', 'kind': 'carddav', 'enabled': 1, 'name': '远程通讯录', 'color_hex': '#3D5A80'},
];

Contact _contact(String name, {String phone = ''}) {
  final c = Contact.create(displayName: name, phones: phone.isEmpty ? const [] : [
    ContactValue(phone, type: 'cell'),
  ]);
  return c;
}

ScheduleItem _item(String title, {ItemKind kind = ItemKind.event, DateTime? start, bool done = false}) =>
    ScheduleItem(
      uid: 'uid-$title',
      kind: kind,
      title: title,
      calendarId: kind == ItemKind.task ? 'tasks_work' : 'local_work',
      startAt: start?.toUtc(),
      dueAt: start?.toUtc(),
      status: done ? ItemStatus.done : ItemStatus.todo,
      createdAt: DateTime.now().toUtc(),
      updatedAt: DateTime.now().toUtc(),
    );

Widget _wrap(Widget child, {required List<ScheduleItem> items}) => ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_StaticSettings.new),
        updateControllerProvider.overrideWith(_NoopUpdate.new),
        cacheStatsProvider.overrideWith((ref) async => const {
              'events': 42, 'tasks': 8, 'contacts': 3, 'conflicts': 2,
            }),
        itemsProvider.overrideWith((ref) async => items),
        calendarsProvider.overrideWith((ref) async => _calendars),
        addressBooksProvider.overrideWith((ref) async => _books),
        contactsProvider.overrideWith((ref) async => [
              _contact('陈静', phone: '138 2046 3310'),
              _contact('林知夏', phone: '139 0000 1234'),
              _contact('周小满'),
            ]),
        contactTypeMappingsProvider
            .overrideWith((ref) async => ContactTypeMappings.defaults),
        syncAccountsProvider.overrideWith((ref) async => const []),
        pendingConflictsProvider.overrideWith((ref) async => const []),
        appInfoProvider.overrideWith((ref) async => const AppInfo(
              version: '0.4.1',
              buildNumber: '1',
              platform: UpdatePlatform.android,
            )),
      ],
      child: MaterialApp(
        theme: AppTheme.buildSeed('#2E7D6B', false),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('zh', 'CN')],
        locale: const Locale('zh', 'CN'),
        home: Scaffold(body: child),
      ),
    );

void main() {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final items = [
    _item('今日评审', start: today.add(const Duration(hours: 10))),
    _item('明日例会', start: today.add(const Duration(days: 1, hours: 9))),
    _item('写周报', kind: ItemKind.task, start: today.add(const Duration(days: 1, hours: 18))),
    _item('无日期任务', kind: ItemKind.task),
    _item('逾期任务', kind: ItemKind.task, start: today.subtract(const Duration(days: 2))),
    _item('已完成任务', kind: ItemKind.task, done: true),
  ];

  Future<void> pumpMobile(WidgetTester tester, Widget page, List<ScheduleItem> items) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_wrap(page, items: items));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('冒烟：日程页列表视图（窄屏）', (tester) async {
    await pumpMobile(tester, const SchedulePage(), items);
    expect(find.text('日程'), findsWidgets);
    expect(find.text('今日评审'), findsOneWidget);
  });

  testWidgets('冒烟：任务页五页签（窄屏）', (tester) async {
    await pumpMobile(tester, const TasksView(), items);
    expect(find.text('任务'), findsWidgets);
    expect(find.text('写周报'), findsOneWidget);
    await tester.tap(find.text('已过期').first);
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('逾期任务'), findsOneWidget);
    await tester.tap(find.text('全部').first);
    await tester.pump(const Duration(milliseconds: 250));
  });

  testWidgets('冒烟：联系人页（窄屏）', (tester) async {
    await pumpMobile(tester, const ContactsView(), items);
    expect(find.text('联系人'), findsWidgets);
    expect(find.text('陈静'), findsWidgets);
  });

  testWidgets('冒烟：更多页（窄屏）', (tester) async {
    await pumpMobile(tester, const MoreHome(), items);
    expect(find.text('同步源'), findsOneWidget);
    expect(find.text('差异审阅'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
  });
}
