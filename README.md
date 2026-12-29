# SQTaks（v0.2.0）

**系统通讯录 / 日程与远程 DAV 的中介同步工具** — Flutter 构建，支持 Android 与 Windows。

应用本身不提供独立的通讯录与日程业务：远程日程、任务、通讯录经本应用同步到系统，本地 SQLite 仅作为缓存与对账索引；配置完成后即便不打开应用，也能在后台自动监听本地与远端变动并双向同步。

[![Build & Release](https://github.com/shileiye/SQTaks/actions/workflows/release.yml/badge.svg)](https://github.com/shileiye/SQTaks/actions/workflows/release.yml)
[![Release](https://img.shields.io/github/v/release/shileiye/SQTaks)](https://github.com/shileiye/SQTaks/releases)

## 核心机制

```
系统通讯录 / 日历 / 任务  ←→  本地 SQLite 缓存（对账 · 指纹 · 冲突队列）  ←→  远程 CalDAV / CardDAV / WebDAV
```

- **双向对等＋用户裁决**：系统与远端同时修改同一条时进入差异审阅队列，并排展示两侧字段，逐条选择「保留系统 / 保留远端 / 保留两份」或批量应用，不静默覆盖。
- **任务落地系统**：CalDAV VTODO 映射为系统日历事件（确定性 `sqtaks_task_` UID、`【任务】` 标题与元数据标记），系统侧编辑回写为缓存任务并同步远端；Windows 通过 WinRT `AppointmentStore` 落地。
- **免打开后台同步**：Android 常驻前台服务持有 ContentObserver 实时监听系统通讯录/日历变动，配合 SyncAdapter / WorkManager 周期轮询远端、开机自启；Windows 每 15 分钟无界面计划任务（`--background-sync`）。
- **完整索引缓存**：缓存正文、UID/ETag/系统 ID 映射、内容哈希与同步状态，支持快速三方对账、去重、冲突审阅与只读检索；账户密码仅存系统安全存储引用键。
- **联系人动态字段**：保留 v0.1.2–v0.1.4 的部门、地址、网址、社交工具、自定义字段、姓名拆分与头像在 vCard / 系统 / 缓存间的三方同步。
- **协议与兼容**：CalDAV（群晖 Calendar 5000/5001、通用 DAV）、CardDAV（vCard 3.0 写出、3.0/4.0 读取）、WebDAV；首次同步按内容指纹与联系人特征去重；保留多线路应用内更新，v0.1.1 用户可平滑升级（schema v9 兼容升级，既有账户与缓存保留）。

## 界面

- **同步控制台**：同步状态、系统↔缓存↔远端通道、免打开后台开关、同步来源与待裁决入口
- **差异审阅**：逐条比对与裁决、批量应用
- **缓存检索**：只读查看缓存中的日程、任务与联系人（编辑请到系统应用或远程服务）
- **后台与设置**：同步开关/间隔、桌面托盘与开机启动、差异提醒、主题、在线更新

Ardot 设计稿：https://ardot.tencent.com/file/763385090322270

## 下载

前往 [Releases](https://github.com/shileiye/SQTaks/releases) 下载：

| 平台 | 产物 | 说明 |
|---|---|---|
| Windows x64 | `SQTaks-v0.2.0-windows-x64.zip` | 解压后运行 `SQTaks.exe` |
| Android | `SQTaks-v0.2.0-android.apk` | 通用 APK，侧载安装 |

## 本地开发

环境要求：Flutter 3.50.4（Dart 3.14.4）

```bash
flutter pub get
flutter analyze
flutter test
flutter run -d windows   # 或 android 设备
```

Android 构建需 JDK 17 与 Android SDK；Windows 构建需 Visual Studio C++ 工具链。

## 自动化流水线

`.github/workflows/release.yml`：

1. **Analyze & Test**：静态分析与 119 项单元 / Widget / 同步测试
2. **Build Windows Desktop**：`windows-latest` 上 `flutter build windows --release` 并打包 zip
3. **Build Android APK**：`ubuntu-latest` + JDK 17 + Android SDK 构建通用 APK
4. **Publish GitHub Release**：推送 `v*` 标签时自动创建 Release 并附带 Windows / Android 产物与 `SHA256SUMS.txt`

发布新版本：

```bash
git tag v0.2.0
git push origin v0.2.0
```

## 项目结构

```
lib/
├── core/          # 数据库（缓存/冲突队列）、模型、主题、同步引擎与差异裁决、后台调度、平台桥接、Provider
├── features/      # console / sync_center(账号修复) / settings
├── shared/        # 自适应脚手架、通用与状态组件
└── main.dart      # 常规入口 + --background-sync 无界面入口 + backgroundSyncMain
android/ ios/ macos/ windows/   # 各端工程与原生桥接（Android SyncAdapter + 常驻服务）
docs/                           # 历史产品规划、UI 规范与阶段交付记录
test/                           # 119 项单元与 Widget 测试
sqtaks-020-refactor-decisions.md # v0.2.0 重构决策记录
```

## 许可证

[Apache-2.0](LICENSE)
