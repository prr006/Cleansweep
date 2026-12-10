package com.cleansweep.storage_volume_info;

import android.content.Context;
import android.os.Build;
import android.os.StatFs;
import android.os.storage.StorageManager;
import android.os.storage.StorageVolume;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public final class StorageVolumeInfoPlugin implements FlutterPlugin, MethodChannel.MethodCallHandler {
  private MethodChannel channel;
  private Context context;

  @Override
  public void onAttachedToEngine(FlutterPluginBinding binding) {
    context = binding.getApplicationContext();
    channel = new MethodChannel(binding.getBinaryMessenger(), "cleansweep/storage_info");
    channel.setMethodCallHandler(this);
  }

  @Override
  public void onMethodCall(MethodCall call, MethodChannel.Result result) {
    if (!"listVolumes".equals(call.method)) {
      result.notImplemented();
      return;
    }
    try {
      StorageManager manager = (StorageManager) context.getSystemService(Context.STORAGE_SERVICE);
      Map<String, String> roots = new LinkedHashMap<>();
      roots.put(context.getFilesDir().getAbsolutePath(), "App device storage");
      File[] external = context.getExternalFilesDirs(null);
      if (external != null) {
        for (File directory : external) {
          if (directory == null) continue;
          String label = "App-accessible storage";
          if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && manager != null) {
            StorageVolume volume = manager.getStorageVolume(directory);
            if (volume != null) label = volume.getDescription(context);
          }
          roots.put(directory.getAbsolutePath(), label);
        }
      }
      List<Map<String, Object>> volumes = new ArrayList<>();
      for (Map.Entry<String, String> entry : roots.entrySet()) {
        Map<String, Object> volume = new LinkedHashMap<>();
        volume.put("name", entry.getValue());
        volume.put("identifier", entry.getKey());
        volume.put("fileSystem", "Android accessible volume");
        try {
          StatFs stats = new StatFs(entry.getKey());
          volume.put("totalBytes", stats.getTotalBytes());
          volume.put("availableBytes", stats.getAvailableBytes());
        } catch (Exception ignored) {
          volume.put("totalBytes", null);
          volume.put("availableBytes", null);
        }
        volumes.add(volume);
      }
      result.success(volumes);
    } catch (SecurityException error) {
      result.error("permission_denied", "Storage capacity is not accessible to this app.", null);
    } catch (Exception error) {
      result.error("storage_unavailable", error.getMessage(), null);
    }
  }

  @Override
  public void onDetachedFromEngine(FlutterPluginBinding binding) {
    channel.setMethodCallHandler(null);
    channel = null;
    context = null;
  }
}
