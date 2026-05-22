package com.kyochon.k1_tablet_v2

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.util.Base64
import android.util.DisplayMetrics
import android.util.Log
import androidx.core.app.NotificationCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.ByteArrayOutputStream

class ScreenCapturePlugin : FlutterPlugin, ActivityAware, PluginRegistry.ActivityResultListener {

    companion object {
        private const val TAG = "ScreenCapture"
        private const val METHOD_CHANNEL = "com.kyochon.k1/screen_capture"
        private const val EVENT_CHANNEL = "com.kyochon.k1/screen_capture_frames"
        private const val REQUEST_CODE = 9001
        private const val NOTIFICATION_CHANNEL_ID = "screen_capture_channel"
        private const val NOTIFICATION_ID = 9001
    }

    private var activity: Activity? = null
    private var context: Context? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null

    private var mediaProjectionManager: MediaProjectionManager? = null
    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null

    private var captureThread: HandlerThread? = null
    private var captureHandler: Handler? = null
    private var isCapturing = false
    private var captureIntervalMs = 100L  // ~10fps
    private var jpegQuality = 65
    private var scaleFactor = 0.5f

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext

        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "startCapture" -> {
                    captureIntervalMs = (call.argument<Int>("intervalMs") ?: 100).toLong()
                    jpegQuality = call.argument<Int>("quality") ?: 65
                    scaleFactor = (call.argument<Double>("scale") ?: 0.5).toFloat()
                    requestScreenCapture()
                    result.success(true)
                }
                "stopCapture" -> {
                    stopCapture()
                    result.success(true)
                }
                "isCapturing" -> {
                    result.success(isCapturing)
                }
                else -> result.notImplemented()
            }
        }

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel?.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
            }
            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        stopCapture()
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivity() {
        stopCapture()
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    private fun requestScreenCapture() {
        val act = activity ?: return
        mediaProjectionManager = act.getSystemService(Context.MEDIA_PROJECTION_SERVICE)
                as MediaProjectionManager
        val intent = mediaProjectionManager?.createScreenCaptureIntent() ?: return
        act.startActivityForResult(intent, REQUEST_CODE)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE) return false

        if (resultCode == Activity.RESULT_OK && data != null) {
            // Start foreground service first (Android 10+ requirement)
            startForegroundService(resultCode, data)
        } else {
            Log.w(TAG, "Screen capture permission denied")
            eventSink?.error("PERMISSION_DENIED", "Screen capture permission denied", null)
        }
        return true
    }

    private fun startForegroundService(resultCode: Int, data: Intent) {
        val ctx = context ?: return

        // Create notification channel
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                NOTIFICATION_CHANNEL_ID,
                "화면 공유",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "K1 화면을 관제 대시보드에 공유 중입니다"
            }
            val nm = ctx.getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(channel)
        }

        // Start the foreground service
        val serviceIntent = Intent(ctx, ScreenCaptureForegroundService::class.java).apply {
            putExtra("resultCode", resultCode)
            putExtra("data", data)
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            ctx.startForegroundService(serviceIntent)
        } else {
            ctx.startService(serviceIntent)
        }

        // Wait a moment for service to start, then begin capture
        Handler(android.os.Looper.getMainLooper()).postDelayed({
            startCapture(resultCode, data)
        }, 500)
    }

    private fun startCapture(resultCode: Int, data: Intent) {
        val act = activity ?: return

        mediaProjection = mediaProjectionManager?.getMediaProjection(resultCode, data)
        if (mediaProjection == null) {
            Log.e(TAG, "Failed to get MediaProjection")
            return
        }

        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        act.windowManager.defaultDisplay.getMetrics(metrics)

        val screenWidth = (metrics.widthPixels * scaleFactor).toInt()
        val screenHeight = (metrics.heightPixels * scaleFactor).toInt()
        val density = metrics.densityDpi

        imageReader = ImageReader.newInstance(
            screenWidth, screenHeight,
            PixelFormat.RGBA_8888, 2
        )

        virtualDisplay = mediaProjection?.createVirtualDisplay(
            "K1ScreenCapture",
            screenWidth, screenHeight, density,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            imageReader?.surface, null, null
        )

        captureThread = HandlerThread("ScreenCaptureThread").also { it.start() }
        captureHandler = Handler(captureThread!!.looper)

        isCapturing = true
        Log.i(TAG, "Started capture: ${screenWidth}x${screenHeight}, interval=${captureIntervalMs}ms")

        scheduleNextCapture()
    }

    private fun scheduleNextCapture() {
        if (!isCapturing) return
        captureHandler?.postDelayed({
            captureFrame()
            scheduleNextCapture()
        }, captureIntervalMs)
    }

    private fun captureFrame() {
        if (!isCapturing || imageReader == null) return

        val image = imageReader?.acquireLatestImage() ?: return
        try {
            val plane = image.planes[0]
            val buffer = plane.buffer
            val pixelStride = plane.pixelStride
            val rowStride = plane.rowStride
            val rowPadding = rowStride - pixelStride * image.width

            val bitmap = Bitmap.createBitmap(
                image.width + rowPadding / pixelStride,
                image.height,
                Bitmap.Config.ARGB_8888
            )
            bitmap.copyPixelsFromBuffer(buffer)

            // Crop to actual width (remove padding)
            val croppedBitmap = if (rowPadding > 0) {
                Bitmap.createBitmap(bitmap, 0, 0, image.width, image.height).also {
                    bitmap.recycle()
                }
            } else {
                bitmap
            }

            // Compress to JPEG
            val outputStream = ByteArrayOutputStream()
            croppedBitmap.compress(Bitmap.CompressFormat.JPEG, jpegQuality, outputStream)
            croppedBitmap.recycle()

            val jpegBytes = outputStream.toByteArray()
            val base64 = Base64.encodeToString(jpegBytes, Base64.NO_WRAP)

            // Send to Flutter via EventChannel
            val frameData = mapOf(
                "image" to base64,
                "width" to image.width,
                "height" to image.height,
                "timestamp" to System.currentTimeMillis(),
                "size" to jpegBytes.size
            )

            Handler(android.os.Looper.getMainLooper()).post {
                eventSink?.success(frameData)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Frame capture error: ${e.message}")
        } finally {
            image.close()
        }
    }

    private fun stopCapture() {
        isCapturing = false
        virtualDisplay?.release()
        virtualDisplay = null
        imageReader?.close()
        imageReader = null
        mediaProjection?.stop()
        mediaProjection = null
        captureThread?.quitSafely()
        captureThread = null
        captureHandler = null

        // Stop foreground service
        context?.let {
            val intent = Intent(it, ScreenCaptureForegroundService::class.java)
            it.stopService(intent)
        }

        Log.i(TAG, "Capture stopped")
    }
}

/**
 * Foreground Service for MediaProjection (Android 10+ requirement).
 */
class ScreenCaptureForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = NotificationCompat.Builder(this, "screen_capture_channel")
            .setContentTitle("K1 화면 공유 중")
            .setContentText("관제 대시보드에 화면을 전송하고 있습니다")
            .setSmallIcon(android.R.drawable.ic_menu_camera)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(9001, notification,
                android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(9001, notification)
        }

        return START_NOT_STICKY
    }
}
