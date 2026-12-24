import Flutter
import UIKit
import EventKit
import Contacts

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    _ = NativeCalendarBridge(binaryMessenger: engineBridge.binaryMessenger)
  }
}


/// iOS EventKit 双向同步桥接（与 Dart NativeCalendarBridge 协议一致）。
final class NativeCalendarBridge {
    static let channelName = "com.magicschedule/native_calendar"
    private let store = EKEventStore()
    private let channel: FlutterMethodChannel

    init(binaryMessenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: NativeCalendarBridge.channelName, binaryMessenger: binaryMessenger)
        channel.setMethodCallHandler(handle)
    }

    private func request(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        if #available(iOS 17.0, *) {
            store.requestFullAccessToEvents { granted, _ in result(granted) }
        } else {
            store.requestAccess(to: .event) { granted, _ in result(granted) }
        }
    }

    private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        switch call.method {
        case "requestPermission":
            request(call, result)
        case "fetchEvents":
            guard let args = call.arguments as? [String: Any],
                  let from = args["from"] as? Int64,
                  let to = args["to"] as? Int64 else {
                return result(nil)
            }
            let start = Date(timeIntervalSince1970: Double(from) / 1000)
            let end = Date(timeIntervalSince1970: Double(to) / 1000)
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
            let events = store.events(matching: predicate)
            var ics = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//MagicSchedule//iOS//ZH\r\n"
            for e in events {
                let uid = e.eventIdentifier ?? UUID().uuidString
                ics += "BEGIN:VEVENT\r\nUID:ios_\(uid)\r\n"
                ics += "DTSTAMP:\(stamp(e.lastModifiedDate ?? Date()))\r\n"
                ics += "DTSTART:\(stamp(e.startDate))\r\nDTEND:\(stamp(e.endDate))\r\n"
                ics += "SUMMARY:\(esc(e.title ?? "未命名"))\r\n"
                ics += "DESCRIPTION:\(esc(e.notes ?? ""))\r\nLOCATION:\(esc(e.location ?? ""))\r\n"
                ics += "END:VEVENT\r\n"
            }
            result(ics + "END:VCALENDAR\r\n")
        case "upsertEvent":
            guard let args = call.arguments as? [String: Any],
                  let uid = args["uid"] as? String,
                  let ics = args["ics"] as? String else { return result(nil) }
            let e = EKEvent(eventStore: store)
            e.calendar = store.defaultCalendarForNewEvents
            e.title = extract(ics, "SUMMARY")
            e.notes = extract(ics, "DESCRIPTION")
            e.location = extract(ics, "LOCATION")
            e.startDate = parse(extract(ics, "DTSTART")) ?? Date()
            e.endDate = parse(extract(ics, "DTEND")) ?? e.startDate.addingTimeInterval(3600)
            do {
                try store.save(e, span: .thisEvent)
                result("ios_\(e.eventIdentifier ?? uid)")
            } catch {
                result(nil)
            }
        case "deleteEvent":
            guard let args = call.arguments as? [String: Any], let uid = args["uid"] as? String else {
                return result(false)
            }
            let id = uid.replacingOccurrences(of: "ios_", with: "")
            if let e = store.event(withIdentifier: id) {
                do {
                    try store.remove(e, span: .thisEvent)
                    result(true)
                } catch { result(false) }
            } else { result(false) }
        case "requestContactsPermission":
            CNContactStore().requestAccess(for: .contacts) { granted, _ in
                DispatchQueue.main.async { result(granted) }
            }
        case "fetchContacts":
            fetchSystemContacts(result)
        case "upsertContact":
            guard let args = call.arguments as? [String: Any] else { return result(nil) }
            upsertSystemContact(args, result)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: - 系统通讯录（Contacts）双向桥接

    private var contactKeys: [CNKeyDescriptor] {
        [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactJobTitleKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactBirthdayKey as CNKeyDescriptor,
        ]
    }

    private func contactLabel(_ label: String?, phone: Bool) -> String {
        if label == CNLabelWork { return "work" }
        if label == CNLabelHome { return "home" }
        return phone ? "cell" : "other"
    }

    private func birthdayString(_ comps: DateComponents?) -> String? {
        guard let c = comps, let m = c.month, let d = c.day else { return nil }
        if let y = c.year { return String(format: "%04d-%02d-%02d", y, m, d) }
        return String(format: "--%02d-%02d", m, d)
    }

    private func parseBirthday(_ raw: String) -> DateComponents? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("--") {
            let digits = s.dropFirst(2).replacingOccurrences(of: "-", with: "")
            guard digits.count == 4, let m = Int(digits.prefix(2)), let d = Int(digits.suffix(2)) else { return nil }
            var c = DateComponents(); c.month = m; c.day = d; return c
        }
        let digits = s.replacingOccurrences(of: "-", with: "")
        if digits.count == 8, let y = Int(digits.prefix(4)),
           let m = Int(digits.dropFirst(4).prefix(2)),
           let d = Int(digits.suffix(2)) {
            var c = DateComponents(); c.year = y; c.month = m; c.day = d; return c
        }
        return nil
    }

    private func fetchSystemContacts(_ result: @escaping FlutterResult) {
        let store = CNContactStore()
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .denied || status == .restricted {
            return result(FlutterError(code: "PERMISSION", message: "Contacts permission denied", details: nil))
        }
        var list: [[String: Any]] = []
        let request = CNContactFetchRequest(keysToFetch: contactKeys)
        request.sortOrder = .userDefault
        do {
            try store.enumerateContacts(with: request) { c, _ in
                let phones: [[String: Any]] = c.phoneNumbers.map { item in
                    ["value": item.value.stringValue, "type": self.contactLabel(item.label, phone: true)]
                }
                let emails: [[String: Any]] = c.emailAddresses.map { item in
                    ["value": item.value as String, "type": self.contactLabel(item.label, phone: false)]
                }
                let name = [c.familyName, c.givenName].filter { !$0.isEmpty }.joined()
                var item: [String: Any] = [
                    "id": c.identifier,
                    "displayName": name.isEmpty ? c.organizationName : name,
                    "givenName": c.givenName,
                    "familyName": c.familyName,
                    "phones": phones,
                    "emails": emails,
                    "company": c.organizationName,
                    "title": c.jobTitle,
                    "note": "",
                    "updatedAt": NSNull(),
                ]
                if let b = self.birthdayString(c.birthday) {
                    item["birthday"] = b
                } else {
                    item["birthday"] = NSNull()
                }
                list.append(item)
            }
            result(list)
        } catch {
            result(FlutterError(code: "CONTACTS_FETCH", message: error.localizedDescription, details: nil))
        }
    }

    private func applySystemContact(_ c: CNMutableContact, _ args: [String: Any]) {
        let displayName = (args["displayName"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let given = (args["givenName"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let family = (args["familyName"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if !given.isEmpty || !family.isEmpty {
            c.givenName = given
            c.familyName = family
        } else if !displayName.isEmpty {
            c.givenName = displayName
            c.familyName = ""
        }
        c.organizationName = args["company"] as? String ?? ""
        c.jobTitle = args["title"] as? String ?? ""
        var phones: [CNLabeledValue<CNPhoneNumber>] = []
        for raw in (args["phones"] as? [[String: Any]] ?? []) {
            let v = (raw["value"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            if v.isEmpty { continue }
            let type = raw["type"] as? String ?? "cell"
            let label = type == "work" ? CNLabelWork : (type == "home" ? CNLabelHome : CNLabelPhoneNumberMobile)
            phones.append(CNLabeledValue(label: label, value: CNPhoneNumber(stringValue: v)))
        }
        c.phoneNumbers = phones
        var emails: [CNLabeledValue<NSString>] = []
        for raw in (args["emails"] as? [[String: Any]] ?? []) {
            let v = (raw["value"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            if v.isEmpty { continue }
            let type = raw["type"] as? String ?? "home"
            let label = type == "work" ? CNLabelWork : (type == "home" ? CNLabelHome : CNLabelOther)
            emails.append(CNLabeledValue(label: label, value: v as NSString))
        }
        c.emailAddresses = emails
        if let b = args["birthday"] as? String, let comps = parseBirthday(b) {
            c.birthday = comps
        } else {
            c.birthday = nil
        }
    }

    private func upsertSystemContact(_ args: [String: Any], _ result: @escaping FlutterResult) {
        let store = CNContactStore()
        let save = CNSaveRequest()
        var target: CNMutableContact
        var isExisting = false
        if let nid = args["nativeId"] as? String, !nid.isEmpty,
           let existing = try? store.unifiedContact(withIdentifier: nid, keysToFetch: contactKeys),
           let mutable = existing.mutableCopy() as? CNMutableContact {
            target = mutable
            save.update(target)
            isExisting = true
        } else {
            target = CNMutableContact()
            save.add(target, toContainerWithIdentifier: nil)
        }
        applySystemContact(target, args)
        do {
            try store.execute(save)
            if isExisting {
                result(target.identifier)
            } else if !target.identifier.isEmpty {
                result(target.identifier)
            } else {
                let phone = (args["phones"] as? [[String: Any]] ?? []).compactMap { $0["value"] as? String }.first ?? ""
                let name = (args["displayName"] as? String ?? "")
                let predicate = phone.isEmpty
                    ? CNContact.predicateForContacts(matchingName: name)
                    : CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone))
                let found = (try? store.unifiedContacts(matching: predicate, keysToFetch: contactKeys)) ?? []
                if let id = found.first?.identifier {
                    result(id)
                } else {
                    result(nil)
                }
            }
        } catch {
            result(FlutterError(code: "CONTACTS_SAVE", message: error.localizedDescription, details: nil))
        }
    }

    private func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f.string(from: d)
    }

    private func parse(_ s: String) -> Date? {
        let clean = s.components(separatedBy: ";").first?.replacingOccurrences(of: "Z", with: "") ?? ""
        let f = DateFormatter()
        f.dateFormat = clean.count == 8 ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss"
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f.date(from: clean)
    }

    private func extract(_ ics: String, _ key: String) -> String {
        for line in ics.components(separatedBy: "\r\n") {
            if line.hasPrefix(key + ":") {
                return String(line.dropFirst(key.count + 1))
                    .replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\,", with: ",")
                    .replacingOccurrences(of: "\\;", with: ";")
            }
        }
        return ""
    }

    private func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: ";", with: "\\;")
    }
}
