package com.agile.app.jao

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.telephony.TelephonyManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Native Android helper for inspecting radio toggles (Mobile Data / Wi-Fi /
 * Airplane Mode / Location Service), evaluating all 8 required permissions &
 * system settings accurately across Android 8-16 (including Samsung One UI),
 * and launching exact system settings screens.
 */
class DevicePermissionsChannelHandler(private val activity: Activity) {
    companion object {
        const val CHANNEL = "com.agile.app.jao/device_permissions"
    }

    private var methodChannel: MethodChannel? = null

    fun register(flutterEngine: FlutterEngine) {
        methodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                handleMethodCall(call, result)
            }
        }
    }

    fun dispose() {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "getDeviceState" -> result.success(buildDeviceState())
                "openInternetSettings" -> result.success(openInternetSettings())
                "openWifiSettings" -> result.success(
                    launchWithFallbacks(
                        Intent(Settings.ACTION_WIFI_SETTINGS),
                        Intent(Settings.ACTION_WIRELESS_SETTINGS),
                        Intent(Settings.ACTION_SETTINGS)
                    )
                )
                "openMobileDataSettings" -> result.success(
                    launchWithFallbacks(
                        Intent(Settings.ACTION_DATA_ROAMING_SETTINGS),
                        Intent(Settings.ACTION_WIRELESS_SETTINGS),
                        Intent(Settings.ACTION_SETTINGS)
                    )
                )
                "openLocationSettings" -> result.success(
                    launchWithFallbacks(
                        Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS),
                        Intent(Settings.ACTION_SETTINGS)
                    )
                )
                "openNotificationSettings" -> result.success(openNotificationSettings())
                "openUnusedAppSettings" -> result.success(openUnusedAppSettings())
                "openBatterySettings" -> {
                    val directDialog = call.argument<Boolean>("directDialog") ?: true
                    result.success(openBatterySettings(directDialog))
                }
                "openInstallUnknownAppsSettings" -> result.success(openInstallUnknownAppsSettings())
                "openAppSettings" -> result.success(openAppDetailsSettings())
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("DEVICE_SETTINGS_ERROR", e.message, null)
        }
    }

    private fun buildDeviceState(): Map<String, Any> {
        val ctx = activity.applicationContext
        val pm = ctx.packageManager
        val pkg = ctx.packageName
        val sdk = Build.VERSION.SDK_INT

        val isAirplaneModeOn = try {
            Settings.Global.getInt(ctx.contentResolver, Settings.Global.AIRPLANE_MODE_ON, 0) == 1
        } catch (_: Exception) {
            false
        }

        val hasCellularHardware = try {
            pm.hasSystemFeature(PackageManager.FEATURE_TELEPHONY)
        } catch (_: Exception) {
            false
        }

        val isWifiEnabled = checkWifiEnabled(ctx)
        val isMobileDataEnabled = if (isAirplaneModeOn) false else checkMobileDataEnabled(ctx)
        val isLocationServiceEnabled = checkLocationServiceEnabled(ctx)

        // 1. Notifications
        val notificationGranted = checkNotificationsGranted(ctx)

        // 2. Camera
        val cameraGranted = hasPermission(ctx, Manifest.permission.CAMERA)

        // 3. Location (Allow all the time)
        val fineLocation = hasPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION)
        val coarseLocation = hasPermission(ctx, Manifest.permission.ACCESS_COARSE_LOCATION)
        val locationWhenInUseGranted = fineLocation || coarseLocation
        val locationAlwaysGranted = if (sdk >= Build.VERSION_CODES.Q) {
            locationWhenInUseGranted && hasPermission(ctx, Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        } else {
            locationWhenInUseGranted
        }

        // 4. Phone
        val phoneGranted = hasPermission(ctx, Manifest.permission.READ_PHONE_STATE)

        // 5. Photos and Videos (Always allow all)
        val photosVideosStatus = checkPhotosVideosStatus(ctx)

        // 6. Turn off "Manage app if unused" (Auto-revoke permissions / hibernation)
        val unusedAppSupported = sdk >= Build.VERSION_CODES.R
        val unusedAppDisabled = if (sdk >= Build.VERSION_CODES.R) {
            try {
                pm.isAutoRevokeWhitelisted
            } catch (_: Exception) {
                false
            }
        } else {
            true
        }

        // 7. Battery Unrestricted
        val batteryUnrestricted = if (sdk >= Build.VERSION_CODES.M) {
            try {
                val powerManager = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
                powerManager?.isIgnoringBatteryOptimizations(pkg) == true
            } catch (_: Exception) {
                false
            }
        } else {
            true
        }

        // 8. Install Unknown Apps
        val installUnknownAppsAllowed = if (sdk >= Build.VERSION_CODES.O) {
            try {
                pm.canRequestPackageInstalls()
            } catch (_: Exception) {
                false
            }
        } else {
            true
        }

        return mapOf(
            "sdkInt" to sdk,
            "isAirplaneModeOn" to isAirplaneModeOn,
            "hasCellularHardware" to hasCellularHardware,
            "isWifiEnabled" to isWifiEnabled,
            "isMobileDataEnabled" to isMobileDataEnabled,
            "isLocationServiceEnabled" to isLocationServiceEnabled,
            "notificationGranted" to notificationGranted,
            "cameraGranted" to cameraGranted,
            "locationWhenInUseGranted" to locationWhenInUseGranted,
            "locationFineGranted" to fineLocation,
            "locationAlwaysGranted" to locationAlwaysGranted,
            "phoneGranted" to phoneGranted,
            "photosVideosStatus" to photosVideosStatus,
            "unusedAppSupported" to unusedAppSupported,
            "unusedAppDisabled" to unusedAppDisabled,
            "batteryUnrestricted" to batteryUnrestricted,
            "installUnknownAppsAllowed" to installUnknownAppsAllowed
        )
    }

    private fun hasPermission(ctx: Context, permission: String): Boolean {
        return ctx.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    }

    private fun checkNotificationsGranted(ctx: Context): Boolean {
        val runtimeOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            hasPermission(ctx, Manifest.permission.POST_NOTIFICATIONS)
        } else {
            true
        }
        val nmOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            try {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                nm?.areNotificationsEnabled() != false
            } catch (_: Exception) {
                true
            }
        } else {
            true
        }
        return runtimeOk && nmOk
    }

    private fun checkPhotosVideosStatus(ctx: Context): String {
        val sdk = Build.VERSION.SDK_INT
        return if (sdk >= Build.VERSION_CODES.TIRAMISU) {
            val images = hasPermission(ctx, Manifest.permission.READ_MEDIA_IMAGES)
            val videos = hasPermission(ctx, Manifest.permission.READ_MEDIA_VIDEO)
            val partial = if (sdk >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                hasPermission(ctx, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            } else {
                false
            }
            when {
                images && videos -> "granted"
                images || videos || partial -> "limited"
                else -> "denied"
            }
        } else {
            if (hasPermission(ctx, Manifest.permission.READ_EXTERNAL_STORAGE)) {
                "granted"
            } else {
                "denied"
            }
        }
    }

    private fun checkWifiEnabled(ctx: Context): Boolean {
        try {
            val wifiManager = ctx.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            if (wifiManager?.isWifiEnabled == true) {
                return true
            }
        } catch (_: Exception) {
        }
        return hasActiveTransport(ctx, NetworkCapabilities.TRANSPORT_WIFI)
    }

    @SuppressLint("MissingPermission")
    private fun checkMobileDataEnabled(ctx: Context): Boolean {
        if (hasActiveTransport(ctx, NetworkCapabilities.TRANSPORT_CELLULAR)) {
            return true
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                val tm = ctx.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
                if (tm != null && tm.simState != TelephonyManager.SIM_STATE_ABSENT) {
                    if (tm.isDataEnabled) {
                        return true
                    }
                }
            } catch (_: SecurityException) {
                // Fall through to Settings.Global check when READ_PHONE_STATE is not granted yet.
            } catch (_: Exception) {
            }
        }
        val keys = listOf("mobile_data", "mobile_data1", "mobile_data2")
        for (key in keys) {
            try {
                if (Settings.Global.getInt(ctx.contentResolver, key, 0) == 1) {
                    return true
                }
            } catch (_: Exception) {
            }
        }
        return false
    }

    private fun hasActiveTransport(ctx: Context, transport: Int): Boolean {
        return try {
            val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            val network = cm?.activeNetwork ?: return false
            val caps = cm.getNetworkCapabilities(network) ?: return false
            caps.hasTransport(transport)
        } catch (_: Exception) {
            false
        }
    }

    private fun checkLocationServiceEnabled(ctx: Context): Boolean {
        return try {
            val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
                ?: return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                lm.isLocationEnabled
            } else {
                @Suppress("DEPRECATION")
                lm.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                    lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun openInternetSettings(): Boolean {
        val intents = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            intents.add(Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY))
        }
        intents.add(Intent(Settings.ACTION_WIRELESS_SETTINGS))
        intents.add(Intent(Settings.ACTION_WIFI_SETTINGS))
        intents.add(Intent(Settings.ACTION_SETTINGS))
        return launchWithFallbacks(*intents.toTypedArray())
    }

    private fun openNotificationSettings(): Boolean {
        val intents = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            intents.add(
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
                }
            )
        }
        intents.add(buildAppDetailsIntent())
        return launchWithFallbacks(*intents.toTypedArray())
    }

    private fun openUnusedAppSettings(): Boolean {
        val intents = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            intents.add(
                Intent(Intent.ACTION_AUTO_REVOKE_PERMISSIONS).apply {
                    data = Uri.fromParts("package", activity.packageName, null)
                }
            )
        }
        intents.add(buildAppDetailsIntent())
        return launchWithFallbacks(*intents.toTypedArray())
    }

    @SuppressLint("BatteryLife")
    private fun openBatterySettings(directDialog: Boolean): Boolean {
        val intents = mutableListOf<Intent>()
        if (directDialog && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            intents.add(
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                    data = Uri.parse("package:${activity.packageName}")
                }
            )
        }
        intents.add(buildAppDetailsIntent())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            intents.add(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        }
        return launchWithFallbacks(*intents.toTypedArray())
    }

    private fun openInstallUnknownAppsSettings(): Boolean {
        val intents = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            intents.add(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                    data = Uri.parse("package:${activity.packageName}")
                }
            )
        }
        intents.add(buildAppDetailsIntent())
        return launchWithFallbacks(*intents.toTypedArray())
    }

    private fun openAppDetailsSettings(): Boolean {
        return launchWithFallbacks(
            buildAppDetailsIntent(),
            Intent(Settings.ACTION_SETTINGS)
        )
    }

    private fun buildAppDetailsIntent(): Intent {
        return Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.fromParts("package", activity.packageName, null)
        }
    }

    private fun launchWithFallbacks(vararg intents: Intent): Boolean {
        for (intent in intents) {
            try {
                activity.startActivity(intent)
                return true
            } catch (_: Exception) {
                // Try next fallback intent.
            }
        }
        return false
    }
}

