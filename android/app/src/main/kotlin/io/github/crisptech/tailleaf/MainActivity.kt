package io.github.crisptech.tailleaf

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine = App.engine(context)

    override fun shouldDestroyEngineWithHost() = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // The app may ask for something as soon as it starts.
        App.screen = this
        super.onCreate(savedInstanceState)
        hideFromRecents()
    }

    override fun onDestroy() {
        // A new screen may be there before the old one goes.
        if (App.screen == this) App.screen = null
        super.onDestroy()
    }

    /** Android keeps a picture of every app on the disk, for the list of open apps. */
    fun hideFromRecents() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(!App.lockable)
        } else if (App.lockable) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, results: IntArray) {
        // Android also says so if the app was left without an answer, with no results.
        if (requestCode != StayService.QUESTION) {
            return super.onRequestPermissionsResult(requestCode, permissions, results)
        }
        if (results.isNotEmpty()) StayService.answered(this)
    }

    @Deprecated("Flutter's activity has no newer way")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == AppUpdate.QUESTION) return AppUpdate.answered(this)
        if (requestCode == Pictures.QUESTION) return Pictures.answered(this, data)
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }
}
