package org.filetrans.filetrans

import android.app.*
import android.app.job.*
import android.content.*
import android.net.NetworkRequest
import android.os.*
import androidx.annotation.Keep

@Keep
object Transfer {
    init { System.loadLibrary("filetrans_core") }
    external fun progress(): Int
    external fun pause(userStop: Boolean)
    private external fun bindStorage(): Boolean
    private lateinit var documents: Storage
    @Synchronized fun configureStorage(context: Context): Storage {
        if (!::documents.isInitialized) documents = Storage(context.applicationContext)
        check(bindStorage()) { "存储服务初始化失败" }
        return documents
    }
    fun storage(request: ByteArray): ByteArray = documents.dispatch(request)
    const val ID = 721
    private const val CHANNEL = "transfers"
    @Volatile var running = false
    @Volatile var visible = false

    fun start(context: Context) {
        if (running) return
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL,"文件传输",NotificationManager.IMPORTANCE_LOW))
        if (Build.VERSION.SDK_INT >= 34) {
            val scheduler = context.getSystemService(JobScheduler::class.java)
            if (scheduler.getPendingJob(ID) != null) return
            val job = JobInfo.Builder(ID,ComponentName(context,TransferJob::class.java))
                .setRequiredNetwork(NetworkRequest.Builder().build())
                .setUserInitiated(true).build()
            check(scheduler.schedule(job) == JobScheduler.RESULT_SUCCESS) { "无法启用后台传输，请保持应用打开" }
        } else {
            context.startForegroundService(Intent(context,TransferService::class.java))
        }
    }

    fun notice(ctx: Context, percent: Int): Notification {
        val launch = PendingIntent.getActivity(ctx,0,Intent(ctx,MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val stop = PendingIntent.getBroadcast(ctx,1,Intent(ctx,PauseReceiver::class.java),PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(ctx,CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("FileTrans · 局域网传输")
            .setContentText(if (percent<=0) "正在准备文件" else "$percent%")
            .setOngoing(true).setOnlyAlertOnce(true).setContentIntent(launch)
            .setProgress(100,percent.coerceAtLeast(0),percent<=0)
            .addAction(Notification.Action.Builder(null,"暂停全部",stop).build())
            .build()
    }
}

class PauseReceiver: BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) { Transfer.pause(true) }
}

class Monitor(val context: Context, val end: () -> Unit): Runnable {
    private val handler = Handler(Looper.getMainLooper())
    init { Transfer.running=true; handler.postDelayed(this,1000) }
    override fun run() {
        val p = Transfer.progress()
        if (p<0) { stop(); end(); return }
        try {
            context.getSystemService(NotificationManager::class.java)
                .notify(Transfer.ID,Transfer.notice(context,p))
        } catch (_: SecurityException) { /* Notifications disabled. */ }
        handler.postDelayed(this,1000)
    }
    fun stop() { handler.removeCallbacks(this); Transfer.running=false }
}

class TransferService: Service() {
    private var monitor: Monitor? = null
    override fun onBind(intent: Intent): IBinder? = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startForeground(Transfer.ID,Transfer.notice(this,0))
        monitor?.stop()
        monitor=Monitor(this) { stopSelf() }
        return START_NOT_STICKY
    }
    override fun onDestroy() { monitor?.stop(); super.onDestroy() }
}

class TransferJob: JobService() {
    private var monitor: Monitor? = null
    override fun onStartJob(params: JobParameters): Boolean {
        if (Build.VERSION.SDK_INT < 34) return false
        setNotification(params,Transfer.ID,Transfer.notice(this,0),JOB_END_NOTIFICATION_POLICY_REMOVE)
        monitor=Monitor(this) { jobFinished(params,false) }
        return true
    }
    override fun onStopJob(params: JobParameters): Boolean {
        monitor?.stop()
        monitor = null
        // This job monitors background progress. A scheduler change must
        // not cancel foreground transfers being managed by the activity.
        val userStop = Build.VERSION.SDK_INT >= 31 && params.stopReason == JobParameters.STOP_REASON_USER
        if (!Transfer.visible || userStop) Transfer.pause(userStop)
        return false
    }
}
