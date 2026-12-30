package com.magicschedule.magic_schedule

import android.content.Intent
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.CalendarContract
import android.provider.ContactsContract
import android.provider.Settings
import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Flutter 通道：com.magicschedule/system_account。
 * 负责系统账号状态、联系人/日历镜像与拉取、以及 ContentObserver 实时变更回调。
 * 所有 ContentResolver 操作放到单线程执行器，避免阻塞主线程。
 */
class SystemAccountPlugin(
    private val context: Context,
    messenger: BinaryMessenger,
    private val withObservers: Boolean = true
) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor()
    private var contactsObserver: ContentObserver? = null
    private var calendarObserver: ContentObserver? = null
    private var pendingContactsNotify: Runnable? = null
    private var pendingCalendarNotify: Runnable? = null

    companion object {
        const val CHANNEL = "com.magicschedule/system_account"
    }

    fun configure() {
        val app = context.applicationContext
        SystemAccountBridge.appContext = app
        if (withObservers) {
            // 仅前台引擎注册监听与实时回调；无界面同步引擎只提供通道方法，避免干扰 headless 判定
            SystemAccountBridge.onChanged = { area ->
                try {
                    channel.invokeMethod("onSystemDataChanged", mapOf("area" to area))
                } catch (_: Throwable) {
                    SystemAccountBridge.recordPending(area)
                }
            }
            registerObservers()
        }
        channel.setMethodCallHandler { call, result -> handle(call, result) }
    }

    /** v0.0.9：Activity 销毁时清理监听，使 SyncAdapter 能判断前台引擎已不可用并启动无界面同步。 */
    fun dispose() {
        try {
            val resolver = context.applicationContext.contentResolver
            contactsObserver?.let { resolver.unregisterContentObserver(it) }
            calendarObserver?.let { resolver.unregisterContentObserver(it) }
        } catch (_: Throwable) {
        }
        contactsObserver = null
        calendarObserver = null
        pendingContactsNotify?.let { mainHandler.removeCallbacks(it) }
        pendingCalendarNotify?.let { mainHandler.removeCallbacks(it) }
        pendingContactsNotify = null
        pendingCalendarNotify = null
        SystemAccountBridge.onChanged = null
        try {
            executor.shutdownNow()
        } catch (_: Throwable) {
        }
    }

    private fun registerObservers() {
        try {
            val resolver = context.applicationContext.contentResolver
            if (contactsObserver == null) {
                contactsObserver = object : ContentObserver(mainHandler) {
                    override fun onChange(selfChange: Boolean) = onSystemChanged("contacts")
                }
                resolver.registerContentObserver(ContactsContract.Contacts.CONTENT_URI, true, contactsObserver!!)
            }
            if (calendarObserver == null) {
                calendarObserver = object : ContentObserver(mainHandler) {
                    override fun onChange(selfChange: Boolean) = onSystemChanged("calendar")
                }
                resolver.registerContentObserver(CalendarContract.Events.CONTENT_URI, true, calendarObserver!!)
            }
        } catch (_: Throwable) {
        }
    }

    private fun hasOwnAccount(): Boolean =
        SystemAccountBridge.findAccount(context) != null ||
            SystemAccountBridge.findContactsAccount(context) != null

    private fun onSystemChanged(area: String) {
        if (SystemAccountBridge.isSuppressed()) return
        if (!hasOwnAccount()) return
        val runnable = Runnable {
            if (!SystemAccountBridge.isSuppressed() && hasOwnAccount()) {
                SystemAccountBridge.notifyDart(area)
            }
        }
        if (area == "contacts") {
            pendingContactsNotify?.let { mainHandler.removeCallbacks(it) }
            pendingContactsNotify = runnable
        } else {
            pendingCalendarNotify?.let { mainHandler.removeCallbacks(it) }
            pendingCalendarNotify = runnable
        }
        mainHandler.postDelayed(runnable, 500L)
    }

    private fun respond(result: MethodChannel.Result, block: () -> Any?) {
        executor.execute {
            try {
                val value = block()
                mainHandler.post { result.success(value) }
            } catch (e: Throwable) {
                mainHandler.post { result.error("SYSTEM_ACCOUNT", e.message ?: e.toString(), null) }
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun toMapList(raw: Any?): List<Map<String, Any?>> {
        val list = raw as? List<*> ?: return emptyList()
        val out = ArrayList<Map<String, Any?>>()
        for (item in list) {
            val m = item as? Map<*, *> ?: continue
            val converted = HashMap<String, Any?>()
            for ((k, v) in m) converted[k.toString()] = v
            out.add(converted)
        }
        return out
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val ctx = context.applicationContext
        when (call.method) {
            "status" -> respond(result) { SystemAccountBridge.status(ctx) }
            "ensureAccount" -> {
                val name = call.argument<String>("accountName") ?: SystemAccountBridge.DEFAULT_ACCOUNT_NAME
                val periodSeconds = (call.argument<Number>("periodSeconds") ?: 0).toLong()
                respond(result) { SystemAccountBridge.ensureAccount(ctx, name, periodSeconds) }
            }
            "updatePeriodicSync" -> {
                val minutes = (call.argument<Number>("minutes") ?: 15).toInt()
                respond(result) {
                    SystemAccountBridge.updatePeriodicSync(ctx, minutes)
                    null
                }
            }
            "removeAccount" -> respond(result) {
                SystemAccountBridge.removeAccount(ctx)
                null
            }
            "pushContacts" -> {
                val args = call.arguments as? Map<*, *>
                val list = toMapList(args?.get("contacts"))
                respond(result) { SystemAccountBridge.pushContacts(ctx, list) }
            }
            "pullContacts" -> respond(result) { SystemAccountBridge.pullContacts(ctx, false) }
            "pullOtherContacts" -> respond(result) { SystemAccountBridge.pullContacts(ctx, true) }
            "pullDeletedContactSourceIds" -> respond(result) {
                SystemAccountBridge.pullDeletedContactSourceIds(ctx)
            }
            "createSystemContact" -> respond(result) {
                val args = call.arguments as? Map<*, *>
                val payload = (args?.get("contact") as? Map<*, *>)
                    ?.mapKeys { it.key.toString() } ?: emptyMap<String, Any?>()
                SystemAccountBridge.createSystemContact(
                    ctx, payload, args?.get("accountName") as? String, args?.get("accountType") as? String
                )
            }
            "updateSystemContact" -> respond(result) {
                val args = call.arguments as? Map<*, *>
                val payload = (args?.get("contact") as? Map<*, *>)
                    ?.mapKeys { it.key.toString() } ?: emptyMap<String, Any?>()
                SystemAccountBridge.updateSystemContact(
                    ctx, args?.get("rawContactId")?.toString().orEmpty(), payload
                )
            }
            "deleteSystemContact" -> respond(result) {
                val args = call.arguments as? Map<*, *>
                SystemAccountBridge.deleteSystemContact(
                    ctx, args?.get("rawContactId")?.toString().orEmpty()
                )
            }
            "ackContacts" -> respond(result) {
                SystemAccountBridge.ackContacts(ctx)
                null
            }
            "pushEvents" -> {
                val args = call.arguments as? Map<*, *>
                val list = toMapList(args?.get("events"))
                respond(result) {
                    SystemAccountBridge.pushEvents(ctx, list)
                    null
                }
            }
            "pullEvents" -> respond(result) { SystemAccountBridge.pullEvents(ctx) }
            "pullDeletedEventUids" -> respond(result) {
                SystemAccountBridge.pullDeletedEventUids(ctx)
            }
            "pullOtherEvents" -> {
                val args = call.arguments as? Map<*, *>
                val from = (args?.get("from") as? Number)?.toLong() ?: 0L
                val to = (args?.get("to") as? Number)?.toLong() ?: 0L
                respond(result) { SystemAccountBridge.pullOtherEvents(ctx, from, to) }
            }
            "ackEvents" -> respond(result) {
                SystemAccountBridge.ackEvents(ctx)
                null
            }
            "consumePending" -> respond(result) { SystemAccountBridge.consumePending(ctx) }
            "requestSync" -> respond(result) {
                SystemAccountBridge.requestSync(ctx)
                null
            }
            "openAppSettings" -> respond(result) {
                try {
                    val intent = Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:${context.packageName}")
                    ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                    context.startActivity(intent)
                    true
                } catch (_: Throwable) {
                    false
                }
            }
            "scheduleBackgroundSync" -> {
                val args = call.arguments as? Map<*, *>
                val minutes = (args?.get("minutes") as? Number)?.toInt() ?: 15
                val enabled = args?.get("enabled") != false
                respond(result) {
                    SystemAccountBridge.scheduleBackgroundSync(ctx, minutes, enabled)
                    null
                }
            }
            "setResidentEnabled" -> {
                val args = call.arguments as? Map<*, *>
                val enabled = args?.get("enabled") == true
                val minutes = (args?.get("minutes") as? Number)?.toInt() ?: 15
                respond(result) {
                    if (enabled) {
                        SqtaksResidentService.start(ctx)
                        SystemAccountBridge.scheduleBackgroundSync(ctx, minutes, true)
                    } else {
                        SqtaksResidentService.stop(ctx)
                    }
                    null
                }
            }
            else -> result.notImplemented()
        }
    }
}
