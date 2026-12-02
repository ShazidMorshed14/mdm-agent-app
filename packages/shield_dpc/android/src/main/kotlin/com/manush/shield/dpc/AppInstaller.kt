package com.manush.shield.dpc

import android.app.DownloadManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.util.Log
import java.io.File
import java.util.concurrent.Executors
import org.json.JSONObject

/**
 * Background download + silent install of policy apps (and the agent itself).
 *
 * Android's DownloadManager does the download, so it keeps going while the agent
 * is closed and nothing on the phone is blocked. Each package has one job:
 *
 *   DOWNLOADING → INSTALLING → INSTALLED
 *                            ↘ FAILED (with a message the admin can act on)
 *
 * Failures become policy failures (shown in the panel) and are retried by themselves;
 * the agent's status page shows each job and has a Retry button.
 * After a failed *install* the APK is kept, so a retry doesn't download it again.
 */
object AppInstaller {
    private const val PREFS = "shield_dpc_install_jobs"
    private const val DIR = "apks"
    const val EXTRA_PACKAGE = "com.manush.shield.dpc.PACKAGE"

    const val DOWNLOADING = "DOWNLOADING"
    const val INSTALLING = "INSTALLING"
    const val INSTALLED = "INSTALLED"
    const val FAILED = "FAILED"

    private const val MINUTE = 60_000L
    private const val INSTALL_TIMEOUT = 10 * MINUTE
    private const val FIRST_RETRY = 5 * MINUTE
    private const val MAX_RETRY = 6 * 60 * MINUTE
    private const val KEEP_INSTALLED = 24 * 60 * MINUTE

    private val worker = Executors.newSingleThreadExecutor()

    private fun prefs(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private fun dm(c: Context) = c.getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager

    private fun job(c: Context, pkg: String): JSONObject? =
        prefs(c).getString(pkg, null)?.let { JSONObject(it) }

    private fun save(c: Context, j: JSONObject) {
        prefs(c).edit().putString(j.getString("packageName"), j.toString()).commit()
    }

    private fun file(c: Context, j: JSONObject) =
        File(c.getExternalFilesDir(DIR), "${j.getString("packageName")}-${j.optLong("versionCode")}.apk")

    private fun now() = System.currentTimeMillis()

    // ── called from Dart ──

    /**
     * Starts the job unless the same one is running or failed recently ([force]: retry now).
     * Returns at once.
     */
    @Synchronized
    fun enqueue(
        c: Context, pkg: String, url: String, label: String, versionCode: Long, isUpdate: Boolean,
        force: Boolean = false,
    ) {
        refresh(c)
        val old = job(c, pkg)
        val same = old != null && old.optString("url") == url && old.optLong("versionCode") == versionCode
        var attempts = 0
        if (old != null && same) {
            if (label.isNotEmpty() && old.optString("label") != label) save(c, old.put("label", label))
            when (old.optString("phase")) {
                DOWNLOADING, INSTALLING -> return
                FAILED -> {
                    if (!force && now() < retryAt(old)) return
                    attempts = if (force) 0 else old.optInt("attempts", 1)
                    // The APK is still here from the failed install: install it again, no download.
                    if (old.optBoolean("fileKept") && file(c, old).exists() && verify(c, old) == null) {
                        old.remove("message")
                        old.remove("network")
                        startInstall(c, old.put("attempts", attempts + 1).put("fileKept", false))
                        Log.i(ShieldAdminReceiver.TAG, "Retrying install of $pkg (attempt ${attempts + 1})")
                        return
                    }
                }
            }
        }
        if (old != null) {
            cancelDownload(c, old)
            file(c, old).delete()
        }

        val j = JSONObject()
            .put("packageName", pkg)
            .put("label", label)
            .put("url", url)
            .put("versionCode", versionCode)
            .put("isUpdate", isUpdate)
            .put("phase", DOWNLOADING)
            .put("attempts", attempts + 1)
            .put("startedAt", now())
            .put("at", now())
        try {
            file(c, j).delete()
            val request = DownloadManager.Request(Uri.parse(url))
                .addRequestHeader("ngrok-skip-browser-warning", "1")
                .setTitle(if (isUpdate) "Updating $label" else "Installing $label")
                .setDescription("Managed by your organization")
                .setMimeType("application/vnd.android.package-archive")
                .setNotificationVisibility(DownloadManager.Request.VISIBILITY_HIDDEN)
                .setDestinationInExternalFilesDir(c, DIR, file(c, j).name)
            j.put("downloadId", dm(c).enqueue(request))
            save(c, j)
            Log.i(ShieldAdminReceiver.TAG, "Download queued: $pkg $versionCode")
        } catch (e: Exception) {
            fail(c, j, "The download could not start: ${e.message}")
        }
    }

    /** Retry button on the phone: tries a failed job again right away. */
    @Synchronized
    fun retry(c: Context, pkg: String): Boolean {
        val j = job(c, pkg) ?: return false
        if (j.optString("phase") != FAILED) return false
        enqueue(
            c, pkg, j.optString("url"), j.optString("label"), j.optLong("versionCode"),
            j.optBoolean("isUpdate"), force = true,
        )
        return true
    }

    /** Drops waiting / failed jobs for apps the policy no longer wants. */
    @Synchronized
    fun keepOnly(c: Context, packages: List<String>) {
        for (j in jobs(c)) {
            val pkg = j.getString("packageName")
            val phase = j.optString("phase")
            if (pkg in packages || phase == INSTALLING || phase == INSTALLED) continue
            cancelDownload(c, j)
            file(c, j).delete()
            prefs(c).edit().remove(pkg).commit()
        }
    }

    /** Current state of every job. Also picks up anything a missed broadcast left behind. */
    @Synchronized
    fun snapshot(c: Context): List<Map<String, Any?>> {
        refresh(c)
        return jobs(c).map { j ->
            val row = mutableMapOf<String, Any?>(
                "packageName" to j.getString("packageName"),
                "label" to j.optString("label"),
                "versionCode" to j.optLong("versionCode"),
                "isUpdate" to j.optBoolean("isUpdate"),
                "phase" to j.optString("phase"),
                "message" to j.optString("message").ifEmpty { null },
                "at" to j.optLong("at"),
                "attempts" to j.optInt("attempts", 1),
            )
            if (j.optString("phase") == FAILED) row["retryAt"] = retryAt(j)
            if (j.optString("phase") == DOWNLOADING) {
                query(c, j)?.let { d ->
                    row["downloadedBytes"] = d.bytes
                    if (d.total > 0) {
                        row["totalBytes"] = d.total
                        row["percent"] = (d.bytes * 100 / d.total).toInt().coerceIn(0, 100)
                    }
                    if (d.status == DownloadManager.STATUS_PAUSED) {
                        row["message"] = when (d.reason) {
                            DownloadManager.PAUSED_WAITING_FOR_NETWORK -> "Waiting for internet"
                            DownloadManager.PAUSED_QUEUED_FOR_WIFI -> "Waiting for Wi-Fi"
                            else -> "Connection lost — trying again"
                        }
                    }
                }
            }
            row
        }
    }

    // ── called from receivers ──

    fun onDownloadComplete(c: Context, downloadId: Long, done: () -> Unit) {
        worker.execute {
            try {
                synchronized(this) {
                    jobs(c).find { it.optLong("downloadId", -1) == downloadId }?.let { advance(c, it) }
                }
            } finally {
                worker.execute(done) // after the install queued above, so Android keeps us alive for it
            }
        }
    }

    @Synchronized
    fun onInstallResult(c: Context, pkg: String, status: Int, message: String?) {
        val j = job(c, pkg) ?: return
        if (status == PackageInstaller.STATUS_SUCCESS) installed(c, j)
        else fail(c, j, friendly(status, message), keepFile = true)
    }

    /** The agent was replaced by a newer version: its own install result never arrives. */
    @Synchronized
    fun onSelfUpdated(c: Context) {
        for (j in jobs(c)) {
            if (j.optString("phase") != INSTALLING) continue
            if (j.getString("packageName") == c.packageName) installed(c, j)
            else if (file(c, j).exists()) startInstall(c, j) // our process died while writing it
        }
    }

    // ── internals ──

    private fun jobs(c: Context): List<JSONObject> =
        prefs(c).all.values.mapNotNull { v -> (v as? String)?.let { JSONObject(it) } }
            .sortedBy { it.optLong("startedAt") }

    private fun refresh(c: Context) {
        for (j in jobs(c)) {
            when (j.optString("phase")) {
                DOWNLOADING -> advance(c, j)
                INSTALLING -> {
                    val have = Dpc(c).installedVersionCode(j.getString("packageName"))
                    val want = j.optLong("versionCode")
                    if (have != null && have >= want) installed(c, j) // result broadcast was lost
                    else if (now() - j.optLong("at") > INSTALL_TIMEOUT) fail(c, j.put("network", true), "Android did not finish the install", keepFile = true)
                }
                INSTALLED -> if (now() - j.optLong("at") > KEEP_INSTALLED) {
                    prefs(c).edit().remove(j.getString("packageName")).commit()
                }
            }
        }
    }

    private class Download(val status: Int, val reason: Int, val bytes: Long, val total: Long)

    private fun query(c: Context, j: JSONObject): Download? =
        dm(c).query(DownloadManager.Query().setFilterById(j.optLong("downloadId", -1)))?.use { q ->
            if (!q.moveToFirst()) return null
            fun num(col: String) = q.getLong(q.getColumnIndexOrThrow(col))
            Download(
                num(DownloadManager.COLUMN_STATUS).toInt(),
                num(DownloadManager.COLUMN_REASON).toInt(),
                num(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR),
                num(DownloadManager.COLUMN_TOTAL_SIZE_BYTES),
            )
        }

    /** DOWNLOADING → INSTALLING / FAILED once the download has ended. */
    private fun advance(c: Context, j: JSONObject) {
        if (j.optString("phase") != DOWNLOADING) return
        val d = query(c, j)
        when {
            d == null -> fail(c, j.put("network", true), "The download was cancelled on the phone")
            d.status == DownloadManager.STATUS_SUCCESSFUL -> {
                val problem = verify(c, j)
                if (problem == null) startInstall(c, j) else fail(c, j, problem)
            }
            d.status == DownloadManager.STATUS_FAILED -> fail(
                c, j.put("network", d.reason != DownloadManager.ERROR_INSUFFICIENT_SPACE && d.reason !in 400..499),
                downloadError(d.reason),
            )
        }
    }

    /** Catches the usual mistakes before Android sees the file. */
    private fun verify(c: Context, j: JSONObject): String? {
        val f = file(c, j)
        if (!f.exists()) return "The downloaded file is missing"
        val info = c.packageManager.getPackageArchiveInfo(f.path, 0)
            ?: return "The link did not return an Android app (APK). Check the APK URL in the catalog."
        val pkg = j.getString("packageName")
        if (info.packageName != pkg) return "The APK is ${info.packageName}, but the catalog says $pkg"
        val have = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode
        else @Suppress("DEPRECATION") info.versionCode.toLong()
        val want = j.optLong("versionCode")
        if (have < want) return "The APK is version code $have, but the catalog asks for $want"
        return null
    }

    private fun startInstall(c: Context, j: JSONObject) {
        save(c, j.put("phase", INSTALLING).put("at", now()))
        val app = c.applicationContext
        worker.execute {
            try {
                commit(app, j.getString("packageName"), file(app, j))
            } catch (e: Exception) {
                synchronized(this) { fail(app, j, friendlyCommit(e), keepFile = true) }
            }
        }
    }

    private fun commit(c: Context, pkg: String, f: File) {
        val installer = c.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(pkg)
        params.setSize(f.length())
        if (Build.VERSION.SDK_INT >= 26) params.setInstallReason(PackageManager.INSTALL_REASON_POLICY)
        if (Build.VERSION.SDK_INT >= 31) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val sessionId = installer.createSession(params)
        installer.openSession(sessionId).use { session ->
            f.inputStream().use { input ->
                session.openWrite("base.apk", 0, f.length()).use { out ->
                    input.copyTo(out, 256 * 1024)
                    session.fsync(out)
                }
            }
            val intent = Intent(c, InstallResultReceiver::class.java).putExtra(EXTRA_PACKAGE, pkg)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            session.commit(PendingIntent.getBroadcast(c, sessionId, intent, flags).intentSender)
        }
        Log.i(ShieldAdminReceiver.TAG, "Install session $sessionId committed for $pkg")
    }

    private fun installed(c: Context, j: JSONObject) {
        cleanUp(c, j)
        j.remove("message")
        save(c, j.put("phase", INSTALLED).put("attempts", 0).put("at", now()))
        Log.i(ShieldAdminReceiver.TAG, "Installed ${j.getString("packageName")}")
    }

    /** [keepFile]: the download was fine, only the install failed — a retry reuses the APK. */
    private fun fail(c: Context, j: JSONObject, message: String, keepFile: Boolean = false) {
        if (!keepFile) cleanUp(c, j)
        j.put("fileKept", keepFile)
        save(c, j.put("phase", FAILED).put("message", message).put("at", now()))
        Log.w(ShieldAdminReceiver.TAG, "Install failed ${j.getString("packageName")}: $message")
    }

    private fun cleanUp(c: Context, j: JSONObject) {
        cancelDownload(c, j)
        file(c, j).delete()
    }

    private fun cancelDownload(c: Context, j: JSONObject) {
        val id = j.optLong("downloadId", -1)
        if (id >= 0) dm(c).remove(id) // also deletes the file
    }

    /**
     * Broken connection: 1, 4, 16 min, then every hour. Anything else (wrong APK, Play Protect…):
     * 5 min, 20 min, 80 min, then every 6 h — a broken APK must not eat the mobile data.
     * The Retry button on the phone skips the wait.
     */
    private fun retryAt(j: JSONObject): Long {
        val network = j.optBoolean("network")
        var wait = if (network) MINUTE else FIRST_RETRY
        repeat((j.optInt("attempts", 1) - 1).coerceIn(0, 5)) { wait *= 4 }
        return j.optLong("at") + wait.coerceAtMost(if (network) 60 * MINUTE else MAX_RETRY)
    }

    private fun downloadError(reason: Int): String = when (reason) {
        DownloadManager.ERROR_INSUFFICIENT_SPACE -> "Not enough free storage to download the app"
        DownloadManager.ERROR_CANNOT_RESUME, DownloadManager.ERROR_HTTP_DATA_ERROR -> "The connection broke during the download"
        DownloadManager.ERROR_TOO_MANY_REDIRECTS -> "The APK URL redirects too many times"
        in 400..599 -> "The download link answered with error $reason"
        else -> "Download failed (code $reason)"
    }

    private fun friendlyCommit(e: Exception): String =
        if (e is SecurityException) "Android refused the install: ${e.message}"
        else "The install could not start: ${e.message}"

    private fun friendly(status: Int, raw: String?): String {
        val m = raw ?: ""
        return when {
            "UPDATE_INCOMPATIBLE" in m || status == PackageInstaller.STATUS_FAILURE_CONFLICT ->
                "The APK is signed with a different key than the installed app. Uninstall the old app first. [$m]"
            "VERSION_DOWNGRADE" in m -> "A newer version is already installed. [$m]"
            "NO_MATCHING_ABIS" in m || status == PackageInstaller.STATUS_FAILURE_INCOMPATIBLE ->
                "This APK does not support this phone (processor or Android version). [$m]"
            status == PackageInstaller.STATUS_FAILURE_STORAGE -> "Not enough free storage to install the app. [$m]"
            status == PackageInstaller.STATUS_FAILURE_BLOCKED -> "The phone blocked the install (e.g. Play Protect). [$m]"
            status == PackageInstaller.STATUS_FAILURE_INVALID -> "The APK is damaged or not signed correctly. [$m]"
            "VERIFICATION_FAILURE" in m || "VERIFICATION_TIMEOUT" in m ->
                "Google Play Protect did not allow this app. Turn off \"Enforce Play Protect\" in the policy " +
                    "(or have the app checked by Google), then tap Retry. [$m]"
            status == PackageInstaller.STATUS_FAILURE_ABORTED -> "The install was cancelled. [$m]"
            else -> "Install failed (status $status). [$m]"
        }
    }
}

class InstallResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val packageName = intent.getStringExtra(AppInstaller.EXTRA_PACKAGE) ?: return
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        Log.i(ShieldAdminReceiver.TAG, "Install $packageName → status $status ${message ?: ""}")
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            // Not device owner (or Android wants confirmation): show the system dialog.
            val confirm: Intent? = if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_INTENT)
            }
            confirm?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)?.let { context.startActivity(it) }
            return
        }
        AppInstaller.onInstallResult(context, packageName, status, message)
    }
}

class DownloadCompleteReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -1)
        if (id < 0) return
        val pending = goAsync()
        AppInstaller.onDownloadComplete(context.applicationContext, id) { pending.finish() }
    }
}

/** After the agent updated itself: close its job and come back to the kiosk screen. */
class SelfUpdatedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        AppInstaller.onSelfUpdated(context.applicationContext)
        val dpc = Dpc(context)
        try {
            if (dpc.status()["kioskHomeEnabled"] == true) dpc.goHome()
        } catch (e: Exception) {
            Log.w(ShieldAdminReceiver.TAG, "Kiosk not reopened after the update: ${e.message}")
        }
    }
}
