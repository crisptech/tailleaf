package io.github.crisptech.tailleaf

import android.annotation.SuppressLint
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.Inet4Address

/**
 * The one Tailleaf in this process, with a screen or without. Android may make the
 * screen anew at any time, for example after a new wallpaper, and [SyncJob] needs
 * none. The app behind them must stay the same one: two would both write the notes.
 */
@SuppressLint("StaticFieldLeak") // It lives as long as the process.
object App {
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null

    /** The app listens to what is said to it. */
    private var listens = false
    private val onListening = mutableListOf<() -> Unit>()

    var screen: MainActivity? = null

    /** The notes are encrypted and open. */
    var lockable = false
        private set

    /** Runs on the main thread, as everything here. */
    fun engine(context: Context): FlutterEngine = engine ?: FlutterEngine(context.applicationContext).also {
        engine = it
        channel = MethodChannel(it.dartExecutor.binaryMessenger, "tailleaf/device").apply {
            setMethodCallHandler { call, result -> answer(context.applicationContext, call, result) }
        }
        // Only the system sends this one, so nobody else can.
        context.applicationContext.registerReceiver(
            object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    if (lockable) channel!!.invokeMethod("screenOff", null)
                }
            },
            IntentFilter(Intent.ACTION_SCREEN_OFF),
        )
    }

    /** Starts the app without a screen if it does not run. */
    fun start(context: Context) {
        val engine = engine(context)
        if (!engine.dartExecutor.isExecutingDart) {
            // Said first, so that the app knows from the start that nobody sees it.
            engine.lifecycleChannel.appIsPaused()
            engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        }
    }

    private fun whenListening(say: () -> Unit) {
        if (listens) say() else onListening += say
    }

    private var syncing: (() -> Unit)? = null

    /** Lets the app sync once. */
    fun sync(context: Context, onDone: () -> Unit) {
        start(context)
        val run = {
            channel!!.invokeMethod("sync", null, object : MethodChannel.Result {
                override fun success(result: Any?) = onDone()
                override fun error(code: String, message: String?, details: Any?) = onDone()
                override fun notImplemented() = onDone()
            })
        }
        syncing = run
        whenListening { if (syncing === run) run() }
    }

    /** The networks at home or at work that this phone is in. Their names stay unknown: Android only tells
     *  them to apps that may know where the phone is. */
    private fun networks(context: Context): List<Map<String, Any>> {
        val manager = context.getSystemService(ConnectivityManager::class.java)
        if (watching == null) {
            watching = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) = soon()
                override fun onLost(network: Network) = soon()
                override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) = soon()
            }.also {
                // Tailscale is a VPN, which a request leaves out unless told otherwise.
                val all = NetworkRequest.Builder().removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                manager.registerNetworkCallback(all.build(), it)
            }
        }
        @Suppress("DEPRECATION")
        return manager.allNetworks.mapNotNull { network ->
            val kind = manager.getNetworkCapabilities(network) ?: return@mapNotNull null
            val wired = kind.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
            if (kind.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return@mapNotNull null
            if (!wired && !kind.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return@mapNotNull null
            val address = manager.getLinkProperties(network)?.linkAddresses
                ?.firstOrNull { it.address is Inet4Address && !it.address.isLinkLocalAddress }
                ?: return@mapNotNull null
            mapOf(
                "id" to "phone",
                "name" to if (wired) "Ethernet" else "Wi-Fi",
                "private" to true,
                "address" to address.address.hostAddress!!,
                "prefix" to address.prefixLength,
            )
        }
    }

    private var watching: ConnectivityManager.NetworkCallback? = null
    private val clock = Handler(Looper.getMainLooper())
    private val changed = Runnable { if (!StayService.runs) networkChanged() }

    /** Several of these come together, from other threads. */
    private fun soon() {
        clock.removeCallbacks(changed)
        clock.postDelayed(changed, 1_000)
    }

    /** Wi-Fi, mobile data or Tailscale came or went. */
    fun networkChanged() {
        if (listens) channel!!.invokeMethod("network", null)
    }

    /** The owner pressed the button in the notification. */
    fun stayOff(context: Context) {
        start(context)
        whenListening { channel!!.invokeMethod("stayOff", null) }
    }

    fun stopSync() {
        syncing = null
        if (listens) channel!!.invokeMethod("stopSync", null)
    }

    private fun answer(context: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "listening" -> {
                listens = true
                onListening.forEach { it() }
                onListening.clear()
                result.success(null)
            }
            "syncWhileClosed" -> {
                SyncJob.plan(context, call.arguments as Boolean)
                result.success(null)
            }
            "networks" -> result.success(networks(context))
            "stay" -> result.success(StayService.turn(context, call.arguments as Boolean))
            "stayShows" -> {
                StayService.show(connected = call.arguments as Boolean)
                result.success(null)
            }
            "stayAwake" -> {
                StayService.stayAwake(call.arguments as Boolean)
                result.success(null)
            }
            "stayAsk" -> {
                screen?.let { StayService.ask(it) }
                result.success(null)
            }
            "stayIsFree" -> result.success(StayService.isFree(context))
            "open" -> result.success(open(Uri.parse(call.arguments as String)))
            "name" -> {
                // What the owner called it, or the model.
                val given = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
                result.success(if (given.isNullOrBlank()) Build.MODEL else given)
            }
            "lockable" -> {
                lockable = call.arguments as Boolean
                screen?.hideFromRecents()
                result.success(null)
            }
            "install" -> screen?.let { AppUpdate.ask(it, File(call.arguments as String)) { why -> result.success(why) } }
                ?: result.success("Open Tailleaf to install it.")
            "pickPictures" -> screen?.let { Pictures.ask(it) { chosen -> result.success(chosen) } }
                ?: result.success(null)
            "fingerprint" -> result.success(Fingerprint.isReady(context))
            "fingerprintKeep" -> screen?.let { Fingerprint.keep(it, name(call), bytes(call), answer(result)) }
                ?: result.error(Fingerprint.FAILED, null, null)
            "fingerprintOpen" -> screen?.let { Fingerprint.open(it, name(call), bytes(call), answer(result)) }
                ?: result.error(Fingerprint.FAILED, null, null)
            "fingerprintForget" -> {
                Fingerprint.forget(call.arguments as String)
                result.success(null)
            }
            "fingerprintCancel" -> {
                Fingerprint.cancel()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun name(call: MethodCall) = (call.arguments as List<*>)[0] as String

    private fun bytes(call: MethodCall) = (call.arguments as List<*>)[1] as ByteArray

    private fun answer(result: MethodChannel.Result) = Fingerprint.Answer { bytes, why ->
        if (bytes != null) result.success(bytes) else result.error(why ?: Fingerprint.FAILED, null, null)
    }

    private fun open(address: Uri): Boolean {
        if (address.scheme !in listOf("http", "https", "mailto")) return false
        return try {
            screen?.startActivity(Intent(Intent.ACTION_VIEW, address)) != null
        } catch (_: ActivityNotFoundException) {
            false
        }
    }
}
