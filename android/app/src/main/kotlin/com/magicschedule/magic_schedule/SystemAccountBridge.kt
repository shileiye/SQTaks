package com.magicschedule.magic_schedule

import android.Manifest
import android.accounts.Account
import android.accounts.AccountManager
import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.CalendarContract
import android.provider.ContactsContract
import android.provider.ContactsContract.CommonDataKinds.Email
import android.provider.ContactsContract.CommonDataKinds.Event
import android.provider.ContactsContract.CommonDataKinds.Note
import android.provider.ContactsContract.CommonDataKinds.Organization
import android.provider.ContactsContract.CommonDataKinds.Phone
import android.provider.ContactsContract.CommonDataKinds.StructuredName
import android.provider.ContactsContract.RawContacts
import androidx.core.content.ContextCompat
import java.security.MessageDigest
import java.util.Calendar
import java.util.TimeZone

/**
 * v0.0.8 系统账号桥接（参照 DAVx⁵ 的账号 + SyncAdapter 模式）：
 * - 账号：ACCOUNT_TYPE = com.magicschedule.magic_schedule.account，显示名「神奇日程」；
 * - 联系人：本应用联系人在系统通讯录中归属「神奇日程」账号的 RawContacts（SOURCE_ID=uid）；
 * - 日历：系统 CalendarProvider 中归属「神奇日程」账号的日历「神奇日程」（Events.SYNC_DATA1=uid）；
 * - 变更通知：ContentObserver / SyncAdapter 变化回调 Dart（Flutter 不在时写入待同步标记，下次启动补同步）。
 */
object SystemAccountBridge {
    const val ACCOUNT_TYPE = "com.magicschedule.magic_schedule.account"
    const val DEFAULT_ACCOUNT_NAME = "神奇日程"
    const val CALENDAR_DISPLAY_NAME = "神奇日程"
    /** v0.3.1：联系人镜像独立账号「神奇通讯录」（与日历账号「神奇日程」分离，MIUI 通讯录账号列表单独展示）。 */
    const val CONTACTS_ACCOUNT_TYPE = "com.magicschedule.magic_schedule.contacts"
    const val CONTACTS_ACCOUNT_NAME = "神奇通讯录"
    private const val BACKGROUND_SYNC_WORK = "sqtaks_periodic_sync"
    private const val NATIVE_EVENT_UID_PREFIX = "sysacc_event_"

    private const val PREFS = "sqtaks_system_account"
    private const val KEY_CALENDAR_ID = "calendar_id"
    private const val KEY_PENDING_CONTACTS = "pending_contacts"
    private const val KEY_PENDING_CALENDAR = "pending_calendar"

    @Volatile
    var appContext: Context? = null

    /** 由 Flutter 插件设置：收到系统侧变化时回调 Dart；为空表示 Flutter 引擎未运行。 */
    @Volatile
    var onChanged: ((String) -> Unit)? = null

    @Volatile
    private var suppressUntil: Long = 0L

    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }

    fun markSelfWrite() {
        suppressUntil = System.currentTimeMillis() + 3000L
    }

    fun isSuppressed(): Boolean = System.currentTimeMillis() < suppressUntil

    /** 通知 Dart 有系统侧变更；引擎不可用时写入待同步标记。 */
    fun notifyDart(area: String) {
        val cb = onChanged
        if (cb != null) {
            mainHandler.post {
                try {
                    cb(area)
                    return@post
                } catch (_: Throwable) {
                }
                recordPending(area)
            }
        } else {
            recordPending(area)
        }
    }

    fun recordPending(area: String) {
        val ctx = appContext ?: return
        val edit = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        if (area == "contacts" || area == "all") edit.putBoolean(KEY_PENDING_CONTACTS, true)
        if (area == "calendar" || area == "all") edit.putBoolean(KEY_PENDING_CALENDAR, true)
        edit.apply()
    }

    fun consumePending(ctx: Context): Boolean {
        val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val any = prefs.getBoolean(KEY_PENDING_CONTACTS, false) || prefs.getBoolean(KEY_PENDING_CALENDAR, false)
        prefs.edit().putBoolean(KEY_PENDING_CONTACTS, false).putBoolean(KEY_PENDING_CALENDAR, false).apply()
        return any
    }

    fun findAccount(ctx: Context): Account? =
        AccountManager.get(ctx).getAccountsByType(ACCOUNT_TYPE).firstOrNull()

    /** v0.3.1：联系人账号「神奇通讯录」。 */
    fun findContactsAccount(ctx: Context): Account? =
        AccountManager.get(ctx).getAccountsByType(CONTACTS_ACCOUNT_TYPE).firstOrNull()

    private fun hasContactsPermission(ctx: Context): Boolean =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED &&
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.WRITE_CONTACTS) == PackageManager.PERMISSION_GRANTED

    private fun hasCalendarPermission(ctx: Context): Boolean =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED &&
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED

    // ---------------- 状态与账号 ----------------

    fun status(ctx: Context): Map<String, Any?> {
        val account = findAccount(ctx)
        val contactsAccount = findContactsAccount(ctx)
        val contactsPermission = hasContactsPermission(ctx)
        val calId = if (account != null) findCalendarId(ctx, account) else null
        val calDisplayName = if (calId != null) calendarDisplayName(ctx, calId) else null
        val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val contactsCount = if (contactsAccount != null && contactsPermission) countContacts(ctx, contactsAccount) else 0
        val eventsCount = if (calId != null && hasCalendarPermission(ctx)) countEvents(ctx, calId) else 0
        val contactsSyncable = contactsAccount != null && ContentResolver.getIsSyncable(contactsAccount, ContactsContract.AUTHORITY) > 0
        val calendarSyncable = account != null && ContentResolver.getIsSyncable(account, CalendarContract.AUTHORITY) > 0
        val autoSync = (contactsAccount != null && ContentResolver.getSyncAutomatically(contactsAccount, ContactsContract.AUTHORITY)) ||
            (account != null && ContentResolver.getSyncAutomatically(account, CalendarContract.AUTHORITY))
        return mapOf<String, Any?>(
            "supported" to true,
            "accountExists" to (account != null),
            "accountName" to (account?.name ?: DEFAULT_ACCOUNT_NAME),
            "accountType" to ACCOUNT_TYPE,
            "contactsAccountExists" to (contactsAccount != null),
            "contactsAccountName" to (contactsAccount?.name ?: CONTACTS_ACCOUNT_NAME),
            "contactsPermission" to contactsPermission,
            "calendarId" to calId,
            "calendarDisplayName" to calDisplayName,
            "contactsCount" to contactsCount,
            "eventsCount" to eventsCount,
            "contactsSyncable" to contactsSyncable,
            "calendarSyncable" to calendarSyncable,
            "autoSync" to autoSync,
            "pendingContacts" to prefs.getBoolean(KEY_PENDING_CONTACTS, false),
            "pendingCalendar" to prefs.getBoolean(KEY_PENDING_CALENDAR, false),
        )
    }

    fun ensureAccount(ctx: Context, accountName: String, periodSeconds: Long = 0L): Map<String, Any?> {
        val am = AccountManager.get(ctx)
        var account = am.getAccountsByType(ACCOUNT_TYPE).firstOrNull()
        if (account == null) {
            val created = Account(accountName.ifBlank { DEFAULT_ACCOUNT_NAME }, ACCOUNT_TYPE)
            try {
                if (am.addAccountExplicitly(created, null, null)) {
                    account = created
                } else {
                    account = am.getAccountsByType(ACCOUNT_TYPE).firstOrNull()
                }
            } catch (_: Throwable) {
                account = am.getAccountsByType(ACCOUNT_TYPE).firstOrNull()
            }
        }
        val acc = account ?: return status(ctx)
        // v0.3.1：联系人镜像使用独立账号「神奇通讯录」
        var contactsAccount = findContactsAccount(ctx)
        var newContactsAccount = false
        if (contactsAccount == null) {
            val createdContacts = Account(CONTACTS_ACCOUNT_NAME, CONTACTS_ACCOUNT_TYPE)
            try {
                if (am.addAccountExplicitly(createdContacts, null, null)) {
                    contactsAccount = createdContacts
                    newContactsAccount = true
                } else {
                    contactsAccount = findContactsAccount(ctx)
                }
            } catch (_: Throwable) {
                contactsAccount = findContactsAccount(ctx)
            }
        }
        try {
            ContentResolver.setIsSyncable(acc, CalendarContract.AUTHORITY, 1)
            ContentResolver.setSyncAutomatically(acc, CalendarContract.AUTHORITY, true)
            // v0.3.1：日历账号不再承载联系人同步（联系人已迁到「神奇通讯录」账号）
            ContentResolver.setIsSyncable(acc, ContactsContract.AUTHORITY, -1)
            val interval = if (periodSeconds > 0L) periodSeconds.coerceAtLeast(900L) else 3600L
            ContentResolver.addPeriodicSync(acc, CalendarContract.AUTHORITY, Bundle(), interval)
        } catch (_: Throwable) {
        }
        if (contactsAccount != null) {
            try {
                ContentResolver.setIsSyncable(contactsAccount, ContactsContract.AUTHORITY, 1)
                ContentResolver.setSyncAutomatically(contactsAccount, ContactsContract.AUTHORITY, true)
                val interval = if (periodSeconds > 0L) periodSeconds.coerceAtLeast(900L) else 3600L
                ContentResolver.addPeriodicSync(contactsAccount, ContactsContract.AUTHORITY, Bundle(), interval)
            } catch (_: Throwable) {
            }
            // v0.3.5：恢复 v0.3.1 的原生账号行为——不主动改写 Settings / Groups，
            // 由 ContactsProvider 在首次写入 raw contact 时自动创建账号设置，
            // 并在账号首次创建时触发一次系统同步，让 MIUI「分账号显示」延迟刷新出该账号。
            if (newContactsAccount) {
                try {
                    ContentResolver.requestSync(contactsAccount, ContactsContract.AUTHORITY, Bundle())
                } catch (_: Throwable) {
                }
            }
        }
        if (hasCalendarPermission(ctx)) {
            ensureCalendar(ctx, acc)?.let { repairCalendar(ctx, acc, it) }
        }
        return status(ctx)
    }

    /** v0.0.9：按应用设置重新下发系统账号的周期同步间隔（秒，下限 900 秒由系统约束兜底）。 */
    fun updatePeriodicSync(ctx: Context, minutes: Int) {
        val seconds = (minutes.coerceAtLeast(15) * 60L).coerceAtLeast(900L)
        try {
            findAccount(ctx)?.let {
                ContentResolver.addPeriodicSync(it, CalendarContract.AUTHORITY, Bundle(), seconds)
            }
            findContactsAccount(ctx)?.let {
                ContentResolver.addPeriodicSync(it, ContactsContract.AUTHORITY, Bundle(), seconds)
            }
        } catch (_: Throwable) {
        }
    }

    /** v0.0.9：读取系统日历显示名，用于界面对账与异常诊断（null 即系统侧显示异常）。 */
    private fun calendarDisplayName(ctx: Context, calendarId: Long): String? {
        return try {
            ctx.contentResolver.query(
                ContentUris.withAppendedId(CalendarContract.Calendars.CONTENT_URI, calendarId),
                arrayOf(CalendarContract.Calendars.CALENDAR_DISPLAY_NAME), null, null, null
            )?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) c.getString(0) else null
            }
        } catch (_: Throwable) {
            null
        }
    }

    /** v0.0.9：修复既有系统日历的名称/可见性/同步开关；旧版本（v0.0.8）安装升级后自愈。 */
    private fun repairCalendar(ctx: Context, account: Account, calId: Long) {
        if (!hasCalendarPermission(ctx)) return
        try {
            var displayName: String? = null
            var name: String? = null
            var owner: String? = null
            var visible = 1
            var syncEvents = 1
            var color = 0
            ctx.contentResolver.query(
                ContentUris.withAppendedId(CalendarContract.Calendars.CONTENT_URI, calId),
                arrayOf(
                    CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
                    CalendarContract.Calendars.NAME,
                    CalendarContract.Calendars.OWNER_ACCOUNT,
                    CalendarContract.Calendars.VISIBLE,
                    CalendarContract.Calendars.SYNC_EVENTS,
                    CalendarContract.Calendars.CALENDAR_COLOR
                ), null, null, null
            )?.use { c ->
                if (c.moveToFirst()) {
                    displayName = if (c.isNull(0)) null else c.getString(0)
                    name = if (c.isNull(1)) null else c.getString(1)
                    owner = if (c.isNull(2)) null else c.getString(2)
                    visible = if (c.isNull(3)) 1 else c.getInt(3)
                    syncEvents = if (c.isNull(4)) 1 else c.getInt(4)
                    color = if (c.isNull(5)) 0 else c.getInt(5)
                }
            }
            val cv = ContentValues()
            val wantedName = CALENDAR_DISPLAY_NAME
            val dn = displayName
            if (dn == null || dn.isBlank() || dn.trim() != wantedName) {
                cv.put(CalendarContract.Calendars.CALENDAR_DISPLAY_NAME, wantedName)
            }
            if (name.isNullOrBlank()) cv.put(CalendarContract.Calendars.NAME, "SQTaks")
            if (owner.isNullOrBlank()) cv.put(CalendarContract.Calendars.OWNER_ACCOUNT, account.name)
            if (visible == 0) cv.put(CalendarContract.Calendars.VISIBLE, 1)
            if (syncEvents == 0) cv.put(CalendarContract.Calendars.SYNC_EVENTS, 1)
            if (color == 0) cv.put(CalendarContract.Calendars.CALENDAR_COLOR, 0xFF2563EB.toInt())
            if (cv.size() > 0) {
                ctx.contentResolver.update(
                    ContentUris.withAppendedId(calendarsSyncUri(account), calId), cv, null, null
                )
            }
        } catch (_: Throwable) {
        }
    }

    fun removeAccount(ctx: Context) {
        val account = findAccount(ctx)
        val contactsAccount = findContactsAccount(ctx)
        if (account == null && contactsAccount == null) return
        markSelfWrite()
        try {
            if (hasContactsPermission(ctx)) {
                val resolver = ctx.contentResolver
                // v0.3.1：清理联系人账号与旧版日历账号下的联系人镜像
                for (acc in listOfNotNull(contactsAccount, account)) {
                    try {
                        resolver.delete(rawContactsSyncUri(acc), null, null)
                        val ids = ArrayList<Long>()
                        resolver.query(rawContactsSyncUri(acc), arrayOf(RawContacts._ID), null, null, null)?.use { c ->
                            while (c.moveToNext()) ids.add(c.getLong(0))
                        }
                        for (id in ids) {
                            resolver.delete(ContentUris.withAppendedId(rawContactsSyncUri(acc), id), null, null)
                        }
                    } catch (_: Throwable) {
                    }
                }
            }
        } catch (_: Throwable) {
        }
        try {
            if (account != null && hasCalendarPermission(ctx)) {
                val resolver = ctx.contentResolver
                val calId = findCalendarId(ctx, account)
                if (calId != null) {
                    resolver.delete(eventsSyncUri(account), "${CalendarContract.Events.CALENDAR_ID} = ?", arrayOf(calId.toString()))
                    resolver.delete(ContentUris.withAppendedId(calendarsSyncUri(account), calId), null, null)
                }
            }
        } catch (_: Throwable) {
        }
        try {
            if (account != null) AccountManager.get(ctx).removeAccountExplicitly(account)
            if (contactsAccount != null) AccountManager.get(ctx).removeAccountExplicitly(contactsAccount)
        } catch (_: Throwable) {
        }
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }

    fun requestSync(ctx: Context) {
        try {
            val extras = Bundle().apply {
                putBoolean(ContentResolver.SYNC_EXTRAS_MANUAL, true)
                putBoolean(ContentResolver.SYNC_EXTRAS_EXPEDITED, true)
            }
            findContactsAccount(ctx)?.let { ContentResolver.requestSync(it, ContactsContract.AUTHORITY, extras) }
            findAccount(ctx)?.let { ContentResolver.requestSync(it, CalendarContract.AUTHORITY, extras) }
        } catch (_: Throwable) {
        }
    }

    /** v0.0.9：注册系统侧后台周期同步（WorkManager → 无界面引擎 → 三方同步总线）。 */
    fun scheduleBackgroundSync(ctx: Context, minutes: Int, enabled: Boolean) {
        try {
            val wm = androidx.work.WorkManager.getInstance(ctx)
            wm.cancelUniqueWork(BACKGROUND_SYNC_WORK)
            if (!enabled) return
            val interval = minutes.coerceIn(15, 1440).toLong()
            val constraints = androidx.work.Constraints.Builder()
                .setRequiredNetworkType(androidx.work.NetworkType.CONNECTED)
                .build()
            @Suppress("DEPRECATION")
            val request = androidx.work.PeriodicWorkRequest.Builder(
                SyncPeriodicWorker::class.java, interval, java.util.concurrent.TimeUnit.MINUTES
            ).setConstraints(constraints).build()
            wm.enqueueUniquePeriodicWork(
                BACKGROUND_SYNC_WORK,
                androidx.work.ExistingPeriodicWorkPolicy.KEEP,
                request
            )
        } catch (_: Throwable) {
        }
    }

    // ---------------- 系统日历（账号日历） ----------------

    private fun calendarsSyncUri(account: Account): Uri =
        CalendarContract.Calendars.CONTENT_URI.buildUpon()
            .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_NAME, account.name)
            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_TYPE, account.type)
            .build()

    private fun eventsSyncUri(account: Account): Uri =
        CalendarContract.Events.CONTENT_URI.buildUpon()
            .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_NAME, account.name)
            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_TYPE, account.type)
            .build()

    private fun findCalendarId(ctx: Context, account: Account): Long? {
        val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val saved = prefs.getLong(KEY_CALENDAR_ID, -1L)
        if (saved > 0) {
            try {
                ctx.contentResolver.query(
                    ContentUris.withAppendedId(CalendarContract.Calendars.CONTENT_URI, saved),
                    arrayOf(CalendarContract.Calendars._ID), null, null, null
                )?.use { c -> if (c.moveToFirst()) return saved }
            } catch (_: Throwable) {
            }
        }
        if (!hasCalendarPermission(ctx)) return null
        try {
            ctx.contentResolver.query(
                CalendarContract.Calendars.CONTENT_URI,
                arrayOf(CalendarContract.Calendars._ID),
                "${CalendarContract.Calendars.ACCOUNT_NAME} = ? AND ${CalendarContract.Calendars.ACCOUNT_TYPE} = ?",
                arrayOf(account.name, account.type), null
            )?.use { c ->
                if (c.moveToFirst()) {
                    val id = c.getLong(0)
                    prefs.edit().putLong(KEY_CALENDAR_ID, id).apply()
                    return id
                }
            }
        } catch (_: Throwable) {
        }
        return null
    }

    private fun ensureCalendar(ctx: Context, account: Account): Long? {
        findCalendarId(ctx, account)?.let { existing ->
            repairCalendar(ctx, account, existing)
            return existing
        }
        if (!hasCalendarPermission(ctx)) return null
        val values = ContentValues().apply {
            put(CalendarContract.Calendars.ACCOUNT_NAME, account.name)
            put(CalendarContract.Calendars.ACCOUNT_TYPE, account.type)
            put(CalendarContract.Calendars.NAME, "SQTaks")
            put(CalendarContract.Calendars.CALENDAR_DISPLAY_NAME, CALENDAR_DISPLAY_NAME)
            put(CalendarContract.Calendars.CALENDAR_COLOR, 0xFF2563EB.toInt())
            put(CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL, CalendarContract.Calendars.CAL_ACCESS_OWNER)
            put(CalendarContract.Calendars.OWNER_ACCOUNT, account.name)
            put(CalendarContract.Calendars.CALENDAR_TIME_ZONE, TimeZone.getDefault().id)
            put(CalendarContract.Calendars.VISIBLE, 1)
            put(CalendarContract.Calendars.SYNC_EVENTS, 1)
        }
        return try {
            val uri = ctx.contentResolver.insert(calendarsSyncUri(account), values) ?: return null
            val id = ContentUris.parseId(uri)
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putLong(KEY_CALENDAR_ID, id).apply()
            repairCalendar(ctx, account, id)
            id
        } catch (_: Throwable) {
            null
        }
    }

    private fun countEvents(ctx: Context, calendarId: Long): Int {
        return try {
            ctx.contentResolver.query(
                CalendarContract.Events.CONTENT_URI,
                arrayOf(CalendarContract.Events._ID),
                "${CalendarContract.Events.CALENDAR_ID} = ? AND ${CalendarContract.Events.DELETED} = 0",
                arrayOf(calendarId.toString()), null
            )?.use { c -> c.count } ?: 0
        } catch (_: Throwable) {
            0
        }
    }

    // ---------------- 联系人（账号 raw contacts） ----------------

    private fun rawContactsSyncUri(account: Account): Uri =
        ContactsContract.RawContacts.CONTENT_URI.buildUpon()
            .appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true")
            .appendQueryParameter(ContactsContract.RawContacts.ACCOUNT_NAME, account.name)
            .appendQueryParameter(ContactsContract.RawContacts.ACCOUNT_TYPE, account.type)
            .build()

    private fun dataSyncUri(account: Account): Uri =
        ContactsContract.Data.CONTENT_URI.buildUpon()
            .appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true")
            .appendQueryParameter(ContactsContract.RawContacts.ACCOUNT_NAME, account.name)
            .appendQueryParameter(ContactsContract.RawContacts.ACCOUNT_TYPE, account.type)
            .build()

    private fun countContacts(ctx: Context, account: Account): Int {
        return try {
            ctx.contentResolver.query(
                rawContactsSyncUri(account),
                arrayOf(RawContacts._ID),
                "${RawContacts.DELETED} = 0", null, null
            )?.use { c -> c.count } ?: 0
        } catch (_: Throwable) {
            0
        }
    }

    fun pushContacts(ctx: Context, contacts: List<Map<String, Any?>>): Map<String, String> {
        val account = findContactsAccount(ctx) ?: return emptyMap()
        if (!hasContactsPermission(ctx)) return emptyMap()
        // v0.3.5：恢复 v0.3.1 行为，不在每次镜像时改写 Settings / Groups
        markSelfWrite()
        val resolver = ctx.contentResolver
        val out = HashMap<String, String>()

        // v0.3.6：开放「神奇通讯录」联系人的系统增删改权限——显式清除只读标志（含升级后的存量联系人）
        try {
            val rawRo = ContentValues().apply { put(RawContacts.RAW_CONTACT_IS_READ_ONLY, 0) }
            resolver.update(
                rawContactsSyncUri(account), rawRo,
                "${RawContacts.RAW_CONTACT_IS_READ_ONLY} != 0", null
            )
            val dataRo = ContentValues().apply { put(ContactsContract.Data.IS_READ_ONLY, 0) }
            resolver.update(
                dataSyncUri(account), dataRo,
                "${ContactsContract.Data.IS_READ_ONLY} != 0", null
            )
        } catch (_: Throwable) {
        }

        // 现有账号 raw contacts：sourceId -> (rawId, contactId, hash)
        val existing = HashMap<String, Triple<Long, Long, String>>()
        val duplicates = ArrayList<Long>()
        // v0.3.6：系统通讯录中直接新建（尚无 SOURCE_ID）的 raw contact，按 providerId 认领回写
        val orphans = ArrayList<Pair<Long, Long>>()
        try {
            resolver.query(
                rawContactsSyncUri(account),
                arrayOf(RawContacts._ID, RawContacts.CONTACT_ID, RawContacts.SOURCE_ID, RawContacts.SYNC1),
                "${RawContacts.DELETED} = 0", null, null
            )?.use { c ->
                while (c.moveToNext()) {
                    val rawId = c.getLong(0)
                    val contactId = if (c.isNull(1)) -1L else c.getLong(1)
                    val sourceId = c.getString(2) ?: ""
                    val hash = c.getString(3) ?: ""
                    if (sourceId.isNotEmpty()) {
                        if (existing.containsKey(sourceId)) {
                            duplicates.add(rawId)
                        } else {
                            existing[sourceId] = Triple(rawId, contactId, hash)
                        }
                    } else {
                        orphans.add(Pair(rawId, contactId))
                    }
                }
            }
        } catch (_: Throwable) {
        }
        for (rawId in duplicates) {
            try {
                resolver.delete(ContentUris.withAppendedId(rawContactsSyncUri(account), rawId), null, null)
            } catch (_: Throwable) {
            }
        }

        val wanted = HashSet<String>()
        for (c in contacts) {
            val uid = c["uid"]?.toString() ?: continue
            if (uid.isEmpty()) continue
            wanted.add(uid)
            val hash = contactHash(c)
            val prev = existing[uid]
            if (prev != null && prev.third == hash) {
                if (prev.second > 0) out[uid] = prev.second.toString()
                continue
            }
            try {
                var rawId: Long
                var contactId: Long
                if (prev != null) {
                    rawId = prev.first
                    contactId = prev.second
                    resolver.delete(dataSyncUri(account), "${ContactsContract.Data.RAW_CONTACT_ID} = ?", arrayOf(rawId.toString()))
                    val cv = ContentValues().apply {
                        put(RawContacts.SYNC1, hash)
                        put(RawContacts.RAW_CONTACT_IS_READ_ONLY, 0)
                    }
                    resolver.update(ContentUris.withAppendedId(rawContactsSyncUri(account), rawId), cv, null, null)
                } else {
                    // 优先认领系统侧新建的无 SOURCE_ID raw contact（按 providerId 匹配），保留其 rawId 并补写 SOURCE_ID
                    val providerId = c["providerId"]?.toString()?.toLongOrNull()
                        ?: c["nativeId"]?.toString()?.toLongOrNull()
                    val adopted = if (providerId != null) {
                        orphans.firstOrNull { it.second == providerId }
                    } else null
                    if (adopted != null) {
                        orphans.remove(adopted)
                        rawId = adopted.first
                        contactId = adopted.second
                        resolver.delete(dataSyncUri(account), "${ContactsContract.Data.RAW_CONTACT_ID} = ?", arrayOf(rawId.toString()))
                        val cv = ContentValues().apply {
                            put(RawContacts.SOURCE_ID, uid)
                            put(RawContacts.SYNC1, hash)
                            put(RawContacts.RAW_CONTACT_IS_READ_ONLY, 0)
                        }
                        resolver.update(ContentUris.withAppendedId(rawContactsSyncUri(account), rawId), cv, null, null)
                    } else {
                        val values = ContentValues().apply {
                            put(RawContacts.ACCOUNT_NAME, account.name)
                            put(RawContacts.ACCOUNT_TYPE, account.type)
                            put(RawContacts.SOURCE_ID, uid)
                            put(RawContacts.SYNC1, hash)
                            put(RawContacts.RAW_CONTACT_IS_READ_ONLY, 0)
                        }
                        val uri = resolver.insert(rawContactsSyncUri(account), values) ?: continue
                        rawId = ContentUris.parseId(uri)
                        contactId = -1L
                        resolver.query(
                            rawContactsSyncUri(account), arrayOf(RawContacts.CONTACT_ID),
                            "${RawContacts._ID} = ?", arrayOf(rawId.toString()), null
                        )?.use { q -> if (q.moveToFirst()) contactId = q.getLong(0) }
                    }
                }
                insertContactData(resolver, dataSyncUri(account), rawId, c)
                if (contactId > 0) out[uid] = contactId.toString()
            } catch (_: Throwable) {
            }
        }

        // 删除系统侧多余的 raw contact（本地已删除或不再镜像）
        for ((sourceId, prev) in existing) {
            if (!wanted.contains(sourceId)) {
                try {
                    resolver.delete(ContentUris.withAppendedId(rawContactsSyncUri(account), prev.first), null, null)
                } catch (_: Throwable) {
                }
            }
        }
        // 未被认领的无 SOURCE_ID raw contact（无效残留）清理
        for ((rawId, _) in orphans) {
            try {
                resolver.delete(ContentUris.withAppendedId(rawContactsSyncUri(account), rawId), null, null)
            } catch (_: Throwable) {
            }
        }

        // v0.3.1：迁移旧版「神奇日程」账号下的联系人镜像——新账号已写入的联系人，删除其旧 raw contact
        // （仅当本次确有本地联系人可推送时执行，避免本地为空时误删旧镜像）
        if (contacts.isNotEmpty() && out.isNotEmpty()) {
            val legacy = findAccount(ctx)
            if (legacy != null && legacy.type != account.type) {
                try {
                    val legacyUri = rawContactsSyncUri(legacy)
                    val legacyRows = ArrayList<Pair<Long, String>>()
                    resolver.query(
                        legacyUri, arrayOf(RawContacts._ID, RawContacts.SOURCE_ID),
                        "${RawContacts.DELETED} = 0", null, null
                    )?.use { c ->
                        while (c.moveToNext()) {
                            legacyRows.add(Pair(c.getLong(0), c.getString(1) ?: ""))
                        }
                    }
                    for ((rawId, src) in legacyRows) {
                        if (src.isEmpty() || out.containsKey(src)) {
                            try {
                                resolver.delete(ContentUris.withAppendedId(legacyUri, rawId), null, null)
                            } catch (_: Throwable) {
                            }
                        }
                    }
                } catch (_: Throwable) {
                }
            }
        }
        return out
    }

    private fun insertContactData(
        resolver: ContentResolver, dataUri: Uri, rawId: Long, c: Map<String, Any?>
    ) {
        fun insert(mime: String, block: ContentValues.() -> Unit) {
            val cv = ContentValues()
            cv.put(ContactsContract.Data.RAW_CONTACT_ID, rawId)
            cv.put(ContactsContract.Data.MIMETYPE, mime)
            cv.put(ContactsContract.Data.IS_READ_ONLY, 0)
            cv.block()
            try {
                resolver.insert(dataUri, cv)
            } catch (_: Throwable) {
            }
        }
        val displayName = c["displayName"]?.toString()?.trim() ?: ""
        val givenName = c["givenName"]?.toString()?.trim() ?: ""
        val middleName = c["middleName"]?.toString()?.trim() ?: ""
        val familyName = c["familyName"]?.toString()?.trim() ?: ""
        if (displayName.isNotEmpty() || givenName.isNotEmpty() || middleName.isNotEmpty() || familyName.isNotEmpty()) {
            insert(StructuredName.CONTENT_ITEM_TYPE) {
                put(StructuredName.DISPLAY_NAME, displayName)
                if (givenName.isNotEmpty()) put(StructuredName.GIVEN_NAME, givenName)
                if (middleName.isNotEmpty()) put(StructuredName.MIDDLE_NAME, middleName)
                if (familyName.isNotEmpty()) put(StructuredName.FAMILY_NAME, familyName)
            }
        }
        (c["phones"] as? List<*>)?.forEach { raw ->
            val map = raw as? Map<*, *> ?: return@forEach
            val number = map["value"]?.toString()?.trim() ?: return@forEach
            if (number.isEmpty()) return@forEach
            val typeText = map["type"]?.toString() ?: "cell"
            val label = map["label"]?.toString()?.trim() ?: ""
            insert(Phone.CONTENT_ITEM_TYPE) {
                put(Phone.NUMBER, number)
                if (typeText == "custom" || label.isNotEmpty()) {
                    put(Phone.TYPE, Phone.TYPE_CUSTOM)
                    if (label.isNotEmpty()) put(Phone.LABEL, label)
                } else {
                    put(Phone.TYPE, when (typeText) {
                        "work" -> Phone.TYPE_WORK
                        "home" -> Phone.TYPE_HOME
                        else -> Phone.TYPE_MOBILE
                    })
                }
            }
        }
        (c["emails"] as? List<*>)?.forEach { raw ->
            val map = raw as? Map<*, *> ?: return@forEach
            val address = map["value"]?.toString()?.trim() ?: return@forEach
            if (address.isEmpty()) return@forEach
            val typeText = map["type"]?.toString() ?: "home"
            val label = map["label"]?.toString()?.trim() ?: ""
            insert(Email.CONTENT_ITEM_TYPE) {
                put(Email.ADDRESS, address)
                if (typeText == "custom" || label.isNotEmpty()) {
                    put(Email.TYPE, Email.TYPE_CUSTOM)
                    if (label.isNotEmpty()) put(Email.LABEL, label)
                } else {
                    put(Email.TYPE, when (typeText) {
                        "work" -> Email.TYPE_WORK
                        "home" -> Email.TYPE_HOME
                        else -> Email.TYPE_OTHER
                    })
                }
            }
        }
        val company = c["company"]?.toString()?.trim() ?: ""
        val department = c["department"]?.toString()?.trim() ?: ""
        val title = c["title"]?.toString()?.trim() ?: ""
        if (company.isNotEmpty() || department.isNotEmpty() || title.isNotEmpty()) {
            insert(Organization.CONTENT_ITEM_TYPE) {
                if (company.isNotEmpty()) put(Organization.COMPANY, company)
                if (department.isNotEmpty()) put(Organization.DEPARTMENT, department)
                if (title.isNotEmpty()) put(Organization.TITLE, title)
            }
        }
        ContactFields.write(c) { mime, block -> insert(mime, block) }
        val note = c["note"]?.toString()?.trim() ?: ""
        if (note.isNotEmpty()) {
            insert(Note.CONTENT_ITEM_TYPE) { put(Note.NOTE, note) }
        }
        val birthday = c["birthday"]?.toString()?.trim() ?: ""
        if (birthday.isNotEmpty()) {
            insert(Event.CONTENT_ITEM_TYPE) {
                put(Event.START_DATE, normalizeBirthdayForAndroid(birthday))
                put(Event.TYPE, Event.TYPE_BIRTHDAY)
            }
        }
    }

    private fun contactHash(c: Map<String, Any?>): String = ContactFields.hash(c)

    fun pullContacts(ctx: Context, excludeOwnAccount: Boolean): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        if (!hasContactsPermission(ctx)) return out
        val account = findContactsAccount(ctx)
        val resolver = ctx.contentResolver
        if (excludeOwnAccount) {
            // v0.3.3：按系统分账号读取其他账号 raw contacts（严格排除「神奇通讯录」与旧「神奇日程」账号，
            // 避免把本应用远程镜像当作系统缓存导致死循环）。即使聚合联系人同时含本应用账号的 raw contact，
            // 也只取其他账号的那一条 raw contact 及其数据。
            try {
                readOtherAccountContacts(resolver, true, out)
            } catch (_: Throwable) {
                out.clear()
                try {
                    readOtherAccountContacts(resolver, false, out)
                } catch (_: Throwable) {
                }
            }
            return out
        }
        if (account == null) return out
        // 本账号联系人：按 raw contact 读取（SOURCE_ID = 本地 uid）
        try {
            val raws = ArrayList<Triple<Long, Long, String>>()
            resolver.query(
                rawContactsSyncUri(account),
                arrayOf(RawContacts._ID, RawContacts.CONTACT_ID, RawContacts.SOURCE_ID),
                "${RawContacts.DELETED} = 0", null, null
            )?.use { c ->
                while (c.moveToNext()) {
                    val rawId = c.getLong(0)
                    val contactId = if (c.isNull(1)) -1L else c.getLong(1)
                    val sourceId = c.getString(2) ?: ""
                    raws.add(Triple(rawId, contactId, sourceId))
                }
            }
            for (r in raws) {
                val contactId = r.second
                if (contactId <= 0) continue
                val (displayName, updatedAt) = contactDisplayNameAndUpdated(resolver, contactId)
                val payload = readContactPayloadByRaw(resolver, r.first, contactId, displayName, updatedAt)
                payload["sourceId"] = r.third
                payload["providerId"] = contactId.toString()
                out.add(payload)
            }
        } catch (_: Throwable) {
        }
        return out
    }

    /** v0.3.3：其他账号联系人数据源 raw contact 信息（排除本应用两个账号）。 */
    private data class OtherRawInfo(val rawId: Long, val accountName: String, val accountType: String)

    private fun findOtherRawInfo(resolver: ContentResolver, contactId: Long): OtherRawInfo? {
        val ownTypes = setOf(CONTACTS_ACCOUNT_TYPE, ACCOUNT_TYPE)
        try {
            resolver.query(
                ContactsContract.RawContacts.CONTENT_URI,
                arrayOf(RawContacts._ID, RawContacts.ACCOUNT_NAME, RawContacts.ACCOUNT_TYPE),
                "${RawContacts.CONTACT_ID} = ? AND ${RawContacts.DELETED} = 0",
                arrayOf(contactId.toString()), null
            )?.use { c ->
                while (c.moveToNext()) {
                    val type = c.getString(2) ?: ""
                    if (ownTypes.contains(type)) continue
                    return OtherRawInfo(c.getLong(0), c.getString(1) ?: "", type)
                }
            }
        } catch (_: Throwable) {
        }
        return null
    }

    private fun isOwnRawContact(resolver: ContentResolver, rawId: Long): Boolean {
        try {
            resolver.query(
                ContactsContract.RawContacts.CONTENT_URI,
                arrayOf(RawContacts.ACCOUNT_TYPE),
                "${RawContacts._ID} = ?", arrayOf(rawId.toString()), null
            )?.use { c ->
                if (c.moveToNext()) {
                    val type = c.getString(0) ?: ""
                    return type == CONTACTS_ACCOUNT_TYPE || type == ACCOUNT_TYPE
                }
            }
        } catch (_: Throwable) {
        }
        return true
    }

    /** v0.3.2/v0.3.3：读取其他账号联系人；withTimestamp=false 时使用最小投影（ROM 兼容降级）。 */
    private fun readOtherAccountContacts(
        resolver: ContentResolver,
        withTimestamp: Boolean,
        out: MutableList<Map<String, Any?>>
    ) {
        val projection = if (withTimestamp) arrayOf(
            ContactsContract.Contacts._ID,
            ContactsContract.Contacts.DISPLAY_NAME,
            ContactsContract.Contacts.CONTACT_LAST_UPDATED_TIMESTAMP
        ) else arrayOf(
            ContactsContract.Contacts._ID,
            ContactsContract.Contacts.DISPLAY_NAME
        )
        resolver.query(
            ContactsContract.Contacts.CONTENT_URI, projection, null, null, null
        )?.use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                val info = findOtherRawInfo(resolver, id) ?: continue
                val updated = if (withTimestamp && !c.isNull(2)) c.getLong(2) else null
                val payload = readContactPayloadByRaw(resolver, info.rawId, id, c.getString(1) ?: "", updated)
                payload["rawContactId"] = info.rawId.toString()
                payload["accountName"] = info.accountName
                payload["accountType"] = info.accountType
                out.add(payload)
            }
        }
    }

    /**
     * v0.3.3：在指定系统账号（或本机账号）新建联系人，只写系统通讯录，不推送远程。
     * 若指定账号受 ROM 限制无法写入，降级为本机账号并返回实际账号信息。
     */
    fun createSystemContact(
        ctx: Context,
        contact: Map<String, Any?>,
        accountName: String?,
        accountType: String?
    ): Map<String, Any?>? {
        if (!hasContactsPermission(ctx)) return null
        markSelfWrite()
        val resolver = ctx.contentResolver
        val name = accountName?.trim().orEmpty()
        val type = accountType?.trim().orEmpty()
        val local = name.isEmpty() && type.isEmpty()
        var actualName = name
        var actualType = type
        var rawUri: Uri? = null
        if (!local) {
            try {
                val uri = ContactsContract.RawContacts.CONTENT_URI.buildUpon()
                    .appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true")
                    .appendQueryParameter(ContactsContract.RawContacts.ACCOUNT_NAME, name)
                    .appendQueryParameter(ContactsContract.RawContacts.ACCOUNT_TYPE, type)
                    .build()
                val values = ContentValues().apply {
                    put(RawContacts.ACCOUNT_NAME, name)
                    put(RawContacts.ACCOUNT_TYPE, type)
                }
                rawUri = resolver.insert(uri, values)
            } catch (_: Throwable) {
                rawUri = null
            }
        }
        if (rawUri == null) {
            try {
                rawUri = resolver.insert(ContactsContract.RawContacts.CONTENT_URI, ContentValues())
            } catch (_: Throwable) {
                return null
            }
            actualName = ""
            actualType = ""
        }
        val inserted = rawUri ?: return null
        val rawId = ContentUris.parseId(inserted)
        insertContactData(resolver, ContactsContract.Data.CONTENT_URI, rawId, contact)
        var contactId = -1L
        try {
            resolver.query(
                ContactsContract.RawContacts.CONTENT_URI,
                arrayOf(RawContacts.CONTACT_ID),
                "${RawContacts._ID} = ?", arrayOf(rawId.toString()), null
            )?.use { c -> if (c.moveToFirst() && !c.isNull(0)) contactId = c.getLong(0) }
        } catch (_: Throwable) {
        }
        return mapOf(
            "rawContactId" to rawId.toString(),
            "providerId" to contactId.toString(),
            "accountName" to actualName,
            "accountType" to actualType
        )
    }

    /** v0.3.3：按来源 raw contact 更新系统其他账号联系人（禁止修改本应用镜像账号）。 */
    fun updateSystemContact(
        ctx: Context, rawContactId: String, contact: Map<String, Any?>
    ): Boolean {
        if (!hasContactsPermission(ctx)) return false
        val rawId = rawContactId.toLongOrNull() ?: return false
        val resolver = ctx.contentResolver
        if (isOwnRawContact(resolver, rawId)) return false
        markSelfWrite()
        return try {
            resolver.delete(
                ContactsContract.Data.CONTENT_URI,
                "${ContactsContract.Data.RAW_CONTACT_ID} = ?", arrayOf(rawId.toString())
            )
            insertContactData(resolver, ContactsContract.Data.CONTENT_URI, rawId, contact)
            true
        } catch (_: Throwable) {
            false
        }
    }

    /** v0.3.3：按来源 raw contact 删除系统其他账号联系人（禁止删除本应用镜像账号）。 */
    fun deleteSystemContact(ctx: Context, rawContactId: String): Boolean {
        if (!hasContactsPermission(ctx)) return false
        val rawId = rawContactId.toLongOrNull() ?: return false
        val resolver = ctx.contentResolver
        if (isOwnRawContact(resolver, rawId)) return false
        markSelfWrite()
        return try {
            resolver.delete(
                ContentUris.withAppendedId(ContactsContract.RawContacts.CONTENT_URI, rawId),
                null, null
            ) > 0
        } catch (_: Throwable) {
            false
        }
    }

    private fun contactDisplayNameAndUpdated(resolver: ContentResolver, contactId: Long): Pair<String, Long?> {
        var name = ""
        var updated: Long? = null
        try {
            resolver.query(
                ContentUris.withAppendedId(ContactsContract.Contacts.CONTENT_URI, contactId),
                arrayOf(ContactsContract.Contacts.DISPLAY_NAME, ContactsContract.Contacts.CONTACT_LAST_UPDATED_TIMESTAMP),
                null, null, null
            )?.use { c ->
                if (c.moveToFirst()) {
                    name = c.getString(0) ?: ""
                    updated = if (c.isNull(1)) null else c.getLong(1)
                }
            }
        } catch (_: Throwable) {
        }
        return Pair(name, updated)
    }

    private fun readContactPayload(
        resolver: ContentResolver, contactId: Long, displayName: String, updatedAt: Long?
    ): Map<String, Any?> {
        val phones = ArrayList<Map<String, Any?>>()
        val emails = ArrayList<Map<String, Any?>>()
        var given = ""
        var family = ""
        var company = ""
        var title = ""
        var note = ""
        var birthday: String? = null
        try {
            resolver.query(
                ContactsContract.Data.CONTENT_URI,
                arrayOf(
                    ContactsContract.Data.MIMETYPE,
                    ContactsContract.Data.DATA1,
                    ContactsContract.Data.DATA2,
                    ContactsContract.Data.DATA3,
                    ContactsContract.Data.DATA4
                ),
                "${ContactsContract.Data.CONTACT_ID} = ?", arrayOf(contactId.toString()), null
            )?.use { d ->
                while (d.moveToNext()) {
                    val mime = d.getString(0) ?: continue
                    val data1 = d.getString(1) ?: ""
                    val data2 = d.getString(2) ?: ""
                    val data3 = d.getString(3) ?: ""
                    val data4 = d.getString(4) ?: ""
                    when (mime) {
                        Phone.CONTENT_ITEM_TYPE -> if (data1.isNotBlank()) {
                            val pt = data2.toIntOrNull() ?: Phone.TYPE_MOBILE
                            val pType = if (pt == Phone.TYPE_CUSTOM) "custom" else contactTypeLabel(pt, true)
                            phones.add(mapOf(
                                "value" to data1,
                                "type" to pType,
                                "label" to data3.takeIf { it.isNotBlank() },
                            ))
                        }
                        Email.CONTENT_ITEM_TYPE -> if (data1.isNotBlank()) {
                            val et = data2.toIntOrNull() ?: Email.TYPE_HOME
                            val eType = if (et == Email.TYPE_CUSTOM) "custom" else contactTypeLabel(et, false)
                            emails.add(mapOf(
                                "value" to data1,
                                "type" to eType,
                                "label" to data3.takeIf { it.isNotBlank() },
                            ))
                        }
                        StructuredName.CONTENT_ITEM_TYPE -> {
                            if (given.isEmpty()) given = data2
                            if (family.isEmpty()) family = data3
                        }
                        Organization.CONTENT_ITEM_TYPE -> {
                            // v0.3.7：Organization.TITLE = DATA4（DATA3 为 TYPE 列，此前误读导致职位错乱）
                            if (data1.isNotEmpty()) company = data1
                            if (data4.isNotEmpty()) title = data4
                        }
                        Note.CONTENT_ITEM_TYPE -> if (data1.isNotEmpty()) note = data1
                        Event.CONTENT_ITEM_TYPE -> {
                            val type = data2.toIntOrNull() ?: 0
                            if (type == Event.TYPE_BIRTHDAY && data1.isNotEmpty()) birthday = normalizeBirthdayForDart(data1)
                        }
                    }
                }
            }
        } catch (_: Throwable) {
        }
        val dyn = ContactFields.read(resolver, "${ContactsContract.Data.CONTACT_ID} = ?", arrayOf(contactId.toString()))
        return mapOf(
            "sourceId" to "",
            "providerId" to contactId.toString(),
            "displayName" to displayName.ifEmpty { listOf(family, given).filter { it.isNotEmpty() }.joinToString("") },
            "givenName" to given,
            "middleName" to dyn.middleName,
            "familyName" to family,
            "nickname" to dyn.nickname,
            "phones" to phones,
            "emails" to emails,
            "company" to company,
            "department" to dyn.department,
            "title" to title,
            "avatar" to dyn.avatar,
            "extraFields" to dyn.extraFields,
            "note" to note,
            "birthday" to birthday,
            "updatedAt" to updatedAt
        )
    }

    private fun readContactPayloadByRaw(
        resolver: ContentResolver, rawId: Long, contactId: Long, displayName: String, updatedAt: Long?
    ): MutableMap<String, Any?> {
        val phones = ArrayList<Map<String, Any?>>()
        val emails = ArrayList<Map<String, Any?>>()
        var given = ""
        var family = ""
        var company = ""
        var title = ""
        var note = ""
        var birthday: String? = null
        try {
            resolver.query(
                ContactsContract.Data.CONTENT_URI,
                arrayOf(
                    ContactsContract.Data.MIMETYPE,
                    ContactsContract.Data.DATA1,
                    ContactsContract.Data.DATA2,
                    ContactsContract.Data.DATA3,
                    ContactsContract.Data.DATA4
                ),
                "${ContactsContract.Data.RAW_CONTACT_ID} = ?", arrayOf(rawId.toString()), null
            )?.use { d ->
                while (d.moveToNext()) {
                    val mime = d.getString(0) ?: continue
                    val data1 = d.getString(1) ?: ""
                    val data2 = d.getString(2) ?: ""
                    val data3 = d.getString(3) ?: ""
                    val data4 = d.getString(4) ?: ""
                    when (mime) {
                        Phone.CONTENT_ITEM_TYPE -> if (data1.isNotBlank()) {
                            val pt = data2.toIntOrNull() ?: Phone.TYPE_MOBILE
                            val pType = if (pt == Phone.TYPE_CUSTOM) "custom" else contactTypeLabel(pt, true)
                            phones.add(mapOf(
                                "value" to data1,
                                "type" to pType,
                                "label" to data3.takeIf { it.isNotBlank() },
                            ))
                        }
                        Email.CONTENT_ITEM_TYPE -> if (data1.isNotBlank()) {
                            val et = data2.toIntOrNull() ?: Email.TYPE_HOME
                            val eType = if (et == Email.TYPE_CUSTOM) "custom" else contactTypeLabel(et, false)
                            emails.add(mapOf(
                                "value" to data1,
                                "type" to eType,
                                "label" to data3.takeIf { it.isNotBlank() },
                            ))
                        }
                        StructuredName.CONTENT_ITEM_TYPE -> {
                            if (given.isEmpty()) given = data2
                            if (family.isEmpty()) family = data3
                        }
                        Organization.CONTENT_ITEM_TYPE -> {
                            // v0.3.7：Organization.TITLE = DATA4（DATA3 为 TYPE 列，此前误读导致职位错乱）
                            if (data1.isNotEmpty()) company = data1
                            if (data4.isNotEmpty()) title = data4
                        }
                        Note.CONTENT_ITEM_TYPE -> if (data1.isNotEmpty()) note = data1
                        Event.CONTENT_ITEM_TYPE -> {
                            val type = data2.toIntOrNull() ?: 0
                            if (type == Event.TYPE_BIRTHDAY && data1.isNotEmpty()) birthday = normalizeBirthdayForDart(data1)
                        }
                    }
                }
            }
        } catch (_: Throwable) {
        }
        val dyn = ContactFields.read(resolver, "${ContactsContract.Data.RAW_CONTACT_ID} = ?", arrayOf(rawId.toString()))
        return mutableMapOf(
            "sourceId" to "",
            "providerId" to contactId.toString(),
            "displayName" to displayName,
            "givenName" to given,
            "middleName" to dyn.middleName,
            "familyName" to family,
            "nickname" to dyn.nickname,
            "phones" to phones,
            "emails" to emails,
            "company" to company,
            "department" to dyn.department,
            "title" to title,
            "avatar" to dyn.avatar,
            "extraFields" to dyn.extraFields,
            "note" to note,
            "birthday" to birthday,
            "updatedAt" to updatedAt
        )
    }

    /**
     * v0.3.6：读取系统侧已标记删除（DELETED=1）的「神奇通讯录」raw contact 的 SOURCE_ID。
     * 用户在系统通讯录删除联系人时 provider 会置 DELETED=1；该标记用于把真实删除（含删光/批量删）
     * 与读取异常导致的空结果区分开，随后由 ackContacts 清理。
     */
    fun pullDeletedContactSourceIds(ctx: Context): List<String> {
        val out = ArrayList<String>()
        if (!hasContactsPermission(ctx)) return out
        val account = findContactsAccount(ctx) ?: return out
        try {
            ctx.contentResolver.query(
                rawContactsSyncUri(account),
                arrayOf(RawContacts.SOURCE_ID),
                "${RawContacts.DELETED} = 1", null, null
            )?.use { c ->
                while (c.moveToNext()) {
                    val src = c.getString(0) ?: ""
                    if (src.isNotEmpty()) out.add(src)
                }
            }
        } catch (_: Throwable) {
        }
        return out
    }

    fun ackContacts(ctx: Context) {
        val account = findContactsAccount(ctx) ?: return
        if (!hasContactsPermission(ctx)) return
        markSelfWrite()
        val resolver = ctx.contentResolver
        try {
            // 清理系统侧已删除标记（DELETED=1）的 raw contact
            val deletedIds = ArrayList<Long>()
            resolver.query(
                rawContactsSyncUri(account), arrayOf(RawContacts._ID),
                "${RawContacts.DELETED} = 1", null, null
            )?.use { c -> while (c.moveToNext()) deletedIds.add(c.getLong(0)) }
            for (id in deletedIds) {
                resolver.delete(ContentUris.withAppendedId(rawContactsSyncUri(account), id), null, null)
            }
            // 清空 DIRTY 标记
            val cv = ContentValues().apply { put(RawContacts.DIRTY, 0) }
            resolver.update(rawContactsSyncUri(account), cv, "${RawContacts.DIRTY} = 1", null)
        } catch (_: Throwable) {
        }
    }

    private fun contactTypeLabel(type: Int, phone: Boolean): String = when {
        phone && type == Phone.TYPE_WORK -> "work"
        phone && type == Phone.TYPE_HOME -> "home"
        !phone && type == Email.TYPE_WORK -> "work"
        !phone && type == Email.TYPE_HOME -> "home"
        !phone -> "other"
        else -> "cell"
    }

    private fun normalizeBirthdayForDart(raw: String): String {
        val s = raw.trim()
        return when {
            s.startsWith("--") && s.length == 7 -> "--" + s.substring(2).replace("-", "")
            s.length == 10 && s.contains("-") -> s.replace("-", "")
            else -> s.replace("-", "")
        }
    }

    private fun normalizeBirthdayForAndroid(raw: String): String {
        val s = raw.trim()
        return when {
            s.startsWith("--") && s.length == 6 -> "--" + s.substring(2, 4) + "-" + s.substring(4, 6)
            s.length == 8 -> s.substring(0, 4) + "-" + s.substring(4, 6) + "-" + s.substring(6, 8)
            else -> s
        }
    }

    // ---------------- 日历事件 ----------------

    private fun eventHash(
        title: String, description: String, location: String,
        startMs: Long, endMs: Long, allDay: Boolean, rrule: String
    ): String {
        val normTitle = title.trim().lowercase().replace(Regex("\\s+"), " ")
        val raw = listOf(
            normTitle, description.trim(), location.trim(),
            startMs.toString(), endMs.toString(), if (allDay) "1" else "0", rrule.trim().uppercase()
        ).joinToString("|")
        return sha256(raw)
    }

    fun pushEvents(ctx: Context, events: List<Map<String, Any?>>) {
        val account = findAccount(ctx) ?: return
        if (!hasCalendarPermission(ctx)) return
        val calId = ensureCalendar(ctx, account) ?: return
        markSelfWrite()
        val resolver = ctx.contentResolver
        val existing = HashMap<String, Pair<Long, String>>() // uid -> (eventId, hash)
        val byId = HashMap<Long, Pair<String, String>>() // providerId -> (uid, hash)
        try {
            resolver.query(
                eventsSyncUri(account),
                arrayOf(
                    CalendarContract.Events._ID,
                    CalendarContract.Events.SYNC_DATA1,
                    CalendarContract.Events.SYNC_DATA2
                ),
                "${CalendarContract.Events.CALENDAR_ID} = ? AND ${CalendarContract.Events.DELETED} = 0",
                arrayOf(calId.toString()), null
            )?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getLong(0)
                    val uid = c.getString(1) ?: ""
                    val hash = c.getString(2) ?: ""
                    byId[id] = Pair(uid, hash)
                    if (uid.isNotEmpty()) existing[uid] = Pair(id, hash)
                }
            }
        } catch (_: Throwable) {
        }

        val wanted = HashSet<String>()
        for (e in events) {
            val uid = e["uid"]?.toString() ?: continue
            if (uid.isEmpty()) continue
            wanted.add(uid)
            val title = e["title"]?.toString() ?: ""
            val desc = e["description"]?.toString() ?: ""
            val loc = e["location"]?.toString() ?: ""
            val startMs = (e["startMs"] as? Number)?.toLong() ?: continue
            val endMsRaw = (e["endMs"] as? Number)?.toLong() ?: (startMs + 3600000L)
            val endMs = if (endMsRaw <= startMs) startMs + 3600000L else endMsRaw
            val allDay = e["allDay"] == true
            val rrule = e["rrule"]?.toString()?.trim() ?: ""
            val hash = e["hash"]?.toString() ?: eventHash(title, desc, loc, startMs, endMs, allDay, rrule)
            var prev = existing[uid]
            var adoptedId: Long? = null
            // v0.0.9：系统日历直接新建的事件没有 SYNC_DATA1，拉取时本地 uid 派生为 sysacc_event_<providerId>；
            // 推送时认领原事件行（写入 SYNC_DATA1/SYNC_DATA2），避免重复插入同一条事件。
            if (prev == null && uid.startsWith(NATIVE_EVENT_UID_PREFIX)) {
                val pid = uid.removePrefix(NATIVE_EVENT_UID_PREFIX).toLongOrNull()
                val row = if (pid != null) byId[pid] else null
                if (pid != null && row != null && (row.first.isEmpty() || row.first == uid)) {
                    prev = Pair(pid, row.second)
                    adoptedId = pid
                }
            }
            if (prev != null && prev.second == hash) {
                if (adoptedId != null) {
                    try {
                        val cv = ContentValues().apply {
                            put(CalendarContract.Events.SYNC_DATA1, uid)
                            put(CalendarContract.Events.SYNC_DATA2, hash)
                        }
                        resolver.update(
                            ContentUris.withAppendedId(eventsSyncUri(account), adoptedId), cv, null, null
                        )
                    } catch (_: Throwable) {
                    }
                }
                continue
            }
            val values = ContentValues().apply {
                put(CalendarContract.Events.CALENDAR_ID, calId)
                put(CalendarContract.Events.TITLE, title)
                put(CalendarContract.Events.DTSTART, startMs)
                put(CalendarContract.Events.DTEND, endMs)
                put(CalendarContract.Events.ALL_DAY, if (allDay) 1 else 0)
                put(CalendarContract.Events.EVENT_TIMEZONE, if (allDay) "UTC" else TimeZone.getDefault().id)
                put(CalendarContract.Events.DESCRIPTION, desc)
                put(CalendarContract.Events.EVENT_LOCATION, loc)
                put(CalendarContract.Events.DIRTY, 0)
                put(CalendarContract.Events.SYNC_DATA1, uid)
                put(CalendarContract.Events.SYNC_DATA2, hash)
                if (rrule.isEmpty()) putNull(CalendarContract.Events.RRULE) else put(CalendarContract.Events.RRULE, rrule)
            }
            try {
                if (prev != null) {
                    resolver.update(ContentUris.withAppendedId(eventsSyncUri(account), prev.first), values, null, null)
                } else {
                    resolver.insert(eventsSyncUri(account), values)
                }
            } catch (_: Throwable) {
            }
        }

        // 删除本地已删除 / 不再镜像的事件
        for ((uid, prev) in existing) {
            if (!wanted.contains(uid)) {
                try {
                    resolver.delete(ContentUris.withAppendedId(eventsSyncUri(account), prev.first), null, null)
                } catch (_: Throwable) {
                }
            }
        }
    }

    private fun allDayUtcMillis(rawMs: Long): Long {
        if (rawMs % 86400000L == 0L) return rawMs
        val local = Calendar.getInstance(TimeZone.getDefault())
        local.timeInMillis = rawMs
        val utc = Calendar.getInstance(TimeZone.getTimeZone("UTC"))
        utc.clear()
        utc.set(local.get(Calendar.YEAR), local.get(Calendar.MONTH), local.get(Calendar.DAY_OF_MONTH))
        return utc.timeInMillis
    }

    private fun readEvent(
        c: android.database.Cursor, withSync: Boolean
    ): Map<String, Any?> {
        val id = c.getLong(c.getColumnIndexOrThrow(CalendarContract.Events._ID))
        val title = optString(c, CalendarContract.Events.TITLE)
        val desc = optString(c, CalendarContract.Events.DESCRIPTION)
        val loc = optString(c, CalendarContract.Events.EVENT_LOCATION)
        val allDay = optInt(c, CalendarContract.Events.ALL_DAY) == 1
        val rrule = optString(c, CalendarContract.Events.RRULE)
        val startRaw = optLong(c, CalendarContract.Events.DTSTART, null)
        val endRaw = optLong(c, CalendarContract.Events.DTEND, null)
        var startMs: Long? = null
        var endMs: Long? = null
        if (startRaw != null) {
            val s = if (allDay) allDayUtcMillis(startRaw) else startRaw
            val defaultSpan = if (allDay) 86400000L else 3600000L
            val eRaw = if (endRaw != null) (if (allDay) allDayUtcMillis(endRaw) else endRaw) else s + defaultSpan
            val e = if (eRaw <= s) s + defaultSpan else eRaw
            startMs = s
            endMs = e
        }
        val uid = if (withSync) optString(c, CalendarContract.Events.SYNC_DATA1) else ""
        val dirty = optInt(c, CalendarContract.Events.DIRTY) == 1
        return mapOf<String, Any?>(
            "uid" to uid,
            "providerId" to id.toString(),
            "title" to title,
            "description" to desc,
            "location" to loc,
            "rrule" to rrule,
            "startMs" to startMs,
            "endMs" to endMs,
            "allDay" to allDay,
            "dirty" to dirty,
        )
    }

    /**
     * v0.3.8：读取「神奇日程」系统日历中已被系统侧标记删除（DELETED=1）事件的 SYNC_DATA1（uid）。
     * 用户在系统日历删除日程/任务时 provider 会置 DELETED=1（含删光/批量删），
     * 该标记用于把真实删除与账号/日历重建或读取异常导致的空结果区分开，支持安全传播，随后由 ackEvents 清理。
     */
    fun pullDeletedEventUids(ctx: Context): List<String> {
        val out = ArrayList<String>()
        if (!hasCalendarPermission(ctx)) return out
        val account = findAccount(ctx) ?: return out
        val calId = findCalendarId(ctx, account) ?: return out
        try {
            ctx.contentResolver.query(
                eventsSyncUri(account),
                arrayOf(CalendarContract.Events.SYNC_DATA1),
                "${CalendarContract.Events.CALENDAR_ID} = ? AND ${CalendarContract.Events.DELETED} = 1",
                arrayOf(calId.toString()), null
            )?.use { c ->
                while (c.moveToNext()) {
                    val uid = c.getString(0) ?: ""
                    if (uid.isNotEmpty()) out.add(uid)
                }
            }
        } catch (_: Throwable) {
        }
        return out
    }

    fun pullEvents(ctx: Context): List<Map<String, Any?>> {
        val account = findAccount(ctx) ?: return emptyList()
        if (!hasCalendarPermission(ctx)) return emptyList()
        val calId = findCalendarId(ctx, account) ?: return emptyList()
        val out = ArrayList<Map<String, Any?>>()
        try {
            ctx.contentResolver.query(
                eventsSyncUri(account),
                arrayOf(
                    CalendarContract.Events._ID, CalendarContract.Events.TITLE,
                    CalendarContract.Events.DTSTART, CalendarContract.Events.DTEND,
                    CalendarContract.Events.ALL_DAY, CalendarContract.Events.RRULE,
                    CalendarContract.Events.DESCRIPTION, CalendarContract.Events.EVENT_LOCATION,
                    CalendarContract.Events.SYNC_DATA1, CalendarContract.Events.DIRTY
                ),
                "${CalendarContract.Events.CALENDAR_ID} = ? AND ${CalendarContract.Events.DELETED} = 0",
                arrayOf(calId.toString()), null
            )?.use { c ->
                while (c.moveToNext()) out.add(readEvent(c, true))
            }
        } catch (_: Throwable) {
        }
        return out
    }

    fun pullOtherEvents(ctx: Context, fromMs: Long, toMs: Long): List<Map<String, Any?>> {
        if (!hasCalendarPermission(ctx)) return emptyList()
        val out = ArrayList<Map<String, Any?>>()
        val resolver = ctx.contentResolver
        val account = findAccount(ctx)
        val ourCalId = if (account != null) findCalendarId(ctx, account) else null
        val otherCalendars = HashMap<Long, Pair<String, String>>() // id -> (displayName, accountName)
        try {
            resolver.query(
                CalendarContract.Calendars.CONTENT_URI,
                arrayOf(
                    CalendarContract.Calendars._ID,
                    CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
                    CalendarContract.Calendars.ACCOUNT_NAME,
                    CalendarContract.Calendars.ACCOUNT_TYPE,
                    CalendarContract.Calendars.VISIBLE
                ),
                null, null, null
            )?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getLong(0)
                    val name = c.getString(1) ?: ""
                    val accName = c.getString(2) ?: ""
                    val accType = c.getString(3) ?: ""
                    val visible = c.getInt(4)
                    if (visible == 0) continue
                    if (ourCalId != null && id == ourCalId) continue
                    if (accType == ACCOUNT_TYPE) continue
                    val lower = name.lowercase()
                    if (lower.contains("生日") || lower.contains("birthday") || lower.contains("anniversary")) continue
                    otherCalendars[id] = Pair(name, accName)
                }
            }
        } catch (_: Throwable) {
        }
        if (otherCalendars.isEmpty()) return out
        val ids = otherCalendars.keys.joinToString(",")
        val selection = "${CalendarContract.Events.DELETED} = 0 AND ${CalendarContract.Events.CALENDAR_ID} IN ($ids) " +
            "AND (${CalendarContract.Events.RRULE} IS NOT NULL OR (${CalendarContract.Events.DTSTART} >= ? AND ${CalendarContract.Events.DTSTART} <= ?))"
        try {
            resolver.query(
                CalendarContract.Events.CONTENT_URI,
                arrayOf(
                    CalendarContract.Events._ID, CalendarContract.Events.TITLE,
                    CalendarContract.Events.DTSTART, CalendarContract.Events.DTEND,
                    CalendarContract.Events.ALL_DAY, CalendarContract.Events.RRULE,
                    CalendarContract.Events.DESCRIPTION, CalendarContract.Events.EVENT_LOCATION,
                    CalendarContract.Events.CALENDAR_ID
                ),
                selection, arrayOf(fromMs.toString(), toMs.toString()), null
            )?.use { c ->
                while (c.moveToNext()) {
                    val calId = c.getLong(c.getColumnIndexOrThrow(CalendarContract.Events.CALENDAR_ID))
                    val meta = otherCalendars[calId] ?: continue
                    val payload = HashMap<String, Any?>(readEvent(c, false))
                    payload["calendarName"] = meta.first
                    payload["accountName"] = meta.second
                    out.add(payload)
                }
            }
        } catch (_: Throwable) {
        }
        return out
    }

    fun ackEvents(ctx: Context) {
        val account = findAccount(ctx) ?: return
        if (!hasCalendarPermission(ctx)) return
        markSelfWrite()
        val calId = findCalendarId(ctx, account) ?: return
        val resolver = ctx.contentResolver
        try {
            resolver.delete(
                eventsSyncUri(account),
                "${CalendarContract.Events.DELETED} = 1 AND ${CalendarContract.Events.CALENDAR_ID} = ?",
                arrayOf(calId.toString())
            )
            val cv = ContentValues().apply { put(CalendarContract.Events.DIRTY, 0) }
            resolver.update(
                eventsSyncUri(account), cv,
                "${CalendarContract.Events.DIRTY} = 1 AND ${CalendarContract.Events.CALENDAR_ID} = ?",
                arrayOf(calId.toString())
            )
        } catch (_: Throwable) {
        }
    }

    // ---------------- 工具 ----------------

    private fun optString(c: android.database.Cursor, column: String): String {
        val idx = c.getColumnIndex(column)
        if (idx < 0 || c.isNull(idx)) return ""
        return c.getString(idx) ?: ""
    }

    private fun optInt(c: android.database.Cursor, column: String): Int {
        val idx = c.getColumnIndex(column)
        if (idx < 0 || c.isNull(idx)) return 0
        return c.getInt(idx)
    }

    private fun optLong(c: android.database.Cursor, column: String, fallback: Long?): Long? {
        val idx = c.getColumnIndex(column)
        if (idx < 0 || c.isNull(idx)) return fallback
        return c.getLong(idx)
    }

    private fun sha256(raw: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(raw.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }
}
