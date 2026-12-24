#ifndef RUNNER_NATIVE_CALENDAR_BRIDGE_H_
#define RUNNER_NATIVE_CALENDAR_BRIDGE_H_

#include <flutter/binary_messenger.h>

// 注册 Windows 原生日历 MethodChannel（WinRT AppointmentStore）。
void RegisterNativeCalendarBridge(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_NATIVE_CALENDAR_BRIDGE_H_
