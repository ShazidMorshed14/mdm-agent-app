package com.manush.shield.dpc

import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.PersistableBundle
import android.util.Log

/**
 * Android 12+ QR provisioning, step 1: "which mode do you want?"
 * We pick fully managed when it is offered, otherwise a work profile.
 */
class ProvisioningModeActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val extras = adminExtras(intent)
        ProvisioningStore.save(this, extras)

        val allowed: List<Int> = if (Build.VERSION.SDK_INT >= 31) {
            intent.getIntegerArrayListExtra(DevicePolicyManager.EXTRA_PROVISIONING_ALLOWED_PROVISIONING_MODES)
                ?: arrayListOf()
        } else {
            arrayListOf()
        }
        val mode = if (Build.VERSION.SDK_INT >= 31 &&
            allowed.isNotEmpty() &&
            !allowed.contains(DevicePolicyManager.PROVISIONING_MODE_FULLY_MANAGED_DEVICE)
        ) {
            DevicePolicyManager.PROVISIONING_MODE_MANAGED_PROFILE
        } else {
            DevicePolicyManager.PROVISIONING_MODE_FULLY_MANAGED_DEVICE
        }
        Log.i(ShieldAdminReceiver.TAG, "GET_PROVISIONING_MODE → $mode (allowed $allowed)")

        val result = Intent().putExtra(DevicePolicyManager.EXTRA_PROVISIONING_MODE, mode)
        if (extras != null) result.putExtra(DevicePolicyManager.EXTRA_PROVISIONING_ADMIN_EXTRAS_BUNDLE, extras)
        setResult(RESULT_OK, result)
        finish()
    }
}

/**
 * Android 12+ QR provisioning, step 2: the DPC may finish its setup here.
 * We only store the extras and grant ourselves location; enrollment with the
 * backend happens when the agent opens (ShieldAdminReceiver launches it).
 */
class PolicyComplianceActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ProvisioningStore.save(this, adminExtras(intent))
        try {
            Dpc(this).grantSelfPermissions()
        } catch (e: Exception) {
            Log.w(ShieldAdminReceiver.TAG, "Self-grant during setup failed: ${e.message}")
        }
        setResult(RESULT_OK)
        finish()
    }
}

internal fun adminExtras(intent: Intent): PersistableBundle? =
    if (Build.VERSION.SDK_INT >= 33) {
        intent.getParcelableExtra(DevicePolicyManager.EXTRA_PROVISIONING_ADMIN_EXTRAS_BUNDLE, PersistableBundle::class.java)
    } else {
        @Suppress("DEPRECATION")
        intent.getParcelableExtra(DevicePolicyManager.EXTRA_PROVISIONING_ADMIN_EXTRAS_BUNDLE)
    }
