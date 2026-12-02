package com.manush.shield.dpc

import android.Manifest
import android.app.ActivityManager
import android.app.ActivityOptions
import android.app.admin.DevicePolicyManager
import android.app.UiModeManager
import android.app.WallpaperManager
import android.app.admin.SystemUpdatePolicy
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import java.io.ByteArrayOutputStream
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.PermissionInfo
import android.location.LocationManager
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.UserManager
import android.net.Uri
import android.provider.AlarmClock
import android.provider.ContactsContract
import android.provider.MediaStore
import android.provider.Settings
import android.provider.Telephony
import android.telecom.TelecomManager
import android.util.Log

/**
 * Every DevicePolicyManager / UserManager call the agent makes lives here.
 * Dart reaches it through ShieldDpcPlugin (method channel "manush.shield/dpc").
 *
 * Rule of thumb: methods throw on failure; the plugin turns exceptions into
 * Dart PlatformExceptions, and the Dart policy applier records them as
 * "policy failures" so the panel shows what didn't apply.
 */
class Dpc(private val context: Context) {

    private val dpm = context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
    private val admin = ShieldAdminReceiver.component(context)
    private val pm: PackageManager = context.packageManager

    // ─── Status ──────────────────────────────────────────

    val isDeviceOwner: Boolean get() = dpm.isDeviceOwnerApp(context.packageName)
    val isProfileOwner: Boolean get() = dpm.isProfileOwnerApp(context.packageName)

    fun status(): Map<String, Any?> = mapOf(
        // 0 = not pinned · 1 = locked by policy (kiosk / quarantine) · 2 = screen pinning
        "lockTaskState" to (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).lockTaskModeState,
        "agentUpdatedAt" to (packageInfo(context.packageName, 0)?.lastUpdateTime ?: 0L),
        "kioskHomeEnabled" to kioskHomeEnabled,
        "isDeviceOwner" to isDeviceOwner,
        "isProfileOwner" to isProfileOwner,
        "isAdminActive" to dpm.isAdminActive(admin),
        "packageName" to context.packageName,
        "adminComponent" to admin.flattenToString(),
        "sdkInt" to Build.VERSION.SDK_INT,
    )

    fun deviceInfo(): Map<String, Any?> {
        val serial: String? = try {
            if (isDeviceOwner || isProfileOwner) Build.getSerial() else null
        } catch (e: SecurityException) {
            null
        }
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        return mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "brand" to Build.BRAND,
            "model" to Build.MODEL,
            "androidVersion" to Build.VERSION.RELEASE,
            "apiLevel" to Build.VERSION.SDK_INT,
            "securityPatchLevel" to Build.VERSION.SECURITY_PATCH,
            "serialNumber" to serial?.takeIf { it.isNotBlank() && it != Build.UNKNOWN },
            "batteryLevel" to if (level >= 0 && scale > 0) (level * 100.0 / scale) else null,
        )
    }

    /** Facts the backend uses for compliance / anti-spoofing. */
    fun complianceState(): Map<String, Any?> {
        val resolver = context.contentResolver
        val lm = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val locationOn = if (Build.VERSION.SDK_INT >= 28) lm.isLocationEnabled
        else lm.isProviderEnabled(LocationManager.GPS_PROVIDER) || lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        return mapOf(
            "isDeviceOwner" to isDeviceOwner,
            "isProfileOwner" to isProfileOwner,
            "developerOptionsEnabled" to (Settings.Global.getInt(resolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1),
            "adbEnabled" to (Settings.Global.getInt(resolver, Settings.Global.ADB_ENABLED, 0) == 1),
            "locationEnabled" to locationOn,
            "autoTimeEnabled" to (Settings.Global.getInt(resolver, Settings.Global.AUTO_TIME, 1) == 1),
            "cameraDisabled" to dpm.getCameraDisabled(null),
            "restrictions" to activeRestrictions(),
        )
    }

    private fun activeRestrictions(): List<String> = try {
        val bundle = dpm.getUserRestrictions(admin)
        bundle.keySet().filter { bundle.getBoolean(it) }
    } catch (e: SecurityException) {
        emptyList()
    }

    // ─── Restrictions ────────────────────────────────────

    /** key = UserManager constant value, e.g. "no_debugging_features". */
    fun setUserRestriction(key: String, enabled: Boolean) {
        if (enabled) dpm.addUserRestriction(admin, key) else dpm.clearUserRestriction(admin, key)
    }

    fun setCameraDisabled(disabled: Boolean) = dpm.setCameraDisabled(admin, disabled)

    fun setScreenCaptureDisabled(disabled: Boolean) = dpm.setScreenCaptureDisabled(admin, disabled)

    /** ENFORCED = on and locked · DISABLED = off and locked · USER_CHOICE = user decides. */
    fun setLocationMode(mode: String) {
        val lock = mode != "USER_CHOICE"
        if (Build.VERSION.SDK_INT >= 28) setUserRestriction(UserManager.DISALLOW_CONFIG_LOCATION, false)
        when (mode) {
            "ENFORCED", "DISABLED" -> {
                val on = mode == "ENFORCED"
                if (Build.VERSION.SDK_INT >= 30) {
                    dpm.setLocationEnabled(admin, on)
                } else if (Build.VERSION.SDK_INT < 28) {
                    @Suppress("DEPRECATION")
                    dpm.setSecureSetting(
                        admin,
                        Settings.Secure.LOCATION_MODE,
                        (if (on) Settings.Secure.LOCATION_MODE_HIGH_ACCURACY else Settings.Secure.LOCATION_MODE_OFF).toString(),
                    )
                }
                // Android 9–10: can't switch it remotely; the agent reports "location off" instead.
            }
        }
        if (Build.VERSION.SDK_INT >= 28) setUserRestriction(UserManager.DISALLOW_CONFIG_LOCATION, lock)
    }

    fun setMicrophoneDisabled(disabled: Boolean) =
        setUserRestriction(UserManager.DISALLOW_UNMUTE_MICROPHONE, disabled)

    // ─── Permissions ─────────────────────────────────────

    /** PROMPT | GRANT | DENY — applies to runtime permission requests from every app. */
    fun setPermissionPolicy(policy: String) {
        dpm.setPermissionPolicy(
            admin,
            when (policy) {
                "GRANT" -> DevicePolicyManager.PERMISSION_POLICY_AUTO_GRANT
                "DENY" -> DevicePolicyManager.PERMISSION_POLICY_AUTO_DENY
                else -> DevicePolicyManager.PERMISSION_POLICY_PROMPT
            },
        )
    }

    /** policy: GRANT | DENY | PROMPT (PROMPT = back to the user's choice). Returns false if Android refused. */
    fun setPermissionGrant(packageName: String, permission: String, policy: String): Boolean {
        val state = when (policy) {
            "GRANT" -> DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED
            "DENY" -> DevicePolicyManager.PERMISSION_GRANT_STATE_DENIED
            else -> DevicePolicyManager.PERMISSION_GRANT_STATE_DEFAULT
        }
        // Granting location again makes Android show "Location can be accessed" again — on every sync.
        if (dpm.getPermissionGrantState(admin, packageName, permission) == state) return true
        return dpm.setPermissionGrantState(admin, packageName, permission, state)
    }

    /** Applies one policy to every dangerous permission the app requests. Returns permissions that failed. */
    fun setAllPermissions(packageName: String, policy: String): List<String> {
        val info = packageInfo(packageName, PackageManager.GET_PERMISSIONS) ?: return emptyList()
        val failed = mutableListOf<String>()
        for (permission in info.requestedPermissions ?: emptyArray()) {
            if (!isDangerous(permission)) continue
            try {
                if (!setPermissionGrant(packageName, permission, policy)) failed += permission
            } catch (e: Exception) {
                failed += permission
            }
        }
        return failed
    }

    private fun isDangerous(permission: String): Boolean = try {
        val p = pm.getPermissionInfo(permission, 0)
        val base = if (Build.VERSION.SDK_INT >= 28) p.protection else @Suppress("DEPRECATION") p.protectionLevel and PermissionInfo.PROTECTION_MASK_BASE
        base == PermissionInfo.PROTECTION_DANGEROUS
    } catch (e: PackageManager.NameNotFoundException) {
        false
    }

    /** Location (incl. background) + phone state for the agent itself. */
    fun grantSelfPermissions() {
        if (!isDeviceOwner && !isProfileOwner) return
        val own = mutableListOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_COARSE_LOCATION,
            Manifest.permission.READ_PHONE_STATE,
        )
        if (Build.VERSION.SDK_INT >= 29) own += Manifest.permission.ACCESS_BACKGROUND_LOCATION
        if (Build.VERSION.SDK_INT >= 31) own += Manifest.permission.BLUETOOTH_CONNECT
        if (Build.VERSION.SDK_INT >= 33) own += Manifest.permission.POST_NOTIFICATIONS
        for (permission in own) {
            try {
                setPermissionGrant(context.packageName, permission, "GRANT")
            } catch (e: Exception) {
                Log.w(ShieldAdminReceiver.TAG, "Self-grant $permission failed: ${e.message}")
            }
        }
    }

    // ─── Apps ────────────────────────────────────────────

    /** Every package incl. hidden ones (hidden apps look "uninstalled" to a normal query). */
    fun installedApps(): List<Map<String, Any?>> {
        @Suppress("DEPRECATION")
        val flags = PackageManager.MATCH_UNINSTALLED_PACKAGES
        val packages: List<PackageInfo> = if (Build.VERSION.SDK_INT >= 33) {
            pm.getInstalledPackages(PackageManager.PackageInfoFlags.of(flags.toLong()))
        } else {
            @Suppress("DEPRECATION")
            pm.getInstalledPackages(flags)
        }
        return packages.mapNotNull { p ->
            val app = p.applicationInfo ?: return@mapNotNull null
            val hidden = isHidden(p.packageName)
            // Skip apps that are genuinely uninstalled (kept data only), not just hidden.
            val installed = (app.flags and ApplicationInfo.FLAG_INSTALLED) != 0
            if (!installed && !hidden) return@mapNotNull null
            mapOf(
                "packageName" to p.packageName,
                "displayName" to app.loadLabel(pm).toString(),
                "versionName" to p.versionName,
                "versionCode" to if (Build.VERSION.SDK_INT >= 28) p.longVersionCode.toInt() else @Suppress("DEPRECATION") p.versionCode,
                "system" to ((app.flags and ApplicationInfo.FLAG_SYSTEM) != 0),
                "launchable" to (pm.getLaunchIntentForPackage(p.packageName) != null),
                "hidden" to hidden,
            )
        }
    }

    fun installedVersionCode(packageName: String): Long? {
        val info = packageInfo(packageName, 0) ?: return null
        return if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else @Suppress("DEPRECATION") info.versionCode.toLong()
    }

    private fun packageInfo(packageName: String, flags: Int): PackageInfo? = try {
        @Suppress("DEPRECATION")
        val all = flags or PackageManager.MATCH_UNINSTALLED_PACKAGES
        if (Build.VERSION.SDK_INT >= 33) pm.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(all.toLong()))
        else @Suppress("DEPRECATION") pm.getPackageInfo(packageName, all)
    } catch (e: PackageManager.NameNotFoundException) {
        null
    }

    fun isHidden(packageName: String): Boolean = try {
        dpm.isApplicationHidden(admin, packageName)
    } catch (e: Exception) {
        false
    }

    /** Hidden = can't be opened or seen, data kept. Returns false if Android refused (e.g. not installed). */
    fun setAppHidden(packageName: String, hidden: Boolean): Boolean {
        if (packageName == context.packageName) return false
        return dpm.setApplicationHidden(admin, packageName, hidden)
    }

    fun setUninstallBlocked(packageName: String, blocked: Boolean) =
        dpm.setUninstallBlocked(admin, packageName, blocked)

    /** Android 11+: user can't force-stop or clear data of these apps. */
    fun setUserControlDisabledPackages(packages: List<String>) {
        if (Build.VERSION.SDK_INT >= 30) dpm.setUserControlDisabledPackages(admin, packages)
    }

    /** Managed configuration for an app (field app credentials etc.). Values: String / Int / Boolean. */
    fun setApplicationRestrictions(packageName: String, values: Map<String, Any?>) {
        val bundle = Bundle()
        for ((key, value) in values) {
            when (value) {
                is Boolean -> bundle.putBoolean(key, value)
                is Int -> bundle.putInt(key, value)
                is Long -> bundle.putInt(key, value.toInt())
                is Double -> bundle.putString(key, value.toString())
                // e.g. Chrome's URLBlocklist / URLAllowlist expect a string array
                is List<*> -> bundle.putStringArray(key, value.map { it.toString() }.toTypedArray())
                null -> {}
                else -> bundle.putString(key, value.toString())
            }
        }
        dpm.setApplicationRestrictions(admin, packageName, bundle)
    }

    // ─── Device ──────────────────────────────────────────

    /** complexity NONE|LOW|MEDIUM|HIGH; maxInactivitySeconds 0 = device default. */
    fun setPasswordPolicy(complexity: String, maxInactivitySeconds: Int) {
        if (Build.VERSION.SDK_INT >= 31) {
            dpm.requiredPasswordComplexity = when (complexity) {
                "LOW" -> DevicePolicyManager.PASSWORD_COMPLEXITY_LOW
                "MEDIUM" -> DevicePolicyManager.PASSWORD_COMPLEXITY_MEDIUM
                "HIGH" -> DevicePolicyManager.PASSWORD_COMPLEXITY_HIGH
                else -> DevicePolicyManager.PASSWORD_COMPLEXITY_NONE
            }
        } else {
            @Suppress("DEPRECATION")
            dpm.setPasswordQuality(
                admin,
                when (complexity) {
                    "LOW" -> DevicePolicyManager.PASSWORD_QUALITY_SOMETHING
                    "MEDIUM" -> DevicePolicyManager.PASSWORD_QUALITY_NUMERIC_COMPLEX
                    "HIGH" -> DevicePolicyManager.PASSWORD_QUALITY_ALPHANUMERIC
                    else -> DevicePolicyManager.PASSWORD_QUALITY_UNSPECIFIED
                },
            )
        }
        dpm.setMaximumTimeToLock(admin, maxInactivitySeconds * 1000L)
    }

    /** True when the user's current screen lock meets the required strength. */
    fun isPasswordSufficient(): Boolean = dpm.isActivePasswordSufficient

    /** Opens Android's "Set screen lock" screen (respects the required strength). */
    fun promptSetPassword() {
        val intent = Intent(DevicePolicyManager.ACTION_SET_NEW_PASSWORD).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
    }

    /** DEFAULT | AUTOMATIC | WINDOWED | POSTPONE */
    fun setSystemUpdatePolicy(type: String, startMinutes: Int, endMinutes: Int) {
        dpm.setSystemUpdatePolicy(
            admin,
            when (type) {
                "AUTOMATIC" -> SystemUpdatePolicy.createAutomaticInstallPolicy()
                "WINDOWED" -> SystemUpdatePolicy.createWindowedInstallPolicy(startMinutes, endMinutes)
                "POSTPONE" -> SystemUpdatePolicy.createPostponeInstallPolicy()
                else -> null
            },
        )
    }

    /** Home and/or lock-screen wallpaper from image bytes (JPEG/PNG). */
    fun setWallpaper(bytes: ByteArray, home: Boolean, lock: Boolean) {
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            ?: throw IllegalArgumentException("Not a valid image")
        var which = 0
        if (home) which = which or WallpaperManager.FLAG_SYSTEM
        if (lock) which = which or WallpaperManager.FLAG_LOCK
        if (which == 0) return
        WallpaperManager.getInstance(context).setBitmap(bitmap, null, true, which)
    }

    /**
     * Switches the whole phone to dark mode. Many Android builds reserve this for
     * system apps (MODIFY_DAY_NIGHT_MODE); then nothing changes and we return false.
     * Returns true when the phone is in dark mode afterwards.
     */
    fun enableDarkMode(): Boolean {
        val ui = context.getSystemService(Context.UI_MODE_SERVICE) as UiModeManager
        if (ui.nightMode == UiModeManager.MODE_NIGHT_YES) return true
        try {
            ui.nightMode = UiModeManager.MODE_NIGHT_YES
        } catch (e: SecurityException) {
            Log.w(ShieldAdminReceiver.TAG, "Dark mode not allowed: ${e.message}")
        }
        return ui.nightMode == UiModeManager.MODE_NIGHT_YES
    }

    /** Text on the lock screen (lost mode). null clears it. */
    fun setLockScreenMessage(message: String?) {
        if (isDeviceOwner) dpm.setDeviceOwnerLockScreenInfo(admin, message)
    }

    fun lockNow() = dpm.lockNow()

    fun reboot() = dpm.reboot(admin)

    fun wipe(reason: String?) {
        if (Build.VERSION.SDK_INT >= 28 && !reason.isNullOrBlank()) dpm.wipeData(0, reason) else dpm.wipeData(0)
    }

    fun clearAppData(packageName: String, done: (Boolean) -> Unit) {
        if (Build.VERSION.SDK_INT < 28) throw UnsupportedOperationException("Clear app data needs Android 9+")
        dpm.clearApplicationUserData(admin, packageName, context.mainExecutor) { _, ok -> done(ok) }
    }

    // ─── Quarantine (lock task) ──────────────────────────

    /**
     * Pins the phone to one app. With a field app: that app (Android 9+);
     * otherwise the agent itself shows its quarantine screen.
     * Returns the package that should be in front.
     */
    fun startQuarantine(kioskPackage: String?): String {
        val target = kioskPackage?.takeIf { packageInfo(it, 0) != null && Build.VERSION.SDK_INT >= 28 }
            ?: context.packageName
        dpm.setLockTaskPackages(admin, arrayOf(context.packageName, target).distinct().toTypedArray())
        if (Build.VERSION.SDK_INT >= 28) {
            dpm.setLockTaskFeatures(admin, DevicePolicyManager.LOCK_TASK_FEATURE_NONE)
        }
        if (target != context.packageName) {
            val launch = pm.getLaunchIntentForPackage(target)?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (launch != null) {
                val options = ActivityOptions.makeBasic().setLockTaskEnabled(true)
                context.startActivity(launch, options.toBundle())
            }
        }
        return target
    }

    /** Background check-in: bring the agent's quarantine screen to the front, pinned (Android 9+). */
    fun launchSelfLocked() {
        val launch = pm.getLaunchIntentForPackage(context.packageName)?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) ?: return
        if (Build.VERSION.SDK_INT >= 28) {
            context.startActivity(launch, ActivityOptions.makeBasic().setLockTaskEnabled(true).toBundle())
        } else {
            context.startActivity(launch)
        }
    }

    // ─── Kiosk ───────────────────────────────────────────

    /** App manifest alias that makes the agent a HOME app (disabled outside kiosk). */
    private val kioskHome get() = ComponentName(context.packageName, "${context.packageName}.KioskHome")

    /**
     * Kiosk on: the agent is the only home screen, and lock-task mode allows just
     * [packages] (+ the agent, + Settings unless blocked). Survives reboots.
     * Kiosk off: everything back to the phone's normal launcher.
     */
    fun setKiosk(
        enabled: Boolean,
        packages: List<String>,
        settingsBlocked: Boolean,
        statusBarDisabled: Boolean,
        powerButtonBlocked: Boolean,
        dataPanel: Boolean = false,
    ) {
        if (!enabled) {
            dpm.clearPackagePersistentPreferredActivities(admin, context.packageName)
            dpm.setLockTaskPackages(admin, arrayOf())
            try { dpm.setStatusBarDisabled(admin, false) } catch (_: Exception) {}
            // The KioskHome component stays enabled until finishKioskExit(): disabling it
            // makes Android close the agent's own screen, killing the sync that runs in it.
            // Until then, name the normal launcher explicitly so Home shows no chooser.
            normalLauncher()?.let { dpm.addPersistentPreferredActivity(admin, homeFilter(), it) }
            return
        }
        enableKioskHome()

        val allowed = buildList {
            add(context.packageName)
            addAll(packages)
            // A required screen lock that isn't set yet: "Set screen lock" lives in Settings and
            // lock-task would block it. Dropped again by the first sync after the lock is set.
            // dataPanel: the kiosk's "Data" button opens Android's mobile-data panel, which is
            // part of Settings — lock-task must let it open, but no Settings tile is shown.
            if (!settingsBlocked || dataPanel || !dpm.isActivePasswordSufficient) {
                add("com.android.settings")
                settingsPackage()?.let { add(it) } // brands that ship Settings under another package
            }
        }.distinct()
        dpm.setLockTaskPackages(admin, allowed.toTypedArray())
        if (Build.VERSION.SDK_INT >= 28) {
            // HOME + recents to move between the allowed apps; keyguard keeps the screen lock working.
            var features = DevicePolicyManager.LOCK_TASK_FEATURE_HOME or
                DevicePolicyManager.LOCK_TASK_FEATURE_OVERVIEW or
                DevicePolicyManager.LOCK_TASK_FEATURE_KEYGUARD
            if (!statusBarDisabled) {
                features = features or DevicePolicyManager.LOCK_TASK_FEATURE_NOTIFICATIONS or
                    DevicePolicyManager.LOCK_TASK_FEATURE_SYSTEM_INFO
            }
            if (!powerButtonBlocked) features = features or DevicePolicyManager.LOCK_TASK_FEATURE_GLOBAL_ACTIONS
            dpm.setLockTaskFeatures(admin, features)
        }
        try { dpm.setStatusBarDisabled(admin, statusBarDisabled) } catch (_: Exception) {}
    }

    /**
     * Makes the agent the home screen without locking anything yet. Used right after
     * provisioning for kiosk enrollments, so the normal launcher never shows.
     */
    fun enableKioskHome() {
        pm.setComponentEnabledSetting(kioskHome, PackageManager.COMPONENT_ENABLED_STATE_ENABLED, PackageManager.DONT_KILL_APP)
        normalLauncher()?.let { dpm.clearPackagePersistentPreferredActivities(admin, it.packageName) }
        dpm.addPersistentPreferredActivity(admin, homeFilter(), kioskHome)
    }

    /** Last step of leaving kiosk, after the sync is done (it may close our own screen). */
    fun finishKioskExit() {
        pm.setComponentEnabledSetting(kioskHome, PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP)
        normalLauncher()?.let { dpm.clearPackagePersistentPreferredActivities(admin, it.packageName) }
    }

    /** Leaves the agent for the phone's normal launcher. */
    fun openNormalLauncher() {
        val launcher = normalLauncher() ?: return goHome()
        context.startActivity(
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
                .setComponent(launcher).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
    }

    private fun homeFilter() = IntentFilter(Intent.ACTION_MAIN).apply {
        addCategory(Intent.CATEGORY_HOME)
        addCategory(Intent.CATEGORY_DEFAULT)
    }

    /** The phone's own home app. Settings' boot-time fallback home has a negative priority. */
    private fun normalLauncher(): ComponentName? {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        @Suppress("DEPRECATION")
        return pm.queryIntentActivities(intent, 0)
            .filter { it.activityInfo.packageName != context.packageName && it.priority >= 0 }
            .maxByOrNull { if ((it.activityInfo.applicationInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0) 1 else 0 }
            ?.activityInfo?.let { ComponentName(it.packageName, it.name) }
    }

    private val kioskHomeEnabled: Boolean
        get() = pm.getComponentEnabledSetting(kioskHome) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED

    /**
     * Kiosk "built-in apps": finds THIS phone's app for each function, whatever the
     * brand (CAMERA → com.oplus.camera on realme, com.sec.android.app.camera on Samsung…).
     * Returns function → package; functions without an app are left out.
     */
    fun resolveBuiltInApps(functions: List<String>): Map<String, String> {
        val result = linkedMapOf<String, String>()
        for (function in functions) {
            val pkg = when (function) {
                "CAMERA" -> resolve(Intent(MediaStore.ACTION_IMAGE_CAPTURE))
                    ?: resolve(Intent(MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA))
                "PHONE" -> (context.getSystemService(Context.TELECOM_SERVICE) as? TelecomManager)?.defaultDialerPackage
                    ?: resolve(Intent(Intent.ACTION_DIAL))
                "MESSAGES" -> Telephony.Sms.getDefaultSmsPackage(context)
                    ?: resolve(Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:")))
                "CONTACTS" -> resolve(Intent.makeMainSelectorActivity(Intent.ACTION_MAIN, Intent.CATEGORY_APP_CONTACTS))
                    ?: resolve(Intent(Intent.ACTION_VIEW, ContactsContract.Contacts.CONTENT_URI))
                "GALLERY" -> resolve(Intent.makeMainSelectorActivity(Intent.ACTION_MAIN, Intent.CATEGORY_APP_GALLERY))
                "BROWSER" -> resolve(Intent.makeMainSelectorActivity(Intent.ACTION_MAIN, Intent.CATEGORY_APP_BROWSER))
                    ?: resolve(Intent(Intent.ACTION_VIEW, Uri.parse("https://example.com")))
                "CLOCK" -> resolve(Intent(AlarmClock.ACTION_SHOW_ALARMS))
                "CALCULATOR" -> resolve(Intent.makeMainSelectorActivity(Intent.ACTION_MAIN, Intent.CATEGORY_APP_CALCULATOR))
                else -> null
            }
            if (pkg != null && pkg != context.packageName) result[function] = pkg
        }
        return result
    }

    /**
     * The phone's default app for [intent]; when there is no default (Android would
     * show a chooser), the first matching system app, else the first match.
     */
    private fun resolve(intent: Intent): String? {
        @Suppress("DEPRECATION")
        val default = pm.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo?.packageName
        if (default != null && default != "android") return default
        @Suppress("DEPRECATION")
        val matches = pm.queryIntentActivities(intent, 0).map { it.activityInfo }
        return (matches.firstOrNull { (it.applicationInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0 } ?: matches.firstOrNull())
            ?.packageName
    }

    /** The package of THIS phone's Settings app. */
    private fun settingsPackage(): String? = resolve(Intent(Settings.ACTION_SETTINGS))

    /**
     * Kiosk quick settings (Android hides its Quick Settings panel in kiosk):
     * WIFI · INTERNET · BLUETOOTH · LOCATION · VOLUME · SETTINGS. Uses the
     * compact system panels on Android 10+, the full settings pages before that.
     */
    fun openSettingsShortcut(kind: String) {
        val panels = Build.VERSION.SDK_INT >= 29
        val action = when (kind) {
            "WIFI" -> if (panels) Settings.Panel.ACTION_WIFI else Settings.ACTION_WIFI_SETTINGS
            "INTERNET" -> if (panels) Settings.Panel.ACTION_INTERNET_CONNECTIVITY else Settings.ACTION_WIRELESS_SETTINGS
            "BLUETOOTH" -> Settings.ACTION_BLUETOOTH_SETTINGS
            "LOCATION" -> Settings.ACTION_LOCATION_SOURCE_SETTINGS
            "VOLUME" -> if (panels) Settings.Panel.ACTION_VOLUME else Settings.ACTION_SOUND_SETTINGS
            else -> Settings.ACTION_SETTINGS
        }
        context.startActivity(Intent(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    /** Opens the phone's home screen (the kiosk, or the normal launcher after kiosk ends). */
    fun goHome() {
        context.startActivity(
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
    }

    /** Label + 96px icon (PNG) of each launchable package, for the kiosk grid. */
    fun launchableApps(packages: List<String>): List<Map<String, Any?>> = packages.mapNotNull { pkg ->
        if (pm.getLaunchIntentForPackage(pkg) == null || isHidden(pkg)) return@mapNotNull null
        try {
            val info = pm.getApplicationInfo(pkg, 0)
            mapOf("packageName" to pkg, "label" to info.loadLabel(pm).toString(), "icon" to iconPng(info.loadIcon(pm)))
        } catch (e: Exception) {
            null
        }
    }

    private fun iconPng(drawable: android.graphics.drawable.Drawable, size: Int = 96): ByteArray {
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(canvas)
        return ByteArrayOutputStream().use { out ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            out.toByteArray()
        }
    }

    /** Opens an app; inside kiosk it stays in lock-task mode (Android 9+). */
    fun launchApp(packageName: String) {
        val launch = pm.getLaunchIntentForPackage(packageName)?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            ?: throw IllegalArgumentException("$packageName can't be opened")
        context.startActivity(launch)
    }

    fun stopQuarantine() {
        dpm.setLockTaskPackages(admin, arrayOf())
    }

    // ─── Development helper ──────────────────────────────

    /** Gives up device-owner rights (debug builds only — the Dart side guards it). */
    fun clearDeviceOwner() {
        if (isDeviceOwner) {
            @Suppress("DEPRECATION")
            dpm.clearDeviceOwnerApp(context.packageName)
        } else if (isProfileOwner) {
            @Suppress("DEPRECATION")
            dpm.clearProfileOwner(admin)
        }
    }
}
