import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/features/console/cache_browse_view.dart';
import 'package:magic_schedule/features/console/conflict_review_view.dart';
import 'package:magic_schedule/features/console/console_dashboard.dart';
import 'package:magic_schedule/shared/widgets/adaptive_scaffold.dart';

class _StaticSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => const {
        'background_service_enabled': '1',
        'auto_sync_enabled': '1',
      };
}

Widget _wrap(Widget child) => ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_StaticSettings.new),
        cacheStatsProvider.overrideWith((ref) async => const {
              'events': 12,
              'tasks': 3,
              'contacts': 25,
              'conflicts': 0,
            }),
        syncAccountsProvider.overrideWith((ref) async => const []),
        pendingConflictsProvider.overrideWith((ref) async => const []),
        itemsProvider.overrideWith((ref) async => const []),
        contactsProvider.overrideWith((ref) async => const []),
        calendarsProvider.overrideWith((ref) async => const [
              {'id': 'local_work', 'kind': 'event', 'sync_enabled': 1, 'name': '我的日程'},
              {'id': 'tasks_work', 'kind': 'task', 'sync_enabled': 1, 'name': '我的任务'},
              {
                'id': 'caldav_x',
                'kind': 'event',
                'sync_enabled': 0,
                'name': '远程日程',
                'source_type': 'caldav'
              },
            ]),
        addressBooksProvider.overrideWith((ref) async => const [
              {'id': 'book1', 'kind': 'carddav', 'enabled': 1, 'name': '远程通讯录'},
              {'id': 'book2', 'kind': 'carddav', 'enabled': 0, 'name': '停用通讯录'},
            ]),
      ],
      child: MaterialApp(home: Scaffold(body: child)),
    );

void main() {
  testWidgets('同步控制台展示系统↔缓存↔远端双向通道、免打开后台、分类同步与只读缓存入口', (tester) async {
    tester.view.physicalSize = const Size(800, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    await tester.pumpWidget(_wrap(const ConsoleDashboard()));
    await tester.pumpAndSettle();
    expect(find.text('双向同步通道'), findsOneWidget);
    expect(find.text('系统内容'), findsOneWidget);
    expect(find.text('本地缓存'), findsOneWidget);
    expect(find.text('远程 DAV'), findsOneWidget);
    expect(find.text('免打开后台同步'), findsOneWidget);
    expect(find.text('分类同步'), findsOneWidget);
    expect(find.text('1/2'), findsNWidgets(2)); // 日程分类 1/2、远程通讯录 1/2
    expect(find.text('1/1'), findsOneWidget); // 任务分类 1/1
    expect(find.textContaining('检索缓存（只读）'), findsOneWidget);
    expect(find.text('0 条差异待裁决'), findsOneWidget);
  });

  testWidgets('差异审阅空态与缓存只读检索', (tester) async {
    await tester.pumpWidget(_wrap(const ConflictReviewView()));
    await tester.pumpAndSettle();
    expect(find.text('没有待裁决差异'), findsOneWidget);

    await tester.pumpWidget(_wrap(const CacheBrowseView()));
    await tester.pumpAndSettle();
    expect(find.textContaining('检索缓存（只读）'), findsOneWidget);
    expect(find.textContaining('只读镜像'), findsOneWidget);
  });

  testWidgets('桌面端自适应脚手架展示控制台、内容管理、差异审阅、缓存检索与设置五个视图', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    await tester.pumpWidget(_wrap(AdaptiveScaffold(
      view: AppView.console,
      onViewChanged: (_) {},
      child: const SizedBox.shrink(),
    )));
    await tester.pumpAndSettle();
    expect(find.text('SQTaks'), findsOneWidget);
    expect(find.text('系统与远程同步中介'), findsOneWidget);
    expect(find.text('内容管理'), findsOneWidget);
    expect(find.text('差异审阅'), findsOneWidget);
    expect(find.text('缓存检索'), findsOneWidget);
    expect(find.text('后台与设置'), findsOneWidget);
  });

  test('AppView 包含控制台、内容、差异审阅、缓存与设置五个主视图', () {
    expect(AppView.values, [
      AppView.console,
      AppView.content,
      AppView.review,
      AppView.cache,
      AppView.settings,
    ]);
  });
}
