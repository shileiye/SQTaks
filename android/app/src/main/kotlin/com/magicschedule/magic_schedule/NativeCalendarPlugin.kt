package com.magicschedule.magic_schedule

import android.Manifest
import android.content.ContentValues
import android.content.pm.PackageManager
import android.provider.CalendarContract
import android.provider.ContactsContract
import android.provider.ContactsContract.CommonDataKinds.Email
import android.provider.ContactsContract.CommonDataKinds.Event
import android.provider.ContactsContract.CommonDataKinds.Note
import android.provider.ContactsContract.CommonDataKinds.Organization
import android.provider.ContactsContract.CommonDataKinds.Phone
import android.provider.ContactsContract.CommonDataKinds.StructuredName
import android.provider.ContactsContract.RawContacts
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/** Android CalendarContract 双向同步桥接，协议与 Dart NativeCalendarBridge 一致。 */
class NativeCalendarPlugin(private val activity: FlutterActivity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private var pendingPermission: MethodChannel.Result? = null
    private var pendingContactsPermission: MethodChannel.Result? = null

    companion object {
        const val CHANNEL = "com.magicschedule/native_calendar"
        const val REQ_CALENDAR = 9127
        const val REQ_CONTACTS = 9128
        private const val UID_PREFIX = "android_cal_"
        private const val PROJECTION_ID = CalendarContract.Events._ID
        private val EVENT_FIELDS = arrayOf(
            CalendarContract.Events._ID,
            CalendarContract.Events.TITLE,
            CalendarContract.Events.DTSTART,
            CalendarContract.Events.DTEND,
            CalendarContract.Events.DESCRIPTION,
            CalendarContract.Events.EVENT_LOCATION,
            CalendarContract.Events.CALENDAR_ID,
            CalendarContract.Events.EVENT_TIMEZONE
        )
    }

    fun configure() {
        channel.setMethodCallHandler { call, result -> handle(call, result) }
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode == REQ_CALENDAR) {
            pendingPermission?.success(grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED)
            pendingPermission = null
        } else if (requestCode == REQ_CONTACTS) {
            val granted = grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            pendingContactsPermission?.success(granted)
            pendingContactsPermission = null
        }
    }

    private fun hasPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED &&
        ContextCompat.checkSelfPermission(activity, Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED

    private fun hasContactsPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED &&
        ContextCompat.checkSelfPermission(activity, Manifest.permission.WRITE_CONTACTS) == PackageManager.PERMISSION_GRANTED

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "requestPermission" -> {
                if (hasPermission()) {
                    result.success(true)
                } else {
                    pendingPermission = result
                    ActivityCompat.requestPermissions(
                        activity,
                        arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR),
                        REQ_CALENDAR
                    )
                }
            }
            "fetchEvents" -> {
                if (!hasPermission()) return result.error("PERMISSION", "Calendar permission denied", null)
                val from = (call.argument<Long>("from") ?: 0L)
                val to = (call.argument<Long>("to") ?: 0L)
                result.success(queryEvents(from, to))
            }
            "upsertEvent" -> {
                if (!hasPermission()) return result.error("PERMISSION", "Calendar permission denied", null)
                val uid = call.argument<String>("uid") ?: ""
                val ics = call.argument<String>("ics") ?: ""
                result.success(upsert(uid, ics))
            }
            "deleteEvent" -> {
                if (!hasPermission()) return result.error("PERMISSION", "Calendar permission denied", null)
                val uid = call.argument<String>("uid") ?: ""
                val id = uid.removePrefix(UID_PREFIX).toLongOrNull() ?: return result.success(false)
                val rows = activity.contentResolver.delete(
                    CalendarContract.Events.CONTENT_URI, "$PROJECTION_ID = ?", arrayOf(id.toString()))
                result.success(rows > 0)
            }
            "requestContactsPermission" -> {
                if (hasContactsPermission()) {
                    result.success(true)
                } else {
                    pendingContactsPermission = result
                    ActivityCompat.requestPermissions(
                        activity,
                        arrayOf(Manifest.permission.READ_CONTACTS, Manifest.permission.WRITE_CONTACTS),
                        REQ_CONTACTS
                    )
                }
            }
            "fetchContacts" -> {
                if (!hasContactsPermission()) return result.error("PERMISSION", "Contacts permission denied", null)
                result.success(fetchContacts())
            }
            "upsertContact" -> {
                if (!hasContactsPermission()) return result.error("PERMISSION", "Contacts permission denied", null)
                @Suppress("UNCHECKED_CAST")
                val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                result.success(upsertContact(args))
            }
            else -> result.notImplemented()
        }
    }

    private fun fetchContacts(): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        val resolver = activity.contentResolver
        val cursor = resolver.query(
            ContactsContract.Contacts.CONTENT_URI,
            arrayOf(
                ContactsContract.Contacts._ID,
                ContactsContract.Contacts.DISPLAY_NAME,
                ContactsContract.Contacts.CONTACT_LAST_UPDATED_TIMESTAMP
            ),
            null, null, ContactsContract.Contacts.DISPLAY_NAME + " ASC"
        ) ?: return out
        cursor.use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                val displayName = c.getString(1) ?: ""
                val updatedAt = if (!c.isNull(2)) c.getLong(2) else null
                val phones = ArrayList<Map<String, Any?>>()
                val emails = ArrayList<Map<String, Any?>>()
                var given = ""
                var family = ""
                var company = ""
                var title = ""
                var note = ""
                var birthday: String? = null
                val data = resolver.query(
                    ContactsContract.Data.CONTENT_URI,
                    arrayOf(
                        ContactsContract.Data.MIMETYPE,
                        ContactsContract.Data.DATA1,
                        ContactsContract.Data.DATA2,
                        ContactsContract.Data.DATA3
                    ),
                    ContactsContract.Data.CONTACT_ID + " = ?", arrayOf(id.toString()), null
                )
                data?.use { d ->
                    while (d.moveToNext()) {
                        val mime = d.getString(0) ?: continue
                        val data1 = d.getString(1) ?: ""
                        val data2 = d.getString(2) ?: ""
                        val data3 = d.getString(3) ?: ""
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
                                if (data1.isNotEmpty()) company = data1
                                if (data3.isNotEmpty()) title = data3
                            }
                            Note.CONTENT_ITEM_TYPE -> if (data1.isNotEmpty()) note = data1
                            Event.CONTENT_ITEM_TYPE -> {
                                val type = data2.toIntOrNull() ?: 0
                                if (type == Event.TYPE_BIRTHDAY && data1.isNotEmpty()) birthday = normalizeBirthdayForDart(data1)
                            }
                        }
                    }
                }
                val dyn = ContactFields.read(resolver, ContactsContract.Data.CONTACT_ID + " = ?", arrayOf(id.toString()))
                out.add(mapOf(
                    "id" to id.toString(),
                    "displayName" to (displayName.ifEmpty { listOf(family, given).filter { it.isNotEmpty() }.joinToString("") }),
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
                ))
            }
        }
        return out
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

    private fun upsertContact(args: Map<String, Any?>): String? {
        val resolver = activity.contentResolver
        val nativeId = args["nativeId"]?.toString()?.takeIf { it.isNotEmpty() }
        var rawContactId: Long? = null
        var contactId: Long? = null
        val existingContactId = nativeId?.toLongOrNull()
        if (existingContactId != null) {
            contactId = existingContactId
            val rc = resolver.query(
                RawContacts.CONTENT_URI, arrayOf(RawContacts._ID),
                RawContacts.CONTACT_ID + " = ?", arrayOf(existingContactId.toString()), null
            )
            rc?.use { c -> if (c.moveToFirst()) rawContactId = c.getLong(0) }
        }
        if (rawContactId == null) {
            val values = ContentValues().apply {
                put(RawContacts.ACCOUNT_TYPE, null as String?)
                put(RawContacts.ACCOUNT_NAME, null as String?)
            }
            val uri = resolver.insert(RawContacts.CONTENT_URI, values) ?: return null
            rawContactId = uri.lastPathSegment?.toLongOrNull() ?: return null
            val rc = resolver.query(
                RawContacts.CONTENT_URI, arrayOf(RawContacts.CONTACT_ID),
                RawContacts._ID + " = ?", arrayOf(rawContactId.toString()), null
            )
            rc?.use { c -> if (c.moveToFirst()) contactId = c.getLong(0) }
        } else {
            resolver.delete(
                ContactsContract.Data.CONTENT_URI,
                ContactsContract.Data.RAW_CONTACT_ID + " = ?", arrayOf(rawContactId.toString())
            )
        }
        val rid = rawContactId ?: return null
        fun insert(mime: String, block: ContentValues.() -> Unit) {
            val cv = ContentValues()
            cv.put(ContactsContract.Data.RAW_CONTACT_ID, rid)
            cv.put(ContactsContract.Data.MIMETYPE, mime)
            cv.block()
            resolver.insert(ContactsContract.Data.CONTENT_URI, cv)
        }
        val displayName = args["displayName"]?.toString()?.trim() ?: ""
        val givenName = args["givenName"]?.toString()?.trim() ?: ""
        val middleName = args["middleName"]?.toString()?.trim() ?: ""
        val familyName = args["familyName"]?.toString()?.trim() ?: ""
        if (displayName.isNotEmpty() || givenName.isNotEmpty() || middleName.isNotEmpty() || familyName.isNotEmpty()) {
            insert(StructuredName.CONTENT_ITEM_TYPE) {
                put(StructuredName.DISPLAY_NAME, displayName)
                if (givenName.isNotEmpty()) put(StructuredName.GIVEN_NAME, givenName)
                if (middleName.isNotEmpty()) put(StructuredName.MIDDLE_NAME, middleName)
                if (familyName.isNotEmpty()) put(StructuredName.FAMILY_NAME, familyName)
            }
        }
        (args["phones"] as? List<*>)?.forEach { raw ->
            val map = raw as? Map<*, *> ?: return@forEach
            val number = map["value"]?.toString()?.trim() ?: ""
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
        (args["emails"] as? List<*>)?.forEach { raw ->
            val map = raw as? Map<*, *> ?: return@forEach
            val address = map["value"]?.toString()?.trim() ?: ""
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
        val company = args["company"]?.toString()?.trim() ?: ""
        val department = args["department"]?.toString()?.trim() ?: ""
        val title = args["title"]?.toString()?.trim() ?: ""
        if (company.isNotEmpty() || department.isNotEmpty() || title.isNotEmpty()) {
            insert(Organization.CONTENT_ITEM_TYPE) {
                if (company.isNotEmpty()) put(Organization.COMPANY, company)
                if (department.isNotEmpty()) put(Organization.DEPARTMENT, department)
                if (title.isNotEmpty()) put(Organization.TITLE, title)
            }
        }
        ContactFields.write(args) { mime, block -> insert(mime, block) }
        val note = args["note"]?.toString()?.trim() ?: ""
        if (note.isNotEmpty()) {
            insert(Note.CONTENT_ITEM_TYPE) { put(Note.NOTE, note) }
        }
        val birthday = args["birthday"]?.toString()?.trim() ?: ""
        if (birthday.isNotEmpty()) {
            insert(Event.CONTENT_ITEM_TYPE) {
                put(Event.START_DATE, normalizeBirthdayForAndroid(birthday))
                put(Event.TYPE, Event.TYPE_BIRTHDAY)
            }
        }
        return contactId?.toString() ?: rawContactId.toString()
    }

    private fun queryEvents(from: Long, to: Long): String {
        val uri = CalendarContract.Instances.CONTENT_URI.buildUpon()
            .appendPath(from.toString()).appendPath(to.toString()).build()
        val sb = StringBuilder("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//MagicSchedule//Android//ZH\r\n")
        val cursor = activity.contentResolver.query(
            uri,
            arrayOf(
                CalendarContract.Instances.EVENT_ID,
                CalendarContract.Instances.TITLE,
                CalendarContract.Instances.BEGIN,
                CalendarContract.Instances.END,
                CalendarContract.Instances.DESCRIPTION,
                CalendarContract.Instances.EVENT_LOCATION
            ),
            null, null, null
        ) ?: return sb.append("END:VCALENDAR\r\n").toString()
        cursor.use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                val title = c.getString(1) ?: "未命名"
                val begin = c.getLong(2)
                val end = c.getLong(3)
                val desc = c.getString(4) ?: ""
                val loc = c.getString(5) ?: ""
                sb.append("BEGIN:VEVENT\r\n")
                    .append("UID:").append(UID_PREFIX).append(id).append("\r\n")
                    .append("DTSTAMP:").append(stamp(System.currentTimeMillis())).append("\r\n")
                    .append("DTSTART:").append(stamp(begin)).append("\r\n")
                    .append("DTEND:").append(stamp(end)).append("\r\n")
                    .append("SUMMARY:").append(escape(title)).append("\r\n")
                    .append("DESCRIPTION:").append(escape(desc)).append("\r\n")
                    .append("LOCATION:").append(escape(loc)).append("\r\n")
                    .append("END:VEVENT\r\n")
            }
        }
        return sb.append("END:VCALENDAR\r\n").toString()
    }

    private fun upsert(uid: String, ics: String): String {
        val summary = extract(ics, "SUMMARY")
        val start = parseStamp(extract(ics, "DTSTART"))
        val end = parseStamp(extract(ics, "DTEND")) ?: (start + 3600_000L)
        val desc = extract(ics, "DESCRIPTION")
        val loc = extract(ics, "LOCATION")
        val calId = defaultCalendarId() ?: return ""
        val values = ContentValues().apply {
            put(CalendarContract.Events.CALENDAR_ID, calId)
            put(CalendarContract.Events.TITLE, summary)
            put(CalendarContract.Events.DTSTART, start)
            put(CalendarContract.Events.DTEND, end)
            put(CalendarContract.Events.DESCRIPTION, desc)
            put(CalendarContract.Events.EVENT_LOCATION, loc)
            put(CalendarContract.Events.EVENT_TIMEZONE, TimeZone.getDefault().id)
        }
        val existingId = uid.removePrefix(UID_PREFIX).toLongOrNull()
        if (existingId != null) {
            val rows = activity.contentResolver.update(
                CalendarContract.Events.CONTENT_URI, values, "$PROJECTION_ID = ?", arrayOf(existingId.toString()))
            if (rows > 0) return UID_PREFIX + existingId
        }
        val uri = activity.contentResolver.insert(CalendarContract.Events.CONTENT_URI, values) ?: return ""
        return UID_PREFIX + uri.lastPathSegment
    }

    private fun defaultCalendarId(): Long? {
        val cursor = activity.contentResolver.query(
            CalendarContract.Calendars.CONTENT_URI,
            arrayOf(CalendarContract.Calendars._ID, CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL),
            "${CalendarContract.Calendars.VISIBLE} = 1", null, null
        ) ?: return null
        cursor.use { c ->
            if (c.moveToFirst()) return c.getLong(0)
        }
        return null
    }

    private fun extract(ics: String, key: String): String {
        val line = ics.lineSequence().firstOrNull { it.startsWith("$key:") } ?: return ""
        return line.substringAfter(':').replace("\\n", "\n").replace("\\,", ",").replace("\\;", ";")
    }

    private fun stamp(ms: Long): String {
        val sdf = SimpleDateFormat("yyyyMMdd'T'HHmmss'Z'", Locale.US)
        sdf.timeZone = TimeZone.getTimeZone("UTC")
        return sdf.format(Date(ms))
    }

    private fun parseStamp(s: String): Long {
        val clean = s.substringBefore(';').trimEnd('Z')
        if (clean.length == 8) {
            val sdf = SimpleDateFormat("yyyyMMdd", Locale.US)
            sdf.timeZone = TimeZone.getTimeZone("UTC")
            return runCatching { sdf.parse(clean)?.time ?: 0L }.getOrDefault(0L)
        }
        val sdf = SimpleDateFormat("yyyyMMdd'T'HHmmss", Locale.US)
        sdf.timeZone = TimeZone.getTimeZone("UTC")
        return runCatching { sdf.parse(clean)?.time ?: 0L }.getOrDefault(0L)
    }

    private fun escape(s: String) = s.replace("\\", "\\\\").replace("\n", "\\n").replace(",", "\\,").replace(";", "\\;")
}
