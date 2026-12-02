package com.manush.shield.dpc

import android.annotation.SuppressLint
import android.app.admin.DevicePolicyManager
import android.bluetooth.BluetoothManager
import android.content.Context
import android.location.LocationManager
import android.media.AudioManager
import android.net.wifi.WifiConfiguration
import android.net.wifi.WifiManager
import android.os.Build
import android.os.UserManager
import android.provider.Settings

/**
 * The kiosk's own quick settings. Android's panels belong to the Settings app, so
 * using them would mean allowing Settings in kiosk. These calls don't: device
 * owners are exempt from the limits on switching Wi-Fi and Bluetooth.
 *
 * A control the policy locks (e.g. Wi-Fi changes blocked) reports `locked` and
 * refuses changes: being device owner must not become a way around the policy.
 */
@SuppressLint("MissingPermission") // granted by the agent itself (Dpc.grantSelfPermissions)
@Suppress("DEPRECATION")
class QuickSettings(private val context: Context) {
    private val admin = ShieldAdminReceiver.component(context)
    private val dpm = context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
    private val users = context.getSystemService(Context.USER_SERVICE) as UserManager
    private val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val bluetooth get() = (context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    private val wifiLocked get() = users.hasUserRestriction(UserManager.DISALLOW_CONFIG_WIFI)
    private val bluetoothLocked get() = users.hasUserRestriction(UserManager.DISALLOW_CONFIG_BLUETOOTH)

    /** Android 9–10 give device owners no way to switch location. */
    private val locationLocked
        get() = Build.VERSION.SDK_INT in 28..29 ||
            (Build.VERSION.SDK_INT >= 28 && users.hasUserRestriction(UserManager.DISALLOW_CONFIG_LOCATION))

    fun state(): Map<String, Any?> = mapOf(
        "wifi" to mapOf("on" to wifi.isWifiEnabled, "ssid" to currentSsid(), "locked" to wifiLocked),
        "bluetooth" to mapOf("on" to safe { bluetooth?.isEnabled }, "locked" to bluetoothLocked),
        "location" to mapOf("on" to locationOn(), "locked" to locationLocked),
        "volume" to STREAMS.mapValues { (_, stream) ->
            audio.getStreamVolume(stream).toDouble() / audio.getStreamMaxVolume(stream).coerceAtLeast(1)
        },
        "brightness" to mapOf(
            "level" to Settings.System.getInt(context.contentResolver, Settings.System.SCREEN_BRIGHTNESS, 128) / 255.0,
            "auto" to (Settings.System.getInt(context.contentResolver, Settings.System.SCREEN_BRIGHTNESS_MODE, 0) == 1),
            "locked" to (Build.VERSION.SDK_INT < 28),
        ),
    )

    fun setWifi(on: Boolean) {
        check(!wifiLocked) { "Wi-Fi is locked by the policy" }
        check(wifi.setWifiEnabled(on)) { "Android refused to switch Wi-Fi" }
    }

    fun setBluetooth(on: Boolean) {
        check(!bluetoothLocked) { "Bluetooth is locked by the policy" }
        val adapter = checkNotNull(bluetooth) { "No Bluetooth on this phone" }
        check(if (on) adapter.enable() else adapter.disable()) { "Android refused to switch Bluetooth" }
    }

    fun setLocation(on: Boolean) {
        check(!locationLocked) { "Location is locked" }
        if (Build.VERSION.SDK_INT >= 30) {
            dpm.setLocationEnabled(admin, on)
        } else {
            val mode = if (on) Settings.Secure.LOCATION_MODE_HIGH_ACCURACY else Settings.Secure.LOCATION_MODE_OFF
            dpm.setSecureSetting(admin, Settings.Secure.LOCATION_MODE, mode.toString())
        }
    }

    fun setVolume(stream: String, level: Double) {
        val id = requireNotNull(STREAMS[stream]) { "Unknown stream $stream" }
        val max = audio.getStreamMaxVolume(id)
        // Silencing the ringer needs Do-Not-Disturb access, so it stops at 1.
        val min = if (id == AudioManager.STREAM_MUSIC) 0 else 1
        audio.setStreamVolume(id, Math.round(level * max).toInt().coerceIn(min, max), 0)
    }

    fun setBrightness(level: Double, auto: Boolean) {
        check(Build.VERSION.SDK_INT >= 28) { "Brightness needs Android 9+" }
        dpm.setSystemSetting(admin, Settings.System.SCREEN_BRIGHTNESS_MODE, if (auto) "1" else "0")
        if (!auto) {
            // Never fully dark: the user must be able to see the slider again.
            dpm.setSystemSetting(admin, Settings.System.SCREEN_BRIGHTNESS, (level * 255).toInt().coerceIn(8, 255).toString())
        }
    }

    /** Networks in range, strongest first. Needs location on (an Android rule). */
    fun scanWifi(): List<Map<String, Any?>> {
        wifi.startScan()
        val saved = wifi.configuredNetworks.orEmpty().map { unquote(it.SSID) }.toSet()
        return wifi.scanResults.filter { !it.SSID.isNullOrBlank() }
            .sortedByDescending { it.level }
            .distinctBy { it.SSID }
            .map {
                mapOf(
                    "ssid" to it.SSID,
                    "level" to WifiManager.calculateSignalLevel(it.level, 4),
                    "secured" to isSecured(it.capabilities),
                    "supported" to isSupported(it.capabilities),
                    "saved" to (it.SSID in saved),
                )
            }
    }

    /** [password] null = open network, or one the phone already knows. */
    fun connectWifi(ssid: String, password: String?) {
        check(!wifiLocked) { "Wi-Fi is locked by the policy" }
        val known = wifi.configuredNetworks.orEmpty().firstOrNull { unquote(it.SSID) == ssid }
        val id = if (known != null && password == null) {
            known.networkId
        } else {
            val config = WifiConfiguration().apply {
                SSID = "\"$ssid\""
                if (password == null) {
                    allowedKeyManagement.set(WifiConfiguration.KeyMgmt.NONE)
                } else {
                    allowedKeyManagement.set(WifiConfiguration.KeyMgmt.WPA_PSK)
                    preSharedKey = "\"$password\""
                }
            }
            if (known != null) {
                config.networkId = known.networkId
                wifi.updateNetwork(config)
            } else {
                wifi.addNetwork(config)
            }
        }
        check(id != -1) { "Android refused this network (wrong password format?)" }
        wifi.disconnect()
        check(wifi.enableNetwork(id, true)) { "Could not connect to $ssid" }
        wifi.reconnect()
    }

    private fun locationOn(): Boolean {
        val lm = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        return if (Build.VERSION.SDK_INT >= 28) lm.isLocationEnabled else lm.isProviderEnabled(LocationManager.GPS_PROVIDER)
    }

    private fun currentSsid(): String? =
        safe { wifi.connectionInfo?.ssid }?.let(::unquote)?.takeIf { it.isNotBlank() && it != "<unknown ssid>" && it != "0x" }

    private fun isSecured(caps: String) = listOf("WPA", "WEP", "SAE", "EAP").any { it in caps }
    /** Open and WPA/WPA2 password networks. Enterprise, WEP and WPA3-only need the Settings app. */
    private fun isSupported(caps: String) = !isSecured(caps) || "PSK" in caps
    private fun unquote(s: String?) = s.orEmpty().removeSurrounding("\"")
    private fun <T> safe(f: () -> T): T? = try { f() } catch (e: Exception) { null }

    private companion object {
        val STREAMS = mapOf(
            "media" to AudioManager.STREAM_MUSIC,
            "ring" to AudioManager.STREAM_RING,
            "alarm" to AudioManager.STREAM_ALARM,
        )
    }
}
