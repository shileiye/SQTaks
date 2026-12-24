#include "native_calendar_bridge.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <winrt/Windows.ApplicationModel.Appointments.h>
#include <winrt/Windows.Foundation.h>

#include <cstdio>
#include <sstream>
#include <string>

using namespace winrt;
using namespace Windows::ApplicationModel::Appointments;
using namespace Windows::Foundation;

namespace {

std::string ToUtf8(const std::wstring& w) {
  if (w.empty()) return {};
  int size = WideCharToMultiByte(CP_UTF8, 0, w.c_str(), -1, nullptr, 0, nullptr, nullptr);
  std::string s(size - 1, '\0');
  WideCharToMultiByte(CP_UTF8, 0, w.c_str(), -1, s.data(), size, nullptr, nullptr);
  return s;
}

std::wstring ToWide(const std::string& s) {
  if (s.empty()) return {};
  int size = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
  std::wstring w(size - 1, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, w.data(), size);
  return w;
}

std::string EscapeIcs(const std::string& s) {
  std::string out;
  for (char c : s) {
    if (c == '\\') out += "\\\\";
    else if (c == '\n') out += "\\n";
    else if (c == ',') out += "\\,";
    else if (c == ';') out += "\\;";
    else out += c;
  }
  return out;
}

std::string UnescapeIcs(const std::string& s) {
  std::string out;
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] == '\\' && i + 1 < s.size()) {
      char n = s[++i];
      if (n == 'n') out += '\n';
      else out += n;
    } else {
      out += s[i];
    }
  }
  return out;
}

std::string ExtractIcs(const std::string& ics, const std::string& key) {
  std::istringstream iss(ics);
  std::string line;
  const std::string prefix = key + ":";
  while (std::getline(iss, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.rfind(prefix, 0) == 0) return UnescapeIcs(line.substr(prefix.size()));
  }
  return {};
}

std::string Stamp(const DateTime& dt) {
  auto t = clock::to_time_t(dt);
  std::tm utc{};
  gmtime_s(&utc, &t);
  char buf[32];
  std::strftime(buf, sizeof(buf), "%Y%m%dT%H%M%SZ", &utc);
  return buf;
}

DateTime ParseStamp(const std::string& raw) {
  std::string s = raw.substr(0, raw.find(';'));
  if (!s.empty() && s.back() == 'Z') s.pop_back();
  std::tm tm{};
  if (s.size() >= 8) {
    tm.tm_year = std::stoi(s.substr(0, 4)) - 1900;
    tm.tm_mon = std::stoi(s.substr(4, 2)) - 1;
    tm.tm_mday = std::stoi(s.substr(6, 2));
  }
  if (s.size() >= 15) {
    tm.tm_hour = std::stoi(s.substr(9, 2));
    tm.tm_min = std::stoi(s.substr(11, 2));
    tm.tm_sec = std::stoi(s.substr(13, 2));
  }
  return clock::from_time_t(_mkgmtime(&tm));
}

AppointmentStore OpenStore() {
  return AppointmentManager::RequestStoreAsync(
      AppointmentStoreAccessType::AppointmentsAllReadWrite).get();
}

AppointmentCalendar FirstCalendar(const AppointmentStore& store) {
  auto calendars = store.FindAppointmentCalendarsAsync().get();
  for (uint32_t i = 0; i < calendars.Size(); ++i) {
    auto cal = calendars.GetAt(i);
    if (!cal.IsReadOnly()) return cal;
  }
  return nullptr;
}

std::string FetchEvents(int64_t from_ms, int64_t to_ms) {
  try {
    auto store = OpenStore();
    auto from = clock::from_time_t(static_cast<time_t>(from_ms / 1000));
    auto span = std::chrono::seconds((to_ms - from_ms) / 1000);
    auto appts = store.FindAppointmentsAsync(from, span).get();
    std::string ics = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//MagicSchedule//Windows//ZH\r\n";
    for (uint32_t i = 0; i < appts.Size(); ++i) {
      auto a = appts.GetAt(i);
      ics += "BEGIN:VEVENT\r\nUID:win_" + ToUtf8(a.LocalId()) + "\r\n";
      ics += "DTSTART:" + Stamp(a.StartTime()) + "\r\n";
      ics += "DTEND:" + Stamp(a.EndTime()) + "\r\n";
      ics += "SUMMARY:" + EscapeIcs(ToUtf8(a.Subject())) + "\r\n";
      ics += "DESCRIPTION:" + EscapeIcs(ToUtf8(a.Details())) + "\r\n";
      ics += "LOCATION:" + EscapeIcs(ToUtf8(a.Location())) + "\r\n";
      ics += "END:VEVENT\r\n";
    }
    return ics + "END:VCALENDAR\r\n";
  } catch (...) {
    return "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n";
  }
}

std::string UpsertEvent(const std::string& ics) {
  try {
    auto store = OpenStore();
    auto cal = FirstCalendar(store);
    if (!cal) return "";
    Appointment appt;
    appt.Subject(ToWide(ExtractIcs(ics, "SUMMARY")));
    appt.Details(ToWide(ExtractIcs(ics, "DESCRIPTION")));
    appt.Location(ToWide(ExtractIcs(ics, "LOCATION")));
    appt.StartTime(ParseStamp(ExtractIcs(ics, "DTSTART")));
    appt.EndTime(ParseStamp(ExtractIcs(ics, "DTEND")));
    cal.SaveAppointmentAsync(appt).get();
    return "win_" + ToUtf8(appt.LocalId());
  } catch (...) {
    return "";
  }
}

bool DeleteEvent(const std::string& uid) {
  try {
    auto store = OpenStore();
    auto id = uid.rfind("win_", 0) == 0 ? uid.substr(4) : uid;
    auto appt = store.GetAppointmentAsync(ToWide(id)).get();
    if (!appt) return false;
    auto cal = store.GetAppointmentCalendarAsync(appt.CalendarId()).get();
    cal.DeleteAppointmentAsync(ToWide(id)).get();
    return true;
  } catch (...) {
    return false;
  }
}

}  // namespace

void RegisterNativeCalendarBridge(flutter::BinaryMessenger* messenger) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "com.magicschedule/native_calendar",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([](const flutter::MethodCall<flutter::EncodableValue>& call,
                                   std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    auto getInt = [&](const char* key, int64_t def) -> int64_t {
      if (!args) return def;
      auto it = args->find(flutter::EncodableValue(key));
      if (it == args->end()) return def;
      if (auto v = std::get_if<int64_t>(&it->second)) return *v;
      if (auto v = std::get_if<int32_t>(&it->second)) return *v;
      return def;
    };
    auto getStr = [&](const char* key) -> std::string {
      if (!args) return {};
      auto it = args->find(flutter::EncodableValue(key));
      if (it == args->end()) return {};
      if (auto v = std::get_if<std::string>(&it->second)) return *v;
      return {};
    };
    if (call.method_name() == "requestPermission") {
      try {
        auto store = OpenStore();
        result->Success(flutter::EncodableValue(true));
      } catch (...) {
        result->Success(flutter::EncodableValue(false));
      }
    } else if (call.method_name() == "fetchEvents") {
      result->Success(flutter::EncodableValue(FetchEvents(getInt("from", 0), getInt("to", 0))));
    } else if (call.method_name() == "upsertEvent") {
      result->Success(flutter::EncodableValue(UpsertEvent(getStr("ics"))));
    } else if (call.method_name() == "deleteEvent") {
      result->Success(flutter::EncodableValue(DeleteEvent(getStr("uid"))));
    } else {
      result->NotImplemented();
    }
  });
  // 通道对象需保持存活：由 messenger 持有 handler，这里释放包装指针是安全的。
  channel.release();
}
