import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_source_share.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/qr_utils.dart';

/// 同步源二维码展示弹窗：扫码 / 复制加密字符串 / 下载二维码图片。
Future<void> showSyncSourceQrDialog(
    BuildContext context, WidgetRef ref, Map<String, Object?> account) async {
  final id = account['id'] as String? ?? '';
  final future = () async {
    final password = await ref.read(syncEngineProvider).readSecret(id) ?? '';
    final share = SyncSourceShare.fromAccount(account, password: password);
    final token = await SyncSourceShareCodec.encode(share);
    return (share, token);
  }();
  await showDialog<void>(
    context: context,
    builder: (_) => _SyncSourceQrDialog(
      account: account,
      data: future,
    ),
  );
}

class _SyncSourceQrDialog extends StatelessWidget {
  final Map<String, Object?> account;
  final Future<(SyncSourceShare, String)> data;
  const _SyncSourceQrDialog({required this.account, required this.data});

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return AlertDialog(
      key: const Key('sync-source-qr-dialog'),
      backgroundColor: c.surface,
      title: Row(
        children: [
          Icon(Icons.qr_code_2, size: 22, color: c.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text('同步源二维码 · ${account['display_name'] ?? ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.text)),
          ),
        ],
      ),
      content: SizedBox(
        width: 400,
        child: FutureBuilder<(SyncSourceShare, String)>(
          future: data,
          builder: (context, snap) {
            if (snap.hasError) {
              return SizedBox(
                height: 180,
                child: Center(
                  child: Text('生成同步源信息失败：${snap.error}',
                      style: TextStyle(fontSize: 12, color: c.danger)),
                ),
              );
            }
            if (!snap.hasData) {
              return const SizedBox(height: 180, child: Center(child: CircularProgressIndicator()));
            }
            final (share, token) = snap.data!;
            return _QrShareBody(
              share: share,
              token: token,
              accountName: account['display_name'] as String? ?? '同步源',
              c: c,
            );
          },
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
      ],
    );
  }
}

class _QrShareBody extends StatefulWidget {
  final SyncSourceShare share;
  final String token;
  final String accountName;
  final ScheduleColors c;
  const _QrShareBody({
    required this.share,
    required this.token,
    required this.accountName,
    required this.c,
  });

  @override
  State<_QrShareBody> createState() => _QrShareBodyState();
}

class _QrShareBodyState extends State<_QrShareBody> {
  late final List<List<bool>> _modules = buildQrModules(widget.token);
  bool _saving = false;

  Future<void> _copyToken() async {
    await Clipboard.setData(ClipboardData(text: widget.token));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已复制同步源加密字符串，可在另一台设备导入')));
  }

  Future<void> _download() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final png = renderQrPng(widget.token, moduleSize: 8, quietModules: 4);
      final safe = widget.accountName.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
      final fileName = 'SQTaks_${safe.isEmpty ? 'sync' : safe}_QR.png';
      String? savedPath;
      if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
        try {
          final loc = await getSaveLocation(
            suggestedName: fileName,
            acceptedTypeGroups: const [
              XTypeGroup(label: 'PNG 图片', extensions: ['png']),
            ],
          );
          if (loc == null) {
            if (mounted) setState(() => _saving = false);
            return;
          }
          await File(loc.path).writeAsBytes(png, flush: true);
          savedPath = loc.path;
        } catch (_) {
          savedPath = null;
        }
      }
      if (savedPath == null) {
        Directory? dir;
        try {
          dir = await getDownloadsDirectory();
        } catch (_) {
          dir = null;
        }
        dir ??= await getApplicationDocumentsDirectory();
        await dir.create(recursive: true);
        final f = File('${dir.path}${Platform.pathSeparator}$fileName');
        await f.writeAsBytes(png, flush: true);
        savedPath = f.path;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('二维码已保存：$savedPath')));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存二维码失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            key: const Key('sync-source-qr'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.divider),
            ),
            child: CustomPaint(
              size: const Size(220, 220),
              painter: QrMatrixPainter(_modules),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '${widget.share.displayName} · ${widget.share.protocolLabel}',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text),
          ),
          const SizedBox(height: 2),
          Text(widget.share.baseUrl,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: c.textSub)),
          const SizedBox(height: 8),
          Text(
            '其他设备在「添加远程同步源」中扫码或导入加密字符串即可快速添加。'
            '加密字符串包含登录凭据，请仅分享给可信设备。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 10.5, color: c.textSub, height: 1.45),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const Key('sync-source-qr-copy'),
                onPressed: _copyToken,
                icon: const Icon(Icons.copy_outlined, size: 16),
                label: const Text('复制加密字符串'),
              ),
              FilledButton.tonalIcon(
                key: const Key('sync-source-qr-download'),
                onPressed: _saving ? null : _download,
                icon: const Icon(Icons.download_outlined, size: 16),
                label: const Text('下载二维码'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 二维码矩阵绘制（黑模块白底，外部容器提供白边静区）。
class QrMatrixPainter extends CustomPainter {
  final List<List<bool>> modules;
  const QrMatrixPainter(this.modules);

  @override
  void paint(Canvas canvas, Size size) {
    final n = modules.length;
    if (n == 0) return;
    final cell = size.width / n;
    final paint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        if (!modules[r][c]) continue;
        canvas.drawRect(Rect.fromLTWH(c * cell, r * cell, cell + 0.3, cell + 0.3), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant QrMatrixPainter oldDelegate) => !identical(oldDelegate.modules, modules);
}

/// 粘贴/输入同步源加密字符串弹窗。
Future<String?> showSyncSourceTokenInputDialog(BuildContext context) =>
    showDialog<String>(context: context, builder: (_) => const _TokenInputDialog());

class _TokenInputDialog extends StatefulWidget {
  const _TokenInputDialog();

  @override
  State<_TokenInputDialog> createState() => _TokenInputDialogState();
}

class _TokenInputDialogState extends State<_TokenInputDialog> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return AlertDialog(
      backgroundColor: c.surface,
      title: Text('导入同步源加密字符串',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.text)),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('粘贴另一台设备「同步源二维码」中复制的加密字符串，自动识别协议并填写地址、账号信息。',
                style: TextStyle(fontSize: 11, color: c.textSub, height: 1.45)),
            const SizedBox(height: 10),
            TextField(
              key: const Key('sync-token-input'),
              controller: _ctrl,
              maxLines: 4,
              minLines: 3,
              style: TextStyle(fontSize: 12, color: c.text),
              decoration: const InputDecoration(hintText: 'SQTaksSync1.…'),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () async {
                  final data = await Clipboard.getData(Clipboard.kTextPlain);
                  final text = data?.text?.trim() ?? '';
                  if (text.isNotEmpty) _ctrl.text = text;
                },
                icon: const Icon(Icons.paste, size: 15),
                label: const Text('从剪贴板粘贴', style: TextStyle(fontSize: 12)),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          key: const Key('sync-token-import'),
          onPressed: () => Navigator.pop(context, _ctrl.text.trim()),
          child: const Text('导入'),
        ),
      ],
    );
  }
}

/// 上传二维码图片并解析为同步源配置。
Future<SyncSourceShare?> pickSyncSourceShareFromImage() async {
  const group = XTypeGroup(
    label: '二维码图片',
    extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'],
  );
  final file = await openFile(acceptedTypeGroups: const [group]);
  if (file == null) return null;
  final bytes = await file.readAsBytes();
  final token = decodeQrImageBytes(bytes);
  return SyncSourceShareCodec.decode(token);
}

/// 相机扫码并解析为同步源配置（Android / iOS 支持）。
Future<SyncSourceShare?> scanSyncSourceShare(BuildContext context) async {
  if (!Platform.isAndroid && !Platform.isIOS) {
    throw const FormatException('当前系统不支持相机扫码，请使用上传二维码或导入加密字符串');
  }
  final token = await Navigator.of(context).push<String>(
    MaterialPageRoute(builder: (_) => const _QrScanPage()),
  );
  if (token == null || token.trim().isEmpty) return null;
  return SyncSourceShareCodec.decode(token);
}

class _QrScanPage extends StatefulWidget {
  const _QrScanPage();

  @override
  State<_QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<_QrScanPage> {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _handled = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    for (final b in capture.barcodes) {
      final text = b.rawValue ?? b.displayValue ?? '';
      if (text.trim().isEmpty) continue;
      _handled = true;
      _controller.stop();
      if (mounted) Navigator.pop(context, text.trim());
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('扫描同步源二维码', style: TextStyle(fontSize: 16)),
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(controller: _controller, onDetect: _onDetect),
          IgnorePointer(
            child: Center(
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white, width: 2),
                ),
              ),
            ),
          ),
          const Positioned(
            left: 20,
            right: 20,
            bottom: 36,
            child: Text('将另一台设备上的「同步源二维码」放入框内',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white, fontSize: 12)),
          ),
        ],
      ),
    );
  }
}
