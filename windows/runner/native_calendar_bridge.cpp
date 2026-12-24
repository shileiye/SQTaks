#include "native_calendar_bridge.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <propkey.h>
#include <propsys.h>
#include <propvarutil.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.ApplicationModel.Appointments.h>

#include <chrono>
#include <cstdio>
#include <memory>
#include <sstream>
#include <string>

#pragma comment(lib, "windowsapp")
#pragma comment(lib, "shell32")
#pragma comment(lib, "propsys")
#pragma comment(lib, "ole32")

namespace appt = winrt::Windows::ApplicationModel::Appointments;
namespace wf = winrt::Windows::Foundation;

namespace {

std::string WideToUtf8(const wchar_t* w) {
  if (!w) return {};
  int len = WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
  if (len <= 1) return {};
  std::string out(static_cast<size_t>(len - 1), '\0');
  WideCharToMultiByte(CP_UTF8, 0, w, -1, out.data(), len, nullptr, nullptr);
  return out;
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

std::string Stamp(const wf::DateTime& dt) {
  auto t = winrt::clock::to_time_t(dt);
  std::tm utc{};
  gmtime_s(&utc, &t);
  char buf[32];
  std::strftime(buf, sizeof(buf), "%Y%m%dT%H%M%SZ", &utc);
  return buf;
}

wf::DateTime ParseStamp(const std::string& raw) {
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
  return winrt::clock::from_time_t(_mkgmtime(&tm));
}

appt::AppointmentStore OpenStore() {
  return appt::AppointmentManager::RequestStoreAsync(
      appt::AppointmentStoreAccessType::AppCalendarsReadWrite).get();
}

appt::AppointmentCalendar FirstCalendar(const appt::AppointmentStore& store) {
  auto calendars = store.FindAppointmentCalendarsAsync().get();
  for (uint32_t i = 0; i < calendars.Size(); ++i) {
    auto cal = calendars.GetAt(i);
    if (cal.CanCreateOrUpdateAppointments()) return cal;
  }
  return nullptr;
}

std::string FetchEvents(int64_t from_ms, int64_t to_ms) {
  try {
    auto store = OpenStore();
    auto from = winrt::clock::from_time_t(static_cast<time_t>(from_ms / 1000));
    auto span = std::chrono::seconds((to_ms - from_ms) / 1000);
    auto appts = store.FindAppointmentsAsync(from, span).get();
    std::string ics = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//MagicSchedule//Windows//ZH\r\n";
    for (uint32_t i = 0; i < appts.Size(); ++i) {
      auto a = appts.GetAt(i);
      auto end_time = a.StartTime() + a.Duration();
      ics += "BEGIN:VEVENT\r\nUID:win_" + winrt::to_string(a.LocalId()) + "\r\n";
      ics += "DTSTART:" + Stamp(a.StartTime()) + "\r\n";
      ics += "DTEND:" + Stamp(end_time) + "\r\n";
      ics += "SUMMARY:" + EscapeIcs(winrt::to_string(a.Subject())) + "\r\n";
      ics += "DESCRIPTION:" + EscapeIcs(winrt::to_string(a.Details())) + "\r\n";
      ics += "LOCATION:" + EscapeIcs(winrt::to_string(a.Location())) + "\r\n";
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
    appt::Appointment appointment;
    appointment.Subject(winrt::to_hstring(ExtractIcs(ics, "SUMMARY")));
    appointment.Details(winrt::to_hstring(ExtractIcs(ics, "DESCRIPTION")));
    appointment.Location(winrt::to_hstring(ExtractIcs(ics, "LOCATION")));
    auto start = ParseStamp(ExtractIcs(ics, "DTSTART"));
    auto end = ParseStamp(ExtractIcs(ics, "DTEND"));
    appointment.StartTime(start);
    auto seconds = static_cast<int64_t>((end.time_since_epoch().count() -
                                         start.time_since_epoch().count()) / 10000000LL);
    if (seconds <= 0) seconds = 3600;
    appointment.Duration(std::chrono::seconds(seconds));
    cal.SaveAppointmentAsync(appointment).get();
    return "win_" + winrt::to_string(appointment.LocalId());
  } catch (...) {
    return "";
  }
}

bool DeleteEvent(const std::string& uid) {
  try {
    auto store = OpenStore();
    auto id = uid.rfind("win_", 0) == 0 ? uid.substr(4) : uid;
    auto appt = store.GetAppointmentAsync(winrt::to_hstring(id)).get();
    if (!appt) return false;
    auto cal = store.GetAppointmentCalendarAsync(appt.CalendarId()).get();
    cal.DeleteAppointmentAsync(winrt::to_hstring(id)).get();
    return true;
  } catch (...) {
    return false;
  }
}

// Windows Toast / 锁屏 / 定时通知要求未打包应用具备与 AUMID 绑定的开始菜单快捷方式。
bool RegisterNotificationApp() {
  const std::wstring aumid = L"MagicSchedule.Desktop.App";
  ::SetCurrentProcessExplicitAppUserModelID(aumid.c_str());

  wchar_t app_data[MAX_PATH] = {};
  if (FAILED(::SHGetFolderPathW(nullptr, CSIDL_APPDATA, nullptr, 0, app_data))) {
    return false;
  }
  const std::wstring dir =
      std::wstring(app_data) + L"\\Microsoft\\Windows\\Start Menu\\Programs";
  ::CreateDirectoryW(dir.c_str(), nullptr);
  const std::wstring link = dir + L"\\神奇日程管理.lnk";

  wchar_t exe[MAX_PATH] = {};
  if (::GetModuleFileNameW(nullptr, exe, MAX_PATH) == 0) return false;
  std::wstring exe_dir(exe);
  const auto pos = exe_dir.find_last_of(L"\\/");
  if (pos != std::wstring::npos) exe_dir = exe_dir.substr(0, pos);

  IShellLinkW* shell_link = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&shell_link)))) {
    return false;
  }
  shell_link->SetPath(exe);
  shell_link->SetWorkingDirectory(exe_dir.c_str());
  shell_link->SetDescription(L"神奇日程管理");

  IPropertyStore* props = nullptr;
  if (SUCCEEDED(shell_link->QueryInterface(IID_PPV_ARGS(&props)))) {
    PROPVARIANT pv;
    ::PropVariantInit(&pv);
    if (SUCCEEDED(::InitPropVariantFromString(aumid.c_str(), &pv))) {
      props->SetValue(PKEY_AppUserModel_ID, pv);
      props->Commit();
    }
    ::PropVariantClear(&pv);
    props->Release();
  }

  IPersistFile* persist = nullptr;
  const bool saved = SUCCEEDED(shell_link->QueryInterface(IID_PPV_ARGS(&persist))) &&
                     SUCCEEDED(persist->Save(link.c_str(), TRUE));
  if (persist) persist->Release();
  shell_link->Release();
  return saved;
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
    if (call.method_name() == "registerNotificationApp") {
      result->Success(flutter::EncodableValue(RegisterNotificationApp()));
    } else if (call.method_name() == "requestPermission") {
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
    } else if (call.method_name() == "launchArgs") {
      result->Success(flutter::EncodableValue(WideToUtf8(GetCommandLineW())));
    } else {
      result->NotImplemented();
    }
  });
  // 通道对象需在引擎生命周期内保持存活。
  channel.release();
}
