package com.magicschedule.magic_schedule

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.database.ContentObserver
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.CalendarContract
import android.provider.ContactsContract

/**
 * v0.2.0：后台常驻服务。
 * 配置完成后即使不打开应用，也持有系统通讯录/日历 ContentObserver 实时监听本地变动，
 * 并立即请求 SyncAdapter 执行「系统 ↔ 本地缓存 ↔ 远端 DAV」三方同步；
 * 远端变动由 WorkManager / SyncAdapter 周期轮询兜底（见 SystemAccountBridge.scheduleBackgroundSync）。
 */
class SqtaksResidentService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var contactsObserver: ContentObserver? = null
    private var calendarObserver: ContentObserver? = null
    private var pendingContacts: Runnable? = null
    private var pendingCalendar: Runnable? = null
    private var lastRequestSyncMs: Long = 0L

    companion object {
        private const val CHANNEL_ID = "sqtaks_resident_sync"
        private const val NOTIFICATION_ID = 20202

        fun start(context: Context) {
            val intent = Intent(context, SqtaksResidentService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, SqtaksResidentService::class.java))
        }

        fun isEnabled(context: Context): Boolean =
            context.getSharedPreferences("sqtaks_resident", Context.MODE_PRIVATE)
                .getBoolean("enabled", false)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        SystemAccountBridge.appContext = applicationContext
        startForegroundNotification()
        registerObservers()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        getSharedPreferences("sqtaks_resident", Context.MODE_PRIVATE)
            .edit().putBoolean("enabled", true).apply()
        return START_STICKY
    }

    override fun onDestroy() {
        try {
            val resolver = applicationContext.contentResolver
            contactsObserver?.let { resolver.unregisterContentObserver(it) }
            calendarObserver?.let { resolver.unregisterContentObserver(it) }
        } catch (_: Throwable) {
        }
        pendingContacts?.let { handler.removeCallbacks(it) }
        pendingCalendar?.let { handler.removeCallbacks(it) }
        contactsObserver = null
        calendarObserver = null
        super.onDestroy()
    }

    private fun startForegroundNotification() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "后台同步服务",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "监听系统通讯录与日历变动并自动双向同步"
                setShowBadge(false)
            }
            nm.createNotificationChannel(channel)
        }
        val notification: Notification = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_account_small)
                .setContentTitle("SQTaks 后台同步中")
                .setContentText("系统通讯录 / 日程 / 任务与远程自动同步")
                .setOngoing(true)
                .build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
                .setSmallIcon(R.drawable.ic_account_small)
                .setContentTitle("SQTaks 后台同步中")
                .setContentText("系统通讯录 / 日程 / 任务与远程自动同步")
                .setOngoing(true)
                .build()
        }
        startForeground(NOTIFICATION_ID, notification)
    }

    private fun registerObservers() {
        try {
            val resolver = applicationContext.contentResolver
            contactsObserver = object : ContentObserver(handler) {
                override fun onChange(selfChange: Boolean) = onLocalChanged("contacts")
            }
            calendarObserver = object : ContentObserver(handler) {
                override fun onChange(selfChange: Boolean) = onLocalChanged("calendar")
            }
            resolver.registerContentObserver(
                ContactsContract.Contacts.CONTENT_URI, true, contactsObserver!!
            )
            resolver.registerContentObserver(
                CalendarContract.Events.CONTENT_URI, true, calendarObserver!!
            )
        } catch (_: Throwable) {
        }
    }

    private fun hasOwnAccount(): Boolean =
        SystemAccountBridge.findAccount(applicationContext) != null ||
            SystemAccountBridge.findContactsAccount(applicationContext) != null

    private fun onLocalChanged(area: String) {
        // v0.3.5：前台引擎已通过 SystemAccountPlugin 注册同一组 ContentObserver，
        // 常驻服务不再重复触发 requestSync，避免「双观察者 → 双同步 → 自写回声」循环。
        if (SystemAccountBridge.onChanged != null) return
        if (SystemAccountBridge.isSuppressed()) return
        if (!hasOwnAccount()) return
        val task = Runnable {
            if (SystemAccountBridge.isSuppressed()) return@Runnable
            if (!hasOwnAccount()) return@Runnable
            // v0.3.5：对 observer 触发的 requestSync 做节流，避免自写回声连续拉起同步
            val now = System.currentTimeMillis()
            if (now - lastRequestSyncMs < 5000L) return@Runnable
            lastRequestSyncMs = now
            SystemAccountBridge.recordPending(area)
            SystemAccountBridge.requestSync(applicationContext)
        }
        if (area == "contacts") {
            pendingContacts?.let { handler.removeCallbacks(it) }
            pendingContacts = task
        } else {
            pendingCalendar?.let { handler.removeCallbacks(it) }
            pendingCalendar = task
        }
        handler.postDelayed(task, 500L)
    }
}
