package com.magicschedule.magic_schedule

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private lateinit var nativeCalendar: NativeCalendarPlugin
    private lateinit var nativeUpdater: NativeUpdaterPlugin
    private lateinit var systemAccount: SystemAccountPlugin
    private lateinit var cameraPermission: CameraPermissionPlugin

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        nativeCalendar = NativeCalendarPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        nativeCalendar.configure()
        nativeUpdater = NativeUpdaterPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        nativeUpdater.configure()
        systemAccount = SystemAccountPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        systemAccount.configure()
        cameraPermission = CameraPermissionPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        cameraPermission.configure()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        try {
            if (::systemAccount.isInitialized) systemAccount.dispose()
        } catch (_: Throwable) {
        }
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (::nativeCalendar.isInitialized) {
            nativeCalendar.onRequestPermissionsResult(requestCode, grantResults)
        }
        if (::cameraPermission.isInitialized) {
            cameraPermission.onRequestPermissionsResult(requestCode, grantResults)
        }
    }
}
