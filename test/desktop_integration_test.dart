import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/platform/desktop_integration.dart';

void main() {
  test('Windows 开机启动命令：写入/删除 HKCU Run 并带 --autostart', () async {
    final calls = <List<String>>[];
    final di = DesktopIntegration(
      runner: (exe, args) async {
        calls.add([exe, ...args]);
        return ProcessResult(1, 0, '', '');
      },
      executablePath: r'C:\Program Files\SQTaks\SQTaks.exe',
      platformOverride: 'windows',
    );
    final r1 = await di.setAutoStart(true);
    expect(r1.ok, isTrue);
    expect(calls.last.first, 'reg');
    expect(calls.last, containsAllInOrder(['add', r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run', '/v', 'SQTaks']));
    expect(calls.last.last, '/f');
    expect(calls.last, contains('"C:\\Program Files\\SQTaks\\SQTaks.exe" --autostart'));

    final calls2 = <List<String>>[];
    final di2 = DesktopIntegration(
      runner: (exe, args) async {
        calls2.add([exe, ...args]);
        return ProcessResult(1, 0, '', '');
      },
      executablePath: r'C:\Apps\SQTaks.exe',
      platformOverride: 'windows',
    );
    final r2 = await di2.setAutoStart(false);
    expect(r2.ok, isTrue);
    expect(calls2.single, containsAllInOrder(['delete', r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run', '/v', 'SQTaks']));
  });

  test('Windows 后台同步服务：计划任务创建与删除参数正确', () async {
    final calls = <List<String>>[];
    final di = DesktopIntegration(
      runner: (exe, args) async {
        calls.add([exe, ...args]);
        return ProcessResult(1, 0, '成功', '');
      },
      executablePath: r'C:\Apps\SQTaks.exe',
      platformOverride: 'windows',
    );
    final r1 = await di.setBackgroundService(true);
    expect(r1.ok, isTrue);
    expect(calls.last.first, 'schtasks');
    expect(calls.last, containsAllInOrder(['/Create', '/TN', 'SQTaksBackgroundSync']));
    expect(calls.last, contains('"C:\\Apps\\SQTaks.exe" --background-sync'));
    expect(calls.last, containsAllInOrder(['/SC', 'MINUTE', '/MO', '15']));

    final r2 = await di.setBackgroundService(false);
    expect(r2.ok, isTrue);
    expect(calls.last, containsAllInOrder(['/Delete', '/TN', 'SQTaksBackgroundSync', '/F']));
  });

  test('计划任务失败返回错误信息；非 Windows 明确提示不支持', () async {
    final failing = DesktopIntegration(
      runner: (exe, args) async => ProcessResult(1, 1, '', '拒绝访问。'),
      executablePath: r'C:\Apps\SQTaks.exe',
      platformOverride: 'windows',
    );
    final r = await failing.setBackgroundService(true);
    expect(r.ok, isFalse);
    expect(r.message, contains('拒绝访问'));

    final linux = DesktopIntegration(
      runner: (exe, args) async => ProcessResult(1, 0, '', ''),
      executablePath: '/usr/bin/sqtaks',
      platformOverride: 'linux',
    );
    final r2 = await linux.setBackgroundService(true);
    expect(r2.ok, isFalse);
    expect(r2.message, contains('仅支持 Windows'));
  });
}
