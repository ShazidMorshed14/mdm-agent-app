package com.manush.shield.dpc

import android.app.admin.DeviceAdminReceiver
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.PersistableBundle
import android.util.Log

/**
 * The agent's device-admin component. Android talks to the DPC through it.
 *
 * Full component name (used by QR provisioning and `adb shell dpm set-device-owner`):
 *   com.manush.shield.agent/com.manush.shield.dpc.ShieldAdminReceiver
 */
class ShieldAdminReceiver : DeviceAdminReceiver() {

    override fun onEnabled(context: Context, intent: Intent) {
        Log.i(TAG, "Device admin enabled")
    }

    /**
     * Fired once provisioning (QR / NFC / managed profile) has finished.
     * Saves the admin extras (enrollment code + server URL from the QR) and
     * opens the agent so it can enroll itself with the backend.
     */
    override fun onProfileProvisioningComplete(context: Context, intent: Intent) {
        Log.i(TAG, "Provisioning complete")
        val extras: PersistableBundle? = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(
                DevicePolicyManager.EXTRA_PROVISIONING_ADMIN_EXTRAS_BUNDLE,
                PersistableBundle::class.java,
            )
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(DevicePolicyManager.EXTRA_PROVISIONING_ADMIN_EXTRAS_BUNDLE)
        }
        ProvisioningStore.save(context, extras)
        val dpc = Dpc(context)
        dpc.grantSelfPermissions()
        if (extras?.getString("kiosk") == "true") {
            // Kiosk policy: be the home screen from the start, then open as home (one
            // instance only), so the user goes setup → Manush Shield → kiosk.
            try {
                dpc.enableKioskHome()
                dpc.goHome()
                return
            } catch (e: Exception) {
                Log.w(TAG, "Kiosk home not ready: ${e.message}")
            }
        }
        launchAgent(context)
    }

    override fun onDisabled(context: Context, intent: Intent) {
        Log.w(TAG, "Device admin disabled")
    }

    companion object {
        const val TAG = "ShieldDpc"

        fun component(context: Context) = ComponentName(context, ShieldAdminReceiver::class.java)

        /** Device-owner apps are allowed to start activities from the background. */
        fun launchAgent(context: Context) {
            val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
            launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                context.startActivity(launch)
            } catch (e: Exception) {
                Log.w(TAG, "Could not open the agent after provisioning: ${e.message}")
            }
        }
    }
}
