import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/features/console/cache_browse_view.dart';
import 'package:magic_schedule/features/console/conflict_review_view.dart';
import 'package:magic_schedule/features/more/more_page.dart';
import 'package:magic_schedule/shared/widgets/adaptive_scaffold.dart';
import 'package:magic_schedule/shared/widgets/app_shell.dart';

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
              'conflicts': 2,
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
  testWidgets('更多页展示同步源、差异审阅、缓存检索、日历分类、通讯录分类与设置六个入口', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    await tester.pumpWidget(_wrap(const MoreHome()));
    await tester.pumpAndSettle();
    expect(find.text('同步源'), findsOneWidget);
    expect(find.text('差异审阅'), findsOneWidget);
    expect(find.text('缓存检索'), findsOneWidget);
    expect(find.text('日历分类'), findsOneWidget);
    expect(find.text('通讯录分类'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('2'), findsOneWidget); // 差异审阅徽标：2 条待裁决
  });

  testWidgets('差异审阅空态与缓存只读检索', (tester) async {
    await tester.pumpWidget(_wrap(const ConflictReviewView()));
    await tester.pumpAndSettle();
    expect(find.text('没有待裁决差异'), findsOneWidget);

    await tester.pumpWidget(_wrap(const CacheBrowseView()));
    await tester.pumpAndSettle();
    expect(find.textContaining('检索缓存（只读）'), findsOneWidget);
  });

  testWidgets('宽屏壳层展示品牌区与五项导航', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    await tester.pumpWidget(_wrap(AppShell(
      view: AppView.home,
      onViewChanged: (_) {},
      versionText: 'v0.4.0',
      child: const SizedBox.shrink(),
    )));
    await tester.pumpAndSettle();
    expect(find.text('神奇日程'), findsOneWidget);
    expect(find.text('v0.4.0'), findsOneWidget);
    for (final label in ['首页', '日程', '任务', '联系人', '更多']) {
      expect(find.text(label), findsOneWidget);
    }
  });

  test('AppView 包含首页、日程、任务、联系人与更多五个主视图', () {
    expect(AppView.values, [
      AppView.home,
      AppView.schedule,
      AppView.tasks,
      AppView.contacts,
      AppView.more,
    ]);
  });
}
