package io.github.crisptech.tailleaf

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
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
                } else {
                    result.notImplemented()
                }
            }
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
