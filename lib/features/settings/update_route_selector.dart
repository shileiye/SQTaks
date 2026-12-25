import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/update/update_routes.dart';

/// 打开「下载线路」选择弹窗：设置页「关于与更新」与软件更新弹窗共用。
Future<void> showUpdateRouteDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => const UpdateRouteDialog(),
  );
}

/// 当前下载线路摘要行（可点击更换）：自动测速 / 指定线路 / 自定义线路。
class UpdateRouteSummaryRow extends ConsumerWidget {
  final ScheduleColors? colorOverride;
  final String keyPrefix;

  const UpdateRouteSummaryRow({super.key, this.colorOverride, this.keyPrefix = 'update-route'});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorOverride ?? colorsOf(context);
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    final selection = UpdateRouteSelection.fromSettings(settings);
    final sub = settings['update_route_mode'] == 'custom' || selection.isAuto
        ? (selection.isAuto
            ? '下载前并发测速全部加速线路与直连，使用最快线路'
            : '下载前并发测速全部加速线路（含自定义线路），使用最快线路')
        : '按指定线路下载，失败时不会静默切换其他线路';
    return Container(
      key: Key('$keyPrefix-summary'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.divider),
      ),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: c.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(Icons.alt_route, size: 17, color: c.primary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('下载线路',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                const SizedBox(height: 2),
                Text(selection.summaryLabel,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.primary)),
                const SizedBox(height: 1),
                Text(sub,
                    style: TextStyle(fontSize: 9.5, color: c.textSub, height: 1.3)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: Key('$keyPrefix-change'),
            onPressed: () => showUpdateRouteDialog(context),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              visualDensity: VisualDensity.compact,
            ),
            child: const Text('选择线路', style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }
}

class UpdateRouteDialog extends ConsumerWidget {
  const UpdateRouteDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final screen = MediaQuery.sizeOf(context);
    final width = screen.width < 600 ? screen.width - 24 : 500.0;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(12),
      child: Container(
        key: const Key('update-route-dialog'),
        width: width,
        constraints: BoxConstraints(maxHeight: screen.height * 0.86),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 8, 8),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(color: c.primary, borderRadius: BorderRadius.circular(10)),
                    child: Icon(Icons.speed, size: 18, color: c.onPrimary),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('下载线路',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
                        Text('下载前自动测速全部线路，使用最快线路',
                            style: TextStyle(fontSize: 10, color: c.textSub)),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const Key('update-route-dialog-close'),
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, color: c.textSub),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                child: const UpdateRouteSelector(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
              child: Row(
                children: [
                  TextButton(
                    key: const Key('update-route-dialog-cancel'),
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  const Spacer(),
                  FilledButton(
                    key: const Key('update-route-dialog-done'),
                    onPressed: () => Navigator.pop(context),
                    child: const Text('完成'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 线路选择组件（列表 + 自定义前缀输入），选择即时持久化。
class UpdateRouteSelector extends ConsumerStatefulWidget {
  const UpdateRouteSelector({super.key});

  @override
  ConsumerState<UpdateRouteSelector> createState() => _UpdateRouteSelectorState();
}

class _UpdateRouteSelectorState extends ConsumerState<UpdateRouteSelector> {
  late final TextEditingController _customCtrl;
  String? _customError;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider).value ?? const <String, String>{};
    _customCtrl = TextEditingController(text: settings['update_custom_route'] ?? '');
  }

  @override
  void dispose() {
    _customCtrl.dispose();
    super.dispose();
  }

  Future<void> _selectMode(String mode) async {
    await ref.read(itemActionsProvider).updateSetting('update_route_mode', mode);
  }

  Future<void> _saveCustom() async {
    if (_saving) return;
    final normalized = normalizeCustomRoutePrefix(_customCtrl.text);
    if (normalized == null) {
      setState(() => _customError = '请输入合法的 http(s) 前缀地址，例如 https://mirror.example.com/');
      return;
    }
    setState(() {
      _saving = true;
      _customError = null;
    });
    try {
      final actions = ref.read(itemActionsProvider);
      await actions.updateSetting('update_custom_route', normalized);
      await actions.updateSetting('update_route_mode', 'custom');
      _customCtrl.text = normalized;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    final selection = UpdateRouteSelection.fromSettings(settings);
    final routes = builtinRoutes(preferMirrors: true);
    final customSaved = normalizeCustomRoutePrefix(settings['update_custom_route'] ?? '');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 自动测速
        _RouteOptionTile(
          key: const Key('update-route-auto'),
          selected: selection.isAuto,
          c: c,
          title: '自动测速（推荐）',
          subtitle: '每次下载前测速全部可用线路，自动使用最快线路',
          trailingText: selection.isAuto ? '当前' : null,
          trailingPrimary: true,
          onTap: () => _selectMode('auto'),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Text('指定线路', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSub)),
            const SizedBox(width: 8),
            Expanded(child: Divider(height: 1, color: c.divider)),
          ],
        ),
        const SizedBox(height: 4),
        for (final route in routes) ...[
          _RouteOptionTile(
            key: ValueKey('update-route-${route.key}'),
            selected: !selection.isAuto && selection.mode == route.key,
            c: c,
            title: route.label,
            subtitle: route.isDirect ? 'github.com · 直接连接 GitHub' : route.prefix,
            onTap: () => _selectMode(route.key),
          ),
          const SizedBox(height: 4),
        ],
        const SizedBox(height: 4),
        Row(
          children: [
            Text('自定义线路', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSub)),
            const SizedBox(width: 8),
            Expanded(child: Divider(height: 1, color: c.divider)),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            InkWell(
              key: const Key('update-route-custom-option'),
              borderRadius: BorderRadius.circular(16),
              onTap: () {
                if (customSaved != null) {
                  _selectMode('custom');
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _RadioDot(selected: selection.mode == 'custom', c: c),
                    const SizedBox(width: 8),
                    Text('自定义线路',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text('前缀代理地址',
                  style: TextStyle(fontSize: 10, color: c.textSub)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const Key('update-route-custom-input'),
                controller: _customCtrl,
                style: TextStyle(fontSize: 12, color: c.text),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'https://mirror.example.com/',
                  hintStyle: TextStyle(fontSize: 11, color: c.textSub),
                  errorText: _customError,
                  errorMaxLines: 2,
                  errorStyle: const TextStyle(fontSize: 10),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.divider),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.primary, width: 1.4),
                  ),
                  errorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.danger),
                  ),
                  focusedErrorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.danger, width: 1.4),
                  ),
                  filled: true,
                  fillColor: c.surfaceAlt,
                ),
                onSubmitted: (_) => _saveCustom(),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              height: 38,
              child: FilledButton(
                key: const Key('update-route-custom-save'),
                onPressed: _saving ? null : _saveCustom,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  minimumSize: const Size(0, 38),
                  textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                ),
                child: const Text('保存并使用'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '最终地址 = 自定义前缀 + GitHub 原始地址；需以 http(s):// 开头。保存后立即切换并持久化。',
          style: TextStyle(fontSize: 9.5, color: c.textSub, height: 1.35),
        ),
        const SizedBox(height: 10),
        Text(
          '自动模式测速失败时按速度顺序切换次快线路；指定线路失败不会静默切换，可随时更换线路。',
          style: TextStyle(fontSize: 9.5, color: c.textSub, height: 1.35),
        ),
      ],
    );
  }
}

class _RouteOptionTile extends StatelessWidget {
  final bool selected;
  final ScheduleColors c;
  final String title;
  final String subtitle;
  final String? trailingText;
  final bool trailingPrimary;
  final VoidCallback onTap;

  const _RouteOptionTile({
    super.key,
    required this.selected,
    required this.c,
    required this.title,
    required this.subtitle,
    this.trailingText,
    this.trailingPrimary = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? c.primary.withValues(alpha: 0.10) : c.surfaceAlt.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? c.primary : c.divider.withValues(alpha: 0.7),
            width: selected ? 1.2 : 1,
          ),
        ),
        child: Row(
          children: [
            _RadioDot(selected: selected, c: c),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                  const SizedBox(height: 1),
                  Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 9.5, color: c.textSub)),
                ],
              ),
            ),
            if (trailingText != null) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: trailingPrimary ? c.primary : c.surfaceAlt,
                  borderRadius: BorderRadius.circular(100),
                ),
                child: Text(
                  trailingText!,
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w600,
                    color: trailingPrimary ? c.onPrimary : c.textSub,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RadioDot extends StatelessWidget {
  final bool selected;
  final ScheduleColors c;
  const _RadioDot({required this.selected, required this.c});

  @override
  Widget build(BuildContext context) => Container(
        width: 16,
        height: 16,
        decoration: BoxDecoration(
          color: selected ? c.primary : Colors.transparent,
          shape: BoxShape.circle,
          border: Border.all(color: selected ? c.primary : c.textSub, width: 1.6),
        ),
        child: selected ? Icon(Icons.check, size: 10, color: c.onPrimary) : null,
      );
}
