import Flutter
import UIKit

/// Only the foreground recording page owns brightness. No camera or writer changes.
final class IosScreenDimPlatform: NSObject {
  private let channel: FlutterMethodChannel
  var onDimChanged: ((Bool) -> Void)?
  private var original: CGFloat?
  private var applied: CGFloat?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "app.packingproof.mobile/screen_dim", binaryMessenger: messenger)
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(willResignActive(_:)), name: UIApplication.willResignActiveNotification, object: nil
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "restore": self.restore()
      case "dim":
        guard UIApplication.shared.applicationState == .active else {
          result(FlutterError(code: "inactive", message: "Screen inactive", details: nil))
          return
        }
        if self.original == nil && UIScreen.main.brightness > 0.08 {
          self.original = UIScreen.main.brightness
          UIScreen.main.brightness = 0.08
          self.applied = UIScreen.main.brightness
          self.onDimChanged?(true)
        }
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
    }
  }

  @objc private func willResignActive(_ notification: Notification) {
    restore()
  }

  func restore() {
    // Preserve a manual adjustment made in Control Center.
    if let original = original, let applied = applied,
       abs(UIScreen.main.brightness - applied) < 0.01 {
      UIScreen.main.brightness = original
    }
    onDimChanged?(false)
    original = nil
    applied = nil
  }
}
