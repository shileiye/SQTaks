# SQTaks（v0.3.8）

**系统通讯录 / 日程与远程 DAV 的中介同步工具** — Flutter 构建，支持 Android 与 Windows。

应用本身不提供独立的通讯录与日程业务：远程日程、任务、通讯录经本应用同步到系统，本地 SQLite 仅作为缓存与对账索引；配置完成后即便不打开应用，也能在后台自动监听本地与远端变动并双向同步。v0.3.0 起恢复 V1 的内容管理（通讯录 / 日历 / 日程 / 任务 / 时间线的增删改查）与分类同步开关，但每一次写入都经三方同步总线传播，不引入独立的本地数据。v0.3.1 将联系人镜像拆分到独立系统账号「神奇通讯录」（日历仍用「神奇日程」），并修复退出应用后误删远程联系人的问题；v0.3.2 修复小米通讯录「分账号显示」看不到「神奇通讯录」的问题，并恢复「导入其他账号联系人」；v0.3.3 将其他账号联系人改为按系统分账号缓存（不推远程、不镜像「神奇通讯录」），支持应用内增删改查写回系统原账号，以及显式「复制到远程通讯录」；v0.3.4 移除遗留占位通讯录，并只允许缓存有真实系统/远程来源的内容、自动清理历史脏数据；v0.3.5 恢复 v0.3.1 由系统通讯录自动维护「神奇通讯录」账号可见性的行为（回退 v0.3.2–v0.3.4 的主动 Settings/分组改写），修复重启后持续同步循环与扫码相机黑屏；v0.3.6 让「神奇通讯录」联系人可在系统通讯录中增删改并与缓存/远端双向同步，且推送到小米分账号的联系人排除仅属于已禁用远程通讯录的联系人；v0.3.7 恢复设置页「联系人字段类型映射管理」，修复远程 QQ 同步到系统通讯录被读回为 Skype 的原生列映射问题，并统一 vCard / 应用 / Android 系统通讯录的类型映射；v0.3.8 按通讯录中继模型改造日程与任务同步，以三端内容哈希驱动避免回声循环，新增系统日历 `DELETED=1` 删除标记与批量熔断、默认远程日历落点与系统桶收养、WebDAV 单文件整体合并与墓碑安全清理。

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
- **内容增删改查（v0.3.0 恢复）**：内容页分段承载联系人 / 日历（日周月年）/ 日程 / 任务 / 时间线；所有写入必须指定同步落点（系统账号 / 系统日历 / CalDAV 分类 / CardDAV 通讯录），无落点禁止保存；删除三端同步并二次确认；待裁决冲突条目编辑被拦截并跳转差异审阅。
- **分类同步开关（v0.3.0 恢复）**：远程通讯录与日程/任务分类可逐项启停；停用后清系统镜像、缓存保留且隐藏，不拉取不推送不删除远端；重新启用自动恢复。
- **远端集合 CRUD 与生日派生（v0.3.0 恢复）**：CalDAV 集合新建 / 改名改色 / 删除；联系人「生日同步到日程」派生到专用分类「生日与纪念日」（需绑定 CalDAV 远程集合）。
- **无日期任务**：允许保存但仅存缓存并标记未同步，补填日期后自动补推系统与远端。
- **神奇通讯录账号（v0.3.1）**：Android 系统联系人镜像落在独立账号「神奇通讯录」（日历仍是「神奇日程」）；系统原生通讯录的增 / 改 / 删同步到对应远程联系人，系统新建联系人写入「默认写入通讯录」（通讯录管理里星标指定）。
- **误删防护（v0.3.1 / v0.3.6）**：通道失败、权限缺失、账号重建、无删除标记的拉取为空/批量缺失超半数仍触发熔断并重建系统镜像；v0.3.6 通过原生 `DELETED=1` 的 `SOURCE_ID` 标记识别真实删除，支持系统侧删光与批量删三端同步。
- **远程服务器二维码（v0.3.1）**：远程账户可展示二维码 / 复制加密字符串 / 下载 PNG；添加账户支持导入字符串、Android 扫码、上传二维码图片（沿用 V1 AES-256-GCM 格式）。
- **分账号显示修复（v0.3.2）**：为「神奇通讯录」写入 `ContactsContract.Settings`（`UNGROUPED_VISIBLE=1`、`SHOULD_SYNC=1`）并声明 `CONTACTS_STRUCTURE`（`res/xml/contacts.xml`），小米/原生通讯录的「分账号显示」即可列出并展示该账号；缺失时账号修复与同步自动自愈。
- **系统通讯录分账号缓存（v0.3.3）**：导入其他系统账号联系人时按账号分别建立 `系统通讯录 · <账号名>` 缓存通讯录（本机固定 `sysacc_local`），严格排除「神奇通讯录」与旧「神奇日程」账号，防止循环；这些联系人只缓存在应用内、不镜像「神奇通讯录」、不推远程。
- **系统联系人增删改查与复制（v0.3.3）**：应用内编辑/删除系统缓存联系人写回系统原账号 raw contact，新建时可选择目标系统账号；需要上传到远程时使用「复制到远程通讯录」，生成全新 UID 的独立联系人，原联系人不受影响，两边此后互不联动（是复制不是同步）。
- **分账号显示（v0.3.5 恢复 v0.3.1 行为）**：不再主动改写 `Settings` / `Groups` / `CONTACTS_STRUCTURE`（实测 v0.3.2–v0.3.4 的主动写入会让 MIUI 分账号显示反而消失）；由系统通讯录在首次写入镜像联系人时自动维护账号设置，并在「神奇通讯录」账号首次创建时触发一次系统同步，使其延迟出现在分账号显示中。
- **重启后持续同步修复（v0.3.5）**：前台与常驻服务不再重复监听同一组 ContentObserver；自写触发的 SyncAdapter 回调不再记 pending；同步中及完成后 5 秒内的回声忽略，`_sysAgain` 重入限制 1 次，后台 `requestSync` 节流 5 秒。
- **扫码相机修复（v0.3.5）**：新增相机权限原生通道，扫码页先检查权限再启动预览，提供权限引导、错误详情、重试与手动粘贴同步码兜底。
- **移除遗留占位通讯录（v0.3.4）**：通讯录清单不再出现 `local_default`「本地通讯录」与 `system_default`「系统通讯录」，仅保留 CardDAV 远程通讯录、`sysacc_*` 系统分账号缓存与用户自建本地清单（schema v13 迁移）。
- **缓存来源对账与清理（v0.3.4）**：本地 SQLite 只保留系统账号或远程服务器上有真实内容支撑的缓存；未授权系统通讯录且未添加任何远程服务器时缓存为空，启动时自动清理历史脏数据，缓存检索页提供来源说明与手动清理入口。
- **神奇通讯录可编辑双向同步（v0.3.6）**：恢复 `res/xml/contacts.xml` 的 `<EditSchema>` 与 `CONTACTS_STRUCTURE` 声明（不恢复 Settings/Groups 主动写入），显式写 `RAW_CONTACT_IS_READ_ONLY=0`；系统侧新建/编辑/删除（含删光与批量删）同步到缓存与远端 CardDAV，远端增删改同步回缓存与系统通讯录。
- **分账号数量排除禁用通讯录（v0.3.6）**：仅属于已禁用远程通讯录（无任何启用通讯录归属）的联系人不再推送到「神奇通讯录」，小米联系人分账号显示的数量同步排除。
- **字段类型映射管理（v0.3.7 恢复）**：设置页 → 联系人 →「管理映射」，可增删改 / 恢复默认；`home → 住宅`、`blog → 博客`、`qq → QQ` 等显示映射仅影响下拉选项与联系人详情，不改变 vCard / 系统通讯录存储的原始值。
- **系统通讯录类型映射统一（v0.3.7）**：修复原生 `ContactFields.read` 把 `Im.TYPE`(DATA2) 误当协议列导致 QQ 读回为 Skype 的缺陷，改为读取 `DATA5`(PROTOCOL)/`DATA6`(CUSTOM_PROTOCOL)；统一社交协议名大小写与别名（AIM/MSN/Yahoo/Google Talk/ICQ/Jabber/LINE/微信/钉钉/飞书等），未知协议用 `PROTOCOL_CUSTOM` 原样保留；同步哈希归一 X-QQ / IMPP 表示差异；同时修复地址七段（含 DATA10 国家）与组织职位/部门的原生列映射。
- **日程任务中继投影与防循环（v0.3.8）**：抽出 `CalendarRelayCodec` 统一「缓存 ↔ 系统日历」投影与三端一致内容哈希，仅 VTODO 任务加 `sqtaks_task_` 前缀并支持 `status`/`priority` 往返还原；系统账号与桌面原生日历同步改为按 `lastHash/localHash/nativeHash` 三方比对，仅内容真正变化才推送，消除自写回声循环；`syncOne()` 远端拉取后补齐回写系统。
- **日程删除熔断（v0.3.8）**：Android 原生 `pullDeletedEventUids` 读取系统日历 `DELETED=1` 标记，区分真实删光/批量删与账号重建/Provider 异常空结果；批量缺失或空结果无标记时熔断并重新推回系统，避免误删缓存与远端。
- **默认远程落点与系统桶收养（v0.3.8）**：新增 `defaultRemoteCalendar`，编辑器新建日程/任务直接优先默认远程 CalDAV 分类；`adoptSystemBucketItems()` 将遗留 `local_work`/`tasks_work` 条目归入默认远程日历，消除系统/本地孤岛。
- **WebDAV 单文件整体合并与墓碑清理（v0.3.8）**：改为「整体读取 → 三端合并 → 内容哈希比较 → 整体写回」，不再抹掉共享 `.ics` 中其它日程并传播远端删除；`purgeDeletedItems()` 仅在删除传播完成后清理已删墓碑，避免复活。

## 界面

- **同步控制台**：同步状态、系统↔缓存↔远端通道、免打开后台开关、分类同步卡片（日程分类 / 任务分类 / 远程通讯录）、同步来源（远程账户支持二维码）与待裁决入口
- **内容**（v0.3.0 新增）：联系人 / 日历 / 日程 / 任务 / 时间线五个分段，含新建、编辑、删除、分类与通讯录管理
- **差异审阅**：逐条比对与裁决、批量应用
- **缓存检索**：只读查看缓存中的日程、任务与联系人
- **后台与设置**：同步开关/间隔、桌面托盘与开机启动、差异提醒、主题、在线更新

设计规范：`docs/24-v0.3.0功能恢复设计规范.md`、`docs/25-v0.3.1-误删修复与神奇通讯录.md`、`docs/26-v0.3.2-分账号显示与其他账号联系人导入.md`、`docs/27-v0.3.3-系统通讯录分账号缓存与复制语义.md`、`docs/28-v0.3.4-分账号显示与缓存清理.md`、`docs/29-v0.3.5-分账号显示回退、同步循环与扫码修复.md`、`docs/30-v0.3.6-神奇通讯录可编辑与双向同步.md`、`docs/31-v0.3.7-字段类型映射恢复与系统通讯录协议统一.md`、`docs/32-v0.3.8-日程任务中继与防循环同步.md`　Ardot 设计稿（v0.2.0 控制台）：https://ardot.tencent.com/file/763385090322270

## 下载

前往 [Releases](https://github.com/shileiye/SQTaks/releases) 下载：

| 平台 | 产物 | 说明 |
|---|---|---|
| Windows x64 | `SQTaks-v0.3.8-windows-x64.zip` | 解压后运行 `SQTaks.exe` |
| Android | `SQTaks-v0.3.8-android.apk` | 通用 APK，侧载安装 |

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

1. **Analyze & Test**：静态分析与 174 项单元 / Widget / 同步测试
2. **Build Windows Desktop**：`windows-latest` 上 `flutter build windows --release` 并打包 zip
3. **Build Android APK**：`ubuntu-latest` + JDK 17 + Android SDK 构建通用 APK
4. **Publish GitHub Release**：推送 `v*` 标签时自动创建 Release 并附带 Windows / Android 产物与 `SHA256SUMS.txt`

发布新版本：

```bash
git tag v0.3.8
git push origin v0.3.8
```

## 项目结构

```
lib/
├── core/          # 数据库（缓存/冲突队列）、模型、主题、同步引擎与差异裁决、后台调度、平台桥接、Provider、二维码工具
├── features/      # console / content（内容页五分段）/ contacts / calendar / calendars / agenda / tasks / timeline / editor / sync_center（系统账号诊断、服务器二维码）/ settings
├── shared/        # 自适应脚手架、通用与状态组件
└── main.dart      # 常规入口 + --background-sync 无界面入口 + backgroundSyncMain
android/ ios/ macos/ windows/   # 各端工程与原生桥接（Android SyncAdapter + 常驻服务 + 神奇日程/神奇通讯录账号）
docs/                           # 历史产品规划、UI 规范与阶段交付记录（24 为 v0.3.0，25 为 v0.3.1，26 为 v0.3.2，27 为 v0.3.3，28 为 v0.3.4，29 为 v0.3.5，30 为 v0.3.6，31 为 v0.3.7，32 为 v0.3.8）
test/                           # 174 项单元与 Widget 测试
sqtaks-020-refactor-decisions.md # v0.2.0 重构决策记录
```

## 许可证

[Apache-2.0](LICENSE)
