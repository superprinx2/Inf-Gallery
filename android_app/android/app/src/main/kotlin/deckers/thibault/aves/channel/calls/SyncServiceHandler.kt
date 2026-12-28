package deckers.thibault.aves.channel.calls

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.app.Activity
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import deckers.thibault.aves.MainActivity
import deckers.thibault.aves.SyncForegroundService
import java.util.concurrent.CompletableFuture
import kotlin.concurrent.thread
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Canal Dart <-> Android para el servicio de sincronización de Inf Gallery. */
class SyncServiceHandler(private val context: Context) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "start" -> {
                    val intent = Intent(context, SyncForegroundService::class.java)
                        .putExtra(SyncForegroundService.EXTRA_TEXT, call.argument<String>("text"))
                    ContextCompat.startForegroundService(context, intent)
                    result.success(true)
                }
                "update" -> {
                    if (SyncForegroundService.running) {
                        val intent = Intent(context, SyncForegroundService::class.java)
                            .setAction(SyncForegroundService.ACTION_UPDATE)
                            .putExtra(SyncForegroundService.EXTRA_TEXT, call.argument<String>("text"))
                            .putExtra(SyncForegroundService.EXTRA_TITLE, call.argument<String>("title"))
                        context.startService(intent)
                    }
                    result.success(SyncForegroundService.running)
                }
                "stop" -> {
                    context.stopService(Intent(context, SyncForegroundService::class.java))
                    result.success(true)
                }
                "shareText" -> {
                    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, call.argument<String>("text"))
                    context.startActivity(Intent.createChooser(send, call.argument<String>("title")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    result.success(true)
                }
                "isRunning" -> result.success(SyncForegroundService.running)
                "wasStoppedByUser" -> result.success(SyncForegroundService.stopRequested)
                "isIgnoringBatteryOptimizations" -> {
                    val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
                    result.success(pm.isIgnoringBatteryOptimizations(context.packageName))
                }
                "requestIgnoreBatteryOptimizations" -> {
                    requestIgnoreBattery()
                    result.success(true)
                }
                "canManageMedia" -> {
                    result.success(
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) android.provider.MediaStore.canManageMedia(context) else true
                    )
                }
                "requestManageMedia" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        val intent = Intent(Settings.ACTION_REQUEST_MANAGE_MEDIA)
                            .setData(Uri.parse("package:${context.packageName}"))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(intent)
                    }
                    result.success(true)
                }
                "deleteMedia" -> {
                    val uris = (call.argument<List<String>>("uris") ?: emptyList()).map { Uri.parse(it) }
                    thread(name = "gi-delete") {
                        val deleted = try {
                            deleteMedia(uris)
                        } catch (e: Exception) {
                            emptyList()
                        }
                        android.os.Handler(android.os.Looper.getMainLooper()).post { result.success(deleted) }
                    }
                }
                "contentUriFor" -> {
                    val path = call.argument<String>("path")
                    result.success(path?.let { androidx.core.content.FileProvider.getUriForFile(context, "${context.packageName}.file_provider", java.io.File(it)).toString() })
                }
                "installApk" -> {
                    val path = call.argument<String>("path") ?: return result.error("no-path", null, null)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !context.packageManager.canRequestPackageInstalls()) {
                        val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES)
                            .setData(Uri.parse("package:${context.packageName}"))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(intent)
                        result.success("needs_permission")
                    } else {
                        val uri = androidx.core.content.FileProvider.getUriForFile(context, "${context.packageName}.file_provider", java.io.File(path))
                        val intent = Intent(Intent.ACTION_VIEW)
                            .setDataAndType(uri, "application/vnd.android.package-archive")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(intent)
                        result.success("started")
                    }
                }
                "deviceName" -> {
                    val name = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
                    result.success(name ?: "${Build.MANUFACTURER} ${Build.MODEL}")
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("sync-error", e.message, null)
        }
    }

    private fun exists(uri: Uri): Boolean = try {
        context.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns._ID), null, null, null)?.use { it.count > 0 } ?: false
    } catch (_: Exception) {
        false
    }

    /**
     * Borra fotos/videos del celular que ya fueron verificados en la laptop.
     * Android 11+: una sola solicitud por tanda (sin preguntar si la app tiene
     * "Administrar multimedia"; si no, una única confirmación del usuario).
     * Devuelve las URI realmente borradas.
     */
    private fun deleteMedia(uris: List<Uri>): List<String> {
        if (uris.isEmpty()) return emptyList()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && context is Activity) {
            val pi = MediaStore.createDeleteRequest(context.contentResolver, uris)
            val completer = CompletableFuture<Boolean>()
            MainActivity.pendingPermissionCompleter = completer
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                try {
                    context.startIntentSenderForResult(pi.intentSender, MainActivity.SCOPED_STORAGE_PERMISSION_REQUEST, null, 0, 0, 0, null)
                } catch (e: Exception) {
                    completer.complete(false)
                }
            }
            completer.join()
            MainActivity.pendingPermissionCompleter = null
        } else {
            for (uri in uris) {
                try {
                    context.contentResolver.delete(uri, null, null)
                } catch (_: Exception) {
                }
            }
        }
        return uris.filter { !exists(it) }.map { it.toString() }
    }

    @SuppressLint("BatteryLife")
    private fun requestIgnoreBattery() {
        val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
            .setData(Uri.parse("package:${context.packageName}"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            context.startActivity(intent)
        } catch (_: Exception) {
            context.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    companion object {
        const val CHANNEL = "galeria_infinite/sync_service"
    }
}
