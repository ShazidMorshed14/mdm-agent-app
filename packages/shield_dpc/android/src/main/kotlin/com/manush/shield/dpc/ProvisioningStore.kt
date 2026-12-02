package com.manush.shield.dpc

import android.content.Context
import android.os.PersistableBundle

/**
 * Keeps the QR's admin extras (enrollment_code, api_base_url) until the
 * Flutter side has used them to enroll.
 */
object ProvisioningStore {
    private const val PREFS = "shield_dpc_provisioning"

    fun save(context: Context, extras: PersistableBundle?) {
        if (extras == null || extras.isEmpty) return
        val editor = prefs(context).edit()
        for (key in extras.keySet()) {
            editor.putString(key, extras.get(key)?.toString())
        }
        editor.apply()
    }

    fun read(context: Context): Map<String, String>? {
        val all = prefs(context).all
        if (all.isEmpty()) return null
        return all.mapValues { it.value?.toString() ?: "" }
    }

    fun clear(context: Context) {
        prefs(context).edit().clear().apply()
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
