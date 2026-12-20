import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let folderAccess = FolderAccess()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    do {
      // Keep the same Application Support/shelf path used by Flutter.
      let files = FileManager.default
      let support = try files.url(
        for: .applicationSupportDirectory,
        in: .userDomainMask,
        appropriateFor: nil,
        create: true
      )
      var shelf = support.appendingPathComponent("shelf", isDirectory: true)
      try files.createDirectory(at: shelf, withIntermediateDirectories: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try shelf.setResourceValues(values)
    } catch {
      NSLog("Could not exclude the Mana Reader shelf from device backup.")
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "mana_reader/folder",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [folderAccess] call, result in
      switch call.method {
      case "pick":
        folderAccess.pick(result)
      case "release":
        folderAccess.release()
        result(nil)
      case "deviceBudget":
        let device = ProcessInfo.processInfo
        result(["memoryMiB": Int(device.physicalMemory / 1_048_576),
                "cores": device.processorCount])
      case "freeBytes":
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        result(values?.volumeAvailableCapacityForImportantUsage)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

private final class FolderAccess: NSObject, UIDocumentPickerDelegate {
  private var pending: FlutterResult?
  private var selected: URL?
  private var scoped = false

  func pick(_ result: @escaping FlutterResult) {
    guard pending == nil, selected == nil else {
      result(FlutterError(code: "busy", message: "A folder import is in progress.", details: nil))
      return
    }
    guard let presenter = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene })
      .filter({ $0.activationState == .foregroundActive })
      .compactMap({ $0.keyWindow?.rootViewController })
      .first,
      presenter.presentedViewController == nil
    else {
      result(FlutterError(code: "unavailable", message: "Could not open Files.", details: nil))
      return
    }

    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
    picker.delegate = self
    picker.isModalInPresentation = true
    pending = result
    presenter.present(picker, animated: true)
  }

  func release() {
    if scoped {
      selected?.stopAccessingSecurityScopedResource()
    }
    selected = nil
    scoped = false
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pending else { return }
    pending = nil
    guard let folder = urls.first else {
      result(FlutterError(code: "permission", message: "Could not access this folder.", details: nil))
      return
    }
    scoped = folder.startAccessingSecurityScopedResource()
    guard scoped || FileManager.default.isReadableFile(atPath: folder.path) else {
      result(FlutterError(code: "permission", message: "Could not access this folder.", details: nil))
      return
    }
    selected = folder
    result(folder.path)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let result = pending
    pending = nil
    result?(nil)
  }
}
