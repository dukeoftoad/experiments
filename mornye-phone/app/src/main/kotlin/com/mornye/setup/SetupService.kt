package com.mornye.setup

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.content.ContextCompat
import androidx.core.app.NotificationCompat
import fi.iki.elonen.NanoHTTPD
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class HelperStatus(
    val running: Boolean = false,
    val pairingCode: String = "",
    val urls: List<String> = emptyList(),
    val message: String = ""
)

/** Keeps the temporary LAN configuration endpoint alive while the user imports settings on the TV. */
class SetupService : Service() {
    private var server: ConfigServer? = null

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopHelper()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        if (server != null) return START_NOT_STICKY

        startForegroundCompat(buildNotification("Starting local setup helper…"))
        return try {
            val activeServer = ConfigServer(this)
            activeServer.start(NanoHTTPD.SOCKET_READ_TIMEOUT, false)
            server = activeServer
            val urls = activeServer.helperUrls()
            mutableStatus.value = HelperStatus(
                running = true,
                pairingCode = activeServer.pairingCode,
                urls = urls,
                message = if (urls.isEmpty()) {
                    "Helper is running, but no private LAN IPv4 address was found."
                } else {
                    "Ready for a TV on this home network."
                }
            )
            updateNotification()
            START_NOT_STICKY
        } catch (error: Exception) {
            mutableStatus.value = HelperStatus(
                message = "Could not start helper: " + (error.message ?: error.javaClass.simpleName)
            )
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            START_NOT_STICKY
        }
    }

    private fun stopHelper() {
        runCatching { server?.stop() }
        server = null
        mutableStatus.value = HelperStatus(message = "Helper stopped. The previous pairing code is no longer valid.")
    }

    private fun updateNotification() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(
            NOTIFICATION_ID,
            buildNotification("Mornye Setup helper is running on your home network")
        )
    }

    private fun startForegroundCompat(notification: Notification) {
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(message: String): Notification {
        val openActivity = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stopService = PendingIntent.getService(
            this,
            1,
            Intent(this, SetupService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_status)
            .setContentTitle("Mornye Setup")
            .setContentText(message)
            .setContentIntent(openActivity)
            .setOngoing(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .addAction(0, "Stop helper", stopService)
            .build()
    }

    private fun createNotificationChannel() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                "Mornye Setup helper",
                NotificationManager.IMPORTANCE_LOW
            )
        )
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        stopHelper()
        super.onDestroy()
    }

    companion object {
        const val PORT = 8788
        private const val CHANNEL_ID = "mornye_setup_helper"
        private const val NOTIFICATION_ID = 78
        private const val ACTION_STOP = "com.mornye.setup.STOP_HELPER"

        private val mutableStatus = MutableStateFlow(HelperStatus())
        val status: StateFlow<HelperStatus> = mutableStatus.asStateFlow()

        fun start(context: Context) {
            ContextCompat.startForegroundService(
                context,
                Intent(context, SetupService::class.java)
            )
        }

        fun stop(context: Context) {
            context.startService(
                Intent(context, SetupService::class.java).setAction(ACTION_STOP)
            )
        }
    }
}
