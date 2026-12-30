package com.magicschedule.magic_schedule

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * v0.3.5：扫码相机权限通道。
 * mobile_scanner 在权限被拒绝或 CameraX 启动失败时只回报错误、不会自行展示界面，
 * 容易表现为「黑屏」。由本通道显式检查/申请 CAMERA 权限，并支持跳转应用设置。
 */
class CameraPermissionPlugin(
    private val activity: Activity,
    messenger: BinaryMessenger
) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private var pendingResult: MethodChannel.Result? = null

    companion object {
        const val CHANNEL = "com.magicschedule/camera_permission"
        private const val REQ_CAMERA = 9128
    }

    fun configure() {
        channel.setMethodCallHandler(::handle)
    }

    private fun hasPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "check" -> result.success(hasPermission())
            "request" -> {
                if (hasPermission()) {
                    result.success(true)
                } else {
                    pendingResult = result
                    try {
                        ActivityCompat.requestPermissions(
                            activity,
                            arrayOf(Manifest.permission.CAMERA),
                            REQ_CAMERA
                        )
                    } catch (_: Throwable) {
                        pendingResult = null
                        result.success(false)
                    }
                }
            }
            "openSettings" -> {
                try {
                    val intent = Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:${activity.packageName}")
                    )
                    activity.startActivity(intent)
                    result.success(true)
                } catch (_: Throwable) {
                    result.success(false)
                }
            }
            else -> result.notImplemented()
        }
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode == REQ_CAMERA) {
            pendingResult?.success(
                grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            )
            pendingResult = null
        }
    }
}
