package com.cleansweep.storage_volume_info

import android.content.Context
import android.os.Build
import android.os.StatFs
import android.os.storage.StorageManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

class StorageVolumeInfoPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "cleansweep/storage_info")
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "listVolumes") {
            result.notImplemented()
            return
        }
        try {
            val manager = context.getSystemService(Context.STORAGE_SERVICE) as StorageManager
            val roots = linkedMapOf<String, Pair<File, String>>()
            roots[context.filesDir.absolutePath] = Pair(context.filesDir, "App device storage")
            context.getExternalFilesDirs(null).filterNotNull().forEach { directory ->
                val storageVolume = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    manager.getStorageVolume(directory)
                } else null
                val label = storageVolume?.getDescription(context) ?: "App-accessible storage"
                roots[directory.absolutePath] = Pair(directory, label)
            }
            val volumes = roots.values.mapNotNull { (directory, label) ->
                try {
                    val stats = StatFs(directory.absolutePath)
                    val total = stats.totalBytes
                    val available = stats.availableBytes
                    mapOf(
                        "name" to label,
                        "identifier" to directory.absolutePath,
                        "totalBytes" to total,
                        "availableBytes" to available,
                        "fileSystem" to "Android accessible volume"
                    )
                } catch (_: Exception) {
                    mapOf(
                        "name" to label,
                        "identifier" to directory.absolutePath,
                        "totalBytes" to null,
                        "availableBytes" to null,
                        "fileSystem" to "Android accessible volume"
                    )
                }
            }
            result.success(volumes)
        } catch (error: SecurityException) {
            result.error("permission_denied", "Storage capacity is not accessible to this app.", null)
        } catch (error: Exception) {
            result.error("storage_unavailable", error.message ?: "Storage query failed.", null)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }
}
