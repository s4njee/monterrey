import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    excludeLibraryFromBackup()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func excludeLibraryFromBackup() {
    guard var directory = try? FileManager.default.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    ) else { return }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? directory.setResourceValues(values)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // The reader's device channel: the battery level for its clock (TAB-8),
    // which hides the status bar (0 to 100, or -1 where it isn't known, as in
    // the simulator), and the rotation lock (TAB-6).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MonterreyDevice") {
      FlutterMethodChannel(name: "dev.monterrey/device", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, result in
          switch call.method {
          case "battery":
            UIDevice.current.isBatteryMonitoringEnabled = true
            let level = UIDevice.current.batteryLevel
            result(level < 0 ? -1 : Int((level * 100).rounded()))
          case "model":
            result(deviceModel())
          case "holdOrientation":
            result(MonterreyViewController.hold(call.arguments as? Bool ?? false))
          default:
            result(FlutterMethodNotImplemented)
          }
        }
    }
  }
}

/// The name the server shows for this device (PR-3). iOS 16 and later give
/// apps "iPad" for the owner's device name, so the hardware identifier names the
/// iPad minis, the tablets this app is tested on; other models are "iPad" or
/// "iPhone", and can be renamed in Settings.
func deviceModel() -> String {
  var identifier = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
  if identifier.isEmpty {
    var system = utsname()
    uname(&system)
    identifier = withUnsafeBytes(of: system.machine) { bytes in
      String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
  }
  let minis = ["iPad11,1", "iPad11,2", "iPad14,1", "iPad14,2", "iPad16,1", "iPad16,2"]
  return minis.contains(identifier) ? "iPad mini" : UIDevice.current.model
}

/// The app's Flutter view, able to hold the orientation the iPad is in while a
/// book is open (TAB-6). iPadOS 26 ignores an app's list of orientations, so
/// SystemChrome.setPreferredOrientations does nothing there; asking the system
/// to lock the current one is the supported way (TN3192). In a window (Stage
/// Manager, Split View) the system decides, and the app doesn't ask.
class MonterreyViewController: FlutterViewController {
  private var orientationHeld = false

  override var prefersInterfaceOrientationLocked: Bool { orientationHeld }

  /// Holds or lets go; whether a view was there to ask.
  static func hold(_ on: Bool) -> Bool {
    let views = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .compactMap { $0.rootViewController as? MonterreyViewController }
    for view in views where view.orientationHeld != on {
      view.orientationHeld = on
      if #available(iOS 26.0, *) {
        view.setNeedsUpdateOfPrefersInterfaceOrientationLocked()
      }
    }
    return !views.isEmpty
  }
}
