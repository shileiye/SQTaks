package com.magicschedule.magic_schedule

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** v0.2.0：开机 / 升级后恢复后台常驻同步服务与周期远端轮询。 */
class SqtaksBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED &&
            action != "android.intent.action.QUICKBOOT_POWERON"
        ) return
        try {
            SystemAccountBridge.appContext = context.applicationContext
            if ((SystemAccountBridge.findAccount(context) != null ||
                    SystemAccountBridge.findContactsAccount(context) != null) &&
                SqtaksResidentService.isEnabled(context)
            ) {
                SqtaksResidentService.start(context)
                SystemAccountBridge.scheduleBackgroundSync(context, 15, true)
            }
        } catch (_: Throwable) {
        }
    }
}
