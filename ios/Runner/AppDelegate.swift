import Flutter
import QuickLook
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
  /// The attachment on the screen.
  private var shown: URL?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let messenger = registrar(forPlugin: "btox/files")?.messenger() {
      FlutterMethodChannel(name: "btox/files", binaryMessenger: messenger)
        .setMethodCallHandler { [weak self] call, result in
          if call.method == "open", let file = call.arguments as? [String], file.count == 2 {
            result(self?.open(file[0], as: file[1]) ?? false)
          } else {
            result(FlutterMethodNotImplemented)
          }
        }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Show an attachment. We need a link with the right name because iOS displays
  /// the name of the file.
  private func open(_ path: String, as name: String) -> Bool {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let link = folder.appendingPathComponent((name as NSString).lastPathComponent)
    guard let screen,
      (try? files.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
      (try? files.linkItem(at: URL(fileURLWithPath: path), to: link)) != nil
    else {
      return false
    }
    shown = link
    let preview = QLPreviewController()
    preview.dataSource = self
    preview.delegate = self
    screen.present(preview, animated: true)
    return true
  }

  /// The page or dialog on top.
  private var screen: UIViewController? {
    let windows = UIApplication.shared.connectedScenes.flatMap { ($0 as? UIWindowScene)?.windows ?? [] }
    var top = windows.first { $0.isKeyWindow }?.rootViewController
    while let next = top?.presentedViewController {
      top = next
    }
    return top
  }

  func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
    shown == nil ? 0 : 1
  }

  func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
    shown! as NSURL
  }

  func previewControllerDidDismiss(_ controller: QLPreviewController) {
    if let shown {
      try? FileManager.default.removeItem(at: shown.deletingLastPathComponent())
    }
    shown = nil
  }
}
