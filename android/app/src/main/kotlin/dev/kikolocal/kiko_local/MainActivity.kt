package dev.kikolocal.kiko_local

import com.ryanheise.audioservice.AudioServiceActivity
import android.os.StatFs
import android.os.Build
import android.os.Environment
import android.net.ConnectivityManager
import android.content.Context
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// audio_service 要求宿主 Activity 提供 AudioService 的 FlutterEngine
/// 配置（官方 README 接入步骤），否则 AudioService.init 抛
/// IllegalStateException 导致启动卡 splash。
class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val importChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.rlplayer/import")
        SubtitleImportService.onTimeout = { runOnUiThread { importChannel.invokeMethod("pauseImport", null) } }
        importChannel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "start" -> {
                        startForegroundService(Intent(this, SubtitleImportService::class.java))
                        result.success(true)
                    }
                    "progress" -> {
                        startService(Intent(this, SubtitleImportService::class.java)
                            .putExtra("text", call.argument<String>("text")))
                        result.success(null)
                    }
                    "stop" -> {
                        stopService(Intent(this, SubtitleImportService::class.java))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) { result.error("import_background", e.message, null) }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.rlplayer/storage")
            .setMethodCallHandler { call, result ->
                if (call.method == "deviceDiagnostics") {
                    result.success(mapOf("manufacturer" to Build.MANUFACTURER,
                        "brand" to Build.BRAND, "model" to Build.MODEL,
                        "android" to Build.VERSION.RELEASE, "sdk" to Build.VERSION.SDK_INT,
                        "build" to Build.DISPLAY, "hardware" to Build.HARDWARE,
                        "fontScale" to resources.configuration.fontScale,
                        "densityDpi" to resources.configuration.densityDpi,
                        "allFiles" to (Build.VERSION.SDK_INT < 30 || Environment.isExternalStorageManager())))
                } else if (call.method == "networkProxy") {
                    val connectivity = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                    val proxy = connectivity.defaultProxy
                    result.success(mapOf("host" to (proxy?.host ?: ""), "port" to (proxy?.port ?: 0),
                        "exclusions" to (proxy?.exclusionList?.toList() ?: emptyList<String>())))
                } else if (call.method == "accessStatus") {
                    val roots = mutableListOf(filesDir.absolutePath, cacheDir.absolutePath)
                    getExternalFilesDirs(null).filterNotNull().forEach {
                        roots.add(it.absolutePath)
                        roots.add(it.absolutePath.replace("/storage/emulated/0", "/sdcard"))
                    }
                    result.success(mapOf("sdk" to Build.VERSION.SDK_INT,
                        "allFiles" to (Build.VERSION.SDK_INT < 30 || Environment.isExternalStorageManager()),
                        "privateRoots" to roots))
                } else if (call.method != "availableBytes") {
                    result.notImplemented()
                } else {
                    try {
                        val path = call.argument<String>("path") ?: filesDir.absolutePath
                        result.success(StatFs(path).availableBytes)
                    } catch (e: Exception) {
                        result.error("storage_unavailable", e.message, null)
                    }
                }
            }
    }
}
