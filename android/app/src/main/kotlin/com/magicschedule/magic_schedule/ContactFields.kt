package com.magicschedule.magic_schedule

import android.content.ContentResolver
import android.content.ContentValues
import android.provider.ContactsContract
import android.util.Base64
import android.provider.ContactsContract.CommonDataKinds.Event
import android.provider.ContactsContract.CommonDataKinds.Im
import android.provider.ContactsContract.CommonDataKinds.Nickname
import android.provider.ContactsContract.CommonDataKinds.Organization
import android.provider.ContactsContract.CommonDataKinds.Photo
import android.provider.ContactsContract.CommonDataKinds.StructuredName
import android.provider.ContactsContract.CommonDataKinds.StructuredPostal
import android.provider.ContactsContract.CommonDataKinds.Website
import java.security.MessageDigest

data class DynamicContactData(
    val nickname: String = "",
    val department: String = "",
    val middleName: String = "",
    val avatar: String = "",
    val extraFields: List<Map<String, Any?>> = emptyList(),
)

/**
 * v0.1.2：Android ContactsContract 动态联系人字段读写与内容摘要。
 * 覆盖部门、昵称、地址（StructuredPostal）、网址（Website）、社交/IM（Im）、
 * 其它事件（Event）与未知数据类型，保证与 vCard / 本地 SQLite 三方字段对齐。
 */
object ContactFields {
    private val projection = arrayOf(
        ContactsContract.Data.MIMETYPE,
        ContactsContract.Data.DATA1,
        ContactsContract.Data.DATA2,
        ContactsContract.Data.DATA3,
        ContactsContract.Data.DATA4,
        ContactsContract.Data.DATA5,
        ContactsContract.Data.DATA6,
        ContactsContract.Data.DATA7,
        ContactsContract.Data.DATA8,
        ContactsContract.Data.DATA9,
        ContactsContract.Data.DATA10,
        ContactsContract.Data.DATA15,
    )

    fun read(resolver: ContentResolver, selection: String, args: Array<String>): DynamicContactData {
        val extra = ArrayList<Map<String, Any?>>()
        var nickname = ""
        var department = ""
        var middleName = ""
        var avatar = ""
        try {
            resolver.query(ContactsContract.Data.CONTENT_URI, projection, selection, args, null)?.use { d ->
                while (d.moveToNext()) {
                    val mime = d.getString(0) ?: continue
                    val data1 = d.getString(1) ?: ""
                    val data2 = d.getString(2) ?: ""
                    val data3 = d.getString(3) ?: ""
                    val data4 = d.getString(4) ?: ""
                    val data5 = d.getString(5) ?: ""
                    val data6 = d.getString(6) ?: ""
                    val data7 = d.getString(7) ?: ""
                    val data8 = d.getString(8) ?: ""
                    val data9 = d.getString(9) ?: ""
                    val data10 = d.getString(10) ?: ""
                    when (mime) {
                        // v0.3.7：Organization.DEPARTMENT = DATA5（此前误读 DATA4 标题列）
                        Organization.CONTENT_ITEM_TYPE -> if (data5.isNotBlank()) department = data5
                        Nickname.CONTENT_ITEM_TYPE -> if (data1.isNotBlank() && nickname.isEmpty()) nickname = data1
                        StructuredName.CONTENT_ITEM_TYPE -> if (data5.isNotBlank() && middleName.isEmpty()) middleName = data5
                        Photo.CONTENT_ITEM_TYPE -> if (avatar.isEmpty()) {
                            try {
                                val blob = d.getBlob(11)
                                if (blob != null && blob.isNotEmpty()) {
                                    val isPng = blob.size >= 4 && blob[0] == 0x89.toByte() &&
                                        blob[1] == 0x50.toByte() && blob[2] == 0x4E.toByte() && blob[3] == 0x47.toByte()
                                    val mimeType = if (isPng) "image/png" else "image/jpeg"
                                    avatar = "data:$mimeType;base64," + Base64.encodeToString(blob, Base64.NO_WRAP)
                                }
                            } catch (_: Throwable) {
                            }
                        }
                        StructuredPostal.CONTENT_ITEM_TYPE -> {
                            // v0.3.7：按 Android 列别名还原 ADR 七段：
                            // POBOX=DATA5、NEIGHBORHOOD(地址2)=DATA6、STREET=DATA4、
                            // CITY=DATA7、REGION=DATA8、POSTCODE=DATA9、COUNTRY=DATA10。
                            val parts = listOf(data5, data6, data4, data7, data8, data9, data10)
                            if (parts.any { it.isNotBlank() }) {
                                extra.add(mapOf(
                                    "key" to "ADR",
                                    "value" to parts.filter { it.isNotBlank() }.joinToString(" "),
                                    "components" to parts,
                                    "type" to postalTypeLabel(data2.toIntOrNull()),
                                    "label" to data3.ifBlank { null },
                                ))
                            }
                        }
                        Website.CONTENT_ITEM_TYPE -> if (data1.isNotBlank()) {
                            extra.add(mapOf(
                                "key" to "URL",
                                "value" to data1,
                                "type" to websiteTypeLabel(data2.toIntOrNull()),
                                "label" to data3.ifBlank { null },
                            ))
                        }
                        Im.CONTENT_ITEM_TYPE -> if (data1.isNotBlank()) {
                            // v0.3.7：协议列是 DATA5(PROTOCOL) 与 DATA6(CUSTOM_PROTOCOL)；
                            // 此前误把 DATA2(Im.TYPE，值 3=OTHER) 当协议，恰好等于 PROTOCOL_SKYPE(3)，
                            // 导致 QQ 等所有社交工具被读回为 skype。
                            extra.add(mapOf(
                                "key" to "IMPP",
                                "value" to data1,
                                "type" to imProtocolName(data5.toIntOrNull(), data6),
                            ))
                        }
                        Event.CONTENT_ITEM_TYPE -> {
                            val type = data2.toIntOrNull() ?: 0
                            if (type != Event.TYPE_BIRTHDAY && data1.isNotBlank()) {
                                extra.add(mapOf(
                                    "key" to "EVENT",
                                    "value" to normalizeEventDate(data1),
                                    "label" to (data3.ifBlank { eventTypeLabel(type) }),
                                ))
                            }
                        }
                    }
                }
            }
        } catch (_: Throwable) {
        }
        return DynamicContactData(nickname, department, middleName, avatar, extra)
    }

    fun write(args: Map<String, Any?>, insert: (String, ContentValues.() -> Unit) -> Unit) {
        val nickname = args["nickname"]?.toString()?.trim() ?: ""
        if (nickname.isNotEmpty()) {
            insert(Nickname.CONTENT_ITEM_TYPE) {
                put(Nickname.NAME, nickname)
                put(Nickname.TYPE, Nickname.TYPE_CUSTOM)
                put(Nickname.LABEL, "昵称")
            }
        }
        val avatar = args["avatar"]?.toString()?.trim() ?: ""
        if (avatar.startsWith("data:") && avatar.contains(";base64,")) {
            try {
                val b64 = avatar.substringAfter(";base64,").replace(Regex("\\s+"), "")
                val bytes = Base64.decode(b64, Base64.DEFAULT)
                if (bytes.isNotEmpty()) {
                    insert(Photo.CONTENT_ITEM_TYPE) {
                        put(ContactsContract.Data.DATA15, bytes)
                    }
                }
            } catch (_: Throwable) {
            }
        }
        val fields = args["extraFields"] as? List<*> ?: return
        for (raw in fields) {
            val map = raw as? Map<*, *> ?: continue
            val key = (map["key"]?.toString() ?: "").uppercase()
            val value = map["value"]?.toString() ?: ""
            val typeText = (map["type"]?.toString() ?: "").lowercase()
            val label = map["label"]?.toString()?.trim().orEmpty()
            val components = (map["components"] as? List<*>)?.map { it?.toString() ?: "" }
            when (key) {
                "ADR" -> {
                    val parts = if (components != null && components.size >= 7) {
                        components
                    } else {
                        val rawParts = value.split(";")
                        List(7) { i -> rawParts.getOrNull(i) ?: "" }
                    }
                    if (parts.none { it.isNotBlank() }) continue
                    insert(StructuredPostal.CONTENT_ITEM_TYPE) {
                        put(StructuredPostal.POBOX, parts[0])
                        put(StructuredPostal.NEIGHBORHOOD, parts[1])
                        put(StructuredPostal.STREET, parts[2])
                        put(StructuredPostal.CITY, parts[3])
                        put(StructuredPostal.REGION, parts[4])
                        put(StructuredPostal.POSTCODE, parts[5])
                        put(StructuredPostal.COUNTRY, parts[6])
                        put(StructuredPostal.FORMATTED_ADDRESS, parts.filter { it.isNotBlank() }.joinToString(" "))
                        val t = postalType(typeText)
                        put(StructuredPostal.TYPE, t)
                        if (t == StructuredPostal.TYPE_CUSTOM) {
                            put(StructuredPostal.LABEL, label.ifEmpty { typeText.ifEmpty { "custom" } })
                        }
                    }
                }
                "URL" -> if (value.isNotBlank()) {
                    insert(Website.CONTENT_ITEM_TYPE) {
                        put(Website.URL, value)
                        val t = websiteType(typeText, label)
                        put(Website.TYPE, t)
                        if (t == Website.TYPE_CUSTOM) {
                            put(Website.LABEL, label.ifEmpty { typeText })
                        }
                    }
                }
                "IMPP", "X-SKYPE", "X-QQ", "X-WECHAT", "X-TELEGRAM", "X-WHATSAPP" -> {
                    val handle = value.substringAfterLast(':').ifEmpty { value }
                    if (handle.isBlank()) continue
                    // v0.3.7：统一协议名（小写 + 别名归一）；未知协议以 PROTOCOL_CUSTOM 保存原协议名，不再折叠
                    val rawProto = if (key.startsWith("X-")) key.removePrefix("X-") else typeText
                    val proto = canonicalProtocol(rawProto).ifEmpty { "other" }
                    insert(Im.CONTENT_ITEM_TYPE) {
                        put(Im.DATA, handle)
                        val p = imProtocol(proto)
                        put(Im.PROTOCOL, p)
                        if (p == Im.PROTOCOL_CUSTOM) put(Im.CUSTOM_PROTOCOL, proto)
                        put(Im.TYPE, Im.TYPE_OTHER)
                    }
                }
                "EVENT" -> if (value.isNotBlank()) {
                    insert(Event.CONTENT_ITEM_TYPE) {
                        put(Event.START_DATE, normalizeEventDate(value))
                        put(Event.TYPE, Event.TYPE_CUSTOM)
                        put(Event.LABEL, label.ifEmpty { "纪念日" })
                    }
                }
            }
        }
    }

    /** 摘要必须覆盖全部动态字段，否则系统通讯录变化不会被察觉。 */
    fun hash(args: Map<String, Any?>): String {
        fun norm(v: Any?): String = (v?.toString() ?: "").trim().replace(Regex("\\s+"), " ")
        val fields = (args["extraFields"] as? List<*>)
            ?.mapNotNull { it as? Map<*, *> }
            ?.map { m ->
                listOf(
                    norm(m["key"]), norm(m["value"]), norm(m["type"]), norm(m["label"]),
                    (m["components"] as? List<*>)?.joinToString(";") ?: "",
                ).joinToString("|")
            }
            ?.sorted()
            ?.joinToString(";") ?: ""
        val raw = listOf(
            norm(args["displayName"]), norm(args["givenName"]), norm(args["middleName"]),
            norm(args["familyName"]), norm(args["nickname"]), norm(args["company"]),
            norm(args["department"]), norm(args["title"]), norm(args["avatar"]), norm(args["note"]),
            args["birthday"]?.toString()?.trim() ?: "", fields,
        ).joinToString("|")
        return sha256(raw)
    }

    private fun sha256(s: String): String {
        val bytes = MessageDigest.getInstance("SHA-256").digest(s.toByteArray(Charsets.UTF_8))
        return bytes.joinToString("") { "%02x".format(it) }
    }

    private fun postalTypeLabel(type: Int?): String = when (type) {
        StructuredPostal.TYPE_HOME -> "home"
        StructuredPostal.TYPE_WORK -> "work"
        StructuredPostal.TYPE_OTHER -> "other"
        StructuredPostal.TYPE_CUSTOM -> "custom"
        else -> "home"
    }

    private fun postalType(type: String): Int = when (type) {
        "work" -> StructuredPostal.TYPE_WORK
        "other" -> StructuredPostal.TYPE_OTHER
        "custom" -> StructuredPostal.TYPE_CUSTOM
        else -> StructuredPostal.TYPE_HOME
    }

    private fun websiteTypeLabel(type: Int?): String = when (type) {
        Website.TYPE_HOME -> "home"
        Website.TYPE_WORK -> "work"
        Website.TYPE_BLOG -> "blog"
        Website.TYPE_PROFILE -> "profile"
        Website.TYPE_CUSTOM -> "custom"
        else -> "other"
    }

    private fun websiteType(type: String, label: String): Int = when {
        type == "work" -> Website.TYPE_WORK
        type == "home" -> Website.TYPE_HOME
        type == "blog" || label.equals("blog", true) -> Website.TYPE_BLOG
        type == "profile" || label.equals("profile", true) -> Website.TYPE_PROFILE
        label.isNotEmpty() -> Website.TYPE_CUSTOM
        else -> Website.TYPE_OTHER
    }

    /** v0.3.7：协议名归一（与 Dart ContactTypeMappings.canonicalProtocol 保持一致）。 */
    private fun canonicalProtocol(raw: String): String {
        val s = raw.trim().lowercase().removePrefix("x-").trim()
        return when (s) {
            "" -> ""
            "weixin", "wx" -> "wechat"
            "google_talk", "googletalk", "google talk", "gtalk" -> "gtalk"
            "windows live", "windows_live", "window live", "live", "msn" -> "msn"
            "sky" -> "skype"
            else -> s
        }
    }

    private fun imProtocolName(type: Int?, custom: String): String = when (type) {
        Im.PROTOCOL_AIM -> "aim"
        Im.PROTOCOL_MSN -> "msn"
        Im.PROTOCOL_YAHOO -> "yahoo"
        Im.PROTOCOL_SKYPE -> "skype"
        Im.PROTOCOL_QQ -> "qq"
        Im.PROTOCOL_GOOGLE_TALK -> "gtalk"
        Im.PROTOCOL_ICQ -> "icq"
        Im.PROTOCOL_JABBER -> "jabber"
        Im.PROTOCOL_NETMEETING -> "netmeeting"
        Im.PROTOCOL_CUSTOM -> canonicalProtocol(custom).ifEmpty { "other" }
        else -> "other"
    }

    private fun imProtocol(name: String): Int = when (canonicalProtocol(name)) {
        "aim" -> Im.PROTOCOL_AIM
        "msn" -> Im.PROTOCOL_MSN
        "yahoo" -> Im.PROTOCOL_YAHOO
        "skype" -> Im.PROTOCOL_SKYPE
        "qq" -> Im.PROTOCOL_QQ
        "gtalk" -> Im.PROTOCOL_GOOGLE_TALK
        "icq" -> Im.PROTOCOL_ICQ
        "jabber" -> Im.PROTOCOL_JABBER
        "netmeeting" -> Im.PROTOCOL_NETMEETING
        else -> Im.PROTOCOL_CUSTOM
    }

    private fun eventTypeLabel(type: Int): String = when (type) {
        Event.TYPE_ANNIVERSARY -> "纪念日"
        Event.TYPE_OTHER -> "重要日期"
        else -> "纪念日"
    }

    private fun normalizeEventDate(raw: String): String {
        val s = raw.trim()
        return when {
            s.startsWith("--") && s.length == 7 -> "--" + s.substring(2).replace("-", "")
            s.length == 10 && s.contains("-") -> s.replace("-", "")
            else -> s.replace("-", "")
        }
    }
}
