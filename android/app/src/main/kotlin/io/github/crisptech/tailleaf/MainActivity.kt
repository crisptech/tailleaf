package io.github.crisptech.tailleaf

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        // Android may make the screen anew at any time, for example after a new
        // wallpaper. The app behind it must stay the same one: two would both
        // write the notes.
        private var engine: FlutterEngine? = null

        /** The notes are encrypted and open. */
        private var lockable = false
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine =
        engine ?: FlutterEngine(context.applicationContext).also { engine = it }

    override fun shouldDestroyEngineWithHost() = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        hideFromRecents()
    }

    /** Android keeps a picture of every app on the disk, for the list of open apps. */
    private fun hideFromRecents() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(!lockable)
        } else if (lockable) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tailleaf/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "open") {
                    result.success(open(Uri.parse(call.arguments as String)))
                } else if (call.method == "name") {
                    // What the owner called it, or the model.
                    val given = Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
                    result.success(if (given.isNullOrBlank()) Build.MODEL else given)
                } else if (call.method == "lockable") {
                    lockable = call.arguments as Boolean
                    hideFromRecents()
                    result.success(null)
                } else if (call.method == "install") {
                    AppUpdate.ask(this, File(call.arguments as String)) { result.success(it) }
                } else if (call.method == "fingerprint") {
                    result.success(Fingerprint.isReady(this))
                } else if (call.method == "fingerprintKeep") {
                    Fingerprint.keep(this, call.arguments as ByteArray, answer(result))
                } else if (call.method == "fingerprintOpen") {
                    Fingerprint.open(this, call.arguments as ByteArray, answer(result))
                } else if (call.method == "fingerprintForget") {
                    Fingerprint.forget()
                    result.success(null)
                } else if (call.method == "fingerprintCancel") {
                    Fingerprint.cancel()
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun answer(result: MethodChannel.Result) = Fingerprint.Answer { bytes, why ->
        if (bytes != null) result.success(bytes) else result.error(why ?: Fingerprint.FAILED, null, null)
    }

    @Deprecated("Flutter's activity has no newer way")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == AppUpdate.QUESTION) return AppUpdate.answered(this)
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun open(address: Uri): Boolean {
        if (address.scheme !in listOf("http", "https", "mailto")) return false
        return try {
            startActivity(Intent(Intent.ACTION_VIEW, address))
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }
}
