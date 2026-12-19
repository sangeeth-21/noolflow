package com.noolflow.noolflow

import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * Hosts Flutter and exposes the in-app updater over a MethodChannel:
 *   canInstall()            -> Boolean  (is "Install unknown apps" allowed for us?)
 *   openInstallSettings()   -> opens that permission screen
 *   install({path})         -> installs a downloaded APK via PackageInstaller
 * Install results come back to Dart as "onInstallStatus" {status, message}.
 */
class MainActivity : FlutterActivity() {
    companion object {
        const val CHANNEL = "com.noolflow.app/updater"
        var channel: MethodChannel? = null
    }

    private val io = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "canInstall" -> result.success(canInstall())
                    "openInstallSettings" -> {
                        startActivity(
                            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                        )
                        result.success(null)
                    }
                    "openNotificationSettings" -> {
                        startActivity(
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        )
                        result.success(null)
                    }
                    "install" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty() || !File(path).exists()) {
                            result.error("NO_FILE", "Update file not found", null)
                        } else {
                            install(File(path), result)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onDestroy() {
        channel = null
        super.onDestroy()
    }

    private fun canInstall(): Boolean = packageManager.canRequestPackageInstalls()

    private fun install(apk: File, result: MethodChannel.Result) {
        // Copying the APK into the session is disk I/O: keep it off the UI thread.
        io.execute {
            try {
                val installer = packageManager.packageInstaller
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                    setAppPackageName(packageName)
                    setSize(apk.length())
                    // Android 12+: once we are the installer of record, updates need no confirmation tap.
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
                    }
                }
                val sessionId = installer.createSession(params)
                installer.openSession(sessionId).use { session ->
                    apk.inputStream().use { input ->
                        session.openWrite("base.apk", 0, apk.length()).use { out ->
                            input.copyTo(out)
                            session.fsync(out)
                        }
                    }
                    val intent = Intent(this, InstallResultReceiver::class.java)
                        .setAction("com.noolflow.app.INSTALL_RESULT")
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                    val pending = PendingIntent.getBroadcast(this, sessionId, intent, flags)
                    session.commit(pending.intentSender)
                }
                runOnUiThread { result.success(true) }
            } catch (e: Exception) {
                runOnUiThread { result.error("INSTALL_FAILED", e.message ?: "Could not start the installer", null) }
            }
        }
    }
}
