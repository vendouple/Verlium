package dev.verlium.verlium

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.os.Build
import android.content.pm.PackageManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.RemoteViews
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

private const val CAPTURE = "dev.verlium.verlium.CAPTURE"

class MainActivity : FlutterActivity() {
    private var companionChannel: MethodChannel? = null
    private var ready = false
    private var permissionResult: MethodChannel.Result? = null

    private fun captureShortcut(enabled: Boolean): Boolean {
        val notifications = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (!enabled) {
            notifications.cancel(310)
            return true
        }
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED) return false
        if (!notifications.areNotificationsEnabled()) return false
        val channel = "verlium_capture"
        if (Build.VERSION.SDK_INT >= 26) {
            notifications.createNotificationChannel(
                NotificationChannel(channel, "Quick capture", NotificationManager.IMPORTANCE_LOW))
            if (notifications.getNotificationChannel(channel)?.importance == NotificationManager.IMPORTANCE_NONE)
                return false
        }
        val intent = Intent(this, MainActivity::class.java).setAction(CAPTURE)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val action = PendingIntent.getActivity(this, 310, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channel)
                      else Notification.Builder(this)
        notifications.notify(310, builder.setSmallIcon(android.R.drawable.ic_input_add)
            .setContentTitle("Verlium · Quick capture").setContentText("Add a task, assignment or reminder")
            .setContentIntent(action).setOngoing(true).setOnlyAlertOnce(true).setShowWhen(false).build())
        return true
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 310) {
            permissionResult?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED && captureShortcut(true))
            permissionResult = null
        }
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        companionChannel = MethodChannel(engine.dartExecutor.binaryMessenger, "verlium/companion").apply {
            setMethodCallHandler { call, result ->
                if (call.method == "ready") {
                    ready = true
                    result.success(null)
                    deliver(intent)
                } else if (call.method == "captureShortcut") {
                    val enabled = call.argument<Boolean>("enabled") == true
                    if (enabled && call.argument<Boolean>("ask") == true && Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        if (permissionResult == null) {
                            permissionResult = result
                            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 310)
                        } else result.success(false)
                    } else result.success(captureShortcut(enabled))
                } else if (call.method == "widget") {
                    val summary = call.arguments as? String ?: ""
                    getSharedPreferences("widget", MODE_PRIVATE).edit().putString("summary", summary).apply()
                    val manager = AppWidgetManager.getInstance(this@MainActivity)
                    val ids = manager.getAppWidgetIds(android.content.ComponentName(this@MainActivity, StudyWidget::class.java))
                    StudyWidget().onUpdate(this@MainActivity, manager, ids)
                    result.success(null)
                } else result.notImplemented()
            }
        }
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (ready) deliver(intent)
    }
    @Suppress("DEPRECATION")
    private fun deliver(incoming: Intent) {
        if (incoming.action != Intent.ACTION_SEND && incoming.action != CAPTURE) return
        setIntent(Intent(this, MainActivity::class.java))
        val text = incoming.getStringExtra(Intent.EXTRA_TEXT)?.take(80000) ?: ""
        val uri = incoming.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        if (uri == null) {
            companionChannel?.invokeMethod("capture", mapOf("text" to text))
            return
        }
        if (uri.scheme != "content" || incoming.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION == 0) return
        Thread {
            val payload = runCatching {
                val ext = when (contentResolver.getType(uri)) {
                    "application/pdf" -> "pdf"
                    "image/jpeg" -> "jpg"
                    "image/png" -> "png"
                    "image/webp" -> "webp"
                    "text/plain" -> "txt"
                    else -> error("Unsupported file type")
                }
                val bytes = contentResolver.openInputStream(uri)!!.use { stream ->
                    val out = java.io.ByteArrayOutputStream()
                    val buffer = ByteArray(16384)
                    while (true) {
                        val count = stream.read(buffer)
                        if (count < 0) break
                        require(out.size() + count <= 25 * 1024 * 1024)
                        out.write(buffer, 0, count)
                    }
                    out.toByteArray()
                }
                mapOf("text" to text, "filename" to "shared.$ext", "bytes" to bytes)
            }.getOrElse { mapOf("error" to "Share a PDF, text file or supported image under 25 MB.") }
            runOnUiThread { companionChannel?.invokeMethod("capture", payload) }
        }.start()
    }
}

class StudyWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val launch = Intent(context, MainActivity::class.java).setAction(CAPTURE)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val action = PendingIntent.getActivity(context, 42, launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val summary = context.getSharedPreferences("widget", Context.MODE_PRIVATE).getString("summary", "Study planner")
        for (id in ids) {
            val views = RemoteViews(context.packageName, android.R.layout.simple_list_item_1)
            views.setTextViewText(android.R.id.text1, "Verlium   + Capture\n$summary")
            views.setInt(android.R.id.text1, "setBackgroundColor", 0xff292647.toInt())
            views.setTextColor(android.R.id.text1, 0xffffffff.toInt())
            views.setOnClickPendingIntent(android.R.id.text1, action)
            manager.updateAppWidget(id, views)
        }
    }
}
