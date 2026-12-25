/// v0.1.0：Provider 兼容导出入口。
/// 模块化拆分后，数据、同步状态、同步控制器与业务动作分别位于独立文件，
/// 既有 import 'core/providers/app_providers.dart' 保持不变。
export 'data_providers.dart';
export 'sync_providers.dart';
export 'sync_controller.dart';
export 'action_providers.dart';
