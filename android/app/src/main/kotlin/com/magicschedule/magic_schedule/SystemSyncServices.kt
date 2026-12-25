package com.magicschedule.magic_schedule

import android.accounts.Account
import android.app.Service
import android.content.AbstractThreadedSyncAdapter
import android.content.ContentProviderClient
import android.content.Context
import android.content.Intent
import android.content.SyncResult
import android.os.Bundle
import android.os.IBinder

/**
 * SyncAdapter（参照 DAVx⁵ 的 Contacts/Calendar SyncAdapter 服务）：
 * 由系统 SyncManager 周期/手动调度；这里不直接访问网络，而是把「系统侧有变更」通知 Flutter 侧
 * 的统一同步服务（SQLite 为唯一事实源）；Flutter 不在运行时写入待同步标记，下次启动补同步。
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
        // 只处理本应用注册的账号；其它触发忽略
        if (account != null && account.type != SystemAccountBridge.ACCOUNT_TYPE) return
        try {
            SystemAccountBridge.recordPending(area)
            SystemAccountBridge.notifyDart(area)
            syncResult?.stats?.let { it.numUpdates = it.numUpdates + 1 }
        } catch (_: Throwable) {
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
