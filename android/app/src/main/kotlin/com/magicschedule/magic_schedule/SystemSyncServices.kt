package com.magicschedule.magic_schedule

import android.accounts.Account
import android.app.Service
import android.content.AbstractThreadedSyncAdapter
import android.content.ContentProviderClient
import android.content.Context
import android.content.Intent
import android.content.SyncResult
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * v0.0.9：无界面同步引擎执行器（参照 DAVx⁵ 由 SyncAdapter 在后台完成同步的思路）。
 * 系统在通讯录/日历变更、网络恢复或周期到达时调度 SyncAdapter；这里启动无界面
 * FlutterEngine 执行 Dart 入口 `backgroundSyncMain`，由统一的三方同步总线完成
 * 「系统 ↔ 本地 ↔ 远端」同步，随后销毁引擎。这样应用未打开时也能自动同步。
 */
object HeadlessSyncRunner {
    private val running = AtomicBoolean(false)
    private const val CHANNEL = "com.magicschedule/background_sync"
    private const val TAG = "SqtaksSync"

    /** 返回是否执行/已由前台引擎接管；超时或异常返回 false（调用方保留 pending 标记）。 */
    fun run(app: Context, timeoutMs: Long = 90_000L): Boolean {
        Log.i(TAG, "run: onChanged=${SystemAccountBridge.onChanged != null} running=${running.get()}")
        // 前台 Flutter 引擎存活：notifyDart 已回调 Dart 侧同步，无需再起无界面引擎
        if (SystemAccountBridge.onChanged != null) {
            Log.i(TAG, "run: handled by foreground engine")
            return true
        }
        if (!running.compareAndSet(false, true)) {
            Log.i(TAG, "run: already running")
            return false
        }
        val latch = CountDownLatch(1)
        var engine: FlutterEngine? = null
        var headlessPlugin: SystemAccountPlugin? = null
        val main = Handler(Looper.getMainLooper())
        try {
            // FlutterLoader.startInitialization 必须在主线程调用（SyncAdapter 回调在线程池线程）
            main.post {
                try {
                    val loader = FlutterInjector.instance().flutterLoader()
                    if (!loader.initialized()) {
                        loader.startInitialization(app)
                    }
                    loader.ensureInitializationCompleteAsync(app, null, main) {
                        try {
                            val eng = FlutterEngine(app)
                            engine = eng
                            // 为无界面引擎注册系统账号通道（不注册前台 ContentObserver，不覆盖 onChanged）
                            try {
                                headlessPlugin = SystemAccountPlugin(app, eng.dartExecutor.binaryMessenger, false).also { it.configure() }
                            } catch (_: Throwable) {
                            }
                            MethodChannel(eng.dartExecutor.binaryMessenger, CHANNEL)
                                .setMethodCallHandler { call, result ->
                                    if (call.method == "done" || call.method == "error") {
                                        result.success(null)
                                        latch.countDown()
                                    } else {
                                        result.notImplemented()
                                    }
                                }
                            eng.dartExecutor.executeDartEntrypoint(
                                DartExecutor.DartEntrypoint(
                                    loader.findAppBundlePath(),
                                    "backgroundSyncMain"
                                )
                            )
                        } catch (t: Throwable) {
                            Log.e(TAG, "engine/dart entrypoint failed", t)
                            latch.countDown()
                        }
                    }
                } catch (t: Throwable) {
                    Log.e(TAG, "ensureInitializationCompleteAsync failed", t)
                    latch.countDown()
                }
            }
            Log.i(TAG, "headless sync engine starting")
            val finished = latch.await(timeoutMs, TimeUnit.MILLISECONDS)
            Log.i(TAG, "headless sync finished=$finished")
            main.post {
                try {
                    headlessPlugin?.dispose()
                } catch (_: Throwable) {
                }
                try {
                    engine?.destroy()
                } catch (_: Throwable) {
                }
            }
            return finished
        } catch (t: Throwable) {
            Log.e(TAG, "headless run failed", t)
            return false
        } finally {
            running.set(false)
        }
    }
}

/**
 * SyncAdapter（参照 DAVx⁵ 的 Contacts/Calendar SyncAdapter 服务）：
 * 由系统 SyncManager 周期/数据变更/网络恢复时调度，触发统一三方同步。
 * 前台引擎存活时把变更通知 Dart 侧（ContentObserver 实时链路）；否则由无界面引擎执行完整同步。
 */
open class SystemAreaSyncAdapter(
    context: Context,
    private val area: String
) : AbstractThreadedSyncAdapter(context, true, false) {

    override fun onPerformSync(
        account: Account?,
        extras: Bundle?,
        authority: String?,
        provider: ContentProviderClient?,
        syncResult: SyncResult?
    ) {
        val app = getContext().applicationContext
        SystemAccountBridge.appContext = app
        // 只处理本应用注册的账号（日历账号「神奇日程」或联系人账号「神奇通讯录」）；其它触发忽略
        if (account != null &&
            account.type != SystemAccountBridge.ACCOUNT_TYPE &&
            account.type != SystemAccountBridge.CONTACTS_ACCOUNT_TYPE
        ) return
        try {
            Log.i("SqtaksSync", "SyncAdapter onPerformSync area=$area authority=$authority")
            // 本应用自身写入触发的 SyncAdapter 回调不再通知 Dart / 重复拉起无界面引擎，
            // 避免「推送 → 系统通知 → 同步 → 再推送」自激循环
            if (SystemAccountBridge.isSuppressed()) {
                // v0.3.5：本应用自写触发的 SyncAdapter 回调不再记录 pending，
                // 否则下次启动会 consumePending() 误判为系统侧变更而再同步一轮
                return
            }
            SystemAccountBridge.markSelfWrite()
            // 先记录待同步标记，任何后续失败都能在下一次前台启动补同步
            SystemAccountBridge.recordPending(area)
            SystemAccountBridge.notifyDart(area)
            val handled = HeadlessSyncRunner.run(app)
            SystemAccountBridge.markSelfWrite()
            if (handled) {
                SystemAccountBridge.consumePending(app)
            }
            syncResult?.stats?.let { it.numUpdates = it.numUpdates + 1 }
        } catch (t: Throwable) {
            Log.e("SqtaksSync", "onPerformSync failed", t)
        }
    }
}

class SystemContactsSyncService : Service() {
    private val adapter: SystemAreaSyncAdapter by lazy {
        SystemAreaSyncAdapter(applicationContext, "contacts")
    }

    override fun onBind(intent: Intent?): IBinder? = adapter.syncAdapterBinder
}

class SystemCalendarSyncService : Service() {
    private val adapter: SystemAreaSyncAdapter by lazy {
        SystemAreaSyncAdapter(applicationContext, "calendar")
    }

    override fun onBind(intent: Intent?): IBinder? = adapter.syncAdapterBinder
}
