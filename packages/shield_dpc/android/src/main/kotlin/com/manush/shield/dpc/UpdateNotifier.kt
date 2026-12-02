package com.manush.shield.dpc

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.os.Build
import androidx.core.app.NotificationCompat

/**
 * "Updating device policies…" notification while the agent applies a new policy,
 * then a short "Policies updated" that clears itself.
 */
object UpdateNotifier {
    private const val CHANNEL = "manush_shield_policy_updates"
    private const val ID = 4201

    private fun manager(context: Context) =
        context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val channel = NotificationChannel(CHANNEL, "Policy updates", NotificationManager.IMPORTANCE_LOW).apply {
            description = "Shown while your organization's settings are applied"
            setShowBadge(false)
        }
        manager(context).createNotificationChannel(channel)
    }

    private fun openAgent(context: Context): PendingIntent? {
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return null
        return PendingIntent.getActivity(context, 0, launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    fun showProgress(context: Context, step: String) {
        ensureChannel(context)
        val n = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_popup_sync)
            .setContentTitle("Updating device policies…")
            .setContentText(step)
            .setProgress(0, 0, true)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setContentIntent(openAgent(context))
            .build()
        manager(context).notify(ID, n)
    }

    fun showDone(context: Context, text: String) {
        ensureChannel(context)
        val n = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.checkbox_on_background)
            .setContentTitle("Policies updated")
            .setContentText(text)
            .setAutoCancel(true)
            .setSilent(true)
            .setTimeoutAfter(6000)
            .setContentIntent(openAgent(context))
            .build()
        manager(context).notify(ID, n)
    }

    fun clear(context: Context) = manager(context).cancel(ID)
}
