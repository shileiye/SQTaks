import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/contact.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/sync/sync_targets.dart';
import '../../shared/widgets/common.dart';
import 'address_books_dialog.dart';

/// v0.3.3：把联系人「复制」为独立新联系人写入远程 CardDAV 通讯录（不是同步）。
/// 原联系人（尤其系统通讯录分账号缓存联系人）保持不动，此后两边互不联动。
Future<bool?> showCopyContactsToRemoteDialog(
  BuildContext context,
  WidgetRef ref,
  List<Contact> contacts,
) async {
  final books = SyncTargets.usableContactBooks(
    ref.read(addressBooksProvider).value ?? const <Map<String, Object?>>[],
  );
  if (books.isEmpty || contacts.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('没有可写的远程 CardDAV 通讯录，请先在控制台添加远程账户'),
      ));
    }
    return false;
  }
  String selected = books.first['id'] as String;
  return showDialog<bool>(
    context: context,
    builder: (ctx) {
      final c = colorsOf(ctx);
      return StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text(contacts.length == 1
              ? '复制「${contacts.first.displayName}」到远程通讯录'
              : '复制 ${contacts.length} 位联系人到远程通讯录'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '复制会生成一条独立的新联系人推送到所选远程通讯录；原联系人（含系统通讯录缓存）保持原样，'
                  '之后两边各自独立，不会互相同步。',
                  style: TextStyle(fontSize: 11, color: c.textSub, height: 1.5),
                ),
                const SizedBox(height: 10),
                ...books.map((b) {
                  final id = b['id'] as String;
                  return InkWell(
                    key: Key('copy-remote-book-$id'),
                    onTap: () => setState(() => selected = id),
                    child: SizedBox(
                      height: 38,
                      child: Row(
                        children: [
                          Icon(
                            selected == id
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            size: 18,
                            color: selected == id ? c.primary : c.textSub,
                          ),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: bookColor(b['color_hex'] as String?),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(addressBookDisplayName(b),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: c.text)),
                          ),
                          Text('CardDAV', style: TextStyle(fontSize: 9, color: c.textSub)),
                        ],
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(
              key: const Key('copy-remote-confirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('复制并推送'),
            ),
          ],
        ),
      );
    },
  ).then((ok) async {
    if (ok != true || !context.mounted) return false;
    try {
      final n = await ref.read(contactActionsProvider).copyToRemoteBooks(contacts, selected);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已复制 $n 位联系人到远程通讯录')));
      }
      return n > 0;
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('复制失败：$e')));
      }
      return false;
    }
  });
}
