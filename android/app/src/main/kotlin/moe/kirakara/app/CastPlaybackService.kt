package moe.kirakara.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder

/** Keep the existing Show session running while the controller is off screen. */
class CastPlaybackService : Service() {
    override fun onCreate() {
        super.onCreate()
        val channel = NotificationChannel("cast", "无线投屏", NotificationManager.IMPORTANCE_LOW)
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        val controller = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val notification = Notification.Builder(this, channel.id)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle("Kirakara 无线投屏")
            .setContentText("点按返回点歌界面")
            .setCategory(Notification.CATEGORY_SERVICE)
            .setOngoing(true)
            .setContentIntent(PendingIntent.getActivity(this, 0, controller, PendingIntent.FLAG_IMMUTABLE))
            .build()
        startForeground(1, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
    }

    // PiP actions target this private service without bringing the controller to the front.
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val policy = PlaybackHost.casting?.policy
        if (policy == null) stopSelf(startId)
        else intent?.action?.let { policy.pictureControl(it) }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
