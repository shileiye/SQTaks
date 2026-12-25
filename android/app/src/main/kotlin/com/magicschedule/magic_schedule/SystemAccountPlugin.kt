package com.magicschedule.magic_schedule

import android.content.Intent
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.CalendarContract
import android.provider.ContactsContract
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Flutter 通道：com.magicschedule/system_account。
 * 负责系统账号状态、联系人/日历镜像与拉取、以及 ContentObserver 实时变更回调。
 * 所有 ContentResolver 操作放到单线程执行器，避免阻塞主线程。
 */
class SystemAccountPlugin(private val activity: FlutterActivity, messenger: BinaryMessenger) {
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
        val app = activity.applicationContext
        SystemAccountBridge.appContext = app
        SystemAccountBridge.onChanged = { area ->
            try {
                channel.invokeMethod("onSystemDataChanged", mapOf("area" to area))
            } catch (_: Throwable) {
                SystemAccountBridge.recordPending(area)
            }
        }
        registerObservers()
        channel.setMethodCallHandler { call, result -> handle(call, result) }
    }

    private fun registerObservers() {
        try {
            val resolver = activity.applicationContext.contentResolver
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

    private fun onSystemChanged(area: String) {
        if (SystemAccountBridge.isSuppressed()) return
        if (SystemAccountBridge.findAccount(activity) == null) return
        val runnable = Runnable {
            if (!SystemAccountBridge.isSuppressed() && SystemAccountBridge.findAccount(activity) != null) {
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
        val ctx = activity.applicationContext
        when (call.method) {
            "status" -> respond(result) { SystemAccountBridge.status(ctx) }
            "ensureAccount" -> {
                val name = call.argument<String>("accountName") ?: SystemAccountBridge.DEFAULT_ACCOUNT_NAME
                respond(result) { SystemAccountBridge.ensureAccount(ctx, name) }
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
                        Uri.parse("package:${activity.packageName}")
                    ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                    activity.startActivity(intent)
                    true
                } catch (_: Throwable) {
                    false
                }
            }
            else -> result.notImplemented()
        }
    }
}
