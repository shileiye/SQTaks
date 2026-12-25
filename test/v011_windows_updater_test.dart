import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/github_update_service.dart';
import 'package:magic_schedule/core/update/update_models.dart';
import 'package:path/path.dart' as p;

class _NoopClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(const Stream<List<int>>.empty(), 500);
}

void main() {
  test('v0.1.1 Windows 更新准备：携带 parentPid，staging 包含原生更新器，保留脚本兜底', () async {
    final temp = Directory.systemTemp.createTempSync('sqtaks_v011_win_');
    addTearDown(() {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final installDir = Directory(p.join(temp.path, 'install'))..createSync(recursive: true);
    final archive = Archive()
      ..add(ArchiveFile('SQTaks.exe', 6, utf8.encode('newapp')))
      ..add(ArchiveFile('sqtaks_updater.exe', 7, utf8.encode('updater')))
      ..add(ArchiveFile('data/app.so', 2, utf8.encode('so')));
    final zipPath = p.join(temp.path, 'update.zip');
    File(zipPath).writeAsBytesSync(ZipEncoder().encodeBytes(archive));

    final service = UpdateService(client: _NoopClient());
    addTearDown(service.dispose);
    final plan = await service.prepareWindowsUpdate(
      archivePath: zipPath,
      release: UpdateRelease(
        version: AppVersion.tryParse('0.1.1')!,
        tagName: 'v0.1.1',
        title: '',
        notes: '',
        releasePageUrl: '',
      ),
      installDir: installDir.path,
      exeName: 'SQTaks.exe',
      currentPid: 4321,
      workDirOverride: p.join(temp.path, 'work'),
    );
    expect(plan.parentPid, 4321);
    expect(plan.installDir, installDir.path);
    expect(File(p.join(plan.stagingDir, 'SQTaks.exe')).readAsStringSync(), 'newapp');
    expect(File(p.join(plan.stagingDir, 'sqtaks_updater.exe')).existsSync(), isTrue);
    expect(File(p.join(plan.stagingDir, 'data', 'app.so')).existsSync(), isTrue);
    // 脚本兜底仍生成且带 BOM（兼容无原生更新器的旧包结构）
    final scriptBytes = File(plan.scriptPath).readAsBytesSync();
    expect(scriptBytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
    final script = utf8.decode(scriptBytes.sublist(3));
    expect(script, contains('Wait-Process -Id 4321'));
    expect(script, contains('Start-Process -FilePath'));
  });

  test('v0.1.1 WindowsApplyPlan 默认 parentPid 可为空（兼容旧调用）', () {
    const plan = WindowsApplyPlan(
      stagingDir: 's',
      installDir: 'i',
      scriptPath: 'p',
      logPath: 'l',
      exePath: 'e',
      version: '0.1.1',
    );
    expect(plan.parentPid, isNull);
  });
}
