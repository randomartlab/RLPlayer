package dev.kikolocal.kiko_local

import android.app.*
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.content.pm.ServiceInfo

/** Keeps an explicitly started import running while its Flutter UI is hidden.
 * Durable checkpoints, rather than this service, recover from process death. */
class SubtitleImportService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var lastNotice = 0L
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onCreate() {
        super.onCreate()
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "字幕导入", NotificationManager.IMPORTANCE_LOW))
        val notification = notice("正在准备导入，切换应用后继续处理")
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else startForeground(ID, notification)
        wakeLock = (getSystemService(POWER_SERVICE) as PowerManager).newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK, "RLPlayer:SubtitleImport").apply {
            setReferenceCounted(false)
            acquire(6 * 60 * 60 * 1000L)
        }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val text = intent?.getStringExtra("text")
        val now = android.os.SystemClock.elapsedRealtime()
        if (text != null && now - lastNotice >= 750) {
            lastNotice = now
            getSystemService(NotificationManager::class.java).notify(ID, notice(text))
        }
        return START_NOT_STICKY
    }
    private fun notice(text: String): Notification {
        val open = packageManager.getLaunchIntentForPackage(packageName)!!
        val pending = PendingIntent.getActivity(this, 2038, open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("RLPlayer · 正在导入字幕")
            .setContentText(text).setStyle(Notification.BigTextStyle().bigText(text))
            .setContentIntent(pending).setOngoing(true).setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_PROGRESS).build()
    }
    override fun onTimeout(startId: Int, fgsType: Int) {
        onTimeout?.invoke()
        stopSelf()
    }
    override fun onDestroy() {
        if (wakeLock?.isHeld == true) wakeLock?.release()
        wakeLock = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
    companion object {
        private const val CHANNEL = "rlplayer_subtitle_import"
        private const val ID = 2038
        var onTimeout: (() -> Unit)? = null
    }
}
