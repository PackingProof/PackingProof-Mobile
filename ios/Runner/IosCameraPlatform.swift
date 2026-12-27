import AVFoundation
import Darwin
import Flutter
import Vision
import os.log
import UIKit

/// 单次录像生命周期操作的聚合计时。
///
/// 只接受调用点定义的阶段名和毫秒数，不保存路径、条码或错误文本。
final class IosCameraOperationTiming: @unchecked Sendable {
  let operation: String

  private let startedAtNs: UInt64
  private let lock = NSLock()
  private var stagesMs: [String: Int64] = [:]
  private var isFinished = false

  init(
    operation: String,
    startedAtNs: UInt64 = DispatchTime.now().uptimeNanoseconds
  ) {
    self.operation = operation
    self.startedAtNs = startedAtNs
  }

  func record(stage: String, durationMs: Int64) {
    lock.lock()
    stagesMs[stage] = max(0, durationMs)
    lock.unlock()
  }

  func record(stage: String, since startedAtNs: UInt64) {
    record(
      stage: stage,
      durationMs: Self.elapsedMilliseconds(
        from: startedAtNs,
        to: DispatchTime.now().uptimeNanoseconds
      )
    )
  }

  /// 原子地结束计时；重复结束返回 nil，避免取消与完成竞态重复关闭 signpost。
  func finish(
    succeeded: Bool,
    endedAtNs: UInt64 = DispatchTime.now().uptimeNanoseconds
  ) -> [String: Any]? {
    lock.lock()
    guard !isFinished else {
      lock.unlock()
      return nil
    }
    isFinished = true
    let stageSnapshot = stagesMs
    lock.unlock()
    return [
      "operation": operation,
      "succeeded": succeeded,
      "totalMs": Self.elapsedMilliseconds(from: startedAtNs, to: endedAtNs),
      "stagesMs": stageSnapshot,
    ]
  }

  static func elapsedMilliseconds(from start: UInt64, to end: UInt64) -> Int64 {
    guard end >= start else { return 0 }
    return Int64((end - start) / 1_000_000)
  }
}

private struct IosCameraPendingFirstWrittenFrame {
  let operation: String
  let writerReadyAtNs: UInt64
  let signpostID: OSSignpostID
}

/// writer 就绪到首个视频帧真正 append 成功的计时。
///
/// 独立持有 signpost 生命周期，销毁时也会幂等收口，不依赖 Flutter registry。
final class IosCameraFirstWrittenFrameTiming: @unchecked Sendable {
  private static let log = OSLog(
    subsystem: "app.packingproof.mobile",
    category: "CameraPerformance"
  )

  private let lock = NSLock()
  private let onFinished: (@Sendable (Bool) -> Void)?
  private var pending: IosCameraPendingFirstWrittenFrame?
  private var lastSnapshot: [String: Any]?

  init(onFinished: (@Sendable (Bool) -> Void)? = nil) {
    self.onFinished = onFinished
  }

  deinit {
    cancelIfNeeded()
  }

  func begin(
    operation: String,
    startedAtNs: UInt64 = DispatchTime.now().uptimeNanoseconds
  ) {
    let signpostID = OSSignpostID(log: Self.log)
    os_signpost(
      .begin,
      log: Self.log,
      name: "CameraFirstWrittenVideoFrame",
      signpostID: signpostID,
      "operation=%{public}@",
      operation as NSString
    )
    let next = IosCameraPendingFirstWrittenFrame(
      operation: operation,
      writerReadyAtNs: startedAtNs,
      signpostID: signpostID
    )
    lock.lock()
    let replaced = pending
    pending = next
    lastSnapshot = nil
    lock.unlock()
    if let replaced {
      finishCancelled(replaced)
    }
  }

  @discardableResult
  func recordWrittenFrameIfNeeded(
    endedAtNs: UInt64 = DispatchTime.now().uptimeNanoseconds
  ) -> Bool {
    lock.lock()
    guard let pending else {
      lock.unlock()
      return false
    }
    let durationMs = IosCameraOperationTiming.elapsedMilliseconds(
      from: pending.writerReadyAtNs,
      to: endedAtNs
    )
    let snapshot: [String: Any] = [
      "operation": pending.operation,
      "writerReadyToFirstWrittenFrameMs": durationMs,
    ]
    self.pending = nil
    lastSnapshot = snapshot
    lock.unlock()
    os_signpost(
      .end,
      log: Self.log,
      name: "CameraFirstWrittenVideoFrame",
      signpostID: pending.signpostID,
      "operation=%{public}@ duration_ms=%{public}lld written=1",
      pending.operation as NSString,
      durationMs
    )
    onFinished?(true)
    return true
  }

  @discardableResult
  func cancelIfNeeded() -> Bool {
    lock.lock()
    guard let pending else {
      lock.unlock()
      return false
    }
    self.pending = nil
    lock.unlock()
    finishCancelled(pending)
    return true
  }

  func snapshot() -> [String: Any]? {
    lock.lock()
    defer { lock.unlock() }
    return lastSnapshot
  }

  private func finishCancelled(_ pending: IosCameraPendingFirstWrittenFrame) {
    os_signpost(
      .end,
      log: Self.log,
      name: "CameraFirstWrittenVideoFrame",
      signpostID: pending.signpostID,
      "operation=%{public}@ written=0",
      pending.operation as NSString
    )
    onFinished?(false)
  }
}

enum IosCameraVideoAppendPolicy {
  @discardableResult
  static func appendWhenReady(
    isReady: Bool,
    append: () -> Bool,
    onWritten: () -> Void
  ) -> Bool {
    guard isReady, append() else { return false }
    onWritten()
    return true
  }
}

/// 实时水印计划迟到时的丢帧上限。
///
/// 计划短暂迟到时先丢帧保住水印；一个分段里累计丢帧超过上限就必须升级为
/// 「无水印继续录」，由 Dart 侧停下后再补水印。否则计划持续迟到时整段录像
/// 不再写入任何视频帧，用户侧看到的就是黑屏，而日志里什么错误都没有。
struct IosLiveWatermarkSkipBudget: Equatable {
  static let maximumSkippedFramesPerSegment = 30

  private(set) var skippedFrames = 0

  mutating func recordSkippedFrame() -> Bool {
    skippedFrames += 1
    return skippedFrames >= Self.maximumSkippedFramesPerSegment
  }

  mutating func reset() {
    skippedFrames = 0
  }
}

enum IosAudioSampleEnergyProbe {
  private static let maximumSamplesPerProbe = 256

  static func normalizedPeak(in sampleBuffer: CMSampleBuffer) -> Double? {
    guard
      let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
      let description = CMAudioFormatDescriptionGetStreamBasicDescription(
        formatDescription
      )?.pointee,
      description.mFormatID == kAudioFormatLinearPCM
    else {
      return nil
    }

    var requiredSize = 0
    let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
      sampleBuffer,
      bufferListSizeNeededOut: &requiredSize,
      bufferListOut: nil,
      bufferListSize: 0,
      blockBufferAllocator: nil,
      blockBufferMemoryAllocator: nil,
      flags: 0,
      blockBufferOut: nil
    )
    guard sizeStatus == noErr, requiredSize >= MemoryLayout<AudioBufferList>.size else {
      return nil
    }

    let storage = UnsafeMutableRawPointer.allocate(
      byteCount: requiredSize,
      alignment: MemoryLayout<AudioBufferList>.alignment
    )
    defer { storage.deallocate() }
    let bufferList = storage.assumingMemoryBound(to: AudioBufferList.self)
    var retainedBlockBuffer: CMBlockBuffer?
    let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
      sampleBuffer,
      bufferListSizeNeededOut: nil,
      bufferListOut: bufferList,
      bufferListSize: requiredSize,
      blockBufferAllocator: kCFAllocatorDefault,
      blockBufferMemoryAllocator: kCFAllocatorDefault,
      flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment),
      blockBufferOut: &retainedBlockBuffer
    )
    guard status == noErr else { return nil }

    let isFloat = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
    let isSignedInteger = description.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
    let bits = Int(description.mBitsPerChannel)
    var remaining = maximumSamplesPerProbe
    var peak = 0.0
    for buffer in UnsafeMutableAudioBufferListPointer(bufferList) {
      guard remaining > 0, let data = buffer.mData else { continue }
      let bytes = Int(buffer.mDataByteSize)
      if isFloat && bits == 32 {
        let values = data.assumingMemoryBound(to: Float.self)
        let count = min(bytes / MemoryLayout<Float>.stride, remaining)
        for index in 0..<count {
          peak = max(peak, min(1, abs(Double(values[index]))))
        }
        remaining -= count
      } else if isFloat && bits == 64 {
        let values = data.assumingMemoryBound(to: Double.self)
        let count = min(bytes / MemoryLayout<Double>.stride, remaining)
        for index in 0..<count {
          peak = max(peak, min(1, abs(values[index])))
        }
        remaining -= count
      } else if isSignedInteger && bits == 16 {
        let values = data.assumingMemoryBound(to: Int16.self)
        let count = min(bytes / MemoryLayout<Int16>.stride, remaining)
        for index in 0..<count {
          peak = max(peak, abs(Double(values[index])) / 32_768)
        }
        remaining -= count
      } else if isSignedInteger && bits == 32 {
        let values = data.assumingMemoryBound(to: Int32.self)
        let count = min(bytes / MemoryLayout<Int32>.stride, remaining)
        for index in 0..<count {
          peak = max(peak, abs(Double(values[index])) / 2_147_483_648)
        }
        remaining -= count
      }
    }
    return remaining == maximumSamplesPerProbe ? nil : peak
  }
}

enum IosCameraCapabilityMode: String {
  case full
  case encoderAnalysis = "encoder_analysis"
  case alternating

  var wireValue: String { rawValue }
}

/// 仅在 sessionQueue 调用。与 Android 保持一致，仅调暗且未编码持续三秒后预览约 15 fps。
struct IosIdlePreviewCadence {
  private var idleStartNs: UInt64 = 0
  private var lastFrameNs: UInt64?
  private var nextDrawNs: UInt64 = 0

  mutating func shouldDraw(nowNs: UInt64, encoding: Bool, dimmed: Bool) -> Bool {
    if let previous = lastFrameNs, dimmed, !encoding, nowNs >= previous,
       nowNs - previous < 1_000_000_000 {
      lastFrameNs = nowNs
    } else {
      idleStartNs = nowNs
      lastFrameNs = nowNs
      nextDrawNs = 0
      return true
    }
    if nowNs - idleStartNs < 3_000_000_000 { return true }
    if nowNs < nextDrawNs { return false }
    let interval: UInt64 = 1_000_000_000 / 15
    nextDrawNs = nowNs - nextDrawNs >= interval ? nowNs + interval : nextDrawNs + interval
    return true
  }
}

/// iOS 使用同一个 AVFoundation 采集管线，但可按初始化时选定的工作模式
/// 控制预览发布和录像期间的扫码，不需要重建 capture session。
enum IosCameraCapabilityPolicy {
  static func mode(named rawMode: String) throws -> IosCameraCapabilityMode {
    switch rawMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "", "unverified", "full":
      return .full
    case IosCameraCapabilityMode.encoderAnalysis.wireValue:
      return .encoderAnalysis
    case IosCameraCapabilityMode.alternating.wireValue:
      return .alternating
    default:
      throw unsupportedModeError(rawMode)
    }
  }

  static func shouldPublishPreview(
    mode: IosCameraCapabilityMode,
    recordingActive: Bool
  ) -> Bool {
    !(mode == .encoderAnalysis && recordingActive)
  }

  static func allowsWorkScan(
    mode: IosCameraCapabilityMode,
    recordingActive: Bool
  ) -> Bool {
    !(mode == .alternating && recordingActive)
  }

  static func probeUnsupportedError(sequence: String) -> PigeonError {
    pigeonError(
      "iOS 相机不支持能力序列探测：\(sequence)",
      code: "camera_capability_probe_unsupported"
    )
  }

  static func unsupportedModeError(_ mode: String) -> PigeonError {
    pigeonError(
      "iOS 相机不支持能力模式：\(mode)",
      code: "camera_capability_mode_unsupported"
    )
  }
}

enum IosCameraStartRetryPolicy {
  static let maximumAttempts = 6
  static let confirmationDelay: TimeInterval = 0.3
  private static let initialRetryDelay: TimeInterval = 0.75
  private static let maximumRetryDelay: TimeInterval = 2

  static func retryDelay(afterAttempt attempt: Int) -> TimeInterval {
    min(initialRetryDelay * TimeInterval(max(1, attempt)), maximumRetryDelay)
  }
}

/// 首次启动在权限完成后一次配置完整会话；只有已配置过的会话才做增量调整。
///
/// iOS 16 上先创建输出、授权后再补麦克风输入并立即启动，会让 CoreMedia 的
/// 异步提交通知与采集管线启动交错，在 AVFCapture 内触发断言。
struct IosCameraSessionSetupPlan: Equatable {
  let configuresFullSession: Bool
  let appliesIncrementalSettings: Bool

  static func make(sessionConfigured: Bool) -> IosCameraSessionSetupPlan {
    IosCameraSessionSetupPlan(
      configuresFullSession: !sessionConfigured,
      appliesIncrementalSettings: sessionConfigured
    )
  }
}

/// 为 metadata 输出提供低频的 Vision 兜底，避免旧设备的 AVFoundation
/// 条码回调偶发停摆时完全没有识别结果。
enum IosBarcodeVisionFallbackPolicy {
  static let minimumInterval: TimeInterval = 0.25
  static let recentCandidateWindow: TimeInterval = 0.8

  /// 面单识别与历史扫码只认一维码，与 Dart 端 `BarcodeCandidatePolicy.workScanFormats`
  /// 和电脑端 `AllowedFormats` 一致；二维码只服务于扫码连接电脑。
  static let workScanFormats: Set<String> = [
    "code128",
    "code39",
    "code93",
    "codabar",
  ]
  static let pairingScanFormats: Set<String> = ["qr"]

  /// 当前扫码用途能否用上这批候选。
  ///
  /// 只有能用的码才允许刷新「近期候选」窗口：面单上的二维码一直停在画面里，如果它
  /// 也算近期候选，Vision 兜底会被持续抑制，条形码只能靠 AVFoundation metadata 识别，
  /// 表现为「有二维码就扫不动、遮住二维码就很快」。
  static func hasUsableCandidate(
    formats: [String?],
    pairingScan: Bool,
    workScan: Bool
  ) -> Bool {
    var allowed = Set<String>()
    if pairingScan { allowed.formUnion(pairingScanFormats) }
    if workScan { allowed.formUnion(workScanFormats) }
    guard !allowed.isEmpty else { return true }
    return formats.contains { format in
      guard let format, !format.isEmpty else { return false }
      return allowed.contains(format)
    }
  }

  static func shouldSchedule(
    now: TimeInterval,
    lastCandidateAt: TimeInterval?,
    lastSubmittedAt: TimeInterval?,
    inFlight: Bool,
    scanningEnabled: Bool,
    ignoreRecentCandidate: Bool = false,
    minimumInterval: TimeInterval = minimumInterval
  ) -> Bool {
    guard scanningEnabled, !inFlight else { return false }
    if !ignoreRecentCandidate,
       let lastCandidateAt,
       now - lastCandidateAt < recentCandidateWindow {
      return false
    }
    if let lastSubmittedAt, now - lastSubmittedAt < minimumInterval {
      return false
    }
    return true
  }
}

/// 真机对照测试用的扫码引擎选择。
///
/// 只有同时设置 benchmark 标记和引擎名称时才会切换路径，
/// 未设置时始终使用 automatic，避免测试开关改变线上行为。
enum IosBarcodeScanEngine: Equatable {
  case automatic
  case metadata
  case vision

  init(environment: [String: String]) {
    guard environment["PACKINGPROOF_SCAN_BENCHMARK"] == "1" else {
      self = .automatic
      return
    }
    switch environment["PACKINGPROOF_IOS_SCAN_ENGINE"]?.lowercased() {
    case "metadata": self = .metadata
    case "vision": self = .vision
    default: self = .automatic
    }
  }
}

struct IosCapturePresetSelection: Equatable {
  let name: String
  let portraitWidth: Int
  let portraitHeight: Int
  let recordingSpecName: String

  init(
    name: String,
    portraitWidth: Int,
    portraitHeight: Int,
    recordingSpecName: String = "hd1080p30"
  ) {
    self.name = name
    self.portraitWidth = portraitWidth
    self.portraitHeight = portraitHeight
    self.recordingSpecName = recordingSpecName
  }

  static func select(
    requestedSpec: String = "hd1080p30",
    supports4K: Bool = false,
    supportsHd1080: Bool,
    supportsHd720: Bool = false,
    supportsHigh: Bool,
    supportsMedium: Bool,
    supportsLow: Bool = false
  ) -> IosCapturePresetSelection? {
    if requestedSpec == "uhd4k30", supports4K {
      return IosCapturePresetSelection(
        name: "hd4K3840x2160",
        portraitWidth: 2160,
        portraitHeight: 3840,
        recordingSpecName: "uhd4k30"
      )
    }
    if requestedSpec == "smooth720p30" {
      if supportsHd720 {
        return IosCapturePresetSelection(
          name: "hd1280x720",
          portraitWidth: 720,
          portraitHeight: 1280,
          recordingSpecName: "smooth720p30"
        )
      }
      if supportsHigh {
        return IosCapturePresetSelection(
          name: "high",
          portraitWidth: 720,
          portraitHeight: 1280,
          recordingSpecName: "smooth720p30"
        )
      }
    }
    if supportsHd1080 {
      return IosCapturePresetSelection(
        name: "hd1920x1080",
        portraitWidth: 1080,
        portraitHeight: 1920
      )
    }
    if supportsHd720 {
      return IosCapturePresetSelection(
        name: "hd1280x720",
        portraitWidth: 720,
        portraitHeight: 1280,
        recordingSpecName: "smooth720p30"
      )
    }
    if supportsHigh {
      return IosCapturePresetSelection(
        name: "high",
        portraitWidth: 720,
        portraitHeight: 1280,
        recordingSpecName: "smooth720p30"
      )
    }
    if supportsMedium {
      return IosCapturePresetSelection(
        name: "medium",
        portraitWidth: 360,
        portraitHeight: 480
      )
    }
    if supportsLow {
      return IosCapturePresetSelection(
        name: "low",
        portraitWidth: 144,
        portraitHeight: 192
      )
    }
    return nil
  }
}

func iosPreferredRecordingFps(
  ranges: [(minimum: Double, maximum: Double)],
  candidates: [Int] = [30, 25, 24, 20, 15]
) -> Int? {
  return candidates.first { fps in
    ranges.contains { range in
      Double(fps) + 0.1 >= range.minimum &&
        Double(fps) - 0.1 <= range.maximum
    }
  }
}

enum IosRecordingSpecEncodingPolicy {
  static func averageBitRate(spec: String, codec: String) -> Int {
    let usesHevc = codec.lowercased() == "hevc"
    switch spec {
    case "uhd4k30": return usesHevc ? 24_000_000 : 35_000_000
    case "smooth720p30": return usesHevc ? 4_500_000 : 6_000_000
    default: return usesHevc ? 7_000_000 : 10_000_000
    }
  }
}

/// 真实硬件型号来自 hw.machine；UIDevice.model 只会返回泛化的 “iPhone”。
enum IosDeviceIdentity {
  static func hardwareIdentifier() -> String {
    var systemInfo = utsname()
    uname(&systemInfo)
    let machineSize = MemoryLayout.size(ofValue: systemInfo.machine)
    return withUnsafePointer(to: &systemInfo.machine) { machinePointer in
      machinePointer.withMemoryRebound(
        to: CChar.self,
        capacity: machineSize
      ) { String(cString: $0) }
    }
  }

  static func displayName(for identifier: String) -> String {
    let names: [String: String] = [
      "iPhone8,1": "iPhone 6s",
      "iPhone8,2": "iPhone 6s Plus",
      "iPhone8,4": "iPhone SE (第 1 代)",
      "iPhone9,1": "iPhone 7",
      "iPhone9,2": "iPhone 7 Plus",
      "iPhone10,1": "iPhone 8",
      "iPhone10,2": "iPhone 8 Plus",
      "iPhone10,3": "iPhone X",
      "iPhone11,2": "iPhone XS",
      "iPhone11,4": "iPhone XS Max",
      "iPhone11,6": "iPhone XS Max",
      "iPhone11,8": "iPhone XR",
      "iPhone12,1": "iPhone 11",
      "iPhone12,3": "iPhone 11 Pro",
      "iPhone12,5": "iPhone 11 Pro Max",
      "iPhone12,8": "iPhone SE (第 2 代)",
      "iPhone13,1": "iPhone 12 mini",
      "iPhone13,2": "iPhone 12",
      "iPhone13,3": "iPhone 12 Pro",
      "iPhone13,4": "iPhone 12 Pro Max",
      "iPhone14,4": "iPhone 13 mini",
      "iPhone14,5": "iPhone 13",
      "iPhone14,2": "iPhone 13 Pro",
      "iPhone14,3": "iPhone 13 Pro Max",
      "iPhone14,6": "iPhone SE (第 3 代)",
    ]
    return names[identifier] ?? identifier
  }
}

enum IosCameraWriterFinishPolicy {
  static func result(
    status: AVAssetWriter.Status,
    writerError: String?
  ) -> Result<Void, Error> {
    switch status {
    case .completed:
      return .success(())
    case .failed:
      return .failure(pigeonError(
        writerError ?? "录像文件写入失败",
        code: "camera_recording_finish_failed"
      ))
    case .cancelled:
      return .failure(pigeonError(
        writerError ?? "录像文件写入已取消",
        code: "camera_recording_finish_cancelled"
      ))
    case .unknown, .writing:
      return .failure(pigeonError(
        writerError ?? "录像文件尚未完成写入",
        code: "camera_recording_finish_incomplete"
      ))
    @unknown default:
      return .failure(pigeonError(
        writerError ?? "录像文件写入状态未知",
        code: "camera_recording_finish_incomplete"
      ))
    }
  }

  static func timeoutError() -> PigeonError {
    pigeonError(
      "录像写入超时",
      code: "camera_recording_finish_timeout"
    )
  }

  static func missingWriterError() -> PigeonError {
    pigeonError(
      "录像写入器不存在",
      code: "camera_recording_writer_missing"
    )
  }
}

struct IosLastSegmentDiagnosticsState {
  let writerStatus: String?
  let writerError: String?
  let trackCheckSucceeded: Bool?
  let trackCount: Int64?
  let trackPresent: Bool?
  let trackInspectionError: String?
}

/// 保存最近完成片段的诊断，并拒绝旧片段迟到的异步音轨结果。
final class IosLastSegmentDiagnostics {
  private let lock = NSLock()
  private var latestSerial: Int64 = -1
  private var writerStatus: String?
  private var writerError: String?
  private var trackCheckSucceeded: Bool?
  private var trackCount: Int64?
  private var trackPresent: Bool?
  private var trackInspectionError: String?

  /// 返回 true 表示 writer 已完成，可在关键路径之外开始音轨检查。
  func recordWriterResult(
    serial: Int64,
    writerStatus: String,
    writerError: String?,
    hasCompletedFile: Bool,
    inspectionError: String?
  ) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard serial >= latestSerial else { return false }
    latestSerial = serial
    self.writerStatus = writerStatus
    self.writerError = writerError
    if hasCompletedFile {
      trackCheckSucceeded = nil
      trackCount = nil
      trackPresent = nil
      trackInspectionError = nil
      return true
    }
    trackCheckSucceeded = false
    trackCount = nil
    trackPresent = nil
    trackInspectionError = inspectionError
    return false
  }

  func recordTrackResult(
    serial: Int64,
    trackCount: Int64?,
    inspectionError: String?
  ) {
    lock.lock()
    defer { lock.unlock() }
    guard serial == latestSerial else { return }
    guard let trackCount, inspectionError == nil else {
      trackCheckSucceeded = false
      self.trackCount = nil
      trackPresent = nil
      trackInspectionError = inspectionError ?? "无法读取录像声音轨道"
      return
    }
    trackCheckSucceeded = true
    self.trackCount = trackCount
    trackPresent = trackCount > 0
    trackInspectionError = nil
  }

  func currentState() -> IosLastSegmentDiagnosticsState {
    lock.lock()
    defer { lock.unlock() }
    return IosLastSegmentDiagnosticsState(
      writerStatus: writerStatus,
      writerError: writerError,
      trackCheckSucceeded: trackCheckSucceeded,
      trackCount: trackCount,
      trackPresent: trackPresent,
      trackInspectionError: trackInspectionError
    )
  }
}

/// 将高频事件限制为一个在途请求，并在忙碌或限速期间只保留最新值。
/// 调用方必须在同一个串行队列上驱动所有状态转换。
struct IosLatestPendingGate<Payload> {
  enum Action {
    case none
    case send(Payload)
    case schedule(TimeInterval)
  }

  private let minimumInterval: TimeInterval
  private var inFlight = false
  private var pending: Payload?
  private var nextSendTime: TimeInterval = 0
  private var wakeScheduled = false

  init(minimumInterval: TimeInterval) {
    self.minimumInterval = max(0, minimumInterval)
  }

  mutating func submit(_ payload: Payload, now: TimeInterval) -> Action {
    pending = payload
    return drain(now: now)
  }

  mutating func complete(now: TimeInterval) -> Action {
    inFlight = false
    return drain(now: now)
  }

  mutating func wake(now: TimeInterval) -> Action {
    wakeScheduled = false
    return drain(now: now)
  }

  mutating func discardPending() {
    pending = nil
  }

  mutating func reset() {
    inFlight = false
    pending = nil
    nextSendTime = 0
    wakeScheduled = false
  }

  private mutating func drain(now: TimeInterval) -> Action {
    guard !inFlight, pending != nil else { return .none }
    if now < nextSendTime {
      guard !wakeScheduled else { return .none }
      wakeScheduled = true
      return .schedule(nextSendTime - now)
    }
    let payload = pending!
    pending = nil
    inFlight = true
    nextSendTime = now + minimumInterval
    return .send(payload)
  }
}

/// iOS 连续相机原生实现：
/// 保持一个 `AVCaptureSession` 常开，用 `AVAssetWriter` 按单号轮换输出文件，
/// 不重启预览，达到接近 Android 连续录像的体验。
final class IosCameraHostApi:
  NSObject,
  CameraHostApi,
  FlutterTexture,
  AVCaptureVideoDataOutputSampleBufferDelegate,
  AVCaptureAudioDataOutputSampleBufferDelegate,
  AVCaptureMetadataOutputObjectsDelegate
{
  private static let performanceLog = OSLog(
    subsystem: "app.packingproof.mobile",
    category: "CameraPerformance"
  )

  private let eventApi: CameraEventApi
  private let textures: FlutterTextureRegistry
  private let audioSessionCoordinator: IosSharedAudioSessionCoordinator
  private let recordingActivityState: IosRecordingActivityState
  private let recordingActivityOwner = UUID()
  private let session = AVCaptureSession()
  private let sessionQueue = DispatchQueue(label: "packingproof.camera.session")
  private let metadataQueue = DispatchQueue(label: "packingproof.camera.metadata")
  private let visionQueue = DispatchQueue(
    label: "packingproof.camera.vision",
    qos: .userInitiated
  )
  private let bufferLock = NSLock()
  private let stateLock = NSLock()
  private let capabilityStateLock = NSLock()
  private let performanceLock = NSLock()
  private let visionStateLock = NSLock()
  private let videoFrameStateLock = NSLock()
  private var videoFramesReceived: Int64 = 0
  private var videoFramesAppended: Int64 = 0
  private var videoFramesSkippedWriterNotReady: Int64 = 0
  private var videoFramesSkippedWatermark: Int64 = 0
  private var lastAppendedVideoFrameAt: TimeInterval?
  private var watermarkSkipBudget = IosLiveWatermarkSkipBudget()
  private let recordingLifecycle = IosCameraRecordingLifecycle()
  /// 最后一次请求的屏幕常亮状态；锁屏会让录像被迫停止，所以要在诊断里留痕。
  private var requestedIdleTimerDisabled = false
  private var barcodeBatchGate =
    IosLatestPendingGate<[BarcodeCandidateDto]>(minimumInterval: 0.1)
  private var barcodeGeneration: UInt64 = 0
  private var capabilityMode = IosCameraCapabilityMode.full
  private var capabilityRecordingActive = false

  private var textureId: Int64 = -1
  private var latestPixelBuffer: CVPixelBuffer?
  private var idlePreview = IosIdlePreviewCadence()
  private var previewDimmed = false

  func setPreviewDimmed(_ dimmed: Bool) {
    sessionQueue.async { [weak self] in self?.previewDimmed = dimmed }
  }

  private var videoDeviceInput: AVCaptureDeviceInput?
  private var audioDeviceInput: AVCaptureDeviceInput?
  private var videoOutput: AVCaptureVideoDataOutput?
  private var audioOutput: AVCaptureAudioDataOutput?
  private var metadataOutput: AVCaptureMetadataOutput?
  private var sessionPresetName = "hd1920x1080"
  private var captureSize = (width: 1080, height: 1920)
  private var sessionConfigured = false

  private var recordingSpecName = "hd1080p30"
  private var recordingFps = 30
  private var requestedRecordingSpecName = "hd1080p30"
  private var preferredVideoCodec = "hevc"
  private var codecFallbackReason: String?
  private var recordingOrientationName = "portrait"
  private var recordAudio = true
  private var pairingScanEnabled = false
  private var workScanEnabled = false
  private var previewActive = true
  /// 手电筒的目标状态：换镜头或恢复预览会重置硬件，需要据此重新点亮。
  private var torchEnabled = false
  private var disposed = false
  private var recoveryRuntimeError = false
  private var runtimeErrorObserver: NSObjectProtocol?
  private var cameraAudioSessionHeld = false

  private var writer: AVAssetWriter?
  private var videoInput: AVAssetWriterInput?
  private var audioInput: AVAssetWriterInput?
  private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
  private let liveWatermarkRenderer = IosLiveWatermarkRenderer()
  private var currentPath: String?
  private var currentTrackingNumber = ""
  private var currentWatermarkFailed = false

  /// 「添加水印」开关：相机初始化时确定，本次相机生命周期内保持不变。
  /// 关闭时预览与成片都不绘制水印，水印结论直接按已完成上报。
  private var liveWatermarkEnabled = true
  private var currentWatermarkError: String?
  private var watermarkPreparationPending = false
  private var preservesWatermarkDuringSplit = false
  private var currentSegmentId = ""
  private var currentStartedAtMs: Int64 = 0
  private var currentSegmentSerial: Int64 = 0
  private var writerSessionStarted = false
  private var sessionId = UUID().uuidString
  private var recordingAudioActive = false
  private var currentAudioSampleCount: Int64 = 0
  private var currentAudioAppendFailedCount: Int64 = 0
  private var currentAudioLastError: String?
  private var currentAudioEnergyProbeCount: Int64 = 0
  private var currentAudioLowEnergyProbeCount: Int64 = 0
  private var currentAudioPeak: Double = 0
  private var lastAudioSampleCount: Int64 = 0
  private var lastAudioAppendFailedCount: Int64 = 0
  private var lastAudioLastError: String?
  private var lastAudioEnergyProbeCount: Int64 = 0
  private var lastAudioLowEnergyProbeCount: Int64 = 0
  private var lastAudioPeak: Double = 0
  private let lastSegmentDiagnostics = IosLastSegmentDiagnostics()
  private let firstWrittenFrameTiming = IosCameraFirstWrittenFrameTiming()
  private var lastOperationTiming: [String: Any]?

  private var visionScanInFlight = false
  private var visionLastSubmittedAt: TimeInterval?
  private var visionLastCandidateAt: TimeInterval?
  private var metadataCallbackCount: Int64 = 0
  private var metadataCandidateCount: Int64 = 0
  private var metadataLastCallbackAt: TimeInterval?
  private var metadataLastCandidateAt: TimeInterval?
  private var visionFrameCount: Int64 = 0
  private var visionCandidateCount: Int64 = 0
  private var visionLastError: String?
  private var visionTotalDurationMs: Int64 = 0
  private var visionMaxDurationMs: Int64 = 0
  private var visionLastDurationMs: Int64 = 0
  private let scanEngine: IosBarcodeScanEngine
  private let scanBenchmarkEnabled: Bool

  /// 按用户规格选择当前镜头支持的预设；不支持时降级到设备可用的预设，
  /// 录像 writer 与预览始终使用同一组尺寸，避免旧设备输出尺寸不匹配。
  private var portraitSize: (width: Int, height: Int) { captureSize }

  init(
    eventApi: CameraEventApi,
    textures: FlutterTextureRegistry,
    audioSessionCoordinator: IosSharedAudioSessionCoordinator = .shared,
    recordingActivityState: IosRecordingActivityState = .shared
  ) {
    self.eventApi = eventApi
    self.textures = textures
    self.audioSessionCoordinator = audioSessionCoordinator
    self.recordingActivityState = recordingActivityState
    self.scanEngine = IosBarcodeScanEngine(
      environment: ProcessInfo.processInfo.environment
    )
    self.scanBenchmarkEnabled =
      ProcessInfo.processInfo.environment["PACKINGPROOF_SCAN_BENCHMARK"] == "1"
    super.init()
    updateTextureId(textures.register(self))
    runtimeErrorObserver = NotificationCenter.default.addObserver(
      forName: .AVCaptureSessionRuntimeError,
      object: session,
      queue: .main
    ) { [weak self] _ in
      self?.sessionQueue.async {
        self?.recoveryRuntimeError = true
      }
    }
  }

  deinit {
    recordingActivityState.setActive(false, owner: recordingActivityOwner)
    markDisposed()
    recordingLifecycle.dispose()
    firstWrittenFrameTiming.cancelIfNeeded()
    clearOutputDelegates()
    let session = self.session
    let audioSessionCoordinator = self.audioSessionCoordinator
    let shouldReleaseAudioSession = cameraAudioSessionHeld
    sessionQueue.async {
      if session.isRunning {
        session.stopRunning()
      }
      if shouldReleaseAudioSession {
        do {
          try audioSessionCoordinator.release(.camera)
        } catch {
          audioSessionCoordinator.abandon(.camera)
          NSLog(
            "PackingProof failed to release camera audio session: %@",
            error.localizedDescription
          )
        }
      }
    }
    if let observer = runtimeErrorObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    runtimeErrorObserver = nil
    // 不在此处触碰 textures：引擎销毁阶段调用 FlutterTextureRegistry 会 SIGSEGV。
  }

  // MARK: - CameraHostApi

  func initialize(
    request: CameraInitializeRequest,
    completion: @escaping (Result<CameraInitializationDto, Error>) -> Void
  ) {
    do {
      let mode = try IosCameraCapabilityPolicy.mode(
        named: request.capabilityMode
      )
      setCapabilityModeState(mode)
    } catch {
      completion(.failure(error))
      return
    }
    let requestedCodec = request.videoCodec.lowercased()
    let hasHevcEncoder = IosVideoCodecCapabilities.hasHevcEncoder
    let hasHevcDecoder = IosVideoCodecCapabilities.hasHevcDecoder
    if requestedCodec == "hevc" && (!hasHevcEncoder || !hasHevcDecoder) {
      preferredVideoCodec = "h264"
      codecFallbackReason = hasHevcEncoder
        ? "no_hevc_decoder" : "hevc_encoder_unavailable"
    } else {
      preferredVideoCodec = requestedCodec
      codecFallbackReason = nil
    }
    recordingOrientationName = ["landscapeLeft", "landscapeRight"].contains(request.recordingOrientation)
      ? request.recordingOrientation : "portrait"
    liveWatermarkEnabled = request.watermarkEnabled
    sessionQueue.async { [weak self] in
      guard let self else {
        completion(.failure(pigeonError("摄像头已经关闭")))
        return
      }
      self.requestedRecordingSpecName = request.recordingSpec
      do {
        try self.acquireRecordingAudioSessionIfNeeded()
        let setupPlan = IosCameraSessionSetupPlan.make(
          sessionConfigured: self.sessionConfigured
        )
        if setupPlan.configuresFullSession {
          try self.configureSessionForInitialization()
        } else if setupPlan.appliesIncrementalSettings {
          self.applyCapturePreset(requestedSpec: request.recordingSpec)
          try self.addAudioInputIfNeeded()
        }
      } catch {
        completion(.failure(error))
        return
      }
      if self.isDisposed {
        self.recoverCamera { recovered in
          if recovered {
            self.markNotDisposed()
            self.finishInitialize(completion)
          } else {
            completion(.failure(pigeonError("摄像头恢复失败")))
          }
        }
      } else {
        self.startSessionWithRetry { succeeded in
          if succeeded {
            self.finishInitialize(completion)
          } else {
            completion(.failure(pigeonError(
              "摄像头启动失败",
              code: "camera_session_start_failed"
            )))
          }
        }
      }
    }
  }

  func ensurePermissions(
    recordAudio: Bool,
    completion: @escaping (Result<Bool, Error>) -> Void
  ) {
    self.recordAudio = recordAudio
    requestVideoAndAudioPermissions(recordAudio: recordAudio) { granted in
      completion(.success(granted))
    }
  }

  func startWork(
    path: String,
    recordAudio: Bool,
    trackingNumber: String,
    completion: @escaping (Result<CameraRecordingStartDto, Error>) -> Void
  ) {
    let timing = IosCameraOperationTiming(operation: "start")
    let signpostID = OSSignpostID(log: Self.performanceLog)
    os_signpost(
      .begin,
      log: Self.performanceLog,
      name: "CameraRecordingStart",
      signpostID: signpostID
    )
    sessionQueue.async { [weak self] in
      guard let self, !self.isDisposed else {
        if let self {
          self.finishPerformanceOperation(
            timing,
            signpostID: signpostID,
            signpostName: "CameraRecordingStart",
            succeeded: false
          )
        } else {
          Self.finishDetachedPerformanceOperation(
            timing,
            signpostID: signpostID,
            signpostName: "CameraRecordingStart",
            succeeded: false
          )
        }
        completion(.failure(pigeonError("摄像头已经关闭")))
        return
      }
      let request: IosCameraRecordingLifecycle.Request
      switch self.recordingLifecycle.begin(
        .start,
        onCancelled: { [weak self] in
          if let self {
            self.finishPerformanceOperation(
              timing,
              signpostID: signpostID,
              signpostName: "CameraRecordingStart",
              succeeded: false
            )
          } else {
            Self.finishDetachedPerformanceOperation(
              timing,
              signpostID: signpostID,
              signpostName: "CameraRecordingStart",
              succeeded: false
            )
          }
          completion(.failure(pigeonError("摄像头已经关闭")))
        }
      ) {
      case .success(let value):
        request = value
      case .failure(let rejection):
        self.finishPerformanceOperation(
          timing,
          signpostID: signpostID,
          signpostName: "CameraRecordingStart",
          succeeded: false
        )
        completion(.failure(self.recordingRequestError(rejection, for: .start)))
        return
      }
      // Publish work activity before session/writer preparation so cleanup
      // cannot contend with the first recording startup path.
      self.recordingActivityState.setActive(
        true, owner: self.recordingActivityOwner
      )
      self.recordAudio = recordAudio
      // 录像一开始就要求保持屏幕常亮，避免 30 秒左右自动锁屏停录。
      self.setIdleTimerDisabled(true)
      do {
        try self.recordPerformanceStage(
          "ensureSession",
          operation: "start",
          signpostName: "CameraEnsureSession",
          timing: timing,
          action: self.ensureRunningForWork
        )
        try self.startWriter(
          path: path,
          trackingNumber: trackingNumber,
          operation: "start",
          timing: timing
        )
        let startedAt = self.currentStartedAtMs
        self.eventApi.segmentStarted(
          event: CameraSegmentStartedDto(
            sessionId: self.sessionId,
            segmentId: self.currentSegmentId,
            startedAtMs: startedAt
          ),
          completion: { _ in }
        )
        if self.recordingLifecycle.complete(request, succeeded: true) {
          self.finishPerformanceOperation(
            timing,
            signpostID: signpostID,
            signpostName: "CameraRecordingStart",
            succeeded: true
          )
          completion(.success(CameraRecordingStartDto(
            path: path,
            startedAtMs: startedAt
          )))
        } else {
          self.recordingActivityState.setActive(
            false, owner: self.recordingActivityOwner
          )
        }
      } catch {
        self.recordingActivityState.setActive(
          false, owner: self.recordingActivityOwner
        )
        if self.recordingLifecycle.complete(request, succeeded: false) {
          self.finishPerformanceOperation(
            timing,
            signpostID: signpostID,
            signpostName: "CameraRecordingStart",
            succeeded: false
          )
          completion(.failure(error))
        }
      }
    }
  }

  func split(
    nextPath: String,
    trackingNumber: String,
    completion: @escaping (Result<CameraRecordingSplitDto, Error>) -> Void
  ) {
    let timing = IosCameraOperationTiming(operation: "split")
    let signpostID = OSSignpostID(log: Self.performanceLog)
    os_signpost(
      .begin,
      log: Self.performanceLog,
      name: "CameraRecordingSplit",
      signpostID: signpostID
    )
    sessionQueue.async { [weak self] in
      guard let self, !self.isDisposed else {
        if let self {
          self.finishPerformanceOperation(
            timing,
            signpostID: signpostID,
            signpostName: "CameraRecordingSplit",
            succeeded: false
          )
        } else {
          Self.finishDetachedPerformanceOperation(
            timing,
            signpostID: signpostID,
            signpostName: "CameraRecordingSplit",
            succeeded: false
          )
        }
        completion(.failure(pigeonError("摄像头已经关闭")))
        return
      }
      let request: IosCameraRecordingLifecycle.Request
      switch self.recordingLifecycle.begin(
        .split,
        onCancelled: { [weak self] in
          if let self {
            self.finishPerformanceOperation(
              timing,
              signpostID: signpostID,
              signpostName: "CameraRecordingSplit",
              succeeded: false
            )
          } else {
            Self.finishDetachedPerformanceOperation(
              timing,
              signpostID: signpostID,
              signpostName: "CameraRecordingSplit",
              succeeded: false
            )
          }
          completion(.failure(pigeonError("摄像头已经关闭")))
        }
      ) {
      case .success(let value):
        request = value
      case .failure(let rejection):
        self.finishPerformanceOperation(
          timing,
          signpostID: signpostID,
          signpostName: "CameraRecordingSplit",
          succeeded: false
        )
        completion(.failure(self.recordingRequestError(rejection, for: .split)))
        return
      }
      guard self.currentPath != nil else {
        if self.recordingLifecycle.complete(request, succeeded: false) {
          self.finishPerformanceOperation(
            timing,
            signpostID: signpostID,
            signpostName: "CameraRecordingSplit",
            succeeded: false
          )
          completion(.failure(pigeonError("当前没有正在录制的视频")))
        }
        return
      }
      let completedPath = self.currentPath ?? ""
      let completedStartedAt = self.currentStartedAtMs
      let boundaryAt = Int64(Date().timeIntervalSince1970 * 1000)
      let finishStartedAtNs = DispatchTime.now().uptimeNanoseconds
      let finishSignpostID = OSSignpostID(log: Self.performanceLog)
      os_signpost(
        .begin,
        log: Self.performanceLog,
        name: "CameraWriterFinish",
        signpostID: finishSignpostID,
        "operation=%{public}@",
        timing.operation as NSString
      )
      self.finishCurrentWriter(preserveWatermarkPreview: true) { [weak self] finishResult in
        let finishMs = IosCameraOperationTiming.elapsedMilliseconds(
          from: finishStartedAtNs,
          to: DispatchTime.now().uptimeNanoseconds
        )
        timing.record(stage: "writerFinish", durationMs: finishMs)
        os_signpost(
          .end,
          log: Self.performanceLog,
          name: "CameraWriterFinish",
          signpostID: finishSignpostID,
          "operation=%{public}@ duration_ms=%{public}lld",
          timing.operation as NSString,
          finishMs
        )
        guard let self else {
          Self.finishDetachedPerformanceOperation(
            timing,
            signpostID: signpostID,
            signpostName: "CameraRecordingSplit",
            succeeded: false
          )
          return
        }
        self.sessionQueue.async {
          guard !self.isDisposed else {
            self.recordingLifecycle.dispose()
            return
          }
          guard self.recordingLifecycle.isPending(request) else { return }
          if case .failure(let error) = finishResult {
            self.clearPreservedWatermarkPreview()
            if self.recordingLifecycle.complete(request, succeeded: false) {
              self.finishPerformanceOperation(
                timing,
                signpostID: signpostID,
                signpostName: "CameraRecordingSplit",
                succeeded: false
              )
              completion(.failure(error))
            }
            return
          }
          do {
            let completedDisposition = try finishResult.get()
            try self.startWriter(
              path: nextPath,
              trackingNumber: trackingNumber,
              operation: "split",
              timing: timing
            )
            if self.recordingLifecycle.complete(request, succeeded: true) {
              self.finishPerformanceOperation(
                timing,
                signpostID: signpostID,
                signpostName: "CameraRecordingSplit",
                succeeded: true
              )
              completion(.success(CameraRecordingSplitDto(
                completedPath: completedPath,
                nextPath: nextPath,
                completedStartedAtMs: completedStartedAt,
                boundaryAtMs: boundaryAt,
                watermarkDisposition: completedDisposition
              )))
            }
          } catch {
            self.clearPreservedWatermarkPreview()
            self.eventApi.nativeError(
              message: "切换录像文件失败：\(error.localizedDescription)",
              completion: { _ in }
            )
            if self.recordingLifecycle.complete(request, succeeded: false) {
              self.finishPerformanceOperation(
                timing,
                signpostID: signpostID,
                signpostName: "CameraRecordingSplit",
                succeeded: false
              )
              completion(.failure(error))
            }
          }
        }
      }
    }
  }

  func stopWork(
    completion: @escaping (Result<CameraRecordingStopDto, Error>) -> Void
  ) {
    sessionQueue.async { [weak self] in
      guard let self, !self.isDisposed else {
        completion(.failure(pigeonError("摄像头已经关闭")))
        return
      }
      let request: IosCameraRecordingLifecycle.Request
      switch self.recordingLifecycle.begin(
        .stop,
        onCancelled: {
          completion(.failure(pigeonError("摄像头已经关闭")))
        }
      ) {
      case .success(let value):
        request = value
      case .failure(let rejection):
        completion(.failure(self.recordingRequestError(rejection, for: .stop)))
        return
      }
      let path = self.currentPath ?? ""
      let startedAt = self.currentStartedAtMs
      let endedAt = Int64(Date().timeIntervalSince1970 * 1000)
      self.setIdleTimerDisabled(false)
      self.finishCurrentWriter { [weak self] finishResult in
        guard let self else {
          return
        }
        self.recordingActivityState.setActive(
          false, owner: self.recordingActivityOwner
        )
        switch finishResult {
        case .success(let watermarkDisposition):
          guard self.recordingLifecycle.complete(request, succeeded: true) else {
            return
          }
          completion(.success(CameraRecordingStopDto(
            path: path,
            startedAtMs: startedAt,
            endedAtMs: endedAt,
            watermarkDisposition: watermarkDisposition
          )))
        case .failure(let error):
          guard self.recordingLifecycle.complete(request, succeeded: false) else {
            return
          }
          completion(.failure(error))
        }
      }
    }
  }

  private func recordingRequestError(
    _ rejection: IosCameraRecordingLifecycle.Rejection,
    for operation: IosCameraRecordingLifecycle.Operation
  ) -> Error {
    switch rejection {
    case .disposed:
      return pigeonError("摄像头已经关闭")
    case .alreadyRecording:
      return pigeonError("当前已有正在录制的视频", code: "camera_busy")
    case .notRecording:
      return pigeonError("当前没有正在录制的视频", code: "camera_not_recording")
    case .transitionInProgress:
      let message = switch operation {
      case .start: "录像状态正在切换"
      case .split: "上一段录像正在保存"
      case .stop: "请等待当前分段保存完成"
      }
      return pigeonError(message, code: "camera_busy")
    }
  }

  private func setCapabilityModeState(_ mode: IosCameraCapabilityMode) {
    capabilityStateLock.lock()
    capabilityMode = mode
    capabilityStateLock.unlock()
  }

  private func capabilitySnapshot() -> (
    mode: IosCameraCapabilityMode,
    recordingActive: Bool
  ) {
    capabilityStateLock.lock()
    defer { capabilityStateLock.unlock() }
    return (capabilityMode, capabilityRecordingActive)
  }

  private func setCapabilityRecordingActive(_ active: Bool) {
    capabilityStateLock.lock()
    capabilityRecordingActive = active
    let shouldResetBarcodeGate = capabilityMode == .alternating
    capabilityStateLock.unlock()
    guard shouldResetBarcodeGate else { return }
    metadataQueue.async { [weak self] in
      guard let self else { return }
      self.barcodeGeneration &+= 1
      self.barcodeBatchGate.reset()
    }
  }

  func getDiagnostics(
    completion: @escaping (Result<[String?: Any?]?, Error>) -> Void
  ) {
    let device = videoDeviceInput?.device
    let size = portraitSize
    let usesHevc = preferredVideoCodec.lowercased() == "hevc"
    let now = ProcessInfo.processInfo.systemUptime
    let metadataDiagnostics = metadataQueue.sync {
      (
        pairingScanEnabled,
        workScanEnabled,
        metadataCallbackCount,
        metadataCandidateCount,
        metadataLastCallbackAt,
        metadataLastCandidateAt,
        metadataOutput?.availableMetadataObjectTypes.map(\.rawValue) ?? [],
        metadataOutput?.metadataObjectTypes.map(\.rawValue) ?? []
      )
    }
    let visionDiagnostics: (
      frameCount: Int64,
      candidateCount: Int64,
      lastCandidateAt: TimeInterval?,
      lastError: String?
    ) = {
      visionStateLock.lock()
      defer { visionStateLock.unlock() }
      return (
        visionFrameCount,
        visionCandidateCount,
        visionLastCandidateAt,
        visionLastError
      )
    }()
    let hardwareIdentifier = IosDeviceIdentity.hardwareIdentifier()
    let activeDimensions = device.map {
      CMVideoFormatDescriptionGetDimensions($0.activeFormat.formatDescription)
    }
    let fpsRangeNames = device?.activeFormat.videoSupportedFrameRateRanges.map {
      "\($0.minFrameRate)-\($0.maxFrameRate)"
    } ?? []
    let audioSession = AVAudioSession.sharedInstance()
    let audioOptions = audioSession.categoryOptions
    let audioOptionNames = Self.audioSessionCategoryOptionNames(audioOptions)
    let audioRoute = audioSession.currentRoute
    let lastSegment = lastSegmentDiagnosticsSnapshot()
    let performance = performanceDiagnosticsSnapshot()
    let videoFrames = videoFrameDiagnosticsSnapshot()
    let capability = capabilitySnapshot()
    completion(.success([
      "device": [
        "manufacturer": "Apple",
        "model": IosDeviceIdentity.displayName(for: hardwareIdentifier),
        "modelIdentifier": hardwareIdentifier,
        "sdkInt": 0,
        "release": UIDevice.current.systemVersion,
      ],
      "camera": [
        "initialized": true,
        "sessionRunning": session.isRunning,
        "previewActive": previewActive,
        "disposed": isDisposed,
        "capabilityMode": capability.mode.wireValue,
        "capabilityRecordingActive": capability.recordingActive,
        "workScanEnabled": metadataDiagnostics.1,
        "pairingScanEnabled": metadataDiagnostics.0,
        "metadataOutputAttached": metadataOutput != nil,
        "metadataCallbackCount": metadataDiagnostics.2,
        "metadataCandidateCount": metadataDiagnostics.3,
        "metadataLastCallbackAgeMs": metadataDiagnostics.4.map {
          Int64(max(0, (now - $0) * 1000))
        },
        "metadataLastCandidateAgeMs": metadataDiagnostics.5.map {
          Int64(max(0, (now - $0) * 1000))
        },
        "metadataAvailableTypes": metadataDiagnostics.6,
        "metadataConfiguredTypes": metadataDiagnostics.7,
        "visionFallbackFrameCount": visionDiagnostics.frameCount,
        "visionFallbackCandidateCount": visionDiagnostics.candidateCount,
        "visionFallbackLastCandidateAgeMs": visionDiagnostics.lastCandidateAt.map {
          Int64(max(0, (now - $0) * 1000))
        },
        "visionFallbackLastError": visionDiagnostics.lastError,
        "videoOutputAttached": videoOutput != nil,
        "videoFramesReceived": videoFrames.received,
        "videoFramesAppended": videoFrames.appended,
        "videoFramesSkippedWriterNotReady": videoFrames.skippedNotReady,
        "videoFramesSkippedWatermark": videoFrames.skippedWatermark,
        "lastAppendedVideoFrameAgeMs": videoFrames.lastAppendedAgeMs,
        "audioOutputAttached": audioOutput != nil,
        "recordingAudioActive": recordingAudioActive,
        "currentAudioSampleCount": currentAudioSampleCount,
        "currentAudioAppendFailedCount": currentAudioAppendFailedCount,
        "currentAudioLastError": currentAudioLastError,
        "currentAudioEnergyProbeCount": currentAudioEnergyProbeCount,
        "currentAudioLowEnergyProbeCount": currentAudioLowEnergyProbeCount,
        "currentAudioPeak": currentAudioPeak,
        "liveWatermarkFailed": currentWatermarkFailed,
        "liveWatermarkError": currentWatermarkError,
        "idleTimerDisabled": requestedIdleTimerDisabled,
        "lastAudioSampleCount": lastAudioSampleCount,
        "lastAudioAppendFailedCount": lastAudioAppendFailedCount,
        "lastAudioLastError": lastAudioLastError,
        "lastAudioEnergyProbeCount": lastAudioEnergyProbeCount,
        "lastAudioLowEnergyProbeCount": lastAudioLowEnergyProbeCount,
        "lastAudioPeak": lastAudioPeak,
        "audioSessionCategory": audioSession.category.rawValue,
        "audioSessionMode": audioSession.mode.rawValue,
        "audioSessionCategoryOptions": audioOptionNames,
        "audioSessionCategoryOptionsRawValue": Int64(audioOptions.rawValue),
        "audioSessionRouteInputs": audioRoute.inputs.map(Self.audioPortSnapshot),
        "audioSessionRouteOutputs": audioRoute.outputs.map(Self.audioPortSnapshot),
        "lastSegmentWriterStatus": lastSegment.writerStatus,
        "lastSegmentWriterError": lastSegment.writerError,
        "lastSegmentAudioTrackCheckSucceeded": lastSegment.trackCheckSucceeded,
        "lastSegmentAudioTrackCount": lastSegment.trackCount,
        "lastSegmentAudioTrackPresent": lastSegment.trackPresent,
        "lastSegmentAudioTrackInspectionError": lastSegment.trackInspectionError,
        "lastCameraOperationTiming": performance.operation,
        "lastFirstWrittenVideoFrameTiming": performance.firstWrittenFrame,
        "cameraPipelineVersion": 2,
        "sessionPreset": sessionPresetName,
        "activeFormatWidth": activeDimensions.map { Int64($0.width) },
        "activeFormatHeight": activeDimensions.map { Int64($0.height) },
        "fpsRanges": fpsRangeNames,
        "cameraDeviceType": device?.deviceType.rawValue ?? "",
        "recordingSpec": recordingSpecName,
        "supportedRecordingSpecs": supportedRecordingSpecs(),
        "cameraId": device?.uniqueID ?? "",
        "videoWidth": size.width,
        "videoHeight": size.height,
        "analysisWidth": size.width,
        "analysisHeight": size.height,
        "videoMime": usesHevc ? "video/hevc" : "video/avc",
      ],
    ]))
  }

  private static func audioSessionCategoryOptionNames(
    _ options: AVAudioSession.CategoryOptions
  ) -> [String] {
    var names: [String] = []
    if options.contains(.mixWithOthers) {
      names.append("mixWithOthers")
    }
    if options.contains(.duckOthers) {
      names.append("duckOthers")
    }
    if options.contains(.interruptSpokenAudioAndMixWithOthers) {
      names.append("interruptSpokenAudioAndMixWithOthers")
    }
    if options.contains(.allowBluetooth) {
      names.append("allowBluetooth")
    }
    if options.contains(.allowBluetoothA2DP) {
      names.append("allowBluetoothA2DP")
    }
    if options.contains(.allowAirPlay) {
      names.append("allowAirPlay")
    }
    if options.contains(.defaultToSpeaker) {
      names.append("defaultToSpeaker")
    }
    if options.contains(.overrideMutedMicrophoneInterruption) {
      names.append("overrideMutedMicrophoneInterruption")
    }
    return names
  }

  private static func audioPortSnapshot(
    _ port: AVAudioSessionPortDescription
  ) -> [String: Any] {
    [
      "type": port.portType.rawValue,
    ]
  }

  private func lastSegmentDiagnosticsSnapshot() -> (
    writerStatus: String?,
    writerError: String?,
    trackCheckSucceeded: Bool?,
    trackCount: Int64?,
    trackPresent: Bool?,
    trackInspectionError: String?
  ) {
    let state = lastSegmentDiagnostics.currentState()
    return (
      state.writerStatus,
      state.writerError,
      state.trackCheckSucceeded,
      state.trackCount,
      state.trackPresent,
      state.trackInspectionError
    )
  }

  private func performanceDiagnosticsSnapshot() -> (
    operation: [String: Any]?,
    firstWrittenFrame: [String: Any]?
  ) {
    performanceLock.lock()
    let operation = lastOperationTiming
    performanceLock.unlock()
    return (operation, firstWrittenFrameTiming.snapshot())
  }

  private func finishPerformanceOperation(
    _ timing: IosCameraOperationTiming,
    signpostID: OSSignpostID,
    signpostName: StaticString,
    succeeded: Bool
  ) {
    guard let snapshot = timing.finish(succeeded: succeeded) else { return }
    performanceLock.lock()
    lastOperationTiming = snapshot
    performanceLock.unlock()
    os_signpost(
      .end,
      log: Self.performanceLog,
      name: signpostName,
      signpostID: signpostID,
      "operation=%{public}@ succeeded=%{public}d total_ms=%{public}lld",
      timing.operation as NSString,
      succeeded ? 1 : 0,
      snapshot["totalMs"] as? Int64 ?? 0
    )
  }

  private static func finishDetachedPerformanceOperation(
    _ timing: IosCameraOperationTiming,
    signpostID: OSSignpostID,
    signpostName: StaticString,
    succeeded: Bool
  ) {
    guard let snapshot = timing.finish(succeeded: succeeded) else { return }
    os_signpost(
      .end,
      log: performanceLog,
      name: signpostName,
      signpostID: signpostID,
      "operation=%{public}@ succeeded=%{public}d total_ms=%{public}lld",
      timing.operation as NSString,
      succeeded ? 1 : 0,
      snapshot["totalMs"] as? Int64 ?? 0
    )
  }

  private func recordPerformanceStage<T>(
    _ stage: String,
    operation: String,
    signpostName: StaticString,
    timing: IosCameraOperationTiming,
    action: () throws -> T
  ) rethrows -> T {
    let signpostID = OSSignpostID(log: Self.performanceLog)
    let startedAtNs = DispatchTime.now().uptimeNanoseconds
    os_signpost(
      .begin,
      log: Self.performanceLog,
      name: signpostName,
      signpostID: signpostID,
      "operation=%{public}@",
      operation as NSString
    )
    defer {
      let durationMs = IosCameraOperationTiming.elapsedMilliseconds(
        from: startedAtNs,
        to: DispatchTime.now().uptimeNanoseconds
      )
      timing.record(stage: stage, durationMs: durationMs)
      os_signpost(
        .end,
        log: Self.performanceLog,
        name: signpostName,
        signpostID: signpostID,
        "operation=%{public}@ duration_ms=%{public}lld",
        operation as NSString,
        durationMs
      )
    }
    return try action()
  }

  func setPairingScanEnabled(
    enabled: Bool,
    completion: @escaping (Result<Void, Error>) -> Void
  ) {
    metadataQueue.async { [weak self] in
      guard let self else {
        completion(.failure(pigeonError("摄像头已经关闭")))
        return
      }
      self.pairingScanEnabled = enabled
      if !self.pairingScanEnabled && !self.workScanEnabled {
        self.barcodeBatchGate.discardPending()
      }
      completion(.success(()))
    }
  }

  func setWorkScanEnabled(
    enabled: Bool,
    completion: @escaping (Result<Void, Error>) -> Void
  ) {
    metadataQueue.async { [weak self] in
      guard let self else {
        completion(.failure(pigeonError("摄像头已经关闭")))
        return
      }
      self.workScanEnabled = enabled
      if !self.pairingScanEnabled && !self.workScanEnabled {
        self.barcodeBatchGate.discardPending()
      }
      completion(.success(()))
    }
  }

  func setPreviewActive(
    active: Bool,
    completion: @escaping (Result<Void, Error>) -> Void
  ) {
    sessionQueue.async { [weak self] in
      guard let self, !self.isDisposed else {
        completion(.failure(pigeonError("摄像头已经关闭")))
        return
      }
      guard self.currentPath == nil else {
        completion(.failure(pigeonError(
          "录像期间不能暂停摄像头",
          code: "camera_busy"
        )))
        return
      }
      self.previewActive = active
      // 预览开着（包括还没开始工作的待机扫码）就要求屏幕常亮；录像期间
      // 不允许关闭预览，所以这里不会削弱录像期的常亮要求。
      self.setIdleTimerDisabled(active)
      if active {
        self.configureOutputDelegates()
        if !self.session.isRunning {
          self.session.startRunning()
        }
        guard self.session.isRunning else {
          completion(.failure(pigeonError(
            "摄像头恢复失败",
            code: "preview_resume_failed"
          )))
          return
        }
        self.applyTorchMode()
      } else {
        self.metadataQueue.sync {
          self.barcodeGeneration &+= 1
          self.barcodeBatchGate.reset()
        }
        if self.session.isRunning {
          self.session.stopRunning()
        }
      }
      completion(.success(()))
    }
  }

  func setTorchEnabled(
    enabled: Bool,
    completion: @escaping (Result<Bool, Error>) -> Void
  ) {
    sessionQueue.async { [weak self] in
      guard let self else {
        completion(.success(false))
        return
      }
      self.torchEnabled = enabled
      completion(.success(self.applyTorchMode()))
    }
  }

  /// 把 `torchEnabled` 写入当前视频设备，返回手电筒是否真的点亮。
  /// 必须在 `sessionQueue` 上调用。
  @discardableResult
  private func applyTorchMode() -> Bool {
    guard let device = videoDeviceInput?.device, device.hasTorch else {
      torchEnabled = false
      return false
    }
    // 关灯永远可以执行；开灯要等硬件可用（过热、会话重配期间会短暂不可用）。
    guard !torchEnabled || device.isTorchAvailable else { return false }
    do {
      try device.lockForConfiguration()
      defer { device.unlockForConfiguration() }
      if torchEnabled {
        try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
      } else {
        device.torchMode = .off
      }
    } catch {
      return false
    }
    return torchEnabled
  }

  func switchCamera(
    completion: @escaping (Result<CameraInitializationDto, Error>) -> Void
  ) {
    let targetPosition: AVCaptureDevice.Position =
      videoDeviceInput?.device.position == .back ? .front : .back
    switchToPosition(targetPosition, completion: completion)
  }

  func listCameras(
    completion: @escaping (Result<[CameraLensDto], Error>) -> Void
  ) {
    completion(.success(backCameraLenses()))
  }

  func switchToCamera(
    cameraId: String,
    completion: @escaping (Result<CameraInitializationDto, Error>) -> Void
  ) {
    guard let device = AVCaptureDevice(uniqueID: cameraId) else {
      completion(.failure(pigeonError("找不到指定的摄像头")))
      return
    }
    replaceVideoDevice(device, completion: completion)
  }

  func probeSequence(
    sequence: String,
    budgetMs: Int64,
    completion: @escaping (Result<[String?: Any?]?, Error>) -> Void
  ) {
    completion(.failure(
      IosCameraCapabilityPolicy.probeUnsupportedError(sequence: sequence)
    ))
  }

  func setCapabilityMode(mode: String) throws {
    let parsed = try IosCameraCapabilityPolicy.mode(named: mode)
    capabilityStateLock.lock()
    guard !capabilityRecordingActive else {
      capabilityStateLock.unlock()
      throw pigeonError(
        "录像期间不能切换工作模式",
        code: "camera_busy"
      )
    }
    capabilityMode = parsed
    capabilityStateLock.unlock()
    metadataQueue.async { [weak self] in
      guard let self else { return }
      self.barcodeGeneration &+= 1
      self.barcodeBatchGate.reset()
    }
  }

  func dispose(completion: @escaping (Result<Void, Error>) -> Void) {
    recordingActivityState.setActive(false, owner: recordingActivityOwner)
    markDisposed()
    recordingLifecycle.dispose()
    firstWrittenFrameTiming.cancelIfNeeded()
    // A settings change rebuilds this host in place. If a Flutter barcode
    // callback is still outstanding, leaving the gate in-flight would block
    // every metadata batch after initialize() recovers the camera.
    metadataQueue.sync {
      barcodeGeneration &+= 1
      barcodeBatchGate.reset()
    }
    // 先移除采样回调，避免 App 终止时 AVCaptureSession 再回调到已释放的
    // self，触发 use-after-free（SIGSEGV）。
    clearOutputDelegates()
    sessionQueue.async { [weak self] in
      guard let self else {
        completion(.success(()))
        return
      }
      self.finishCurrentWriter { _ in }
      if self.session.isRunning {
        self.session.stopRunning()
      }
      let textureId = self.currentTextureId
      if textureId >= 0 {
        self.textures.unregisterTexture(textureId)
        self.updateTextureId(-1)
      }
      do {
        try self.releaseRecordingAudioSession()
        completion(.success(()))
      } catch {
        completion(.failure(error))
      }
    }
  }

  /// 终止前同步停止相机并解除纹理注册，保证之后 Flutter 引擎可安全销毁。
  func prepareForTermination() {
    recordingActivityState.setActive(false, owner: recordingActivityOwner)
    markDisposed()
    recordingLifecycle.dispose()
    firstWrittenFrameTiming.cancelIfNeeded()
    clearOutputDelegates()
    if let observer = runtimeErrorObserver {
      NotificationCenter.default.removeObserver(observer)
      runtimeErrorObserver = nil
    }
    sessionQueue.sync { [weak self] in
      guard let self else { return }
      self.finishCurrentWriter(false) { _ in }
      if self.session.isRunning {
        self.session.stopRunning()
      }
      do {
        try self.releaseRecordingAudioSession()
      } catch {
        NSLog(
          "PackingProof failed to release camera audio session during termination: %@",
          error.localizedDescription
        )
      }
      let textureId = self.currentTextureId
      if textureId >= 0 {
        self.textures.unregisterTexture(textureId)
        self.updateTextureId(-1)
      }
    }
    metadataQueue.sync {}
  }

  // MARK: - FlutterTexture

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    bufferLock.lock()
    defer { bufferLock.unlock() }
    guard let latestPixelBuffer else { return nil }
    return Unmanaged.passRetained(latestPixelBuffer)
  }

  // MARK: - AVCapture delegates

  func captureOutput(
    _ output: AVCaptureOutput,
    didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    guard !isDisposed else { return }
    if output === videoOutput {
      guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
        return
      }
      let capability = capabilitySnapshot()
      recordVideoFrameReceived()
      scheduleVisionFallback(for: pixelBuffer)
      // 扫码先拿到原帧。只有空闲帧能跳过水印绘制和 Flutter 纹理发布。
      guard idlePreview.shouldDraw(
        nowNs: DispatchTime.now().uptimeNanoseconds,
        encoding: writer != nil || capability.recordingActive,
        dimmed: previewDimmed
      ) else { return }
      var shouldAppendVideo = true
      var transientWatermarkFailure = false
      // 支持实时水印时，预览和成片始终复用同一份已烧录像素；Flutter
      // 不再在空闲/停止状态切换到另一套水印布局。
      let watermarkRequired = liveWatermarkEnabled && !currentWatermarkFailed
      if watermarkRequired {
        do {
          try liveWatermarkRenderer.apply(
            to: pixelBuffer,
            orientation: recordingOrientationName,
            trackingNumber: currentTrackingNumber
          )
        } catch let error where iosLiveWatermarkErrorIsTransient(error) {
          // broad-catch: 谓词只接收可重试的水印领域错误并保留录像连续性
          transientWatermarkFailure = true
          if writer != nil {
            if watermarkSkipBudgetExhausted() {
              // 计划持续迟到：继续写入无水印帧，由 Dart 侧停下后补水印；
              // 继续等计划只会让整段录像没有任何视频帧，用户看到的就是黑屏。
              currentWatermarkFailed = true
              currentWatermarkError = "实时水印计划持续迟到：\(error)"
              eventApi.nativeError(
                message: "录像继续保存，但实时水印写入失败",
                completion: { _ in }
              )
              transientWatermarkFailure = false
            } else {
              shouldAppendVideo = false
              recordVideoFrameDropped(byWatermark: true)
            }
          }
          if !currentWatermarkFailed {
            prepareInitialWatermarkPlanIfNeeded(from: pixelBuffer)
          }
        } catch {
          if writer != nil {
            currentWatermarkFailed = true
            currentWatermarkError = String(describing: error)
            eventApi.nativeError(
              message: "录像继续保存，但实时水印写入失败",
              completion: { _ in }
            )
          }
        }
      }
      if IosCameraCapabilityPolicy.shouldPublishPreview(
        mode: capability.mode,
        recordingActive: capability.recordingActive
      ) && IosLiveWatermarkHostPolicy.shouldPublishPreviewFrame(
        watermarkRequired: watermarkRequired,
        transientPreparationFailure: transientWatermarkFailure
      ) {
        bufferLock.lock()
        latestPixelBuffer = pixelBuffer
        bufferLock.unlock()
        let textureId = currentTextureId
        if textureId >= 0 && !isDisposed {
          textures.textureFrameAvailable(textureId)
        }
      }
      if shouldAppendVideo {
        appendVideo(sampleBuffer, pixelBuffer: pixelBuffer)
      }
    } else if output === audioOutput {
      appendAudio(sampleBuffer)
    }
  }

  func metadataOutput(
    _ output: AVCaptureMetadataOutput,
    didOutput metadataObjects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    guard !isDisposed else { return }
    let capability = capabilitySnapshot()
    let effectiveWorkScan = workScanEnabled &&
      IosCameraCapabilityPolicy.allowsWorkScan(
        mode: capability.mode,
        recordingActive: capability.recordingActive
      )
    guard pairingScanEnabled || effectiveWorkScan else { return }
    guard scanEngine != .vision else { return }
    let detectedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
    let now = ProcessInfo.processInfo.systemUptime
    metadataCallbackCount &+= 1
    metadataLastCallbackAt = now
    var candidates: [BarcodeCandidateDto] = []
    for object in metadataObjects {
      guard let machineReadable = object as? AVMetadataMachineReadableCodeObject,
            let value = machineReadable.stringValue else {
        continue
      }
      let bounds = machineReadable.bounds
      let area = Int64(max(1, Int(bounds.width * bounds.height * 1_000_000)))
      candidates.append(BarcodeCandidateDto(
        value: value,
        area: area,
        format: metadataTypeName(machineReadable.type),
        detectedAtMs: detectedAtMs
      ))
    }
    if !candidates.isEmpty {
      if scanBenchmarkEnabled {
        print(
          "[scan_benchmark] engine=metadata uptime_ms=\(Int64(now * 1000)) " +
            "candidate_count=\(candidates.count)"
        )
      }
      metadataCandidateCount += Int64(candidates.count)
      metadataLastCandidateAt = now
      // 只有本次扫码用得上的码才刷新近期候选，避免面单二维码把条形码的
      // Vision 兜底压住。
      if IosBarcodeVisionFallbackPolicy.hasUsableCandidate(
        formats: candidates.map(\.format),
        pairingScan: pairingScanEnabled,
        workScan: effectiveWorkScan
      ) {
        markVisionCandidate(at: now)
      }
    }
    // Empty observations let Dart rearm a previously confirmed barcode after
    // the label leaves the frame, including same-code stop recording.
    handleBarcodeBatchAction(barcodeBatchGate.submit(
      candidates,
      now: ProcessInfo.processInfo.systemUptime
    ), generation: barcodeGeneration)
  }

  /// metadata 输出是首选路径；Vision 只在没有近期候选时低频补偿，避免在新设备
  /// 上重复做完整图像分析，也避免旧设备录像时被持续高负载拖慢。
  private func scheduleVisionFallback(for pixelBuffer: CVPixelBuffer) {
    guard !isDisposed else { return }
    guard scanEngine != .metadata else { return }
    let (pairingScan, workScan) = metadataQueue.sync {
      (pairingScanEnabled, workScanEnabled)
    }
    let capability = capabilitySnapshot()
    let effectiveWorkScan = workScan &&
      IosCameraCapabilityPolicy.allowsWorkScan(
        mode: capability.mode,
        recordingActive: capability.recordingActive
      )
    let scanningEnabled = pairingScan || effectiveWorkScan
    guard scanningEnabled else { return }
    let now = ProcessInfo.processInfo.systemUptime
    let benchmarkMinimumInterval =
      scanEngine == .vision && scanBenchmarkEnabled
        ? (1.0 / 30.0)
        : IosBarcodeVisionFallbackPolicy.minimumInterval
    visionStateLock.lock()
    defer { visionStateLock.unlock() }
    guard IosBarcodeVisionFallbackPolicy.shouldSchedule(
      now: now,
      lastCandidateAt: scanEngine == .vision ? nil : visionLastCandidateAt,
      lastSubmittedAt: visionLastSubmittedAt,
      inFlight: visionScanInFlight,
      scanningEnabled: scanningEnabled,
      ignoreRecentCandidate: scanEngine == .vision,
      minimumInterval: benchmarkMinimumInterval
    ) else {
      return
    }
    visionScanInFlight = true
    visionLastSubmittedAt = now
    // video connection 已经固定为 portrait，交给 Vision 时不要再旋转一次；
    // 前摄镜像也由 connection 完成，因此两种镜头都使用 .up。
    let orientation: CGImagePropertyOrientation = .up
    visionQueue.async { [weak self, pixelBuffer] in
      guard let self else { return }
      self.runVisionFallback(
        on: pixelBuffer,
        orientation: orientation,
        submittedAt: now,
        pairingScan: pairingScan,
        workScan: effectiveWorkScan
      )
    }
  }

  private func runVisionFallback(
    on pixelBuffer: CVPixelBuffer,
    orientation: CGImagePropertyOrientation,
    submittedAt: TimeInterval,
    pairingScan: Bool,
    workScan: Bool
  ) {
    let request = Self.makeVisionBarcodeRequest()
    do {
      let handler = VNImageRequestHandler(
        cvPixelBuffer: pixelBuffer,
        orientation: orientation,
        options: [:]
      )
      try handler.perform([request])
      let observations = request.results ?? []
      let detectedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
      let candidates = observations.compactMap { observation -> BarcodeCandidateDto? in
        guard let value = observation.payloadStringValue, !value.isEmpty else {
          return nil
        }
        let area = Int64(max(
          1,
          Int(observation.boundingBox.width * observation.boundingBox.height * 1_000_000)
        ))
        return BarcodeCandidateDto(
          value: value,
          area: area,
          format: visionSymbologyName(observation.symbology),
          detectedAtMs: detectedAtMs
        )
      }
      visionStateLock.lock()
      visionFrameCount += 1
      let frameNumber = visionFrameCount
      let durationMs = Int64(
        max(0, (ProcessInfo.processInfo.systemUptime - submittedAt) * 1000)
      )
      visionLastDurationMs = durationMs
      visionTotalDurationMs += durationMs
      visionMaxDurationMs = max(visionMaxDurationMs, durationMs)
      visionLastError = nil
      if !candidates.isEmpty {
        visionCandidateCount += Int64(candidates.count)
        if IosBarcodeVisionFallbackPolicy.hasUsableCandidate(
          formats: candidates.map(\.format),
          pairingScan: pairingScan,
          workScan: workScan
        ) {
          visionLastCandidateAt = ProcessInfo.processInfo.systemUptime
        }
      }
      visionScanInFlight = false
      visionStateLock.unlock()
      if scanBenchmarkEnabled {
        print(
          "[scan_benchmark] engine=vision frame=\(frameNumber) " +
            "uptime_ms=\(Int64(ProcessInfo.processInfo.systemUptime * 1000)) " +
            "latency_ms=\(durationMs) candidate_count=\(candidates.count)"
        )
      }
      if IosBarcodeVisionFallbackPolicy.hasUsableCandidate(
        formats: candidates.map(\.format),
        pairingScan: pairingScan,
        workScan: workScan
      ) {
        markVisionCandidate(at: ProcessInfo.processInfo.systemUptime)
      }
      metadataQueue.async { [weak self] in
        guard let self, !self.isDisposed else {
          return
        }
        let capability = self.capabilitySnapshot()
        let effectiveWorkScan = self.workScanEnabled &&
          IosCameraCapabilityPolicy.allowsWorkScan(
            mode: capability.mode,
            recordingActive: capability.recordingActive
          )
        guard self.pairingScanEnabled || effectiveWorkScan else { return }
        self.handleBarcodeBatchAction(self.barcodeBatchGate.submit(
          candidates,
          now: ProcessInfo.processInfo.systemUptime
        ), generation: self.barcodeGeneration)
      }
    } catch {
      visionStateLock.lock()
      visionFrameCount += 1
      let frameNumber = visionFrameCount
      let durationMs = Int64(
        max(0, (ProcessInfo.processInfo.systemUptime - submittedAt) * 1000)
      )
      visionLastDurationMs = durationMs
      visionTotalDurationMs += durationMs
      visionMaxDurationMs = max(visionMaxDurationMs, durationMs)
      visionLastError = error.localizedDescription
      visionScanInFlight = false
      visionStateLock.unlock()
      if scanBenchmarkEnabled {
        print(
          "[scan_benchmark] engine=vision frame=\(frameNumber) " +
            "uptime_ms=\(Int64(ProcessInfo.processInfo.systemUptime * 1000)) " +
            "latency_ms=\(durationMs) candidate_count=0 error=1"
        )
      }
    }
  }

  private func markVisionCandidate(at uptime: TimeInterval) {
    visionStateLock.lock()
    visionLastCandidateAt = uptime
    visionStateLock.unlock()
  }

  private func visionSymbologyName(_ symbology: VNBarcodeSymbology) -> String {
    switch symbology {
    case .ean13: return "ean13"
    case .ean8: return "ean8"
    case .code128: return "code128"
    case .code39: return "code39"
    case .code93: return "code93"
    case .codabar: return "codabar"
    case .qr: return "qr"
    case .dataMatrix: return "dataMatrix"
    case .pdf417: return "pdf417"
    case .aztec: return "aztec"
    case .upce: return "upce"
    default: return symbology.rawValue.lowercased()
    }
  }

  private func handleBarcodeBatchAction(
    _ action: IosLatestPendingGate<[BarcodeCandidateDto]>.Action,
    generation: UInt64
  ) {
    switch action {
    case .none:
      return
    case .send(let candidates):
      eventApi.barcodeBatch(candidates: candidates) { [weak self] _ in
        guard let self else { return }
        self.metadataQueue.async { [weak self] in
          guard let self else { return }
          guard generation == self.barcodeGeneration else { return }
          guard !self.isDisposed,
                self.pairingScanEnabled || self.workScanEnabled else {
            self.barcodeBatchGate.discardPending()
            _ = self.barcodeBatchGate.complete(
              now: ProcessInfo.processInfo.systemUptime
            )
            return
          }
          self.handleBarcodeBatchAction(self.barcodeBatchGate.complete(
            now: ProcessInfo.processInfo.systemUptime
          ), generation: generation)
        }
      }
    case .schedule(let delay):
      metadataQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
        guard let self else { return }
        guard generation == self.barcodeGeneration else { return }
        guard !self.isDisposed,
              self.pairingScanEnabled || self.workScanEnabled else {
          self.barcodeBatchGate.discardPending()
          _ = self.barcodeBatchGate.wake(
            now: ProcessInfo.processInfo.systemUptime
          )
          return
        }
        self.handleBarcodeBatchAction(self.barcodeBatchGate.wake(
          now: ProcessInfo.processInfo.systemUptime
        ), generation: generation)
      }
    }
  }

  // MARK: - Session configuration

  private func supportedRecordingSpecs() -> [String] {
    var specs: [String] = []
    if session.canSetSessionPreset(.hd4K3840x2160), preferred4KRecordingFps() != nil {
      specs.append("uhd4k30")
    }
    if session.canSetSessionPreset(.hd1920x1080) {
      specs.append("hd1080p30")
    }
    if session.canSetSessionPreset(.hd1280x720)
        || session.canSetSessionPreset(.high) {
      specs.append("smooth720p30")
    }
    return specs
  }

  private func applyCapturePreset(requestedSpec: String) {
    session.beginConfiguration()
    applyCapturePresetWithinConfiguration(requestedSpec: requestedSpec)
    session.commitConfiguration()
    refreshRecordingFpsFromActiveFormat()
  }

  private func applyCapturePresetWithinConfiguration(requestedSpec: String) {
    let preferred4KFps = preferred4KRecordingFps()
    let presetSelection = IosCapturePresetSelection.select(
      requestedSpec: requestedSpec,
      supports4K:
        session.canSetSessionPreset(.hd4K3840x2160) && preferred4KFps != nil,
      supportsHd1080: session.canSetSessionPreset(.hd1920x1080),
      supportsHd720: session.canSetSessionPreset(.hd1280x720),
      supportsHigh: session.canSetSessionPreset(.high),
      supportsMedium: session.canSetSessionPreset(.medium),
      supportsLow: session.canSetSessionPreset(.low)
    )
    guard let presetSelection else { return }
    sessionPresetName = presetSelection.name
    captureSize = (
      width: presetSelection.portraitWidth,
      height: presetSelection.portraitHeight
    )
    recordingSpecName = presetSelection.recordingSpecName
    switch presetSelection.name {
    case "hd4K3840x2160": session.sessionPreset = .hd4K3840x2160
    case "hd1920x1080": session.sessionPreset = .hd1920x1080
    case "hd1280x720": session.sessionPreset = .hd1280x720
    case "high": session.sessionPreset = .high
    case "medium": session.sessionPreset = .medium
    default: session.sessionPreset = .low
    }
    recordingFps = presetSelection.recordingSpecName == "uhd4k30" ? preferred4KFps ?? 30 : 30
  }

  private func preferred4KRecordingFps() -> Int? {
    guard let device = videoDeviceInput?.device else { return nil }
    let ranges = device.formats.flatMap { format -> [(minimum: Double, maximum: Double)] in
      let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
      guard dimensions.width == 3840, dimensions.height == 2160 else { return [] }
      return format.videoSupportedFrameRateRanges.map {
        (minimum: $0.minFrameRate, maximum: $0.maxFrameRate)
      }
    }
    return iosPreferredRecordingFps(ranges: ranges)
  }

  private func refreshRecordingFpsFromActiveFormat() {
    guard recordingSpecName == "uhd4k30", let device = videoDeviceInput?.device else {
      recordingFps = 30
      return
    }
    recordingFps = iosPreferredRecordingFps(
      ranges: device.activeFormat.videoSupportedFrameRateRanges.map {
        (minimum: $0.minFrameRate, maximum: $0.maxFrameRate)
      }
    ) ?? 30
  }

  /// 首次初始化必须在权限完成后调用，并且必须在 sessionQueue 上执行。
  ///
  /// 视频、麦克风和全部输出放在同一个配置事务中提交，避免首次授权时先挂
  /// 音频输出、再补麦克风输入，与随后的 startRunning 形成 CoreMedia 配置
  /// 通知竞态（崩溃点 BpvNbXN9ExAYg8G8VBQcnq）。
  private func configureSessionForInitialization() throws {
    guard !sessionConfigured else { return }
    guard let videoDevice = Self.defaultVideoDevice(position: .back) else {
      throw pigeonError(
        "找不到可用的后置摄像头",
        code: "camera_video_input_missing"
      )
    }

    let videoInput = try AVCaptureDeviceInput(device: videoDevice)
    let audioInput: AVCaptureDeviceInput?
    if recordAudio {
      guard let audioDevice = AVCaptureDevice.default(for: .audio) else {
        throw pigeonError("未找到麦克风输入", code: "audio_input_missing")
      }
      audioInput = try AVCaptureDeviceInput(device: audioDevice)
    } else {
      audioInput = nil
    }

    let videoOutput = AVCaptureVideoDataOutput()
    // 保持系统缺省的丢弃迟到帧语义，避免视频帧在串行 sessionQueue 上堆积，
    // 进而把 metadata 回调（扫码）长时间排挤掉，导致「偶尔能扫上、大部分扫不上」。
    videoOutput.alwaysDiscardsLateVideoFrames = true
    videoOutput.videoSettings = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ]
    let audioOutput = AVCaptureAudioDataOutput()
    let metadataOutput = AVCaptureMetadataOutput()

    session.beginConfiguration()
    var addedInputs: [AVCaptureInput] = []
    var addedOutputs: [AVCaptureOutput] = []
    func attachInput(_ input: AVCaptureInput) throws {
      guard session.canAddInput(input) else {
        throw pigeonError(
          "无法添加摄像头输入",
          code: "camera_input_unavailable"
        )
      }
      session.addInput(input)
      addedInputs.append(input)
    }
    func attachOutput(_ output: AVCaptureOutput) throws {
      guard session.canAddOutput(output) else {
        throw pigeonError(
          "摄像头输出不可用",
          code: "camera_output_unavailable"
        )
      }
      session.addOutput(output)
      addedOutputs.append(output)
    }

    do {
      try attachInput(videoInput)
      if let audioInput {
        try attachInput(audioInput)
      }
      self.videoDeviceInput = videoInput
      configureVideoDevice(videoDevice)

      // 输入已经挂载后再协商 preset，避免 canSetSessionPreset 在旧设备上
      // 因为空 session 的能力判断过早而误选默认规格。
      applyCapturePresetWithinConfiguration(
        requestedSpec: requestedRecordingSpecName
      )
      try attachOutput(videoOutput)
      try attachOutput(audioOutput)
      try attachOutput(metadataOutput)

      if let connection = videoOutput.connection(with: .video) {
        // Flutter 纹理和写入器共同使用协商后的缓冲尺寸；最终方向只写入
        // AVAssetWriterInput.transform，避免横屏设置物理旋转采集帧。
        connection.videoOrientation = .portrait
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = iosRecordingCaptureShouldMirror(
          frontCamera: videoDevice.position == .front
        )
      }
      let availableTypes = metadataOutput.availableMetadataObjectTypes
      metadataOutput.metadataObjectTypes = Self.supportedMetadataTypes.filter {
        availableTypes.contains($0)
      }
      session.commitConfiguration()
    } catch {
      for output in addedOutputs {
        session.removeOutput(output)
      }
      for input in addedInputs {
        session.removeInput(input)
      }
      self.videoDeviceInput = nil
      session.commitConfiguration()
      throw error
    }

    videoDeviceInput = videoInput
    audioDeviceInput = audioInput
    self.videoOutput = videoOutput
    self.audioOutput = audioOutput
    self.metadataOutput = metadataOutput
    sessionConfigured = true
    refreshRecordingFpsFromActiveFormat()
    configureOutputDelegates()
  }

  /// 旧设备默认对焦/曝光模式可能停留在锁定状态，导致面单距离变化时
  /// metadata 与 Vision 都拿不到可解码的清晰条纹；只在设备支持时启用连续模式。
  private func configureVideoDevice(_ device: AVCaptureDevice) {
    do {
      try device.lockForConfiguration()
      if device.isFocusModeSupported(.continuousAutoFocus) {
        device.focusMode = .continuousAutoFocus
      }
      if device.isExposureModeSupported(.continuousAutoExposure) {
        device.exposureMode = .continuousAutoExposure
      }
      if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
        device.whiteBalanceMode = .continuousAutoWhiteBalance
      }
      device.unlockForConfiguration()
    } catch {
      // 对焦是增强项；设备拒绝配置时继续使用系统默认采集模式。
    }
  }

  /// 幂等地重挂 video/audio/metadata 的 delegate：只覆盖 delegate 与 queue，
  /// 不创建新 output、不创建新 queue、不改变 output 数量。
  private func configureOutputDelegates() {
    videoOutput?.setSampleBufferDelegate(self, queue: sessionQueue)
    audioOutput?.setSampleBufferDelegate(self, queue: sessionQueue)
    // 扫码回调走独立队列，避免与视频帧写入 / AVAssetWriter 在 sessionQueue 上排队。
    metadataOutput?.setMetadataObjectsDelegate(self, queue: metadataQueue)
  }

  /// 摘除全部 delegate，避免已释放对象再收到回调。
  private func clearOutputDelegates() {
    videoOutput?.setSampleBufferDelegate(nil, queue: nil)
    audioOutput?.setSampleBufferDelegate(nil, queue: nil)
    metadataOutput?.setMetadataObjectsDelegate(nil, queue: nil)
  }

  /// 录像期音频会话：同时支持录音与播放提示音，避免被 .playback 降级。
  private func acquireRecordingAudioSessionIfNeeded() throws {
    guard !cameraAudioSessionHeld else { return }
    try audioSessionCoordinator.acquire(.camera)
    cameraAudioSessionHeld = true
  }

  private func restoreRecordingAudioSession() throws {
    if !cameraAudioSessionHeld {
      try acquireRecordingAudioSessionIfNeeded()
      return
    }
    try audioSessionCoordinator.ensureActive(for: .camera)
  }

  private func releaseRecordingAudioSession() throws {
    guard cameraAudioSessionHeld else { return }
    try audioSessionCoordinator.release(.camera)
    cameraAudioSessionHeld = false
  }

  /// 工作开始前只负责让会话可运行，不重注册纹理、不处理 dispose 恢复。
  private func ensureRunningForWork() throws {
    if recordAudio {
      try restoreRecordingAudioSession()
    }
    try addAudioInputIfNeeded()
    configureOutputDelegates()
    restoreMetadataOutputForWork()
    guard outputsAreValidForWork() else {
      throw pigeonError(
        "摄像头输出状态异常",
        code: "camera_outputs_invalid"
      )
    }
    if !session.isRunning {
      session.startRunning()
    }
    guard session.isRunning else {
      throw pigeonError(
        "摄像头会话未运行",
        code: "camera_session_not_running"
      )
    }
  }

  /// 录像期间保持屏幕常亮：锁屏会让应用被系统挂起，录像被迫停止、文件只剩
  /// 前面一截。Dart 侧的 wakelock 插件仍是主路径，这里在原生录像开始/结束
  /// 各兜一层，并把请求状态写进诊断，便于确认"黑屏停录"是不是锁屏造成的。
  private func setIdleTimerDisabled(_ disabled: Bool) {
    requestedIdleTimerDisabled = disabled
    DispatchQueue.main.async {
      UIApplication.shared.isIdleTimerDisabled = disabled
    }
  }

  /// 恢复扫码输出配置。`AVCaptureOutput.connections` 本身只包含该 output
  /// 的 connection，因此从其中取出的首个 connection 即为当前 metadata output
  /// 的有效 connection；这里不遍历 session 中其他 output 的 connection。
  private func restoreMetadataOutputForWork() {
    guard let metadataOutput else {
      // 某些旧设备可以正常提供视频帧，但 metadata 输出没有可用连接；
      // Vision 兜底仍可从同一视频帧识别条码，不应因此阻断整个工作流。
      return
    }
    let availableTypes = metadataOutput.availableMetadataObjectTypes
    let configuredTypes = Self.supportedMetadataTypes.filter {
      availableTypes.contains($0)
    }
    guard !configuredTypes.isEmpty else {
      metadataOutput.metadataObjectTypes = []
      return
    }
    metadataOutput.metadataObjectTypes = configuredTypes
    guard !metadataOutput.metadataObjectTypes.isEmpty else {
      return
    }
    guard let connection = metadataOutput.connections.first else {
      return
    }
    connection.isEnabled = true
  }

  /// 校验三个 output 均仍挂载在当前 session 上。
  private func outputsAreValid() -> Bool {
    let outputs = session.outputs
    let videoValid = videoOutput.map { outputs.contains($0) } ?? false
    let audioValid = audioOutput.map { outputs.contains($0) } ?? false
    let metadataValid = metadataOutput.map { outputs.contains($0) } ?? true
    return videoValid && audioValid && metadataValid
  }

  private func outputsAreValidForWork() -> Bool {
    let outputs = session.outputs
    let videoValid = videoOutput.map { outputs.contains($0) } ?? false
    let metadataValid = metadataOutput.map { outputs.contains($0) } ?? true
    let audioValid = !recordAudio || (audioOutput.map { outputs.contains($0) } ?? false)
    return videoValid && metadataValid && audioValid
  }

  private func addAudioInputIfNeeded() throws {
    guard recordAudio else { return }
    if let audioDeviceInput, session.inputs.contains(audioDeviceInput) {
      return
    }
    let wasRunning = session.isRunning
    if wasRunning {
      session.stopRunning()
    }
    guard let audioDevice = AVCaptureDevice.default(for: .audio) else {
      if wasRunning {
        session.startRunning()
      }
      throw pigeonError("未找到麦克风输入", code: "audio_input_missing")
    }
    let input: AVCaptureDeviceInput
    do {
      input = try AVCaptureDeviceInput(device: audioDevice)
    } catch {
      if wasRunning {
        session.startRunning()
      }
      throw error
    }
    session.beginConfiguration()
    do {
      guard session.canAddInput(input) else {
        throw pigeonError("无法添加麦克风输入", code: "audio_input_missing")
      }
      session.addInput(input)
      audioDeviceInput = input
      session.commitConfiguration()
    } catch {
      session.commitConfiguration()
      if wasRunning {
        session.startRunning()
      }
      throw error
    }
    if wasRunning {
      session.startRunning()
    }
  }

  /// 恢复已 dispose 的相机：校验 outputs → 重注册纹理 → 重挂 delegate →
  /// 重启 session，并在短时间内有界确认运行状态。
  private func recoverCamera(completion: @escaping (Bool) -> Void) {
    guard outputsAreValid() else {
      completion(false)
      return
    }
    if currentTextureId < 0 {
      let newId = textures.register(self)
      guard newId >= 0 else {
        completion(false)
        return
      }
      updateTextureId(newId)
    }
    configureOutputDelegates()
    startSessionWithRetry(allowDisposed: true) { [weak self] succeeded in
      guard let self else {
        completion(false)
        return
      }
      if succeeded {
        completion(true)
      } else {
        self.rollbackRecovery()
        completion(false)
      }
    }
  }

  private func startSessionWithRetry(
    attempt: Int = 1,
    allowDisposed: Bool = false,
    completion: @escaping (Bool) -> Void
  ) {
    guard allowDisposed || !isDisposed else {
      completion(false)
      return
    }
    recoveryRuntimeError = false
    if !session.isRunning {
      session.startRunning()
    }
    sessionQueue.asyncAfter(
      deadline: .now() + IosCameraStartRetryPolicy.confirmationDelay
    ) { [weak self] in
      guard let self, allowDisposed || !self.isDisposed else {
        completion(false)
        return
      }
      if self.session.isRunning && !self.recoveryRuntimeError {
        completion(true)
        return
      }
      guard attempt < IosCameraStartRetryPolicy.maximumAttempts else {
        completion(false)
        return
      }
      self.sessionQueue.asyncAfter(
        deadline: .now() + IosCameraStartRetryPolicy.retryDelay(
          afterAttempt: attempt
        )
      ) { [weak self] in
        self?.startSessionWithRetry(
          attempt: attempt + 1,
          allowDisposed: allowDisposed,
          completion: completion
        )
      }
    }
  }

  /// 恢复失败时回滚纹理与 delegate，保持 disposed 状态干净。
  private func rollbackRecovery() {
    clearOutputDelegates()
    let textureId = currentTextureId
    if textureId >= 0 {
      textures.unregisterTexture(textureId)
      updateTextureId(-1)
    }
  }

  /// 初始化完成：发 sessionStarted 事件并返回初始化结果。
  private func finishInitialize(
    _ completion: @escaping (Result<CameraInitializationDto, Error>) -> Void
  ) {
    eventApi.sessionStarted(
      event: CameraSessionStartedDto(
        sessionId: sessionId,
        startedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
      ),
      completion: { _ in }
    )
    completion(.success(initializationDto()))
  }

  private func replaceVideoDevice(
    _ device: AVCaptureDevice,
    completion: @escaping (Result<CameraInitializationDto, Error>) -> Void
  ) {
    sessionQueue.async { [weak self] in
      guard let self, !self.isDisposed else {
        completion(.failure(pigeonError("摄像头已经关闭")))
        return
      }
      do {
        let input = try AVCaptureDeviceInput(device: device)
        self.session.beginConfiguration()
        if let oldInput = self.videoDeviceInput {
          self.session.removeInput(oldInput)
        }
        guard self.session.canAddInput(input) else {
          self.session.commitConfiguration()
          completion(.failure(pigeonError("无法切换到该摄像头")))
          return
        }
        self.session.addInput(input)
        self.videoDeviceInput = input
        self.configureVideoDevice(device)
        self.applyTorchMode()
        self.applyCapturePresetWithinConfiguration(
          requestedSpec: self.requestedRecordingSpecName
        )
        self.session.commitConfiguration()
        self.refreshRecordingFpsFromActiveFormat()
        if let connection = self.videoOutput?.connection(with: .video) {
          // 切换镜头后仍保持竖屏采集，并显式固定前摄镜像语义。
          connection.videoOrientation = .portrait
          connection.automaticallyAdjustsVideoMirroring = false
          connection.isVideoMirrored = iosRecordingCaptureShouldMirror(
            frontCamera: device.position == .front
          )
        }
        completion(.success(self.initializationDto()))
      } catch {
        completion(.failure(error))
      }
    }
  }

  private func switchToPosition(
    _ position: AVCaptureDevice.Position,
    completion: @escaping (Result<CameraInitializationDto, Error>) -> Void
  ) {
    guard let device = Self.defaultVideoDevice(position: position) else {
      completion(.failure(pigeonError("找不到可切换的摄像头")))
      return
    }
    replaceVideoDevice(device, completion: completion)
  }

  private func initializationDto() -> CameraInitializationDto {
    let device = videoDeviceInput?.device
    let size = portraitSize
    let usesHevc = preferredVideoCodec.lowercased() == "hevc"
    return CameraInitializationDto(
      textureId: currentTextureId,
      previewWidth: Int64(size.width),
      previewHeight: Int64(size.height),
      sensorOrientation: 0,
      fps: Int64(recordingFps),
      videoMime: usesHevc ? "video/hevc" : "video/avc",
      codecFallbackReason: codecFallbackReason,
      flashAvailable: device?.hasTorch == true,
      lensDirection: device?.position == .front ? "front" : "back",
      canSwitchCamera: Self.hasFrontCamera && Self.hasBackCamera,
      cameraId: device?.uniqueID,
      zoomRatio: Double(device?.videoZoomFactor ?? 1)
    )
  }

  // MARK: - Recording

  private func startWriter(
    path: String,
    trackingNumber: String,
    operation: String,
    timing: IosCameraOperationTiming
  ) throws {
    let stagePrefix = operation == "split" ? "next" : ""
    if recordAudio {
      try recordPerformanceStage(
        stagePrefix.isEmpty ? "audioSession" : "nextAudioSession",
        operation: operation,
        signpostName: "CameraAudioSession",
        timing: timing,
        action: acquireRecordingAudioSessionIfNeeded
      )
    }
    let setup = try recordPerformanceStage(
      stagePrefix.isEmpty ? "writerSetup" : "nextWriterSetup",
      operation: operation,
      signpostName: "CameraWriterSetup",
      timing: timing
    ) { () throws -> (
      writer: AVAssetWriter,
      videoInput: AVAssetWriterInput,
      audioInput: AVAssetWriterInput?,
      adaptor: AVAssetWriterInputPixelBufferAdaptor
    ) in
      let url = URL(fileURLWithPath: path)
      try? FileManager.default.removeItem(at: url)
      let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
      let codec: AVVideoCodecType =
        preferredVideoCodec.lowercased() == "hevc" ? .hevc : .h264
      let size = portraitSize
      let videoSettings: [String: Any] = [
        AVVideoCodecKey: codec,
        AVVideoWidthKey: size.width,
        AVVideoHeightKey: size.height,
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey:
            IosRecordingSpecEncodingPolicy.averageBitRate(
              spec: recordingSpecName,
              codec: preferredVideoCodec
            ),
          AVVideoExpectedSourceFrameRateKey: recordingFps,
        ],
      ]
      let videoInput = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: videoSettings
      )
      videoInput.expectsMediaDataInRealTime = true
      videoInput.transform = iosRecordingTransform(
        for: recordingOrientationName,
        sourceSize: CGSize(width: size.width, height: size.height)
      )
      let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: videoInput,
        sourcePixelBufferAttributes: [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
          kCVPixelBufferWidthKey as String: size.width,
          kCVPixelBufferHeightKey as String: size.height,
        ]
      )

      var audioInput: AVAssetWriterInput?
      if recordAudio {
        guard audioOutput != nil else {
          throw pigeonError(
            "未找到麦克风输入",
            code: "audio_input_missing"
          )
        }
        let settings: [String: Any] = [
          AVFormatIDKey: kAudioFormatMPEG4AAC,
          AVSampleRateKey: 48_000,
          AVNumberOfChannelsKey: 1,
          AVEncoderBitRateKey: 96_000,
        ]
        audioInput = AVAssetWriterInput(
          mediaType: .audio,
          outputSettings: settings
        )
        audioInput?.expectsMediaDataInRealTime = true
      }

      if writer.canAdd(videoInput) {
        writer.add(videoInput)
      } else {
        throw pigeonError("无法创建录像视频轨道")
      }
      if let audioInput {
        guard writer.canAdd(audioInput) else {
          throw pigeonError(
            "无法创建录像声音轨道",
            code: "audio_track_creation_failed"
          )
        }
        writer.add(audioInput)
      }
      return (writer, videoInput, audioInput, adaptor)
    }
    let writer = setup.writer
    let videoInput = setup.videoInput
    let audioInput = setup.audioInput
    let adaptor = setup.adaptor

    var watermarkPrepared = false
    let watermarkSourceBuffer: CVPixelBuffer? = recordPerformanceStage(
      stagePrefix.isEmpty ? "watermarkPrepare" : "nextWatermarkPrepare",
      operation: operation,
      signpostName: "CameraWatermarkPrepare",
      timing: timing
    ) {
      bufferLock.lock()
      let source = latestPixelBuffer
      bufferLock.unlock()
      if let source, liveWatermarkEnabled {
        do {
          try liveWatermarkRenderer.prepare(
            to: source,
            orientation: recordingOrientationName,
            trackingNumber: trackingNumber
          )
          watermarkPrepared = true
        } catch {
          // broad-catch: 预生成失败记录原因并让后续帧继续尝试
          currentWatermarkError = String(describing: error)
        }
      } else {
        liveWatermarkRenderer.reset()
      }
      return source
    }
    watermarkPreparationPending = false

    try recordPerformanceStage(
      stagePrefix.isEmpty ? "startWriting" : "nextStartWriting",
      operation: operation,
      signpostName: "CameraWriterStartWriting",
      timing: timing
    ) {
      guard writer.startWriting() else {
        throw writer.error ?? pigeonError("开始录像失败")
      }
    }
    self.writer = writer
    self.videoInput = videoInput
    self.audioInput = audioInput
    self.pixelBufferAdaptor = adaptor
    self.currentPath = path
    self.setCapabilityRecordingActive(true)
    self.currentTrackingNumber = trackingNumber
    // 同步首帧准备失败时仍允许专用队列重试；只有异步准备也失败才把本段
    // 标记为 partial，避免一次瞬时栅格化失败让整段永久失去水印。
    self.currentWatermarkFailed = false
    if watermarkPrepared || watermarkSourceBuffer == nil {
      self.currentWatermarkError = nil
    }
    self.preservesWatermarkDuringSplit = false
    self.currentSegmentId = UUID().uuidString
    self.currentStartedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
    self.currentSegmentSerial += 1
    self.writerSessionStarted = false
    self.resetWatermarkSkipBudget()
    firstWrittenFrameTiming.begin(operation: operation)
    self.recordingAudioActive = recordAudio && audioInput != nil
    self.currentAudioSampleCount = 0
    self.currentAudioAppendFailedCount = 0
    self.currentAudioLastError = nil
    self.currentAudioEnergyProbeCount = 0
    self.currentAudioLowEnergyProbeCount = 0
    self.currentAudioPeak = 0
    // 常规路径已在 writer 对外可见前准备好首份完整水印。没有预览帧或
    // 同步准备瞬时失败时才走后台重试；就绪前不写入无水印视频帧。
    if liveWatermarkEnabled, !watermarkPrepared, let watermarkSourceBuffer {
      prepareInitialWatermarkPlanIfNeeded(from: watermarkSourceBuffer)
    }
  }

  private func prepareInitialWatermarkPlanIfNeeded(from pixelBuffer: CVPixelBuffer) {
    guard !watermarkPreparationPending,
          !currentWatermarkFailed else {
      return
    }
    watermarkPreparationPending = true
    let segmentSerial = currentSegmentSerial
    let orientation = recordingOrientationName
    let trackingNumber = currentTrackingNumber
    liveWatermarkRenderer.prepareAsynchronously(
      to: pixelBuffer,
      orientation: orientation,
      trackingNumber: trackingNumber
    ) { [weak self] result in
      guard let self else { return }
      self.sessionQueue.async {
        guard self.currentSegmentSerial == segmentSerial else {
          return
        }
        self.watermarkPreparationPending = false
        if case .failure(let error) = result {
          if !IosLiveWatermarkHostPolicy.preparationFailureIsFatal(error) {
            return
          }
          self.currentWatermarkFailed = true
          self.currentWatermarkError = String(describing: error)
          self.eventApi.nativeError(
            message: "录像继续保存，但实时水印准备失败",
            completion: { _ in }
          )
        }
      }
    }
  }

  private func clearPreservedWatermarkPreview() {
    guard IosLiveWatermarkHostPolicy.shouldClearPreservedPreview(
      writerActive: writer != nil,
      preservingSplit: preservesWatermarkDuringSplit
    ) else { return }
    preservesWatermarkDuringSplit = false
    currentTrackingNumber = ""
    currentWatermarkFailed = false
    currentWatermarkError = nil
    liveWatermarkRenderer.reset()
    watermarkPreparationPending = false
  }

  private func appendVideo(_ sampleBuffer: CMSampleBuffer, pixelBuffer: CVPixelBuffer) {
    guard let writer, let videoInput, writer.status == .writing else { return }
    let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    if !writerSessionStarted {
      writer.startSession(atSourceTime: timestamp)
      writerSessionStarted = true
    }
    let appended = IosCameraVideoAppendPolicy.appendWhenReady(
      isReady: videoInput.isReadyForMoreMediaData,
      append: { [pixelBufferAdaptor] in
        pixelBufferAdaptor?.append(
          pixelBuffer,
          withPresentationTime: timestamp
        ) == true
      },
      onWritten: { [firstWrittenFrameTiming] in
        firstWrittenFrameTiming.recordWrittenFrameIfNeeded()
      }
    )
    if appended {
      recordVideoFrameAppended()
    } else {
      recordVideoFrameDropped(byWatermark: false)
    }
  }

  private func recordVideoFrameReceived() {
    videoFrameStateLock.lock()
    videoFramesReceived += 1
    videoFrameStateLock.unlock()
  }

  private func recordVideoFrameAppended() {
    videoFrameStateLock.lock()
    videoFramesAppended += 1
    lastAppendedVideoFrameAt = ProcessInfo.processInfo.systemUptime
    videoFrameStateLock.unlock()
  }

  private func recordVideoFrameDropped(byWatermark: Bool) {
    videoFrameStateLock.lock()
    if byWatermark {
      videoFramesSkippedWatermark += 1
    } else {
      videoFramesSkippedWriterNotReady += 1
    }
    videoFrameStateLock.unlock()
  }

  /// 记录一次因水印计划迟到而丟掉的视频帧；返回 true 表示预算用尽，
  /// 调用方必须升级为「无水印继续录」。
  private func watermarkSkipBudgetExhausted() -> Bool {
    videoFrameStateLock.lock()
    defer { videoFrameStateLock.unlock() }
    return watermarkSkipBudget.recordSkippedFrame()
  }

  private func resetWatermarkSkipBudget() {
    videoFrameStateLock.lock()
    watermarkSkipBudget.reset()
    videoFrameStateLock.unlock()
  }

  private func videoFrameDiagnosticsSnapshot() -> (
    received: Int64,
    appended: Int64,
    skippedNotReady: Int64,
    skippedWatermark: Int64,
    lastAppendedAgeMs: Int64?
  ) {
    videoFrameStateLock.lock()
    defer { videoFrameStateLock.unlock() }
    let now = ProcessInfo.processInfo.systemUptime
    return (
      videoFramesReceived,
      videoFramesAppended,
      videoFramesSkippedWriterNotReady,
      videoFramesSkippedWatermark,
      lastAppendedVideoFrameAt.map { Int64(max(0, (now - $0) * 1000)) }
    )
  }

  private func appendAudio(_ sampleBuffer: CMSampleBuffer) {
    guard let writer, let audioInput, writer.status == .writing,
          writerSessionStarted, audioInput.isReadyForMoreMediaData else {
      return
    }
    currentAudioSampleCount += 1
    if currentAudioSampleCount.isMultiple(of: 30),
       let peak = IosAudioSampleEnergyProbe.normalizedPeak(in: sampleBuffer) {
      currentAudioEnergyProbeCount += 1
      currentAudioPeak = max(currentAudioPeak, peak)
      if peak < 0.0005 {
        currentAudioLowEnergyProbeCount += 1
      }
    }
    if !audioInput.append(sampleBuffer) {
      currentAudioAppendFailedCount += 1
      if currentAudioLastError == nil {
        currentAudioLastError =
          writer.error?.localizedDescription ?? "声音样本写入失败"
      }
    }
  }

  private func finishCurrentWriter(
    _ sendEvents: Bool = true,
    preserveWatermarkPreview: Bool = false,
    timeout: TimeInterval = 5,
    completion: @escaping (Result<CameraWatermarkDisposition, Error>) -> Void
  ) {
    guard let writer else {
      completion(.failure(IosCameraWriterFinishPolicy.missingWriterError()))
      return
    }
    setCapabilityRecordingActive(false)
    firstWrittenFrameTiming.cancelIfNeeded()
    let completedPath = currentPath
    let completedStartedAt = currentStartedAtMs
    let completedSegmentId = currentSegmentId
    let completedSegmentSerial = currentSegmentSerial
    // 关闭「添加水印」时片段生来就是最终成片：既不产生待补水印，也不按失败上报。
    let completedWatermarkDisposition: CameraWatermarkDisposition =
      liveWatermarkEnabled && currentWatermarkFailed ? .failedPartial : .completed
    let endedAt = Int64(Date().timeIntervalSince1970 * 1000)
    videoInput?.markAsFinished()
    audioInput?.markAsFinished()
    self.writer = nil
    self.videoInput = nil
    self.audioInput = nil
    self.pixelBufferAdaptor = nil
    self.currentPath = nil
    self.preservesWatermarkDuringSplit = preserveWatermarkPreview
    if !preserveWatermarkPreview {
      self.currentTrackingNumber = ""
      self.currentWatermarkFailed = false
      self.currentWatermarkError = nil
      self.liveWatermarkRenderer.reset()
    }
    self.watermarkPreparationPending = false
    writerSessionStarted = false
    resetWatermarkSkipBudget()
    lastAudioSampleCount = currentAudioSampleCount
    lastAudioAppendFailedCount = currentAudioAppendFailedCount
    lastAudioLastError = currentAudioLastError
    lastAudioEnergyProbeCount = currentAudioEnergyProbeCount
    lastAudioLowEnergyProbeCount = currentAudioLowEnergyProbeCount
    lastAudioPeak = currentAudioPeak
    currentAudioSampleCount = 0
    currentAudioAppendFailedCount = 0
    currentAudioLastError = nil
    currentAudioEnergyProbeCount = 0
    currentAudioLowEnergyProbeCount = 0
    currentAudioPeak = 0
    recordingAudioActive = false

    let finishLock = NSLock()
    var didFinish = false
    let timeoutItem = DispatchWorkItem { [weak self] in
      finishLock.lock()
      guard !didFinish else {
        finishLock.unlock()
        return
      }
      didFinish = true
      finishLock.unlock()
      writer.cancelWriting()
      self?.recordLastSegmentResult(
        serial: completedSegmentSerial,
        writerStatus: "cancelled",
        writerError: "录像写入超时",
        path: nil,
        inspectionError: "录像写入超时"
      )
      if sendEvents, let completedPath {
        self?.eventApi.segmentFailed(
          event: CameraSegmentFailedDto(
            sessionId: self?.sessionId ?? "",
            segmentId: completedSegmentId,
            reason: "录像写入超时"
          ),
          completion: { _ in }
        )
      }
      completion(.failure(IosCameraWriterFinishPolicy.timeoutError()))
    }
    sessionQueue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

    writer.finishWriting { [weak self] in
      finishLock.lock()
      guard !didFinish else {
        finishLock.unlock()
        return
      }
      didFinish = true
      finishLock.unlock()
      timeoutItem.cancel()
      let writerStatus = writer.status
      let writerError = writer.error?.localizedDescription
      let finishResult = IosCameraWriterFinishPolicy.result(
        status: writerStatus,
        writerError: writerError
      )
      self?.recordLastSegmentResult(
        serial: completedSegmentSerial,
        writerStatus: Self.writerStatusName(writerStatus),
        writerError: writerError,
        path: writerStatus == .completed ? completedPath : nil,
        inspectionError: writerStatus == .completed
          ? nil
          : writerError ?? "录像文件写入失败"
      )
      if sendEvents {
        guard let self else {
          completion(finishResult.map { completedWatermarkDisposition })
          return
        }
        if writerStatus == .completed, let completedPath, !completedSegmentId.isEmpty {
          self.eventApi.segmentCompleted(
            event: CameraSegmentCompletedDto(
              sessionId: self.sessionId,
              segmentId: completedSegmentId,
              path: completedPath,
              startedAtMs: completedStartedAt,
              endedAtMs: endedAt
            ),
            completion: { _ in }
          )
        } else if let completedPath {
          self.eventApi.segmentFailed(
            event: CameraSegmentFailedDto(
              sessionId: self.sessionId,
              segmentId: completedSegmentId,
              reason: writer.error?.localizedDescription ?? "录像文件写入失败"
            ),
            completion: { _ in }
          )
        }
      }
      completion(finishResult.map { completedWatermarkDisposition })
    }
  }

  private static func writerStatusName(_ status: AVAssetWriter.Status) -> String {
    switch status {
    case .unknown:
      return "unknown"
    case .writing:
      return "writing"
    case .completed:
      return "completed"
    case .failed:
      return "failed"
    case .cancelled:
      return "cancelled"
    @unknown default:
      return "unknown"
    }
  }

  private func recordLastSegmentResult(
    serial: Int64,
    writerStatus: String,
    writerError: String?,
    path: String?,
    inspectionError: String?
  ) {
    let hasCompletedFile = path?.isEmpty == false
    guard lastSegmentDiagnostics.recordWriterResult(
      serial: serial,
      writerStatus: writerStatus,
      writerError: writerError,
      hasCompletedFile: hasCompletedFile,
      inspectionError: inspectionError
    ), let path else { return }

    // 音轨检查只用于诊断。同步读取 AVURLAsset tracks 会解析刚写完的 MP4，
    // 不能阻塞 split completion 和下一段 writer 的启动。
    inspectLastSegmentAudioTrack(serial: serial, path: path)
  }

  private func inspectLastSegmentAudioTrack(serial: Int64, path: String) {
    let url = URL(fileURLWithPath: path)
    let asset = AVURLAsset(url: url)
    asset.loadTracks(withMediaType: .audio) { [weak self] tracks, error in
      guard let self else { return }
      if let error {
        self.lastSegmentDiagnostics.recordTrackResult(
          serial: serial,
          trackCount: nil,
          inspectionError: error.localizedDescription
        )
        return
      }
      self.lastSegmentDiagnostics.recordTrackResult(
        serial: serial,
        trackCount: tracks.map { Int64($0.count) },
        inspectionError: tracks == nil ? "无法读取录像声音轨道" : nil
      )
    }
  }

  private var isDisposed: Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return disposed
  }

  private func markDisposed() {
    stateLock.lock()
    disposed = true
    stateLock.unlock()
  }

  private func markNotDisposed() {
    stateLock.lock()
    disposed = false
    stateLock.unlock()
    recordingLifecycle.resetAfterDispose()
  }

  private var currentTextureId: Int64 {
    stateLock.lock()
    defer { stateLock.unlock() }
    return textureId
  }

  private func updateTextureId(_ newValue: Int64) {
    stateLock.lock()
    textureId = newValue
    stateLock.unlock()
  }

  // MARK: - Helpers

  private func requestVideoAndAudioPermissions(
    recordAudio: Bool,
    completion: @escaping (Bool) -> Void
  ) {
    AVCaptureDevice.requestAccess(for: .video) { videoGranted in
      guard videoGranted else {
        completion(false)
        return
      }
      guard recordAudio else {
        completion(true)
        return
      }
      AVCaptureDevice.requestAccess(for: .audio) { audioGranted in
        completion(audioGranted)
      }
    }
  }

  private func backCameraLenses() -> [CameraLensDto] {
    Self.backDevices.map { device in
      CameraLensDto(
        cameraId: device.uniqueID,
        focalLength: 0,
        zoomRatio: Self.zoomRatio(for: device),
        isMain: device.deviceType == .builtInWideAngleCamera
      )
    }
  }

  private func metadataTypeName(_ type: AVMetadataObject.ObjectType) -> String {
    switch type {
    case .ean13: return "ean13"
    case .ean8: return "ean8"
    case .code128: return "code128"
    case .code39: return "code39"
    case .code93: return "code93"
    case .codabar: return "codabar"
    case .qr: return "qr"
    case .dataMatrix: return "dataMatrix"
    case .pdf417: return "pdf417"
    case .aztec: return "aztec"
    case .upce: return "upce"
    default: return type.rawValue
    }
  }

  private static let supportedMetadataTypes: [AVMetadataObject.ObjectType] = [
    .ean13,
    .ean8,
    .code128,
    .code39,
    .code93,
    .codabar,
    .qr,
    .dataMatrix,
    .pdf417,
    .aztec,
    .upce,
  ]

  // iOS 15.8.8 的 Vision Data Matrix 检测器会触发进程级断言，Swift 无法捕获。
  // 仅限制 Vision 兜底，AVFoundation 主路径仍可识别 Data Matrix。
  static func makeVisionBarcodeRequest(
    systemMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
  ) -> VNDetectBarcodesRequest {
    let request = VNDetectBarcodesRequest()
    request.symbologies = systemMajorVersion == 15
      ? visionSymbologies.filter { $0 != .dataMatrix }
      : visionSymbologies
    return request
  }

  private static let visionSymbologies: [VNBarcodeSymbology] = [
    .ean13,
    .ean8,
    .code128,
    .code39,
    .code93,
    .codabar,
    .qr,
    .dataMatrix,
    .pdf417,
    .aztec,
    .upce,
  ]

  private static let backDevices: [AVCaptureDevice] = {
    AVCaptureDevice.DiscoverySession(
      deviceTypes: [
        .builtInWideAngleCamera,
        .builtInUltraWideCamera,
        .builtInTelephotoCamera,
      ],
      mediaType: .video,
      position: .back
    ).devices
  }()

  private static let frontDevices: [AVCaptureDevice] = {
    AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInWideAngleCamera],
      mediaType: .video,
      position: .front
    ).devices
  }()

  private static var hasBackCamera: Bool { !backDevices.isEmpty }
  private static var hasFrontCamera: Bool { !frontDevices.isEmpty }

  private static func defaultVideoDevice(
    position: AVCaptureDevice.Position
  ) -> AVCaptureDevice? {
    if position == .front {
      return frontDevices.first
    }
    // 显式优先主摄（广角）：DiscoverySession 的设备顺序没有文档保证，
    // 若把超广角排到首位，初始化或翻转回后置会落在 0.5x，导致条码过小扫不上。
    return backDevices.first(where: {
      $0.deviceType == .builtInWideAngleCamera
    }) ?? backDevices.first
  }

  private static func zoomRatio(for device: AVCaptureDevice) -> Double {
    switch device.deviceType {
    case .builtInUltraWideCamera: return 0.5
    case .builtInTelephotoCamera: return 2.0
    default: return 1.0
    }
  }

}
