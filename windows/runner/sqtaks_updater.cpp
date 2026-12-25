// SQTaks 原生 Windows 更新器（v0.1.1）。
//
// 独立的 WIN32 小程序，随安装包分发；由应用在下载并解压更新包后启动：
//   sqtaks_updater.exe --pid=<旧进程PID> --src=<staging目录> --dst=<安装目录>
//                      --exe=<新版本exe> --log=<日志路径> --version=<版本>
// 流程：等待旧进程退出 -> 递归复制 staging 覆盖安装目录（带重试） -> 启动新版本。
// 不依赖 PowerShell、执行策略或脚本文件，避免旧方案在父进程退出后脚本未执行的问题。

#include <windows.h>
#include <shellapi.h>
#include <stdio.h>
#include <stdlib.h>

#include <string>
#include <vector>

namespace {

void EnsureParentDirectory(const std::wstring& filePath) {
  const size_t pos = filePath.find_last_of(L"\\/");
  if (pos == std::wstring::npos) return;
  std::wstring dir = filePath.substr(0, pos);
  if (dir.empty()) return;
  // 创建整条目录链
  for (size_t i = 0; i < dir.size(); ++i) {
    if (dir[i] == L'\\' || dir[i] == L'/') {
      if (i == 0) continue;
      const std::wstring part = dir.substr(0, i);
      if (part.size() == 2 && part[1] == L':') continue;
      CreateDirectoryW(part.c_str(), nullptr);
    }
  }
  CreateDirectoryW(dir.c_str(), nullptr);
}

std::string WideToUtf8(const std::wstring& value) {
  if (value.empty()) return std::string();
  const int size = WideCharToMultiByte(CP_UTF8, 0, value.c_str(), static_cast<int>(value.size()),
                                       nullptr, 0, nullptr, nullptr);
  if (size <= 0) return std::string();
  std::string out(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, value.c_str(), static_cast<int>(value.size()), &out[0], size,
                      nullptr, nullptr);
  return out;
}

void WriteLog(const std::wstring& logPath, const std::wstring& message) {
  if (logPath.empty()) return;
  SYSTEMTIME st;
  GetLocalTime(&st);
  wchar_t stamp[64];
  swprintf_s(stamp, L"[%04u-%02u-%02u %02u:%02u:%02u.%03u] ", st.wYear, st.wMonth, st.wDay,
             st.wHour, st.wMinute, st.wSecond, st.wMilliseconds);
  std::wstring line = std::wstring(stamp) + message + L"\r\n";
  const std::string utf8 = WideToUtf8(line);
  HANDLE file = CreateFileW(logPath.c_str(), FILE_APPEND_DATA,
                            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                            OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return;
  DWORD written = 0;
  WriteFile(file, utf8.data(), static_cast<DWORD>(utf8.size()), &written, nullptr);
  CloseHandle(file);
}

std::wstring FullPathOf(const std::wstring& path) {
  wchar_t buffer[MAX_PATH * 4];
  const DWORD len = GetFullPathNameW(path.c_str(), static_cast<DWORD>(sizeof(buffer) / sizeof(buffer[0])),
                                     buffer, nullptr);
  if (len == 0 || len >= sizeof(buffer) / sizeof(buffer[0])) return path;
  return std::wstring(buffer, len);
}

std::wstring QuoteArg(const std::wstring& arg) {
  if (arg.empty()) return L"\"\"";
  if (arg.find_first_of(L" \t\"") == std::wstring::npos) return arg;
  std::wstring out = L"\"";
  for (const wchar_t ch : arg) {
    if (ch == L'"') {
      out += L"\\\"";
    } else {
      out += ch;
    }
  }
  out += L"\"";
  return out;
}

bool CopyFileWithRetry(const std::wstring& src, const std::wstring& dst, std::wstring& errorText) {
  DWORD lastError = 0;
  for (int attempt = 1; attempt <= 40; ++attempt) {
    if (CopyFileW(src.c_str(), dst.c_str(), FALSE)) return true;
    lastError = GetLastError();
    if (lastError == ERROR_FILE_NOT_FOUND || lastError == ERROR_PATH_NOT_FOUND) break;
    Sleep(250);
  }
  errorText = L"copy failed (" + std::to_wstring(lastError) + L")";
  return false;
}

bool CopyTree(const std::wstring& srcDir, const std::wstring& dstDir, const std::wstring& selfExe,
              const std::wstring& logPath, int& copiedFiles, int& skippedSelf, std::wstring& errorText) {
  CreateDirectoryW(dstDir.c_str(), nullptr);
  const std::wstring pattern = srcDir + L"\\*";
  WIN32_FIND_DATAW data;
  HANDLE find = FindFirstFileW(pattern.c_str(), &data);
  if (find == INVALID_HANDLE_VALUE) {
    const DWORD err = GetLastError();
    if (err == ERROR_FILE_NOT_FOUND) return true;
    errorText = L"cannot enumerate " + srcDir + L" (" + std::to_wstring(err) + L")";
    return false;
  }
  bool ok = true;
  do {
    const std::wstring name = data.cFileName;
    if (name == L"." || name == L"..") continue;
    const std::wstring srcPath = srcDir + L"\\" + name;
    const std::wstring dstPath = dstDir + L"\\" + name;
    if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
      if (!CopyTree(srcPath, dstPath, selfExe, logPath, copiedFiles, skippedSelf, errorText)) {
        ok = false;
        break;
      }
    } else {
      // 若更新器从安装目录启动，跳过覆盖正在运行的自身
      if (_wcsicmp(FullPathOf(dstPath).c_str(), selfExe.c_str()) == 0) {
        skippedSelf++;
        WriteLog(logPath, L"skip running updater: " + dstPath);
        continue;
      }
      if (!CopyFileWithRetry(srcPath, dstPath, errorText)) {
        errorText = L"cannot copy " + srcPath + L" -> " + dstPath + L": " + errorText;
        WriteLog(logPath, errorText);
        ok = false;
        break;
      }
      copiedFiles++;
    }
  } while (FindNextFileW(find, &data));
  FindClose(find);
  return ok;
}

bool FileExists(const std::wstring& path) {
  const DWORD attrs = GetFileAttributesW(path.c_str());
  return attrs != INVALID_FILE_ATTRIBUTES && !(attrs & FILE_ATTRIBUTE_DIRECTORY);
}

std::wstring GetSelfExePath() {
  wchar_t buffer[MAX_PATH * 4];
  const DWORD len = GetModuleFileNameW(nullptr, buffer, static_cast<DWORD>(sizeof(buffer) / sizeof(buffer[0])));
  if (len == 0) return L"";
  return FullPathOf(std::wstring(buffer, len));
}

struct Options {
  DWORD parentPid = 0;
  std::wstring src;
  std::wstring dst;
  std::wstring exe;
  std::wstring log;
  std::wstring version;
  std::vector<std::wstring> launchArgs;
};

bool ParseArguments(Options& opts) {
  int argc = 0;
  LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  if (argv == nullptr) return false;
  for (int i = 1; i < argc; ++i) {
    std::wstring arg = argv[i];
    auto valueOf = [&](const std::wstring& prefix) -> std::wstring {
      if (arg.rfind(prefix, 0) == 0) return arg.substr(prefix.size());
      return L"";
    };
    if (arg.rfind(L"--pid=", 0) == 0) {
      opts.parentPid = static_cast<DWORD>(_wtoi(valueOf(L"--pid=").c_str()));
    } else if (arg.rfind(L"--src=", 0) == 0) {
      opts.src = valueOf(L"--src=");
    } else if (arg.rfind(L"--dst=", 0) == 0) {
      opts.dst = valueOf(L"--dst=");
    } else if (arg.rfind(L"--exe=", 0) == 0) {
      opts.exe = valueOf(L"--exe=");
    } else if (arg.rfind(L"--log=", 0) == 0) {
      opts.log = valueOf(L"--log=");
    } else if (arg.rfind(L"--version=", 0) == 0) {
      opts.version = valueOf(L"--version=");
    } else if (arg.rfind(L"--launch-arg=", 0) == 0) {
      opts.launchArgs.push_back(valueOf(L"--launch-arg="));
    }
  }
  LocalFree(argv);
  if (opts.src.empty() || opts.dst.empty() || opts.exe.empty()) return false;
  opts.src = FullPathOf(opts.src);
  opts.dst = FullPathOf(opts.dst);
  opts.exe = FullPathOf(opts.exe);
  if (!opts.log.empty()) opts.log = FullPathOf(opts.log);
  return true;
}

}  // namespace

int APIENTRY wWinMain(HINSTANCE instance, HINSTANCE prevInstance, LPWSTR commandLine,
                      int showCommand) {
  (void)instance;
  (void)prevInstance;
  (void)commandLine;
  (void)showCommand;

  Options opts;
  if (!ParseArguments(opts)) {
    // 参数解析失败也要留下现场，便于排查（默认写到系统临时目录）
    wchar_t tempDir[MAX_PATH];
    const DWORD tempLen = GetTempPathW(MAX_PATH, tempDir);
    if (tempLen > 0 && tempLen < MAX_PATH) {
      std::wstring fallbackLog = std::wstring(tempDir, tempLen) + L"sqtaks_updater_parse_error.log";
      WriteLog(fallbackLog, std::wstring(L"parse failed, cmdline=") + GetCommandLineW());
    }
    return 1;
  }
  EnsureParentDirectory(opts.log);
  const std::wstring selfExe = GetSelfExePath();
  WriteLog(opts.log, L"updater started, version=" + opts.version +
                         L", parentPid=" + std::to_wstring(opts.parentPid));
  WriteLog(opts.log, L"src=" + opts.src + L" dst=" + opts.dst + L" exe=" + opts.exe);

  // 1) 等待旧进程退出（最长 30 秒）
  if (opts.parentPid != 0 && opts.parentPid != GetCurrentProcessId()) {
    HANDLE proc = OpenProcess(SYNCHRONIZE, FALSE, opts.parentPid);
    if (proc != nullptr) {
      const DWORD waitResult = WaitForSingleObject(proc, 30000);
      CloseHandle(proc);
      WriteLog(opts.log, waitResult == WAIT_OBJECT_0 ? L"old process exited"
                                                      : L"wait old process timed out");
    } else {
      WriteLog(opts.log, L"old process handle unavailable, continue");
    }
  }
  Sleep(300);

  // 2) 递归复制 staging -> 安装目录（覆盖旧文件，失败重试）
  int copied = 0;
  int skippedSelf = 0;
  std::wstring errorText;
  CreateDirectoryW(opts.dst.c_str(), nullptr);
  if (!CopyTree(opts.src, opts.dst, selfExe, opts.log, copied, skippedSelf, errorText)) {
    WriteLog(opts.log, L"update copy failed: " + errorText);
    return 2;
  }
  WriteLog(opts.log, L"copy finished, files=" + std::to_wstring(copied) +
                         L", skippedSelf=" + std::to_wstring(skippedSelf));

  // 3) 校验新版本 exe 已就位
  if (!FileExists(opts.exe)) {
    WriteLog(opts.log, L"target exe missing after copy: " + opts.exe);
    return 3;
  }

  // 4) 启动新版本（工作目录为安装目录）
  std::wstring cmdLine = QuoteArg(opts.exe);
  for (const auto& arg : opts.launchArgs) {
    cmdLine += L" ";
    cmdLine += QuoteArg(arg);
  }
  std::vector<wchar_t> mutableCmd(cmdLine.begin(), cmdLine.end());
  mutableCmd.push_back(L'\0');
  STARTUPINFOW si;
  PROCESS_INFORMATION pi;
  ZeroMemory(&si, sizeof(si));
  ZeroMemory(&pi, sizeof(pi));
  si.cb = sizeof(si);
  const BOOL started = CreateProcessW(opts.exe.c_str(), mutableCmd.data(), nullptr, nullptr, FALSE,
                                      0, nullptr, opts.dst.c_str(), &si, &pi);
  if (!started) {
    const DWORD err = GetLastError();
    WriteLog(opts.log, L"launch new version failed (" + std::to_wstring(err) + L")");
    return 4;
  }
  WriteLog(opts.log, L"new version launched, pid=" + std::to_wstring(pi.dwProcessId));
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  WriteLog(opts.log, L"done");
  return 0;
}
