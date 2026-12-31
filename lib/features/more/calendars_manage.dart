import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';
import '../../shared/widgets/sq.dart';
import '../calendars/calendar_lists_dialog.dart';
import '../contacts/address_books_dialog.dart';

/// 日历分类管理页：打开完整管理面板（同步开关、显示、颜色、排序、增删）。
class CalendarsManagePage extends ConsumerWidget {
  const CalendarsManagePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final cals = ref.watch(calendarsProvider).value ?? const [];
    return ListView(
      padding: const EdgeInsets.only(bottom: 40),
      children: [
        SqCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('日历分类清单', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 4),
            Text('共 ${cals.length} 个分类。同步开关决定是否拉取与推送；显示开关仅影响界面。',
                style: TextStyle(fontSize: 12, color: c.textSub)),
            const SizedBox(height: 12),
            SqSoftButton(
              label: '打开分类管理面板',
              icon: Icons.layers_rounded,
              expanded: true,
              onPressed: () => showCalendarListsDialog(context, ref),
            ),
          ]),
        ),
        const SizedBox(height: 12),
        for (final cal in cals)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SqCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: c.calendarColor(cal['color_hex'] as String?, 0),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(calendarDisplayName(cal),
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.text))),
                SqTag(cal['kind'] == 'task' ? '任务' : '日程', color: c.textFaint, outline: true),
                const SizedBox(width: 6),
                SqTag((cal['sync_enabled'] as int? ?? 1) == 1 ? '同步中' : '已停用',
                    color: (cal['sync_enabled'] as int? ?? 1) == 1 ? c.success : c.textFaint),
              ]),
            ),
          ),
      ],
    );
  }
}

/// 通讯录分类管理页：打开完整管理面板（启停、别名、默认写入、增删）。
class AddressBooksManagePage extends ConsumerWidget {
  const AddressBooksManagePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final books = ref.watch(addressBooksProvider).value ?? const [];
    return ListView(
      padding: const EdgeInsets.only(bottom: 40),
      children: [
        SqCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('通讯录清单', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 4),
            Text('共 ${books.length} 本。禁用后该通讯录停止同步且联系人不再显示。',
                style: TextStyle(fontSize: 12, color: c.textSub)),
            const SizedBox(height: 12),
            SqSoftButton(
              label: '打开通讯录管理面板',
              icon: Icons.import_contacts_rounded,
              expanded: true,
              onPressed: () => showAddressBooksDialog(context, ref),
            ),
          ]),
        ),
        const SizedBox(height: 12),
        for (final book in books)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SqCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: c.calendarColor(book['color_hex'] as String?, 1),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(addressBookDisplayName(book),
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.text))),
                SqTag(switch (book['kind']) {
                  'carddav' => '远程',
                  'system' => '系统',
                  _ => '本地',
                }, color: c.primary, outline: true),
                const SizedBox(width: 6),
                SqTag((book['enabled'] as int? ?? 1) == 1 ? '启用' : '停用',
                    color: (book['enabled'] as int? ?? 1) == 1 ? c.success : c.textFaint),
              ]),
            ),
          ),
      ],
    );
  }
}
