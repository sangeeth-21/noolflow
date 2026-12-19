package com.noolflow.noolflow

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.os.Handler
import android.os.Looper

/** Receives PackageInstaller results for in-app updates. */
class InstallResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)

        when (status) {
            // Android needs the user to confirm: show the system install dialog.
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirm: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_INTENT)
                }
                confirm?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (confirm != null) context.startActivity(confirm)
                notify("pending", null)
            }
            PackageInstaller.STATUS_SUCCESS -> notify("success", null)
            PackageInstaller.STATUS_FAILURE_ABORTED -> notify("cancelled", message)
            else -> notify("failed", describe(status, message))
        }
    }

    private fun describe(status: Int, message: String?): String = when (status) {
        PackageInstaller.STATUS_FAILURE_CONFLICT,
        PackageInstaller.STATUS_FAILURE_INCOMPATIBLE ->
            "This update is signed differently from the installed app. Uninstall and reinstall Noolflow."
        PackageInstaller.STATUS_FAILURE_STORAGE -> "Not enough storage space to install the update."
        PackageInstaller.STATUS_FAILURE_INVALID -> "The downloaded update is invalid."
        PackageInstaller.STATUS_FAILURE_BLOCKED -> "Installing the update was blocked by the device."
        else -> message ?: "The update could not be installed."
    }

    private fun notify(status: String, message: String?) {
        Handler(Looper.getMainLooper()).post {
            MainActivity.channel?.invokeMethod("onInstallStatus", mapOf("status" to status, "message" to message))
        }
    }
}
