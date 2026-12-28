import Flutter
import UIKit

/// Only the foreground recording page owns brightness. No camera or writer changes.
final class IosScreenDimPlatform: NSObject {
  private let channel: FlutterMethodChannel
  var onDimChanged: ((Bool) -> Void)?
  private var original: CGFloat?
  // iOS 真机写入 0.08 后可能稳定在 0.10，使用可直接核对的低亮目标。
  static let dimLevel: CGFloat = 0.10

  static func shouldRestore(current: CGFloat, original: CGFloat) -> Bool {
    // 写入后立即读取可能仍是旧值。快速唤醒时也要撤销尚未生效的调暗。
    abs(current - dimLevel) < 0.001 || abs(current - original) < 0.001
  }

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
        let current = UIScreen.main.brightness
        if self.original == nil && current > Self.dimLevel {
          self.original = current
          UIScreen.main.brightness = Self.dimLevel
        }
        self.onDimChanged?(true)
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
    if let original = original,
       Self.shouldRestore(current: UIScreen.main.brightness, original: original) {
      UIScreen.main.brightness = original
    }
    onDimChanged?(false)
    original = nil
  }
}
