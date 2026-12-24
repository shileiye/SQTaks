# 神奇日程管理（SQTaks）

本地优先、跨平台的日程与任务管理器 — Flutter 构建，支持 Windows / macOS 桌面端、Android / iOS 移动端与 PAD 自适应布局。

[![Build & Release](https://github.com/shileiye/SQTaks/actions/workflows/release.yml/badge.svg)](https://github.com/shileiye/SQTaks/actions/workflows/release.yml)
[![Release](https://img.shields.io/github/v/release/shileiye/SQTaks)](https://github.com/shileiye/SQTaks/releases)

## 功能特性（v0.0.4）

- **首页日历视图**：支持 日 / 周 / 月 / 年 切换，含全天行、当前时间指示线、重复规则展开
- **多视图**：日程视图、任务视图（智能清单 / 优先级 / 完成态）、统一时间线视图（日程与定时任务同轴展示 + 待排任务池）
- **桌面托盘与后台**：关闭窗口可最小化到托盘（默认开启），左键托盘恢复关闭前页面；右键菜单支持打开软件 / 软件设置 / 同步设置 / 退出软件；支持开机启动与 Windows 后台同步服务（计划任务，无需打开主界面即可定时同步）
- **同步策略**：实时同步（增删改成功 300ms 防抖立即推送）或定时同步（可配置 1–1440 分钟间隔）；应用隐藏到托盘/后台运行时同样生效
- **首次同步去重**：日程/任务除 UUID 外增加标题+时间+提醒等内容指纹（SHA-256），首次同步与跨 UID 场景按「最新更新时间优先」合并，避免重复创建；联系人按姓名、电话、邮箱综合特征去重并保留较新记录
- **手机系统通讯录双向同步**：Android ContactsContract / iOS Contacts 拉取系统联系人入库并经 CardDAV 同步；软件联系人写回系统通讯录，通过 native_id 与同步哈希避免重复与回声
- **侧栏日历滚动与清单过滤**：左侧「我的日历」支持大量清单滚动展示；取消勾选（禁用）清单后，日历/日程/任务/时间线/今日聚焦均隐藏该清单内容
- **三套主题 × 日间/夜间**：澄空 ClearSky、暖纸 WarmPaper、星屿 Nebula，支持跟随系统并即时切换
- **多端自适应**：手机（<600dp）单栏 + 底部导航；PAD（600–1100dp）图标导航 + 双栏；桌面（≥1100dp）侧栏 + 主区 + 今日聚焦
- **统一 SQLite 存储**：业务数据与配置统一存储于 `magic_schedule.db`（WAL、外键、索引），账户密码仅存系统安全存储引用键
- **日历清单完整 CRUD**：新建 / 重命名 / 改色 / 显隐 / 删除；本地 SQLite 立即生效，绑定 CalDAV 后通过 `MKCALENDAR` / `PROPPATCH` / `DELETE` 实时同步到服务端
- **实时同步与最近成功时间**：条目新增、修改、完成、删除立即落库并防抖实时推送 CalDAV；服务端删除检测、冲突副本保护；同步中心 / 侧栏 / 顶栏 / 清单管理 / 联系人页展示最近一次成功同步时间
- **联系人模块**：姓名、昵称、电话、邮箱、公司、职位、地址、备注、生日、多个事件/纪念日；支持只记月日（不含年份）
- **群晖 CardDAV 同步**：vCard 3.0 写出、3.0 / 4.0 读取，群晖 Contacts 双向同步，远端删除与冲突副本保护
- **生日与事件同步到日程**：每个联系人独立开关；开启后在「生日与纪念日」专用日历生成每年全天重复事件（2 月 29 日平年落到 3 月 1 日）；关闭或删除联系人即移除生成事件
- **WebDAV / CalDAV 同步**：重点适配 Synology Calendar（CalDAV，端口 5000/5001，不支持 QuickConnect），支持 ETag 增量与冲突副本保护
- **系统原生日历双向同步**：Android `CalendarContract`、iOS/macOS `EventKit`、Windows `WinRT AppointmentStore`
- **通知与后台**：定时通知、锁屏高优先级/私密通知、后台周期同步（WorkManager / BGTaskScheduler / 桌面常驻）

## 下载

前往 [Releases](https://github.com/shileiye/SQTaks/releases) 下载：

| 平台 | 产物 | 说明 |
|---|---|---|
| Windows x64 | `SQTaks-v0.0.4-windows-x64.zip` | 解压后运行 `SQTaks.exe` |
| Android | `SQTaks-v0.0.4-android.apk` | 通用 APK，debug 签名仅供测试 |

## 本地开发

环境要求：Flutter 3.50.4（Dart 3.14.4）

```bash
flutter pub get
flutter analyze
flutter test
flutter run -d windows   # 或 chrome / android 设备
```

Android 构建需 JDK 17 与 Android SDK；iOS / macOS 需 Xcode。

## 自动化流水线

`.github/workflows/release.yml`：

1. **Analyze & Test**：静态分析与 49 项单元 / 组件 / 实时同步 / 去重测试（默认跳过真实服务器联调，可通过环境变量开启）
2. **Build Windows Desktop**：`windows-latest` 上 `flutter build windows --release` 并打包为 zip
3. **Build Android APK**：`ubuntu-latest` + JDK 17 + Android SDK 构建通用 APK
4. **Publish GitHub Release**：推送 `v*` 标签时自动创建 Release 并附加 Windows / Android 产物

发布新版本：

```bash
git tag v0.0.4
git push origin v0.0.4
```

## 项目结构

```
lib/
├── core/          # 数据库、模型、主题、同步引擎、通知、平台桥接、Provider
├── features/      # calendar / contacts / calendars / agenda / tasks / timeline / editor / sync_center / settings
├── shared/        # 自适应脚手架、通用组件
└── main.dart
android/ ios/ macos/ windows/   # 各端工程与原生日历桥接
docs/                           # 产品规划、UI 设计规范、阶段交付汇总
test/                           # 单元与 Widget 测试
```

## 文档

- [产品与技术规划](docs/01-产品与技术规划-v0.0.1.md)
- [UI 设计与组件规范](docs/02-UI设计与组件规范.md)
- [阶段交付汇总 v0.0.1](docs/03-阶段交付汇总-v0.0.1.md)
- [联系人模块需求调研结论 v0.0.3](docs/04-联系人模块需求调研结论-v0.0.3.md)
- [联系人 UI 设计与组件规范 v0.0.3](docs/05-联系人UI设计与组件规范-v0.0.3.md)
- [v0.0.4 需求与改进方案](docs/06-v0.0.4需求与改进方案.md)
- [v0.0.4 界面与交互设计规范](docs/07-v0.0.4界面与交互设计规范.md)
- Ardot 设计稿：https://ardot.tencent.com/file/761455064779831

## 许可证

[Apache-2.0](LICENSE)
