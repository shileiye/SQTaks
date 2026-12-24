import Flutter
import UIKit
import EventKit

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
        default:
            result(FlutterMethodNotImplemented)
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
