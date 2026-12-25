package com.magicschedule.magic_schedule

import android.content.Context
import androidx.work.Worker
import androidx.work.WorkerParameters

/**
 * v0.0.9：原生后台周期同步 Worker。
 * 由 WorkManager 按期唤醒，启动无界面 FlutterEngine 执行统一三方同步总线
 * （系统账号 ↔ 本地 SQLite ↔ CalDAV/CardDAV/WebDAV），实现应用未打开时的自动同步。
 */
class SyncPeriodicWorker(appContext: Context, params: WorkerParameters) : Worker(appContext, params) {
    override fun doWork(): Result {
        val app = applicationContext
        SystemAccountBridge.appContext = app
        return try {
            android.util.Log.i("SqtaksSync", "SyncPeriodicWorker doWork")
            if (HeadlessSyncRunner.run(app)) Result.success() else Result.retry()
        } catch (_: Throwable) {
            Result.retry()
        }
    }
}
