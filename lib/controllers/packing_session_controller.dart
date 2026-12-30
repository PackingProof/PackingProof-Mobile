// ignore_for_file: annotate_overrides

import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../app/app_build_config.dart';
import '../models/barcode_marker.dart';
import '../models/app_settings.dart';
import '../models/backup_retention_policy.dart';
import '../models/lan_backup.dart';
import '../models/recording_session.dart';
import '../models/order_info.dart';
import '../models/recording_operation_mode.dart';
import '../models/recording_spec.dart';
import '../models/recording_video_codec.dart';
import '../models/recording_orientation.dart';
import '../models/speech_prompt.dart';
import '../models/storage_notice.dart';
import '../models/courier_rules.dart';
import '../models/work_mode.dart';
import '../platform/contracts/media_platform.dart';
import '../platform/platform_capabilities.dart';
import '../platform/platform_container.dart';
import '../services/barcode_candidate_policy.dart';
import '../services/barcode_stability_tracker.dart';
import '../services/barcode_work_mode_policy.dart';
import '../services/record_then_scan_policy.dart';
import '../services/camera_diagnostics_service.dart';
import '../services/camera_capability_policy.dart';
import '../services/continuous_camera_service.dart';
import '../services/diagnostics_log_service.dart';
import '../services/initial_recording_prompt_policy.dart';
import '../services/lan_backup_service.dart';
import '../services/max_volume_service.dart';
import '../services/microphone_busy_policy.dart';
import '../services/order_info_receiver_service.dart';
import '../services/rejected_barcode_policy.dart';
import '../services/remote_video_clip_service.dart';
import '../services/repeat_log_gate.dart';
import '../services/nv21_center_crop.dart';
import '../services/recording_timeline.dart';
import '../services/recording_database.dart';
import '../services/session_repository.dart';
import '../services/speech_prompt_service.dart';
import '../services/jd_barcode_policy.dart';
import '../services/video_watermark_service.dart';

part 'packing_session_app_support.dart';
part 'packing_session_backup_coordinator.dart';
part 'packing_session_barcode_coordinator.dart';
part 'packing_session_camera_coordinator.dart';
part 'packing_session_order_coordinator.dart';
part 'packing_session_pairing_coordinator.dart';
part 'packing_session_settings_coordinator.dart';
part 'packing_session_storage_coordinator.dart';
part 'packing_session_watermark_coordinator.dart';
part 'packing_session_watermark_helpers.dart';

enum BarcodeCapturePurpose { stopBarcode, history }

enum PackingSessionPhase {
  initializing,
  ready,
  waitingForBarcode,
  starting,
  recording,
  saving,
  error,
}

class PackingSessionController extends ChangeNotifier
    with
        _PackingSessionAppSupport,
        _PackingSessionBackupCoordinator,
        _PackingSessionStorageCoordinator,
        _PackingSessionWatermarkCoordinator,
        _PackingSessionBarcodeCoordinator,
        _PackingSessionOrderCoordinator,
        _PackingSessionPairingCoordinator,
        _PackingSessionSettingsCoordinator,
        _PackingSessionCameraCoordinator {
  PackingSessionController({
    SessionRepository? repository,
    SpeechPromptSink? speechService,
    MaxVolumeSink? maxVolumeService,
    LanBackupSink? lanBackupService,
    VideoWatermarkSink? videoWatermarkService,
    OrderInfoReceiverSink? orderInfoReceiver,
    SystemMediaPresenter? systemMediaPresenter,
    DiagnosticsLogService? runtimeLog,
    CameraDiagnosticsService? cameraDiagnostics,
    PlatformCapabilities? capabilities,
    ContinuousCameraService? cameraService,
    ContinuousCameraService Function()? cameraServiceFactory,
    Future<PackageInfo> Function()? packageInfoLoader,
    // Named parameters cannot use a private initializing formal.
    // ignore: prefer_initializing_formals
    AppBuildConfig buildConfig = AppBuildConfig.environment,
  }) : _repository =
           repository ??
           SessionRepository(
             availableRecordingStorageBytes: AppContainer.forCurrentPlatform()
                 .backup
                 .availableRecordingStorageBytes,
           ),
       _speechService = speechService ?? SpeechPromptService(),
       _maxVolumeService = maxVolumeService ?? MaxVolumeService(),
       _videoWatermarkService =
           videoWatermarkService ?? VideoWatermarkService(),
       _orderInfoReceiver = orderInfoReceiver ?? OrderInfoReceiverService(),
       _systemMediaPresenter =
           systemMediaPresenter ??
           AppContainer.forCurrentPlatform().systemMediaPresenter,
       _capabilities =
           capabilities ?? AppContainer.forCurrentPlatform().capabilities,
       _nativeCamera = cameraService,
       _cameraServiceFactory =
           cameraServiceFactory ?? ContinuousCameraService.new,
       _packageInfoLoader = packageInfoLoader ?? PackageInfo.fromPlatform,
       // ignore: prefer_initializing_formals
       _buildConfig = buildConfig,
       _barcodeScanner = BarcodeScanner(
         formats: const <BarcodeFormat>[BarcodeFormat.all],
       ) {
    _runtimeLog =
        runtimeLog ??
        DiagnosticsLogService(runtimeMetadataLoader: _loadRuntimeMetadata);
    _cameraDiagnostics = cameraDiagnostics ?? CameraDiagnosticsService();
    _lanBackupService =
        lanBackupService ??
        LanBackupService(
          platform: AppContainer.forCurrentPlatform().backup,
          logEvent: (String kind, Map<String, Object?> extra) =>
              _runtimeLog.log(kind: kind, extra: extra),
        );
  }

  static const Duration analysisInterval = Duration(milliseconds: 200);
  static const Duration transitionSettleDelay = Duration(milliseconds: 120);
  static const Duration _previewTransitionQuietPeriod = Duration(
    milliseconds: 350,
  );
  static const Duration initialModeAnnouncementDelay = Duration(
    milliseconds: 250,
  );
  static const Duration _shutdownOperationTimeout = Duration(milliseconds: 400);
  static const int recordingFps = 30;

  @override
  Duration get _analysisInterval => analysisInterval;

  @override
  final SessionRepository _repository;
  @override
  final SpeechPromptSink _speechService;
  final MaxVolumeSink _maxVolumeService;
  @override
  late final LanBackupSink _lanBackupService;
  @override
  final VideoWatermarkSink _videoWatermarkService;
  final PlatformCapabilities _capabilities;
  @override
  final OrderInfoReceiverSink _orderInfoReceiver;
  @override
  final SystemMediaPresenter _systemMediaPresenter;
  @override
  final BarcodeScanner _barcodeScanner;
  final Future<PackageInfo> Function() _packageInfoLoader;
  final AppBuildConfig _buildConfig;
  @override
  final RecordingTimeline _timeline = RecordingTimeline();
  final InitialRecordingPromptPolicy _initialPromptPolicy =
      InitialRecordingPromptPolicy();
  @override
  late final CameraDiagnosticsService _cameraDiagnostics;
  @override
  late final DiagnosticsLogService _runtimeLog;
  Future<Map<String, Object?>>? _runtimeMetadataFuture;
  Future<void> _previewStateTail = Future<void>.value();
  Future<void>? _previewTransitionDrain;
  int _previewTransitionRevision = 0;
  bool _previewPauseRequested = false;
  int _pendingPreviewTransitions = 0;
  final Set<Future<void>> _backgroundTasks = <Future<void>>{};
  Future<void>? _shutdownFuture;
  bool _shutdownAbandonedStop = false;
  PlatformCapabilities get capabilities => _capabilities;

  @override
  CameraController? _cameraController;
  @override
  ContinuousCameraService? _nativeCamera;
  @override
  final ContinuousCameraService Function() _cameraServiceFactory;
  @override
  ContinuousCameraInitialization? _nativeInitialization;
  @override
  PackingSessionPhase _phase = PackingSessionPhase.initializing;
  // 条码候选和相机状态会频繁通知首页；仅在内容变化时复制不可变快照，
  // 避免每次通知都为两个离屏录像页重新分配集合。
  List<RecordingSession> _sessionItems = <RecordingSession>[];
  List<RecordingSession> _sessionSnapshot = const <RecordingSession>[];
  LocalRecordingStatistics _localRecordingStatistics =
      const LocalRecordingStatistics();
  Timer? _elapsedTimer;
  Timer? _feedbackTimer;
  Timer? _rejectedBarcodeTimer;
  Timer? _initialPromptTimer;
  Duration _elapsed = Duration.zero;
  final ValueNotifier<Duration> _elapsedListenable = ValueNotifier<Duration>(
    Duration.zero,
  );
  BarcodeMarker? _lastMarker;
  @override
  UnbackedRetentionPolicy _unbackedRetention = UnbackedRetentionPolicy.days30;
  @override
  BackedRetentionPolicy _backedRetention = BackedRetentionPolicy.days7;
  @override
  UnbackedRetentionPolicy _returnUnbackedRetention =
      UnbackedRetentionPolicy.days3;
  @override
  BackedRetentionPolicy _returnBackedRetention = BackedRetentionPolicy.days1;
  @override
  bool _appIsActive = true;
  bool _workStoppedByInactive = false;
  bool _stoppingForLifecycle = false;
  bool _backgroundSaveFailed = false;
  Future<void>? _lifecycleDisposal;
  bool _previewActive = false;
  bool _wakelockApplied = false;
  @override
  String? _errorMessage;
  Completer<void>? _postRollPending;
  bool _stopAnnounced = false;
  @override
  String? _cameraNotice;
  bool _cameraNoticeWarning = false;
  String? _rejectedBarcodeMessage;
  @override
  bool _disposed = false;
  bool _backupListenerAttached = false;
  bool _backgroundServicesInitialized = false;
  String? _recordingId;
  String? _activeSegmentId;
  int _segmentIndex = 1;
  bool _torchEnabled = false;
  bool _workActive = false;
  bool _workStarting = false;
  Set<int> _hiddenRemoteRecordingIdItems = <int>{};
  Set<int> _hiddenRemoteRecordingIdSnapshot = const <int>{};

  @override
  List<RecordingSession> get _sessions => _sessionItems;

  @override
  set _sessions(List<RecordingSession> value) {
    _sessionItems = value;
    _sessionSnapshot = List<RecordingSession>.unmodifiable(value);
  }

  Set<int> get _hiddenRemoteRecordingIds => _hiddenRemoteRecordingIdItems;

  @override
  set _hiddenRemoteRecordingIds(Set<int> value) {
    _hiddenRemoteRecordingIdItems = value;
    _hiddenRemoteRecordingIdSnapshot = Set<int>.unmodifiable(value);
  }

  LanBackupSnapshot get backupSnapshot => _lanBackupService.snapshot;
  bool get flashAvailable => _supportsNativeCamera
      ? _nativeInitialization?.flashAvailable == true
      : _cameraController?.value.isInitialized == true;
  bool get torchEnabled => _torchEnabled;
  bool get cameraSwitchAvailable =>
      _supportsNativeCamera &&
      _nativeInitialization?.canSwitchCamera == true &&
      !_pairingScanActive &&
      !capturingBarcode;
  List<NativeCameraLens> get backCameraLenses => _backCameraLenses;
  bool get multiBackCameraAvailable => _backCameraLenses.length >= 2;
  @override
  bool get _supportsNativeCamera =>
      _capabilities.supports(PlatformCapability.continuousCameraRecording);
  @override
  bool get _supportsCameraCapabilityNegotiation =>
      _capabilities.supports(PlatformCapability.cameraCapabilityNegotiation);
  String? get activeCameraId => _nativeInitialization?.cameraId;
  bool get frontCameraActive =>
      _supportsNativeCamera && _nativeInitialization?.isFrontCamera == true;
  String? get errorMessage => _errorMessage;

  /// 探测完成后的一次性能力说明（取走即消费）。
  String? takeCapabilityNoticeForDisplay() {
    final String? message = _capabilityNoticeMessage;
    _capabilityNoticeMessage = null;
    return message;
  }

  String? get scanWarningMessage =>
      _storageWarningMessage ?? _scanWarningMessage;
  @override
  int get activePostRollSeconds => _postRollPending == null ? 0 : _postRollSeconds;
  String? get cameraNotice => _cameraNotice;
  bool get cameraNoticeWarning => _cameraNoticeWarning;
  String? get rejectedBarcodeMessage => _rejectedBarcodeMessage;
  int get storageNoticeRevision => _storageNoticeRevision;
  @override
  bool get isRecording => _phase == PackingSessionPhase.recording;
  @override
  bool get isWorking => _workActive;
  RecordingOperationMode get operationMode => _operationMode;
  Set<int> get hiddenRemoteRecordingIds => _hiddenRemoteRecordingIdSnapshot;
  @override
  bool get isBusy =>
      _workStarting ||
      _phase == PackingSessionPhase.initializing ||
      _phase == PackingSessionPhase.starting ||
      _phase == PackingSessionPhase.saving;
  @override
  bool get isCameraReady =>
      (_supportsNativeCamera
          ? _nativeInitialization != null
          : _cameraController?.value.isInitialized == true) &&
      _phase != PackingSessionPhase.error;

  @override
  Future<void> _initializeBackgroundServices(AppSettings settings) async {
    if (_disposed || _backgroundServicesInitialized) return;
    try {
      await _logAppUpgradeIfNeeded(settings);
    } on Object {
      // Runtime metadata is diagnostic and must not delay camera availability.
    }
    await _resumePendingWatermarks();
    await _initializeGalleryAutoBackup(settings);
    if (_capabilities.supports(PlatformCapability.lanBackup)) {
      if (!_backupListenerAttached) {
        _lanBackupService.addListener(_handleBackupChanged);
        _backupListenerAttached = true;
      }
      if (!await _initializeBackupService(settings)) return;
      try {
        await _drainCleanupEvents();
      } on Object {
        // Local history remains available even when optional cleanup cannot run.
      }
      if (_lanBackupService.snapshot.autoEnabled) {
        _scheduleAutomaticBackupBootstrap('app_start');
      } else {
        _runInBackground(_registerRepositorySessionsForRetention());
      }
    }
    if (_capabilities.supports(PlatformCapability.orderInfoReceiver)) {
      await _initializeOrderReceiverBinding();
    }
    _backgroundServicesInitialized = true;
    if (!_disposed) notifyListeners();
  }

  Future<void> toggleTorch() async {
    if (!flashAvailable || isBusy) return;
    final bool enabled = !_torchEnabled;
    try {
      if (_supportsNativeCamera) {
        final bool ok = await _nativeCamera!.setTorchEnabled(enabled);
        if (enabled && !ok) {
          // 硬件拒绝点亮：_torchEnabled 本来就是 false，提示后保持关闭。
          _showCameraNotice('闪光灯暂时不可用');
          if (!_disposed) notifyListeners();
          return;
        }
      } else {
        await _cameraController!.setFlashMode(
          enabled ? FlashMode.torch : FlashMode.off,
        );
      }
      // 原生关闭接口返回 false 是正常状态，成功后一律以请求值更新 UI。
      _torchEnabled = enabled;
      notifyListeners();
    } on Object {
      _torchEnabled = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> switchCamera() async {
    if (!cameraSwitchAvailable || isBusy || isWorking) return;
    final Stopwatch stopwatch = Stopwatch()..start();
    bool usedFallback = false;
    try {
      if (_torchEnabled) {
        await _nativeCamera!.setTorchEnabled(false);
        _torchEnabled = false;
      }
      _errorMessage = null;
      _setPhase(PackingSessionPhase.initializing);
      _nativeInitialization = await _nativeCamera!.switchCamera();
      await _refreshBackCameraLenses();
      await _resolveCameraCapability();
      if (_phase == PackingSessionPhase.error) return;
      _setPhase(PackingSessionPhase.ready);
      unawaited(_captureCameraDiagnosticsSnapshot('switch_camera'));
    } on Object {
      usedFallback = true;
      await _disposeCamera();
      await initialize();
      if (!_disposed) {
        _errorMessage = '摄像头切换失败，已恢复后置摄像头';
        notifyListeners();
      }
    } finally {
      stopwatch.stop();
      unawaited(
        _runtimeLog.log(
          kind: 'camera_switch_timing',
          extra: <String, Object?>{
            'target': 'oppositeFacing',
            'cameraId': activeCameraId,
            'durationMs': stopwatch.elapsedMilliseconds,
            'usedFallback': usedFallback,
            'ready': isCameraReady,
          },
        ),
      );
    }
  }

  Future<void> switchToCamera(String cameraId) async {
    final ContinuousCameraService? nativeCamera = _nativeCamera;
    if (nativeCamera == null ||
        isBusy ||
        isWorking ||
        !_backCameraLenses.any(
          (NativeCameraLens lens) => lens.cameraId == cameraId,
        )) {
      return;
    }
    final NativeCameraLens selectedLens = _backCameraLenses.firstWhere(
      (NativeCameraLens lens) => lens.cameraId == cameraId,
    );
    final Stopwatch stopwatch = Stopwatch()..start();
    bool usedFallback = false;
    try {
      if (_torchEnabled) {
        await nativeCamera.setTorchEnabled(false);
        _torchEnabled = false;
      }
      _errorMessage = null;
      _setPhase(PackingSessionPhase.initializing);
      _nativeInitialization = await nativeCamera.switchToCamera(cameraId);
      await _refreshBackCameraLenses();
      await _resolveCameraCapability();
      if (_phase == PackingSessionPhase.error) return;
      _setPhase(PackingSessionPhase.ready);
      if (selectedLens.zoomRatio < 1.0) {
        _showCameraNoticeWarning('超广角受硬件限制，扫码识别质量与速度不如主摄');
      }
      unawaited(_captureCameraDiagnosticsSnapshot('switch_lens'));
    } on Object {
      usedFallback = true;
      await _disposeCamera();
      await initialize();
      if (!_disposed) {
        _errorMessage = '摄像头切换失败，已恢复默认后置摄像头';
        notifyListeners();
      }
    } finally {
      stopwatch.stop();
      unawaited(
        _runtimeLog.log(
          kind: 'camera_switch_timing',
          extra: <String, Object?>{
            'target': 'cameraId',
            'requestedCameraId': cameraId,
            'cameraId': activeCameraId,
            'durationMs': stopwatch.elapsedMilliseconds,
            'usedFallback': usedFallback,
            'ready': isCameraReady,
          },
        ),
      );
    }
  }

  @override
  Future<void> startWork({bool startRecordingImmediately = false}) async {
    final int generation = _operationGeneration + 1;
    final CameraController? camera = _cameraController;
    final bool cameraUnavailable = _supportsNativeCamera
        ? _nativeInitialization == null
        : camera == null || !camera.value.isInitialized;
    final bool alreadyStarting = _workStarting;
    if (_disposed ||
        !_appIsActive ||
        cameraUnavailable ||
        alreadyStarting ||
        isBusy ||
        isWorking) {
      unawaited(
        _runtimeLog.log(
          kind: 'start_work_skipped',
          extra: <String, Object?>{
            'generation': generation,
            'cameraUnavailable': cameraUnavailable,
            'alreadyStarting': alreadyStarting,
            'isBusy': isBusy,
            'isWorking': isWorking,
            'phase': _phase.name,
            'nativeInitialized': _nativeInitialization != null,
          },
        ),
      );
      return;
    }
    _operationGeneration = generation;
    bool cancelled() =>
        _disposed || !_appIsActive || generation != _operationGeneration;
    _workStarting = true;
    _setPhase(PackingSessionPhase.starting);
    final _PackingOperationTiming timing = _PackingOperationTiming();
    String timingOutcome = 'error';
    try {
      await _repository.pauseSharedFileMigration();
      if (cancelled()) return;
      unawaited(
        _runtimeLog.log(
          kind: 'start_work',
          extra: <String, Object?>{
            'recordAudio': _recordAudioEnabled,
            'recordingSpec': _recordingSpec.storageValue,
            'videoCodec': _preferredVideoCodec.storageValue,
            'capabilityPreference': _capabilityPreference.storageValue,
            'capabilityMode': _capabilityMode.wireValue,
          },
        ),
      );
      _queuedStorageNoticePriority = -1;
      _reclaimedCount = 0;
      _reclaimedBytes = 0;
      _storageWarningMessage = null;
      final StorageSpaceResult storage = await timing.measure(
        'storageReclaim',
        _reclaimStorage,
      );
      if (cancelled()) return;
      if (storage.insufficient) {
        timingOutcome = 'insufficient_storage';
        if (_storagePressurePolicy == StoragePressurePolicy.preserveFootage) {
          _errorMessage = BackupStoragePolicy.preserveFootageInsufficientNotice;
        } else {
          _errorMessage = storage.insufficientMessage;
        }
        if (_reclaimedCount > 0) {
          _errorMessage = '$_reclaimSummary。$_errorMessage';
        }
        _setPhase(PackingSessionPhase.ready);
        await _resumeSharedFileMigrationIfIdle();
        return;
      }

      await timing.measure('maxVolumeBegin', _beginMaxVolumeIfNeeded);
      await timing.measure('maxVolumeBoost', _boostMaxVolumeIfNeeded);
      if (cancelled()) return;

      _errorMessage = null;
      _lastMarker = null;
      _candidateCode = '';
      _timeline.reset();
      _activeOrderInfo = null;
      _lastAnnouncedOrderSignature = '';
      _stabilityTracker.reset();
      _speechService.resetIncidents();
      if (_speechService case final SpeechPromptService speech) {
        await timing.measure(
          'fixedSpeechPrewarm',
          speech.prepareDuplicateOrderWarning,
        );
      }
      _beginInitialPromptFlow();

      await timing.measure('wakelock', _syncWakelock);
      await timing.measure('preview', () => setPreviewActive(true));
      await timing.measure('workScan', () => _syncWorkScanForCamera());
      if (cancelled()) return;
      unawaited(_captureCameraDiagnosticsSnapshot('start_work'));
      _workActive = true;
      _startStorageMonitor();
      await timing.measure(
        'orderReceiver',
        () => _syncReceiverKeepAlive(false),
      );
      if (cancelled()) return;
      if (startRecordingImmediately) {
        await timing.measure('recording', _startImmediateRecording);
        if (cancelled()) return;
      } else {
        _setElapsed(Duration.zero);
        _setPhase(PackingSessionPhase.waitingForBarcode);
      }
      timingOutcome = 'success';
      unawaited(
        _runtimeLog.log(
          kind: 'start_work_done',
          extra: <String, Object?>{'generation': generation},
        ),
      );
      _scheduleInitialModeAnnouncement();
    } on CameraException catch (error) {
      timingOutcome = 'camera_error';
      unawaited(
        _runtimeLog.log(
          kind: 'start_work_error',
          extra: <String, Object?>{
            'generation': generation,
            'type': 'camera',
            'error': '$error',
          },
        ),
      );
      await _disableWorkScan();
      _cancelInitialPromptFlow();
      _workActive = false;
      _stopStorageMonitor();
      _activeOrderInfo = null;
      _timeline.reset();
      await _syncWakelock();
      await _endMaxVolumeSession();
      _setCameraError(error);
      await _resumeSharedFileMigrationIfIdle();
    } on Object catch (error) {
      timingOutcome = 'error';
      unawaited(
        _runtimeLog.log(
          kind: 'start_work_error',
          extra: <String, Object?>{
            'generation': generation,
            'type': 'unknown',
            'error': '$error',
          },
        ),
      );
      await _disableWorkScan();
      _cancelInitialPromptFlow();
      _workActive = false;
      _stopStorageMonitor();
      _activeOrderInfo = null;
      _timeline.reset();
      await _syncWakelock();
      await _endMaxVolumeSession();
      _errorMessage = '无法开始录制，请重新检查摄像头\n$error';
      _setPhase(PackingSessionPhase.error);
      _speakErrorMessage(error.toString());
      await _resumeSharedFileMigrationIfIdle();
    } finally {
      if (cancelled() && !isWorking && !_disposed) {
        _cancelInitialPromptFlow();
        await _endMaxVolumeSession();
        await _resumeSharedFileMigrationIfIdle();
        if (_phase == PackingSessionPhase.starting && isCameraReady) {
          _setPhase(PackingSessionPhase.ready);
        }
      }
      _workStarting = false;
      if (!_disposed) notifyListeners();
      unawaited(
        _runtimeLog.log(
          kind: 'start_work_stage_timing',
          extra: timing.finish(outcome: timingOutcome),
        ),
      );
    }
  }

  /// 开始录制按钮与 START 指令共用的入口：立即开录，不再等待面单。
  Future<void> startRecording() async {
    if (isRecording || isBusy) return;
    if (!isWorking) {
      await startWork(startRecordingImmediately: true);
    } else {
      final generation = _operationGeneration;
      try {
        await _startImmediateRecording();
      } on Object catch (error) {
        // broad-catch: START inside an existing session must remain retryable.
        if (!_disposed && generation == _operationGeneration) {
          _recoverStartFailure(error, '');
        }
      }
    }
  }

  Future<void> _startImmediateRecording() async {
    await _startRecording('');
    if (isRecording) _beepForScanAction('start');
  }

  // 收尾、再次点击和实际保存可能依次进入，整段录像只在首次触发时播报。
  void _announceStopTriggered() {
    if (_stopAnnounced || _storageStopRequested || _disposed) return;
    _stopAnnounced = true;
    _speechService.resetIncidents();
    _speechService.enqueue(SpeechPrompt.recordingStopped);
  }

  @override
  Future<void> _stopAfterPostRoll() async {
    if (isWorking && await _waitForPostRoll()) {
      await stopWork();
    }
  }

  Future<void> stopWorkManually() async {
    if (_disposed || !isWorking || isBusy) return;
    if (_postRollPending != null) {
      // 收尾期间再次点击直接停录，不启动第二轮倒计时。
      await stopWork();
      return;
    }
    await _stopAfterPostRoll();
  }

  Completer<void>? _nativeOpening;
  Future<RecordingSession?>? _stoppingWork;

  @override
  Future<RecordingSession?> stopWork() {
    // hidden、paused、手动结束和关闭控制器可能在原生停录返回前相继到达。
    final running = _stoppingWork;
    if (running != null) return running;
    final completion = Completer<RecordingSession?>();
    _stoppingWork = completion.future;
    completion.complete(_stopWork().whenComplete(() => _stoppingWork = null));
    return completion.future;
  }

  Future<RecordingSession?> _stopWork() async {
    _cancelPostRoll();
    final int generation = ++_operationGeneration;
    if (!isWorking) {
      unawaited(
        _runtimeLog.log(
          kind: 'stop_work_skipped',
          extra: <String, Object?>{
            'generation': generation,
            'reason': 'not_working',
          },
        ),
      );
      await _resumeSharedFileMigrationIfIdle();
      return null;
    }
    // 原生已受理开录但尚未给出起点时，等本次交接完成后再走唯一的停录路径。
    final opening = _nativeOpening;
    if (opening != null) await opening.future;
    final bool silentStorageStop = _storageStopRequested;
    final String stoppedCode = _timeline.currentCode;
    final CameraController? camera = _cameraController;
    final DateTime? startedAt = _timeline.recordingStartedAt;
    final bool recordingUnavailable = _supportsNativeCamera
        ? _nativeCamera == null
        : camera == null || !camera.value.isRecordingVideo;
    if (startedAt == null) {
      unawaited(
        _runtimeLog.log(
          kind: 'stop_work_skipped',
          extra: <String, Object?>{
            'generation': generation,
            'reason': 'no_recording',
          },
        ),
      );
      _cancelInitialPromptFlow();
      await _disableWorkScan();
      _workActive = false;
      _stopStorageMonitor();
      _candidateCode = '';
      _setActiveOrderInfo(null, announce: false);
      _stabilityTracker.reset();
      await _syncWakelock();
      await _endMaxVolumeSession();
      _setPhase(PackingSessionPhase.ready);
      await _releaseStorageNoticeAfterWork();
      await _resumeSharedFileMigrationIfIdle();
      return null;
    }
    if (recordingUnavailable) {
      unawaited(
        _runtimeLog.log(
          kind: 'stop_work_skipped',
          extra: <String, Object?>{
            'generation': generation,
            'reason': 'recording_unavailable',
          },
        ),
      );
      return null;
    }
    _cancelInitialPromptFlow();
    _announceStopTriggered();
    _setPhase(PackingSessionPhase.saving);
    await _disableWorkScan();
    // 切到后台后可能不再绘制下一帧。
    if (_appIsActive && !_disposed) await WidgetsBinding.instance.endOfFrame;

    try {
      final List<RecordingSession> savedSessions = _supportsNativeCamera
          ? await _finishNativeRecording()
          : await _finishRecording();
      unawaited(_captureCameraDiagnosticsSnapshot('stop_work'));
      _candidateCode = '';
      _stabilityTracker.reset();
      // 待机扫码恢复时，留在画面中的上一单仍须先离场。
      _stabilityTracker.lockConfirmed(stoppedCode);
      _workActive = false;
      _stopStorageMonitor();
      await _syncWakelock();
      await _endMaxVolumeSession();
      await Future<void>.delayed(transitionSettleDelay);
      _setPhase(PackingSessionPhase.ready);
      if (silentStorageStop) await _speechService.clear();
      unawaited(
        _runtimeLog.log(
          kind: 'stop_work_done',
          extra: <String, Object?>{
            'generation': generation,
            'savedCount': savedSessions.length,
          },
        ),
      );
      _setActiveOrderInfo(null, announce: false);
      await _releaseStorageNoticeAfterWork();
      await _resumeSharedFileMigrationIfIdle();
      return savedSessions.isEmpty ? null : savedSessions.last;
    } on Object catch (error) {
      unawaited(
        _runtimeLog.log(
          kind: 'stop_work_error',
          extra: <String, Object?>{
            'generation': generation,
            'error': '$error',
            if (_stoppingForLifecycle) 'reason': 'app_inactive',
          },
        ),
      );
      _timeline.reset();
      _workActive = false;
      _stopStorageMonitor();
      await _syncWakelock();
      await _endMaxVolumeSession();
      if (_stoppingForLifecycle) {
        _backgroundSaveFailed = true;
        _errorMessage = '后台录像保存失败，请保留应用并检查录像记录';
        if (_appIsActive && !_disposed && isCameraReady) {
          _setPhase(PackingSessionPhase.ready);
          await _releaseStorageNoticeAfterWork();
          _showBackgroundSaveFailure();
        } else {
          _setPhase(PackingSessionPhase.error);
        }
      } else {
        _errorMessage = '录像保存失败，请保留应用并重试\n$error';
        _setPhase(PackingSessionPhase.error);
        if (!silentStorageStop) {
          _speakErrorMessage(error.toString());
        }
      }
      await _resumeSharedFileMigrationIfIdle();
      return null;
    }
  }

  @override
  Future<void> _resumeSharedFileMigrationIfIdle() async {
    if (_disposed || isWorking) return;
    try {
      await _repository.resumeSharedFileMigration();
    } on Object catch (error, stackTrace) {
      developer.log(
        'PackingSessionController failed to resume shared file migration',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 轮换模式：完成当前订单的录像并回到扫码，工作会话继续。
  ///
  /// 只复用录像 finalize 链（原生 stopWork + 入库/水印/备份），
  /// 不复用「结束工作」的 controller 收尾：Wakelock、最大音量会话、
  /// 存储监控与 _workActive 都保持不变。
  Future<void> finishCurrentOrder() async {
    if (!canFinishCurrentOrder || _nativeCamera == null) return;
    _cancelPostRoll();
    _cancelInitialPromptFlow();
    _announceStopTriggered();
    _setPhase(PackingSessionPhase.saving);
    await WidgetsBinding.instance.endOfFrame;
    try {
      final List<RecordingSession> saved = await _finishNativeRecording();
      unawaited(_captureCameraDiagnosticsSnapshot('finish_order'));
      _lastMarker = null;
      _candidateCode = '';
      _setElapsed(Duration.zero);
      _setActiveOrderInfo(null, announce: false);
      _setPhase(PackingSessionPhase.waitingForBarcode);
      if (saved.isNotEmpty) {
        _showCameraNotice('本单已完成，请扫描下一张面单');
      }
      notifyListeners();
    } on Object catch (error) {
      await _endFailedOrder();
      _errorMessage = '本单录像保存失败，请保留应用并重试\n$error';
      _setPhase(PackingSessionPhase.error);
      _speakErrorMessage(error.toString());
    }
  }

  Future<void> _endFailedOrder() async {
    _timeline.reset();
    _workActive = false;
    _stopStorageMonitor();
    _setActiveOrderInfo(null, announce: false);
    await _syncWakelock();
    await _endMaxVolumeSession();
    await _resumeSharedFileMigrationIfIdle();
  }

  Future<void> _startRecording(String trackingNumber) async {
    _errorMessage = null;
    if (_supportsNativeCamera) {
      await _startNativeRecording(trackingNumber);
      return;
    }
    final CameraController? camera = _cameraController;
    if (camera == null || !camera.value.isInitialized) {
      throw CameraException('CameraNotReady', '摄像头尚未准备完成');
    }

    final DateTime startedAt = DateTime.now();
    _timeline.start(startedAt);
    _setElapsed(Duration.zero);
    _setPhase(PackingSessionPhase.starting);
    await WidgetsBinding.instance.endOfFrame;
    await camera.lockCaptureOrientation(DeviceOrientation.portraitUp);
    await camera.startVideoRecording(
      onAvailable: _processFrame,
      enablePersistentRecording: true,
    );
    try {
      await camera.setFocusMode(FocusMode.auto);
      await camera.setFocusPoint(const Offset(0.5, 0.52));
      await camera.setExposurePoint(const Offset(0.5, 0.52));
    } on CameraException {
      // Some devices keep continuous autofocus without exposing focus points.
    }
    await Future<void>.delayed(transitionSettleDelay);
    _setPhase(PackingSessionPhase.recording);
    _startElapsedTimer();
  }

  Future<void> _startNativeRecording(String trackingNumber) async {
    final generation = _operationGeneration;
    bool stillCurrent() =>
        !_disposed &&
        generation == _operationGeneration &&
        isWorking &&
        _appIsActive;
    final ContinuousCameraService? camera = _nativeCamera;
    if (camera == null || _nativeInitialization == null) {
      throw StateError('摄像头尚未准备完成');
    }
    final _PackingOperationTiming timing = _PackingOperationTiming();
    String timingOutcome = 'error';
    try {
      _setPhase(PackingSessionPhase.starting);
      await timing.measure(
        'endOfFrame',
        () => WidgetsBinding.instance.endOfFrame,
      );
      if (!stillCurrent()) return;
      final String recordingId = _sessionId(DateTime.now());
      final String path = await timing.measure(
        'recordingPath',
        () => _repository.recordingPath(recordingId),
      );
      if (!stillCurrent()) return;
      _nativeOpening = Completer<void>();
      final NativeRecordingStart started = await timing.measure(
        'nativeStart',
        () => camera.startWork(
          path,
          recordAudio: _recordAudioEnabled,
          trackingNumber: trackingNumber,
        ),
      );
      unawaited(_captureCameraDiagnosticsSnapshot('native_start'));
      _recordingId = recordingId;
      _activeSegmentId = recordingId;
      _segmentIndex = 1;
      _timeline.start(started.startedAt);
      if (!stillCurrent()) {
        // 只交付保存所需的时间线，不恢复已失效的录制界面和提示音。
        if (trackingNumber.isNotEmpty) {
          _timeline.bindCode(trackingNumber, started.startedAt);
        }
        timingOutcome = 'interrupted';
        return;
      }
      _setElapsed(Duration.zero);
      _setPhase(PackingSessionPhase.recording);
      _startElapsedTimer();
      timingOutcome = 'success';
    } finally {
      _nativeOpening?.complete();
      _nativeOpening = null;
      unawaited(
        _runtimeLog.log(
          kind: 'native_recording_timing',
          extra: <String, Object?>{
            'operation': 'start',
            ...timing.finish(outcome: timingOutcome),
          },
        ),
      );
    }
  }

  Future<List<RecordingSession>> _finishRecording() async {
    final CameraController camera = _cameraController!;
    final DateTime startedAt = _timeline.recordingStartedAt!;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    final XFile captured = await camera.stopVideoRecording();
    final DateTime endedAt = DateTime.now();
    final String sessionId = _sessionId(startedAt);
    final List<RecordingSession> drafts = _timeline.buildSessions(
      endedAt: endedAt,
      filePath: captured.path,
      recordingId: sessionId,
      operationMode: _operationMode,
      videoCodec: _videoCodecFromMime(_nativeInitialization?.videoMime),
    );
    final String savedPath = await _repository.finalizeVideo(
      recoverySession: drafts.single,
      sourcePath: captured.path,
      sessionId: sessionId,
      startedAt: startedAt,
      trackingNumber: _firstTrackingNumber(drafts),
      operationMode: _operationMode,
    );
    if (_boundOrderLookup != null) await _boundOrderLookup;
    final List<RecordingSession> sessions = drafts
        .map(
          (RecordingSession draft) => _sessionWithPath(
            draft,
            savedPath,
            orderInfo: _activeOrderInfo,
            watermarkStatus: flutterRecordingWatermarkStatus(
              watermarkEnabled: _watermarkEnabled,
            ),
          ),
        )
        .toList(growable: false);
    _sessions = await _repository.addSessions(sessions);
    await _enqueueBackupIfNeeded(savedPath, sessions);
    _setElapsed(endedAt.difference(startedAt));
    _timeline.reset();
    return sessions;
  }

  Future<List<RecordingSession>>? _nativeFinish;

  Future<List<RecordingSession>> _finishNativeRecording() {
    // 扫码收尾或轮换模式下的完成本单也可能与结束工作重叠。
    return _nativeFinish ??= _saveNativeRecording().whenComplete(
      () => _nativeFinish = null,
    );
  }

  Future<List<RecordingSession>> _saveNativeRecording() async {
    final ContinuousCameraService camera = _nativeCamera!;
    final String segmentId = _activeSegmentId!;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    final NativeRecordingStop stopped = await camera.stopWork();
    if (_shutdownAbandonedStop) {
      throw StateError('控制器已关闭，忽略迟到的原生停录结果');
    }
    final RecordingSegmentDraft? draft = _timeline.finish(stopped.endedAt);
    if (draft == null) {
      throw StateError('找不到当前录像片段');
    }
    if (_boundOrderLookup != null) await _boundOrderLookup;
    final RecordingSession recovery =
        _standaloneSession(
          id: segmentId,
          path: stopped.path,
          draft: draft,
          orderInfo: _activeOrderInfo,
        ).copyWith(
          watermarkStatus: nativeWatermarkStatus(
            stopped.watermarkDisposition,
            watermarkEnabled: _watermarkEnabled,
          ),
        );
    final String savedPath = await _repository.finalizeVideo(
      recoverySession: recovery,
      sourcePath: stopped.path,
      sessionId: segmentId,
      startedAt: draft.startedAt,
      trackingNumber: draft.markers.isEmpty ? '' : draft.markers.first.code,
      operationMode: _operationMode,
    );
    final session = recovery.copyWith(filePath: savedPath);
    _sessions = await _repository.addSession(session);
    if (nativeWatermarkNeedsPostProcess(
      stopped.watermarkDisposition,
      watermarkEnabled: _watermarkEnabled,
    )) {
      await _resumePendingWatermarks();
    } else {
      _runInBackground(
        _enqueueBackupIfNeeded(savedPath, <RecordingSession>[session]),
      );
    }
    _setElapsed(stopped.endedAt.difference(_timeline.recordingStartedAt!));
    _timeline.reset();
    _recordingId = null;
    _activeSegmentId = null;
    return <RecordingSession>[session];
  }

  void _startElapsedTimer() {
    _elapsedTimer?.cancel();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final DateTime? startedAt = _timeline.segmentStartedAt;
      if (startedAt == null || _disposed) {
        return;
      }
      _setElapsed(DateTime.now().difference(startedAt));
    });
  }

  void _setElapsed(Duration value) {
    _elapsed = value;
    _elapsedListenable.value = value;
  }

  Future<void> _syncReceiverKeepAlive(bool enabled) async {
    try {
      await _orderInfoReceiver
          .setBackgroundKeepAlive(enabled)
          .timeout(const Duration(seconds: 2));
    } on Object catch (error) {
      developer.log('收单保活更新失败', error: error);
    }
  }

  Future<void> handleInactive() async {
    _cancelPostRoll();
    _appIsActive = false;
    if (_workStarting && !isWorking) _operationGeneration++;
    await _syncWakelock();
    final bool keepOrderReceiver = isWorking;
    if (isWorking) _workStoppedByInactive = true;
    // 锁屏、切后台都会走到这里：手里没有日志时，这条记录能直接证明
    // "录二三十秒后屏幕黑掉、录像停"是不是被系统挂起造成的。
    unawaited(
      _runtimeLog.log(
        kind: 'app_lifecycle',
        extra: <String, Object?>{
          'state': 'inactive',
          'working': isWorking,
          'recording': isRecording,
          'phase': _phase.name,
        },
      ),
    );
    unawaited(_syncReceiverKeepAlive(keepOrderReceiver));
    if (isWorking) {
      _stoppingForLifecycle = true;
      try {
        await stopWork();
      } finally {
        _stoppingForLifecycle = false;
      }
    }
    // 停录期间可能已回到前台，不再释放仍在用的相机。
    if (_appIsActive || _disposed) return;
    if (_phase != PackingSessionPhase.saving) {
      await (_lifecycleDisposal ??= _disposeCamera().whenComplete(
        () => _lifecycleDisposal = null,
      ));
    }
    if (!_appIsActive) await _endMaxVolumeSession();
  }

  void _showBackgroundSaveFailure() {
    _backgroundSaveFailed = false;
    _showCameraNoticeWarning('后台录像保存失败，请保留应用并检查录像记录');
  }

  Future<void> handleResumed() async {
    _appIsActive = true;
    await _syncWakelock();
    if (_workStoppedByInactive) {
      _workStoppedByInactive = false;
      // 让操作员知道录像为什么只录了一半：锁屏/切后台会停录。
      _showCameraNotice('锁屏或切到后台会停止录制，请保持屏幕常亮');
    }
    unawaited(
      _runtimeLog.log(
        kind: 'app_lifecycle',
        extra: <String, Object?>{
          'state': 'resumed',
          'working': isWorking,
          'recording': isRecording,
          'phase': _phase.name,
        },
      ),
    );
    // 等待已经开始的释放，避免旧释放回调覆盖新预览状态。
    await _lifecycleDisposal;
    if (!_appIsActive || _disposed) return;
    final bool needsInitialization = _supportsNativeCamera
        ? _nativeInitialization == null
        : _cameraController?.value.isInitialized != true;
    if (needsInitialization && _phase != PackingSessionPhase.saving) {
      await initialize();
    }
    if (_backgroundSaveFailed && !_disposed) _showBackgroundSaveFailure();
    await _resumePendingWatermarks();
    unawaited(_syncReceiverKeepAlive(false));
    unawaited(_lanBackupService.refresh(onResume: true));
    if (isWorking) {
      await _beginMaxVolumeIfNeeded();
    }
  }

  @override
  Future<void> _beginMaxVolumeIfNeeded() async {
    if (!_maxVolumeEnabled || !_appIsActive) {
      return;
    }
    try {
      await _maxVolumeService.beginSession();
    } on Object {
      // Volume convenience must never block the camera workflow.
    }
  }

  bool get capturingBarcode => _capture != null;

  bool beginBarcodeCapture(
    BarcodeCapturePurpose purpose,
    ValueChanged<List<String>> receiver,
  ) {
    if (!_supportsNativeCamera ||
        _disposed ||
        isBusy ||
        isWorking ||
        !isCameraReady ||
        capturingBarcode ||
        _pairingScanActive ||
        _idleAutoStartRunning) {
      return false;
    }
    _capture = (purpose: purpose, receive: receiver);
    _stabilityTracker.reset();
    unawaited(setPreviewActive(true));
    return true;
  }

  void confirmBarcodeCapture() {
    if (_capture?.purpose == BarcodeCapturePurpose.history) {
      _beepForScanAction('history');
    }
  }

  void endBarcodeCapture() {
    if (!capturingBarcode) return;
    _capture = null;
    // 预览异步关闭，忽略迟到帧，直至下一次主动打开相机。
    _ignoreAfterCapture = true;
    if (!_disposed) unawaited(setPreviewActive(false));
  }

  Future<void> setPreviewActive(bool active) async {
    if (!_supportsNativeCamera) return;
    if (active) _ignoreAfterCapture = false;
    _previewActive = active;
    if (!active) _previewPauseRequested = true;
    _previewTransitionRevision++;
    unawaited(_syncWakelock());
    _pendingPreviewTransitions++;
    final Future<void> drain = _previewTransitionDrain ??=
        _runPreviewTransitionDrain();
    _previewStateTail = drain;
    try {
      await drain;
    } finally {
      _pendingPreviewTransitions--;
    }
  }

  Future<void> _runPreviewTransitionDrain() async {
    try {
      while (true) {
        // 等点击停下来，只处理这一批操作最终需要的状态。
        int observedRevision;
        do {
          observedRevision = _previewTransitionRevision;
          await Future<void>.delayed(_previewTransitionQuietPeriod);
        } while (observedRevision != _previewTransitionRevision);
        final int revision = _previewTransitionRevision;
        final bool target = _previewActive;
        final bool pauseRequested = _previewPauseRequested;
        _previewPauseRequested = false;
        if (target && pauseRequested) {
          // 这一批操作曾进入历史页。即使最终马上回到录制页，也强制走一次
          // 暂停/恢复，确保相机和预览纹理在同一批结束后确实重建。
          await _setNativePreviewState(false);
          if (revision != _previewTransitionRevision) continue;
        }
        await _setNativePreviewState(target);
        if (revision == _previewTransitionRevision) return;
      }
    } finally {
      _previewTransitionDrain = null;
    }
  }

  Future<void> _setNativePreviewState(bool active) async {
    try {
      await _nativeCamera?.setPreviewActive(active);
    } on Object {
      // Preview power tuning must never block navigation or recording.
    }
  }

  Future<void> _setNativeWorkScanEnabled(bool enabled) async {
    if (!_supportsNativeCamera) return;
    try {
      await _nativeCamera?.setWorkScanEnabled(enabled);
    } on Object {
      if (enabled) rethrow;
    }
  }

  /// 屏幕保持常亮 = 应用在前台且相机预览已打开。
  ///
  /// 待机扫码阶段（还没点「开始工作」）也算：屏幕一锁，系统会把应用挂起，
  /// 待机扫码和正在进行的录像都会断掉，用户看到的就是"录二三十秒自动黑屏停
  /// 了"。切到历史/设置或退到后台时预览关闭，这里随之放开。
  Future<void> _syncWakelock() async {
    final bool desired = _appIsActive && _previewActive;
    if (desired == _wakelockApplied) return;
    final bool previous = _wakelockApplied;
    _wakelockApplied = desired;
    try {
      if (desired) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } on Object {
      // broad-catch: 保持常亮失败不影响录像主流程，下次状态变化再试。
      _wakelockApplied = previous;
    }
  }

  Future<void> _endMaxVolumeSession() async {
    try {
      await _maxVolumeService.endSession();
    } on Object {
      // Android may already have released the activity during shutdown.
    }
  }

  @override
  Future<void> _disableMaxVolume() async {
    try {
      await _maxVolumeService.disable();
    } on Object {
      // Volume convenience must never block settings persistence.
    }
  }

  Future<void> _boostMaxVolumeIfNeeded() async {
    if (!_maxVolumeEnabled || !_appIsActive) {
      return;
    }
    try {
      await _maxVolumeService.boost();
    } on Object {
      // Volume convenience must never block recording startup.
    }
  }

  Future<void> refreshSessions() async {
    await _lanBackupService.refresh();
    await _reloadRecentSessions();
    notifyListeners();
  }

  Future<void> updateSession(RecordingSession session) async {
    _sessions = await _repository.updateSession(session);
    await _refreshLocalStatistics();
    notifyListeners();
  }

  Future<RecordingSession> prepareSessionFileForPlayback(String sessionId) =>
      _repository.prepareSessionFileForAccess(sessionId);

  Future<void> deleteSessions(Set<String> sessionIds) async {
    _sessions = await _repository.deleteSessions(sessionIds);
    await _refreshLocalStatistics();
    notifyListeners();
  }

  Future<void> hideRemoteRecordings(Set<int> ids) async {
    if (ids.isEmpty) return;
    _hiddenRemoteRecordingIds = <int>{..._hiddenRemoteRecordingIds, ...ids};
    await _repository.saveHiddenRemoteRecordingIds(_hiddenRemoteRecordingIds);
    notifyListeners();
  }

  @visibleForTesting
  void handleNativeRecordingFallbackForTesting(
    Map<Object?, Object?> info, {
    bool recordDiagnostics = true,
  }) {
    _handleNativeRecordingFallback(info, recordDiagnostics: recordDiagnostics);
  }

  // 再次手动停录、切后台、存储保护和关闭由各自的停录流程接管。
  void _cancelPostRoll() {
    final pending = _postRollPending;
    _postRollPending = null;
    pending?.complete();
  }

  Future<bool> _waitForPostRoll() async {
    if (!isRecording) return true;
    if (_disposed || !_appIsActive || _storageStopRequested) return false;
    _cancelInitialPromptFlow();
    if (!_stopAnnounced) _beepForScanAction('stop');
    _announceStopTriggered();
    if (_postRollSeconds > 0) {
      final pending = _postRollPending = Completer<void>();
      notifyListeners();
      await pending.future.timeout(
        Duration(seconds: _postRollSeconds),
        onTimeout: () {},
      );
      if (!identical(_postRollPending, pending)) return false;
      _postRollPending = null;
    }
    return !_disposed && isRecording && _appIsActive && !_storageStopRequested;
  }

  @override
  Future<RecordingSession?> _saveCurrentVideoAndWait() async {
    if (!isWorking ||
        !isRecording ||
        !_timeline.isActive ||
        !_appIsActive ||
        _disposed ||
        _storageStopRequested) {
      return null;
    }
    if (!await _waitForPostRoll()) return null;
    if (_disposed ||
        !isRecording ||
        !_timeline.isActive ||
        !_appIsActive ||
        _storageStopRequested) {
      return null;
    }
    _setPhase(PackingSessionPhase.saving);
    await WidgetsBinding.instance.endOfFrame;
    try {
      final List<RecordingSession> savedSessions = _supportsNativeCamera
          ? await _finishNativeRecording()
          : await _finishRecording();
      _candidateCode = '';
      _setElapsed(Duration.zero);
      await Future<void>.delayed(transitionSettleDelay);
      _setPhase(PackingSessionPhase.waitingForBarcode);
      _setActiveOrderInfo(null, announce: false);
      return savedSessions.isEmpty ? null : savedSessions.last;
    } on Object catch (error) {
      await _endFailedOrder();
      _errorMessage = '录像保存失败，请保留应用并重试\n$error';
      _setPhase(PackingSessionPhase.error);
      _speakErrorMessage(error.toString());
      return null;
    }
  }

  @override
  Future<BarcodeMarker?> _splitNativeRecording(
    String code, {
    required void Function(BarcodeMarker marker) onSegmentStarted,
  }) async {
    final ContinuousCameraService? camera = _nativeCamera;
    final String? recordingId = _recordingId;
    final String? completedId = _activeSegmentId;
    if (camera == null || recordingId == null || completedId == null) {
      return null;
    }
    if (!isWorking || !await _ensureStorageForSegment()) return null;
    final _PackingOperationTiming timing = _PackingOperationTiming();
    String timingOutcome = 'error';
    try {
      final int nextIndex = _segmentIndex + 1;
      final OrderInfo? completedOrderInfo = _activeOrderInfo;
      final String nextId =
          '${recordingId}_${nextIndex.toString().padLeft(3, '0')}';
      final String nextPath = await timing.measure(
        'recordingPath',
        () => _repository.recordingPath(nextId),
      );
      final NativeRecordingSplit? split = await timing.measure(
        'nativeSplit',
        () => _splitNativeWithStorageRecovery(camera, nextPath, code),
      );
      if (split == null) return null;
      unawaited(_captureCameraDiagnosticsSnapshot('native_split'));
      final RecordingSegmentTransition? transition = _timeline.startNext(
        code,
        split.boundaryAt,
      );
      if (transition == null) {
        throw StateError('录像时间线无法开始下一段');
      }
      _activeSegmentId = nextId;
      _segmentIndex = nextIndex;
      if (_isCurrentSegmentCode(code)) {
        _setActiveOrderInfo(null, announce: false);
        _resetSegmentElapsed();
        onSegmentStarted(transition.marker);
      }
      final RecordingSession recovery =
          _standaloneSession(
            id: completedId,
            path: split.completedPath,
            draft: transition.completed,
            orderInfo: completedOrderInfo,
          ).copyWith(
            watermarkStatus: nativeWatermarkStatus(
              split.watermarkDisposition,
              watermarkEnabled: _watermarkEnabled,
            ),
          );
      final String savedPath = await timing.measure(
        'finalizeVideo',
        () => _repository.finalizeVideo(
          recoverySession: recovery,
          sourcePath: split.completedPath,
          sessionId: completedId,
          startedAt: transition.completed.startedAt,
          trackingNumber: transition.completed.markers.isEmpty
              ? ''
              : transition.completed.markers.first.code,
          operationMode: _operationMode,
        ),
      );
      final completed = recovery.copyWith(filePath: savedPath);
      _sessions = await timing.measure(
        'persistSession',
        () => _repository.addSession(completed),
      );
      if (nativeWatermarkNeedsPostProcess(
        split.watermarkDisposition,
        watermarkEnabled: _watermarkEnabled,
      )) {
        await timing.measure('watermarkRecovery', _resumePendingWatermarks);
      } else {
        _runInBackground(
          _enqueueBackupIfNeeded(savedPath, <RecordingSession>[completed]),
        );
      }
      timingOutcome = 'success';
      return transition.marker;
    } finally {
      unawaited(
        _runtimeLog.log(
          kind: 'native_recording_timing',
          extra: <String, Object?>{
            'operation': 'split',
            ...timing.finish(outcome: timingOutcome),
          },
        ),
      );
    }
  }

  @override
  Future<BarcodeMarker?> _splitCameraRecording(
    String code, {
    required OrderInfo? nextOrderInfo,
    required void Function(BarcodeMarker marker) onSegmentStarted,
  }) async {
    final CameraController? camera = _cameraController;
    if (camera == null ||
        !camera.value.isRecordingVideo ||
        !_timeline.isActive) {
      return null;
    }
    final OrderInfo? completedOrderInfo = _activeOrderInfo;
    final DateTime boundaryAt = DateTime.now();
    final RecordingSegmentTransition? transition = _timeline.startNext(
      code,
      boundaryAt,
    );
    if (transition == null) return null;
    _setActiveOrderInfo(nextOrderInfo, announce: false);

    try {
      final XFile captured = await camera.stopVideoRecording();
      final DateTime endedAt = DateTime.now();
      final String completedId = _sessionId(transition.completed.startedAt);
      final RecordingSession recovery = _standaloneSession(
        id: completedId,
        path: captured.path,
        draft: RecordingSegmentDraft(
          startedAt: transition.completed.startedAt,
          endedAt: endedAt,
          markers: transition.completed.markers,
        ),
        orderInfo: completedOrderInfo,
      );
      final String savedPath = await _repository.finalizeVideo(
        recoverySession: recovery,
        sourcePath: captured.path,
        sessionId: completedId,
        startedAt: transition.completed.startedAt,
        trackingNumber: transition.completed.markers.isEmpty
            ? ''
            : transition.completed.markers.first.code,
        operationMode: _operationMode,
      );
      final completed = recovery.copyWith(filePath: savedPath);
      _sessions = await _repository.addSession(completed);
      await _resumePendingWatermarks();

      _timeline.start(boundaryAt);
      _timeline.bindCode(code, boundaryAt);
      await camera.startVideoRecording(
        onAvailable: _processFrame,
        enablePersistentRecording: true,
      );
      _resetSegmentElapsed();
      _setPhase(PackingSessionPhase.recording);
      onSegmentStarted(transition.marker);
      return transition.marker;
    } on Object catch (error) {
      _timeline.reset();
      _workActive = false;
      _stopStorageMonitor();
      await _syncWakelock();
      await _endMaxVolumeSession();
      _errorMessage = '录像分段保存失败\n$error';
      _setPhase(PackingSessionPhase.error);
      _speechService.enqueue(SpeechPrompt.segmentSaveFailed);
      if (!_disposed) notifyListeners();
      return null;
    }
  }

  void _resetSegmentElapsed() {
    _setElapsed(Duration.zero);
    notifyListeners();
  }

  RecordingSession _standaloneSession({
    required String id,
    required String path,
    required RecordingSegmentDraft draft,
    required OrderInfo? orderInfo,
  }) {
    return RecordingSession(
      id: id,
      filePath: path,
      startedAt: draft.startedAt,
      endedAt: draft.endedAt,
      markers: List<BarcodeMarker>.unmodifiable(draft.markers),
      skus: _timeline.skus,
      recordThenScan: _postPrint,
      orderInfo: orderInfo,
      operationMode: _operationMode,
      recordingOrientation: _recordingOrientation,
      videoCodec: _videoCodecFromMime(_nativeInitialization?.videoMime),
      watermarkStatus: WatermarkProcessingStatus.pending,
    );
  }

  @override
  String _firstTrackingNumber(List<RecordingSession> sessions) {
    for (final RecordingSession session in sessions) {
      if (session.markers.isNotEmpty && session.markers.first.code.isNotEmpty) {
        return session.markers.first.code;
      }
    }
    return '';
  }

  RecordingSession _sessionWithPath(
    RecordingSession session,
    String filePath, {
    OrderInfo? orderInfo,
    WatermarkProcessingStatus? watermarkStatus,
  }) => RecordingSession(
    id: session.id,
    filePath: filePath,
    startedAt: session.startedAt,
    endedAt: session.endedAt,
    markers: session.markers,
    skus: _timeline.skus,
    recordThenScan: _postPrint,
    mediaStart: session.mediaStart,
    mediaEnd: session.mediaEnd,
    orderInfo: orderInfo ?? session.orderInfo,
    operationMode: session.operationMode,
    recordingOrientation: session.recordingOrientation,
    videoCodec: session.videoCodec,
    watermarkStatus: watermarkStatus ?? session.watermarkStatus,
    watermarkAttemptCount: session.watermarkAttemptCount,
  );

  @override
  void _announceSkuStarted() => _announceInitialRecordingStarted();

  @override
  void _bindCurrentCode(String code, DateTime now) {
    final BarcodeMarker? marker = _timeline.bindCode(code, now);
    if (marker == null) {
      return;
    }
    _beepForScanAction('start');
    _announceInitialRecordingStarted();
    _showMarkerFeedback(marker);
  }

  @override
  Future<void> _reloadRecentSessions() async {
    _sessions = await _repository.loadRecentSessionMetadata();
    await _refreshLocalStatistics();
  }

  @override
  Future<void> _refreshLocalStatistics() async {
    try {
      _localRecordingStatistics = await _repository
          .loadLocalRecordingStatistics();
    } on Object {
      // Statistics must never block history or recording operations.
    }
  }

  void _showMarkerFeedback(BarcodeMarker marker) {
    if (_rejectedBarcodeMessage != null) {
      _rejectedBarcodeTimer?.cancel();
      _rejectedBarcodeMessage = null;
      _speechService.resolveIncident('invalid-order-number');
    }
    _lastMarker = marker;
    _candidateCode = '';
    _feedbackTimer?.cancel();
    _pairingFeedbackTimer?.cancel();
    _feedbackTimer = Timer(const Duration(seconds: 3), () {
      if (_disposed) {
        return;
      }
      _lastMarker = null;
      notifyListeners();
    });
    notifyListeners();
  }

  @override
  void _showRejectedBarcodeNotice(
    RejectedBarcodeDecision decision,
    DateTime now,
  ) {
    _rejectedBarcodeMessage = decision.message;
    _lastRejectedBarcodeCode = decision.code;
    _lastRejectedBarcodeAt = now;
    _rejectedBarcodeTimer?.cancel();
    _rejectedBarcodeTimer = Timer(const Duration(seconds: 4), () {
      if (_disposed) return;
      _rejectedBarcodeMessage = null;
      _speechService.resolveIncident('invalid-order-number');
      notifyListeners();
    });
    if (isWorking) {
      _speechService.enqueue(
        SpeechPrompt.invalidTrackingNumber,
        incidentKey: 'invalid-order-number',
      );
    }
    notifyListeners();
  }

  @override
  void _setCameraError(CameraException error) {
    _errorMessage = switch (error.code) {
      'CameraAccessDenied' ||
      'CameraAccessDeniedWithoutPrompt' => '需要摄像头权限才能识别面单和录像\n请允许权限后重试',
      'CameraAccessRestricted' => '系统限制了摄像头访问，请检查设备设置',
      'AudioAccessDenied' ||
      'AudioAccessDeniedWithoutPrompt' => '需要麦克风权限才能录制声音\n请允许权限后重试',
      'AudioAccessRestricted' => '系统限制了麦克风访问，请检查设备设置',
      'NoCamera' => '没有检测到可用摄像头',
      _ => '摄像头暂时不可用，请重试\n${error.description ?? error.code}',
    };
    _setPhase(PackingSessionPhase.error);
    _speakErrorMessage('${error.code} ${error.description ?? ''}');
  }

  @override
  void _speakErrorMessage(String message) {
    final String normalized = message.toLowerCase();
    if (normalized.contains('未准备') ||
        normalized.contains('摄像头初始化') ||
        normalized.contains('摄像头打开') ||
        normalized.contains('camera_not_ready')) {
      return;
    }
    final SpeechPrompt prompt;
    if (normalized.contains('麦克风被占用')) {
      prompt = SpeechPrompt.microphoneBusy;
    } else if (normalized.contains('permission') ||
        normalized.contains('权限') ||
        normalized.contains('accessdenied') ||
        normalized.contains('accessrestricted')) {
      prompt = SpeechPrompt.permissionRequired;
    } else if (normalized.contains('没有检测到') ||
        normalized.contains('nocamera')) {
      prompt = SpeechPrompt.cameraNotFound;
    } else if (normalized.contains('断开')) {
      prompt = SpeechPrompt.cameraDisconnected;
    } else if (normalized.contains('声音') || normalized.contains('麦克风')) {
      prompt = SpeechPrompt.audioRecordingFailed;
    } else if (normalized.contains('分段')) {
      prompt = SpeechPrompt.segmentSaveFailed;
    } else if (normalized.contains('文件创建')) {
      prompt = SpeechPrompt.videoFileCreateFailed;
    } else if (normalized.contains('保存')) {
      prompt = SpeechPrompt.recordingSaveFailed;
    } else if (normalized.contains('视频编码器')) {
      prompt = SpeechPrompt.recordingFailed;
    } else {
      prompt = SpeechPrompt.recordingFailed;
    }
    _speechService.enqueue(prompt, incidentKey: prompt.name);
  }

  @override
  void _setPhase(PackingSessionPhase value) {
    if (value == PackingSessionPhase.recording) _stopAnnounced = false;
    _phase = value;
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  Future<void> _disposeCamera() async {
    _cancelInitialPromptFlow();
    _microphoneBusyRetryTimer?.cancel();
    _microphoneBusyRetryTimer = null;
    if (_supportsNativeCamera) {
      final ContinuousCameraService? nativeCamera = _nativeCamera;
      _nativeCamera = null;
      _nativeInitialization = null;
      _backCameraLenses = const <NativeCameraLens>[];
      _torchEnabled = false;
      if (nativeCamera != null) {
        await nativeCamera.dispose();
      }
      if (!_disposed && _phase != PackingSessionPhase.error) {
        _phase = PackingSessionPhase.initializing;
        notifyListeners();
      }
      return;
    }
    final CameraController? camera = _cameraController;
    _cameraController = null;
    _torchEnabled = false;
    if (camera != null) {
      await camera.dispose();
    }
    if (!_disposed && _phase != PackingSessionPhase.error) {
      _phase = PackingSessionPhase.initializing;
      notifyListeners();
    }
  }

  @override
  void _runInBackground(Future<void> task) {
    _backgroundTasks.add(task);
    unawaited(
      task
          .then<void>(
            (_) {},
            onError: (Object error, StackTrace stackTrace) {
              developer.log(
                'PackingSessionController background task failed',
                error: error,
                stackTrace: stackTrace,
              );
            },
          )
          .whenComplete(() => _backgroundTasks.remove(task)),
    );
  }

  Future<void> _drainBackgroundTasksForShutdown() async {
    final List<Future<void>> pending = _backgroundTasks.toList(growable: false);
    if (pending.isEmpty) return;
    try {
      await Future.wait<void>(
        pending.map(
          (Future<void> task) => task.catchError((Object _, StackTrace _) {}),
        ),
      ).timeout(_shutdownOperationTimeout);
    } on TimeoutException {
      developer.log(
        'PackingSessionController stopped waiting for background tasks during shutdown',
      );
    } finally {
      _backgroundTasks.removeAll(pending);
    }
  }

  Future<bool> _awaitShutdownOperation<T>(
    String operation,
    Future<T> task,
  ) async {
    try {
      await task.timeout(_shutdownOperationTimeout);
      return true;
    } on TimeoutException catch (error, stackTrace) {
      developer.log(
        'PackingSessionController stopped waiting for $operation during shutdown',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    } on Object catch (error, stackTrace) {
      developer.log(
        'PackingSessionController failed $operation during shutdown',
        error: error,
        stackTrace: stackTrace,
      );
      return true;
    }
  }

  Future<void> shutdown() => _shutdownFuture ??= _shutdown();

  Future<void> _shutdown() async {
    _cancelPostRoll();
    _disposed = true;
    await _repository.pauseSharedFileMigration();
    _stopStorageMonitor();
    await _cancelWatermarkForShutdown();
    final Future<void>? storageStop = _storageStopFuture;
    if (storageStop != null) {
      final bool stopped = await _awaitShutdownOperation<void>(
        'for storage stop',
        storageStop,
      );
      _shutdownAbandonedStop = !stopped;
    }
    if ((isWorking || _stoppingWork != null) && !_storageStopRequested) {
      final bool stopped = await _awaitShutdownOperation<RecordingSession?>(
        'to stop active recording',
        stopWork(),
      );
      _shutdownAbandonedStop = !stopped;
    }
    _clearPendingComputerReplacement();
    _elapsedTimer?.cancel();
    _feedbackTimer?.cancel();
    for (final timer in _duplicateTimers.values) {
      timer.cancel();
    }
    _duplicateTimers.clear();
    _cameraNoticeTimer?.cancel();
    _rejectedBarcodeTimer?.cancel();
    _initialPromptTimer?.cancel();
    _pairingFeedbackTimer?.cancel();
    _storageMonitorTimer?.cancel();
    _diagnosticsTimer?.cancel();
    _pendingDiagnosticsTrigger = null;
    if (_backupListenerAttached) {
      _lanBackupService.removeListener(_handleBackupChanged);
      _backupListenerAttached = false;
    }
    _detachOrderReceiverBinding();

    final CameraController? camera = _cameraController;
    _cameraController = null;
    final ContinuousCameraService? nativeCamera = _nativeCamera;
    _nativeCamera = null;
    _nativeInitialization = null;

    if (_pendingCameraInitializations > 0) {
      await _cameraInitializeTail.catchError((Object _, StackTrace _) {});
    }
    if (_pendingPreviewTransitions > 0) {
      await _previewStateTail.catchError((Object _, StackTrace _) {});
    }
    await _drainBackgroundTasksForShutdown();

    Future<void> cleanup(
      String component,
      Future<void> Function() operation,
    ) async {
      try {
        await operation();
      } on Object catch (error, stackTrace) {
        developer.log(
          'PackingSessionController failed to close $component',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }

    await Future.wait<void>(<Future<void>>[
      // 关停时必须直接释放，不能按"预览还开着"再判定一次。
      cleanup('wakelock', WakelockPlus.disable),
      if (camera != null) cleanup('camera', camera.dispose),
      if (nativeCamera != null) cleanup('nativeCamera', nativeCamera.dispose),
      cleanup('barcodeScanner', _barcodeScanner.close),
      cleanup('speechService', _speechService.dispose),
      cleanup('maxVolumeService', _maxVolumeService.dispose),
      if (_orderInfoSubscription != null)
        cleanup('orderInfoSubscription', _orderInfoSubscription!.cancel),
      cleanup('orderInfoReceiver', _orderInfoReceiver.dispose),
      cleanup('lanBackupService', _lanBackupService.dispose),
    ]);
    _orderInfoSubscription = null;
    await _awaitShutdownOperation<void>(
      'to close repository',
      cleanup('repository', _repository.dispose),
    );
    await _awaitShutdownOperation<void>(
      'to flush diagnostics',
      Future.wait<void>(<Future<void>>[
        _runtimeLog.flush(),
        _cameraDiagnostics.flush(),
      ]),
    );
  }

  String _sessionId(DateTime value) {
    String two(int number) => number.toString().padLeft(2, '0');
    String three(int number) => number.toString().padLeft(3, '0');
    return '${value.year}${two(value.month)}${two(value.day)}_'
        '${two(value.hour)}${two(value.minute)}${two(value.second)}_'
        '${three(value.millisecond)}';
  }

  @override
  void dispose() {
    unawaited(shutdown().whenComplete(_elapsedListenable.dispose));
    super.dispose();
  }
}
