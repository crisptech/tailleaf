package io.github.crisptech.tailleaf

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings

/**
 * Keeps the app running while it is closed, so that notes come and go at once. Android
 * allows that only with a notification. It is there as long as the owner wants to stay
 * connected and the notes can be read.
 */
class StayService : Service() {
    companion object {
        private const val CHANNEL = "stay"
        private const val ID = 1
        private const val OFF = "off"
        private const val WANTED = "stay"

        /** Android's own limit would be the battery. */
        private const val LONGEST = 30_000L

        private var running: StayService? = null
        val runs get() = running != null
        private var connected = false

        /** Android ends the app if the service is stopped before its notification is there. */
        private var mayStop = false

        private fun memory(context: Context) = context.getSharedPreferences("stay", Context.MODE_PRIVATE)

        /** False if Android does not let it start now. */
        fun turn(context: Context, on: Boolean): Boolean {
            // Read after a restart of the phone, before the app can say anything.
            memory(context).edit().putBoolean(WANTED, on).apply()
            if (!on) {
                // If it is only starting, it sees then that nobody wants it any more.
                if (mayStop) {
                    context.stopService(Intent(context, StayService::class.java))
                    // It ends a moment later. Turned on again before that, a new one has to start.
                    running = null
                    mayStop = false
                }
                return false
            }
            return start(context)
        }

        /** Starts it if the owner wants it and it is gone. */
        fun revive(context: Context) {
            if (memory(context).getBoolean(WANTED, false)) start(context)
        }

        private fun start(context: Context): Boolean {
            if (running != null) return true
            val intent = Intent(context, StayService::class.java)
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                true
            } catch (_: IllegalStateException) {
                // From the background this needs the permission to run there.
                false
            }
        }

        fun show(connected: Boolean) {
            if (connected == this.connected) return
            this.connected = connected
            post()
        }

        private fun post() {
            val service = running ?: return
            service.getSystemService(NotificationManager::class.java).notify(ID, service.notification())
        }

        fun stayAwake(on: Boolean) {
            val lock = running?.awake ?: return
            if (on) lock.acquire(LONGEST) else if (lock.isHeld) lock.release()
        }

        /** Whether Android leaves the app alone, and may start it again. */
        fun isFree(context: Context) = context.getSystemService(PowerManager::class.java)
            .isIgnoringBatteryOptimizations(context.packageName)

        /** Android's two questions, one after the other. Both may be refused. */
        fun ask(screen: MainActivity) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                screen.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
            ) {
                screen.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), QUESTION)
            } else {
                askToBeFree(screen)
            }
        }

        const val QUESTION = 4703

        fun answered(screen: MainActivity) {
            // It was there before the owner allowed it, and Android has dropped it.
            post()
            askToBeFree(screen)
        }

        // Tailleaf is not in the Play Store, which allows this only to some apps.
        @SuppressLint("BatteryLife")
        private fun askToBeFree(screen: MainActivity) {
            if (isFree(screen)) return
            try {
                screen.startActivity(
                    Intent(
                        Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                        Uri.parse("package:${screen.packageName}"),
                    ),
                )
            } catch (_: ActivityNotFoundException) {
                // Then it runs as well as this phone lets it.
            }
        }
    }

    private lateinit var awake: PowerManager.WakeLock
    private val clock = Handler(Looper.getMainLooper())
    private val changed = Runnable { App.networkChanged() }

    private val networks = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = soon()
        override fun onLost(network: Network) = soon()
        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) = soon()
    }

    /** Several of these come together, from other threads. */
    private fun soon() {
        awake.acquire(5_000)
        clock.removeCallbacks(changed)
        clock.postDelayed(changed, 1_000)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = this
        awake = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "tailleaf:sync")
            .apply { setReferenceCounted(false) }
        // Tailscale is a VPN, which a request leaves out unless told otherwise.
        getSystemService(ConnectivityManager::class.java).registerNetworkCallback(
            NetworkRequest.Builder().removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN).build(),
            networks,
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            } else {
                startForeground(ID, notification())
            }
        } catch (_: IllegalStateException) {
            // Android started it again, but does not let it stay. The job goes on.
            stopSelf()
            return START_NOT_STICKY
        }
        mayStop = true
        if (!memory(this).getBoolean(WANTED, false)) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.action == OFF) App.stayOff(this) else App.start(this)
        return START_STICKY
    }

    override fun onDestroy() {
        running = null
        connected = false
        mayStop = false
        clock.removeCallbacksAndMessages(null)
        getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(networks)
        if (awake.isHeld) awake.release()
        super.onDestroy()
    }

    private fun notification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "Stay connected", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Android shows this while Tailleaf syncs with the app closed."
                    setShowBadge(false)
                },
            )
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        }
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        val off = PendingIntent.getService(
            this, 1, Intent(this, StayService::class.java).setAction(OFF), PendingIntent.FLAG_IMMUTABLE,
        )
        @Suppress("DEPRECATION")
        return builder
            .setSmallIcon(R.drawable.ic_stay)
            .setColor(0xFF17694F.toInt())
            .setContentTitle(if (connected) "Connected" else "Waiting for your computer")
            .setContentIntent(open)
            .setVisibility(Notification.VISIBILITY_SECRET)
            .setShowWhen(false)
            .setOngoing(true)
            .addAction(Notification.Action.Builder(0, "Turn off", off).build())
            .build()
    }
}

/** The phone was restarted, or the app has a new version. */
class StayStarter : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            StayService.revive(context)
        }
    }
}
