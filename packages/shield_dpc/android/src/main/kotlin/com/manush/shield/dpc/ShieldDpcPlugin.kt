package com.manush.shield.dpc

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Bridge between Dart (lib/shield_dpc.dart) and Dpc.kt.
 *
 * Registered on every Flutter engine — including the background engine the
 * workmanager plugin starts for periodic check-ins — so policies and commands
 * work while the agent's screen is closed.
 *
 * Adding a feature = one method in Dpc.kt + one `"name" ->` line below + one
 * Dart method in shield_dpc.dart.
 */
class ShieldDpcPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {

    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private var activity: Activity? = null
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "manush.shield/dpc")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) { activity = binding.activity }
    override fun onDetachedFromActivityForConfigChanges() { activity = null }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) { activity = binding.activity }
    override fun onDetachedFromActivity() { activity = null }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val dpc = Dpc(context)
        try {
            when (call.method) {
                // ── status / info ──
                "status" -> result.success(dpc.status())
                "deviceInfo" -> result.success(dpc.deviceInfo())
                "complianceState" -> result.success(dpc.complianceState())
                "provisioningExtras" -> result.success(ProvisioningStore.read(context))
                "clearProvisioningExtras" -> { ProvisioningStore.clear(context); result.success(null) }
                "grantSelfPermissions" -> { dpc.grantSelfPermissions(); result.success(null) }

                // ── restrictions ──
                "setUserRestriction" -> {
                    dpc.setUserRestriction(call.arg("key"), call.arg("enabled"))
                    result.success(null)
                }
                "setCameraDisabled" -> { dpc.setCameraDisabled(call.arg("disabled")); result.success(null) }
                "setMicrophoneDisabled" -> { dpc.setMicrophoneDisabled(call.arg("disabled")); result.success(null) }
                "setScreenCaptureDisabled" -> { dpc.setScreenCaptureDisabled(call.arg("disabled")); result.success(null) }
                "setLocationMode" -> { dpc.setLocationMode(call.arg("mode")); result.success(null) }
                "setPasswordPolicy" -> {
                    dpc.setPasswordPolicy(call.arg("complexity"), call.arg("maxInactivitySeconds"))
                    result.success(null)
                }
                "isPasswordSufficient" -> result.success(dpc.isPasswordSufficient())
                "promptSetPassword" -> { dpc.promptSetPassword(); result.success(null) }
                "setSystemUpdatePolicy" -> {
                    dpc.setSystemUpdatePolicy(call.arg("type"), call.arg("startMinutes"), call.arg("endMinutes"))
                    result.success(null)
                }

                // ── permissions ──
                "setPermissionPolicy" -> { dpc.setPermissionPolicy(call.arg("policy")); result.success(null) }
                "setPermissionGrant" -> result.success(
                    dpc.setPermissionGrant(call.arg("packageName"), call.arg("permission"), call.arg("policy")),
                )
                "setAllPermissions" -> result.success(dpc.setAllPermissions(call.arg("packageName"), call.arg("policy")))

                // ── apps ──
                "installedApps" -> background(result) { dpc.installedApps() }
                "installedVersionCode" -> result.success(dpc.installedVersionCode(call.arg("packageName")))
                "setAppHidden" -> result.success(dpc.setAppHidden(call.arg("packageName"), call.arg("hidden")))
                "setUninstallBlocked" -> {
                    dpc.setUninstallBlocked(call.arg("packageName"), call.arg("blocked"))
                    result.success(null)
                }
                "setUserControlDisabledPackages" -> {
                    dpc.setUserControlDisabledPackages(call.arg("packages"))
                    result.success(null)
                }
                "setApplicationRestrictions" -> {
                    dpc.setApplicationRestrictions(call.arg("packageName"), call.arg("values"))
                    result.success(null)
                }
                "enqueueInstall" -> background(result) {
                    AppInstaller.enqueue(
                        context,
                        call.arg("packageName"),
                        call.arg("url"),
                        call.arg("label"),
                        call.arg<Number>("versionCode").toLong(),
                        call.arg("isUpdate"),
                    )
                    null
                }
                "keepInstalls" -> background(result) {
                    AppInstaller.keepOnly(context, call.arg("packages"))
                    null
                }
                "installs" -> background(result) { AppInstaller.snapshot(context) }
                "retryInstall" -> background(result) { AppInstaller.retry(context, call.arg("packageName")) }
                "enableDarkMode" -> result.success(dpc.enableDarkMode())
                "setWallpaper" -> background(result) {
                    dpc.setWallpaper(call.arg("bytes"), call.arg("home"), call.arg("lock"))
                    null
                }

                // ── device commands ──
                "lockNow" -> { dpc.lockNow(); result.success(null) }
                "reboot" -> { dpc.reboot(); result.success(null) }
                "wipe" -> { dpc.wipe(call.argument<String>("reason")); result.success(null) }
                "setLockScreenMessage" -> { dpc.setLockScreenMessage(call.argument<String>("message")); result.success(null) }
                "clearAppData" -> dpc.clearAppData(call.arg("packageName")) { ok -> main.post { result.success(ok) } }

                // ── quarantine ──
                "startQuarantine" -> {
                    val target = dpc.startQuarantine(call.argument<String>("kioskPackage"))
                    if (target == context.packageName) {
                        // startLockTask only works while our screen is in front; otherwise relaunch it pinned.
                        try {
                            activity?.startLockTask() ?: dpc.launchSelfLocked()
                        } catch (e: IllegalArgumentException) {
                            dpc.launchSelfLocked()
                        }
                    }
                    result.success(target)
                }
                "stopQuarantine" -> {
                    try { activity?.stopLockTask() } catch (_: Exception) {}
                    dpc.stopQuarantine()
                    result.success(null)
                }

                // ── policy-update notification ──
                "updateNotification" -> {
                    when (call.argument<String>("state")) {
                        "progress" -> UpdateNotifier.showProgress(context, call.argument<String>("text") ?: "")
                        "done" -> UpdateNotifier.showDone(context, call.argument<String>("text") ?: "")
                        else -> UpdateNotifier.clear(context)
                    }
                    result.success(null)
                }

                // ── kiosk ──
                "setKiosk" -> {
                    dpc.setKiosk(
                        call.arg("enabled"),
                        call.arg("packages"),
                        call.arg("settingsBlocked"),
                        call.arg("statusBarDisabled"),
                        call.arg("powerButtonBlocked"),
                        call.argument<Boolean>("dataPanel") ?: false,
                    )
                    result.success(null)
                }
                "startKioskLockTask" -> {
                    // Only works while our screen is in front and the agent is in the lock-task list.
                    try { activity?.startLockTask() } catch (_: Exception) {}
                    result.success(null)
                }
                "goHome" -> { dpc.goHome(); result.success(null) }
                "openNormalLauncher" -> { dpc.openNormalLauncher(); result.success(null) }
                "finishKioskExit" -> { dpc.finishKioskExit(); result.success(null) }
                "exitLockTask" -> {
                    // Leaves kiosk / pinning for our own screen (works only while it is in front).
                    try { activity?.stopLockTask() } catch (_: Exception) {}
                    result.success(null)
                }
                "launchableApps" -> background(result) { dpc.launchableApps(call.arg("packages")) }
                "resolveBuiltInApps" -> result.success(dpc.resolveBuiltInApps(call.arg("functions")))
                "launchApp" -> { dpc.launchApp(call.arg("packageName")); result.success(null) }
                "quickSettings" -> background(result) { QuickSettings(context).state() }
                "setQuickSetting" -> background(result) {
                    val qs = QuickSettings(context)
                    when (val kind = call.arg<String>("kind")) {
                        "WIFI" -> qs.setWifi(call.arg("on"))
                        "BLUETOOTH" -> qs.setBluetooth(call.arg("on"))
                        "LOCATION" -> qs.setLocation(call.arg("on"))
                        "VOLUME" -> qs.setVolume(call.arg("stream"), call.arg("level"))
                        "BRIGHTNESS" -> qs.setBrightness(call.arg("level"), call.arg("auto"))
                        else -> throw IllegalArgumentException("Unknown setting $kind")
                    }
                    null
                }
                "scanWifi" -> background(result) { QuickSettings(context).scanWifi() }
                "connectWifi" -> background(result) {
                    QuickSettings(context).connectWifi(call.arg("ssid"), call.argument<String>("password"))
                    null
                }
                "openSettingsShortcut" -> { dpc.openSettingsShortcut(call.arg("kind")); result.success(null) }

                // ── development ──
                "clearDeviceOwner" -> { dpc.clearDeviceOwner(); result.success(null) }

                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            Log.w(ShieldAdminReceiver.TAG, "${call.method} failed: ${e.javaClass.simpleName}: ${e.message}")
            result.error(e.javaClass.simpleName, e.message ?: e.toString(), null)
        }
    }

    /** Slow work (file copy, package scan) off the main thread. */
    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        io.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                Log.w(ShieldAdminReceiver.TAG, "Background call failed: ${e.message}")
                main.post { result.error(e.javaClass.simpleName, e.message ?: e.toString(), null) }
            }
        }
    }
}

/** Required argument, typed. Throws IllegalArgumentException when missing. */
private inline fun <reified T> MethodCall.arg(name: String): T {
    val value = argument<Any?>(name) ?: throw IllegalArgumentException("Missing argument '$name'")
    @Suppress("UNCHECKED_CAST")
    return when {
        T::class == Int::class && value is Number -> value.toInt() as T
        else -> value as T
    }
}
