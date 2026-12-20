import BackgroundTasks
import UIKit

/// 所有窗口的创建、到期和释放都在主队列串行处理。
final class IosBackgroundBackup {
  static let shared = IosBackgroundBackup()
  private let identifier = "app.packingproof.mobile.backup.processing"
  private var token: UUID?
  private var shortTask: UIBackgroundTaskIdentifier = .invalid
  private var processing: BGProcessingTask?
  private weak var host: IosBackupHostApi?

  func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) {
      [weak self] task in
      guard let self, let task = task as? BGProcessingTask,
            UIApplication.shared.applicationState == .background else {
        task.setTaskCompleted(success: false)
        return
      }
      let host = PigeonPlatform.backgroundBackupHost()
      guard host.automaticBackupEnabled else {
        task.setTaskCompleted(success: true)
        return
      }
      let id = self.token ?? UUID()
      self.processing = task
      task.expirationHandler = { [weak self] in
        DispatchQueue.main.async { self?.finish(id, drained: false) }
      }
      if self.token == nil { self.start(host, id: id) }
      self.endShortTask()
    }
  }

  func enterBackground(_ host: IosBackupHostApi) {
    if token == nil && host.automaticBackupEnabled {
      let id = UUID()
      shortTask = UIApplication.shared.beginBackgroundTask(withName: "录像备份") {
        [weak self] in
        guard self?.processing == nil else { return }
        self?.finish(id, drained: false)
      }
      if shortTask == .invalid {
        schedule()
      } else {
        start(host, id: id)
      }
    }
    host.onHostBackground()
  }

  private func start(_ host: IosBackupHostApi, id: UUID) {
    self.host = host
    token = id
    // 被系统终止时仍有下一次执行机会，队列清空后撤销。
    schedule()
    host.beginBackgroundUploads { [weak self] drained in
      self?.finish(id, drained: drained)
    }
  }

  func foreground() {
    if let token { finish(token, drained: true) }
  }

  func shutdown() {
    if let token { finish(token, drained: false) }
  }

  private func finish(_ id: UUID, drained: Bool) {
    guard token == id else { return }
    token = nil
    host?.endBackgroundUploads()
    if drained || host?.automaticBackupEnabled == false {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
    processing?.setTaskCompleted(success: drained)
    processing = nil
    endShortTask()
  }

  private func endShortTask() {
    guard shortTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(shortTask)
    shortTask = .invalid
  }

  private func schedule() {
    let request = BGProcessingTaskRequest(identifier: identifier)
    request.requiresNetworkConnectivity = true
    request.requiresExternalPower = false
    request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      NSLog("PackingProof background scheduling failed: %@", error.localizedDescription)
    }
  }
}
