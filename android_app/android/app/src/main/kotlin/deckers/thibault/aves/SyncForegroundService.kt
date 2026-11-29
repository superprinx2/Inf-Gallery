package deckers.thibault.aves

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat

/**
 * Inf Gallery: servicio en primer plano que mantiene viva la sincronización
 * con la laptop aunque el celular esté bloqueado. Muestra una notificación fija
 * y retiene el Wi-Fi y la CPU. Solo se detiene cuando el usuario lo detiene
 * (botón "Detener" o al cerrar la app).
 */
class SyncForegroundService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var title: String = DEFAULT_TITLE
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopRequested = true
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_UPDATE -> {
                val text = intent.getStringExtra(EXTRA_TEXT) ?: DEFAULT_TEXT
                intent.getStringExtra(EXTRA_TITLE)?.let { title = it }
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.notify(NOTIFICATION_ID, buildNotification(text))
                return START_NOT_STICKY
            }
        }
        stopRequested = false
        val notification = buildNotification(intent?.getStringExtra(EXTRA_TEXT) ?: DEFAULT_TEXT)
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0
        ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, type)
        acquireLocks()
        running = true
        return START_NOT_STICKY
    }

    private fun acquireLocks() {
        if (wakeLock == null) {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "GaleriaInfinite:sync").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
        if (wifiLock == null) {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            @Suppress("DEPRECATION")
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) WifiManager.WIFI_MODE_FULL_LOW_LATENCY else WifiManager.WIFI_MODE_FULL_HIGH_PERF
            wifiLock = wm.createWifiLock(mode, "GaleriaInfinite:sync").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
    }

    private fun releaseLocks() {
        try {
            wakeLock?.let { if (it.isHeld) it.release() }
        } catch (_: Exception) {
        }
        try {
            wifiLock?.let { if (it.isHeld) it.release() }
        } catch (_: Exception) {
        }
        wakeLock = null
        wifiLock = null
    }

    private fun buildNotification(text: String): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && nm.getNotificationChannel(CHANNEL_ID) == null) {
            val channel = NotificationChannel(CHANNEL_ID, "Sincronización con la PC", NotificationManager.IMPORTANCE_LOW)
            channel.description = "Mantiene la conexión con tu laptop mientras el celular está bloqueado"
            channel.setShowBadge(false)
            nm.createNotificationChannel(channel)
        }
        val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val openIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val openPi = PendingIntent.getActivity(this, 0, openIntent, piFlags)
        val stopPi = PendingIntent.getService(this, 1, Intent(this, SyncForegroundService::class.java).setAction(ACTION_STOP), piFlags)
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setContentIntent(openPi)
            .addAction(0, "Detener", stopPi)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // El usuario cerró la app desde "Recientes": se detiene todo.
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        releaseLocks()
        running = false
        super.onDestroy()
    }

    companion object {
        const val CHANNEL_ID = "galeria_infinite_sync"
        const val NOTIFICATION_ID = 7710
        const val ACTION_STOP = "galeria_infinite.STOP_SYNC"
        const val ACTION_UPDATE = "galeria_infinite.UPDATE_SYNC"
        const val EXTRA_TEXT = "text"
        const val EXTRA_TITLE = "title"
        const val DEFAULT_TITLE = "Inf Gallery · Conectando con tu PC…"
        const val DEFAULT_TEXT = "Conectado. Puedes bloquear el celular."

        @Volatile
        var running = false

        /** true si el usuario pulsó "Detener" en la notificación. */
        @Volatile
        var stopRequested = false
    }
}
