package io.github.crisptech.tailleaf

import android.app.Activity
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageInstaller.SessionParams
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import java.io.File
import kotlin.concurrent.thread

/**
 * Replaces this app with a newer one. Android checks that it has the same id and
 * the same maker, and asks the owner if it wants to. If it works, this app ends,
 * so an answer only ever comes if it does not.
 */
class AppUpdate : BroadcastReceiver() {
    companion object {
        const val QUESTION = 1

        private var answer: ((String) -> Unit)? = null

        /** Android also answers for a try that was given up. */
        private var latest = 0

        private fun say(problem: String) {
            answer?.invoke(problem)
            answer = null
        }

        /** What to install once the owner is back from Android's settings. */
        private var waiting: File? = null

        /**
         * Android wants the owner to allow this once. Its own question gives up the
         * installation on the way to the settings, so this asks before it starts.
         */
        fun ask(activity: Activity, file: File, onProblem: (String) -> Unit) {
            answer = onProblem
            if (isAllowed(activity)) return install(activity.applicationContext, file)
            waiting = file
            val page = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.fromParts("package", activity.packageName, null)
            )
            try {
                activity.startActivityForResult(page, QUESTION)
            } catch (e: ActivityNotFoundException) {
                waiting = null
                say("This device does not let apps install updates.")
            }
        }

        /** The owner is back from the settings. */
        fun answered(context: Context) {
            val file = waiting ?: return
            waiting = null
            if (isAllowed(context)) {
                install(context.applicationContext, file)
            } else {
                say("Android has to allow Tailleaf to install updates.")
            }
        }

        private fun isAllowed(context: Context) =
            Build.VERSION.SDK_INT < Build.VERSION_CODES.O || context.packageManager.canRequestPackageInstalls()

        private fun install(context: Context, file: File) {
            val turn = ++latest
            val main = Handler(Looper.getMainLooper())
            thread {
                try {
                    val installer = context.packageManager.packageInstaller
                    // What an earlier try left behind.
                    installer.mySessions.forEach { installer.abandonSession(it.sessionId) }
                    val params = SessionParams(SessionParams.MODE_FULL_INSTALL)
                    params.setAppPackageName(context.packageName)
                    params.setSize(file.length())
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        params.setRequireUserAction(SessionParams.USER_ACTION_NOT_REQUIRED)
                    }
                    installer.openSession(installer.createSession(params)).use { session ->
                        session.openWrite("app", 0, file.length()).use { out ->
                            file.inputStream().use { it.copyTo(out) }
                            session.fsync(out)
                        }
                        val mutable =
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                        val back = PendingIntent.getBroadcast(
                            context, turn, Intent(context, AppUpdate::class.java).putExtra("turn", turn),
                            PendingIntent.FLAG_UPDATE_CURRENT or mutable,
                        )
                        session.commit(back.intentSender)
                    }
                } catch (e: Exception) {
                    main.post { say("Android could not install it: ${e.message}") }
                }
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.getIntExtra("turn", 0) != latest) return
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_SUCCESS -> {}
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val ask = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                if (ask == null) return say("Android could not ask you.")
                context.startActivity(ask.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
            PackageInstaller.STATUS_FAILURE_ABORTED -> say("The update was not installed.")
            else -> say(
                "Android did not install it: " +
                    intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
            )
        }
    }
}
