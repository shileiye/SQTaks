package com.magicschedule.magic_schedule

import android.Manifest
import android.content.ContentValues
import android.content.pm.PackageManager
import android.provider.CalendarContract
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

    companion object {
        const val CHANNEL = "com.magicschedule/native_calendar"
        const val REQ_CALENDAR = 9127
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
        }
    }

    private fun hasPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED &&
        ContextCompat.checkSelfPermission(activity, Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED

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
            else -> result.notImplemented()
        }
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
