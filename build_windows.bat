@echo off
chcp 65001 >nul
echo =========================================================
echo  神奇日程管理 v0.0.1 - Windows 可测试版构建脚本
echo =========================================================
echo.
echo 前置依赖：
echo   1. Flutter 3.50.4 SDK（已在 E:\flutter_sdk\flutter）
echo   2. Visual Studio 2022 Build Tools - 勾选「使用 C++ 的桌面开发」
echo      以及 Windows 11 SDK (10.0.22621)
echo      下载：https://visualstudio.microsoft.com/downloads/
echo.
set PATH=E:\flutter_sdk\flutter\bin;%PATH%

echo [1/4] 检查环境...
flutter --version
if errorlevel 1 goto :error

echo [2/4] 获取依赖...
flutter pub get
if errorlevel 1 goto :error

echo [3/4] 静态分析与测试...
flutter analyze
if errorlevel 1 goto :error
flutter test
if errorlevel 1 goto :error

echo [4/4] 构建 Windows Release 可执行文件...
flutter build windows --release
if errorlevel 1 goto :error

echo.
echo =========================================================
echo  构建成功！
echo  可执行文件：build\windows\x64\runner\Release\magic_schedule.exe
echo  完整分发目录：build\windows\x64\runner\Release\
echo  可将整个 Release 目录压缩后交给人工测试。
echo =========================================================
exit /b 0

:error
echo.
echo [失败] 构建过程中出现错误，请按上方日志排查。
exit /b 1
