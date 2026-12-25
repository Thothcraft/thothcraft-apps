package com.friend.ios

import android.accessibilityservice.AccessibilityService
import android.app.Activity
import android.app.admin.DeviceAdminReceiver
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class ThothLockAdmin : DeviceAdminReceiver()

class ThothNavigationService : AccessibilityService() {
    companion object { internal var active: ThothNavigationService? = null }
    override fun onServiceConnected() { active = this }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit
    override fun onInterrupt() = Unit
    override fun onDestroy() {
        if (active === this) active = null
        super.onDestroy()
    }
}

/** Private APK. Actions are user-initiated from a foreground task card. */
internal object ThothDeviceActions {
    fun register(activity: Activity, engine: FlutterEngine) {
        val admin = ComponentName(activity, ThothLockAdmin::class.java)
        val policy = activity.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
        MethodChannel(engine.dartExecutor.binaryMessenger, "thothcraft/private-controls")
            .setMethodCallHandler { call, result ->
                val nav = ThothNavigationService.active
                if (call.method == "status") {
                    result.success(mapOf("navigation" to (nav != null), "lock" to policy.isAdminActive(admin)))
                    return@setMethodCallHandler
                }
                if (!activity.hasWindowFocus()) {
                    result.error("foreground", "Open the task on this phone to continue.", null)
                    return@setMethodCallHandler
                }
                try {
                    when (call.method) {
                        "accessibility" -> {
                            activity.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                            result.success(true)
                        }
                        "admin" -> {
                            activity.startActivity(Intent(DevicePolicyManager.ACTION_ADD_DEVICE_ADMIN)
                                .putExtra(DevicePolicyManager.EXTRA_DEVICE_ADMIN, admin)
                                .putExtra(DevicePolicyManager.EXTRA_ADD_EXPLANATION,
                                    "Allow screen locking from a task you confirm on this phone."))
                            result.success(true)
                        }
                        "removeAdmin" -> { policy.removeActiveAdmin(admin); result.success(true) }
                        "home", "recents" -> {
                            val action = if (call.method == "home") AccessibilityService.GLOBAL_ACTION_HOME
                                         else AccessibilityService.GLOBAL_ACTION_RECENTS
                            result.success(nav?.performGlobalAction(action) == true)
                        }
                        "lock" -> {
                            if (policy.isAdminActive(admin)) { policy.lockNow(); result.success(true) }
                            else result.success(false)
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("permission", "Check phone permissions in Settings.", null)
                }
            }
    }
}
