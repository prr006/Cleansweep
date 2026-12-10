import Flutter
import Foundation

public class StorageVolumeInfoPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "cleansweep/storage_info", binaryMessenger: registrar.messenger())
    let instance = StorageVolumeInfoPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "listVolumes" else {
      result(FlutterMethodNotImplemented)
      return
    }
    do {
      let values = try FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
      let total = (values[.systemSize] as? NSNumber)?.int64Value
      let available = (values[.systemFreeSize] as? NSNumber)?.int64Value
      let totalValue: Any = total.map { $0 as Any } ?? NSNull()
      let availableValue: Any = available.map { $0 as Any } ?? NSNull()
      result([[
        "name": "App-accessible device storage",
        "identifier": "app-container-volume",
        "totalBytes": totalValue,
        "availableBytes": availableValue,
        "fileSystem": "FileManager volume capacity"
      ]])
    } catch {
      result(FlutterError(code: "storage_unavailable", message: error.localizedDescription, details: nil))
    }
  }
}
