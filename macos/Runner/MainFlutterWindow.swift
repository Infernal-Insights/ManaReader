import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let controller = FlutterViewController()
    let windowFrame = frame
    contentViewController = controller
    setFrame(windowFrame, display: true)
    RegisterGeneratedPlugins(registry: controller)

    // Keep potentially slow bookmark resolution off the UI thread. All access
    // to the store runs on the same serial queue, including overlapping scans.
    let channel = FlutterMethodChannel(
      name: "mana_reader/mac_access",
      binaryMessenger: controller.engine.binaryMessenger
    )
    let access = LibraryAccess()
    let queue = DispatchQueue(label: "com.infernalinsights.manareader.access")
    channel.setMethodCallHandler { call, result in
      queue.async {
        let value: Any?
        do {
          switch call.method {
          case "restore":
            value = try access.restore()
          case "remember", "rememberDownloads":
            value = (call.arguments as? String).map {
              access.remember($0, downloads: call.method == "rememberDownloads")
            } ?? false
          case "forget":
            if let path = call.arguments as? String { try access.forget(path) }
            value = nil
          case "prune":
            if let args = call.arguments as? [String: Any], let paths = args["sources"] as? [String] {
              try access.prune(paths, downloads: args["downloads"] as? String)
            }
            value = nil
          case "freeBytes":
            value = (call.arguments as? String).flatMap { try? access.freeBytes($0) }
          default:
            value = FlutterMethodNotImplemented
          }
        } catch {
          value = FlutterError(
            code: "access", message: "Could not update access to linked books.", details: nil
          )
        }
        DispatchQueue.main.async { result(value) }
      }
    }

    super.awakeFromNib()
  }
}
