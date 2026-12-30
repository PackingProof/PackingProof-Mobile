import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/controllers/packing_session_controller.dart';
import 'package:packing_proof_mobile/models/app_settings.dart';
import 'package:packing_proof_mobile/models/lan_backup.dart';
import 'package:packing_proof_mobile/models/order_info.dart';
import 'package:packing_proof_mobile/models/recording_operation_mode.dart';
import 'package:packing_proof_mobile/models/recording_session.dart';
import 'package:packing_proof_mobile/models/recording_video_codec.dart';
import 'package:packing_proof_mobile/models/speech_prompt.dart';
import 'package:packing_proof_mobile/models/storage_notice.dart';
import 'package:packing_proof_mobile/models/work_mode.dart';
import 'package:packing_proof_mobile/models/courier_rules.dart';
import 'package:packing_proof_mobile/platform/contracts/camera_platform.dart';
import 'package:packing_proof_mobile/platform/contracts/backup_platform.dart';
import 'package:packing_proof_mobile/platform/generated/platform_api.g.dart';
import 'package:packing_proof_mobile/platform/platform_capabilities.dart';
import 'package:packing_proof_mobile/screens/packing_home_screen.dart';
import 'package:packing_proof_mobile/services/barcode_stability_tracker.dart';
import 'package:packing_proof_mobile/services/camera_capability_policy.dart';
import 'package:packing_proof_mobile/services/continuous_camera_service.dart';
import 'package:packing_proof_mobile/services/diagnostics_log_service.dart';
import 'package:packing_proof_mobile/services/lan_backup_service.dart';
import 'package:packing_proof_mobile/services/max_volume_service.dart';
import 'package:packing_proof_mobile/services/order_info_receiver_service.dart';
import 'package:packing_proof_mobile/services/session_repository.dart';
import 'package:packing_proof_mobile/services/speech_prompt_service.dart';
import 'package:packing_proof_mobile/services/video_watermark_service.dart';
import 'package:wakelock_plus_platform_interface/src/method_channel_wakelock_plus.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

import 'test_repository.dart';

class _FakeCameraPlatform implements CameraPlatform {
  bool fullSupported = false;
  int startWorkCalls = 0;
  bool failStart = false;
  Completer<void>? open;
  int splitCalls = 0;
  bool failSplit = false;
  bool workScanEnabled = false;
  int storageLowSplitsRemaining = 0;
  int stopWorkCalls = 0;
  Completer<NativeRecordingStop>? pendingStop;
  String lastMode = 'unverified';
  String lastInitializeMode = 'unverified';
  bool? lastInitializeWatermarkEnabled;
  NativeWatermarkDisposition stopWatermarkDisposition =
      NativeWatermarkDisposition.completed;
  String? lastPath;
  int diagnosticsCalls = 0;
  Completer<void>? diagnosticsBlocker;
  bool Function()? sharedFileMigrationPaused;
  bool? migrationPausedWhenRecordingStarted;

  @override
  void Function(List<NativeBarcodeCandidate> candidates)? onBarcodeBatch;
  @override
  void Function(String message)? onError;
  @override
  void Function()? onStorageCritical;
  @override
  void Function(Map<Object?, Object?> results)? onProbeFinished;
  @override
  void Function(Map<Object?, Object?> info)? onRecordingFallback;

  @override
  Future<ContinuousCameraInitialization> initialize({
    String videoCodec = 'hevc',
    String recordingSpec = 'hd1080p30',
    String capabilityMode = 'unverified',
    bool watermarkEnabled = true,
  }) async {
    lastInitializeMode = capabilityMode;
    lastInitializeWatermarkEnabled = watermarkEnabled;
    return const ContinuousCameraInitialization(
      textureId: 1,
      previewWidth: 1920,
      previewHeight: 1080,
      sensorOrientation: 90,
      fps: 30,
      videoMime: 'video/hevc',
      flashAvailable: false,
      lensDirection: 'back',
      canSwitchCamera: false,
      cameraId: 'back0',
    );
  }

  @override
  Future<bool> ensurePermissions({required bool recordAudio}) async => true;

  @override
  Future<NativeRecordingStart> startWork(
    String path, {
    required bool recordAudio,
    required String trackingNumber,
  }) async {
    migrationPausedWhenRecordingStarted = sharedFileMigrationPaused?.call();
    startWorkCalls++;
    await open?.future;
    if (failStart) throw StateError('测试开录失败');
    lastPath = path;
    File(path).createSync(recursive: true);
    return NativeRecordingStart(path: path, startedAt: DateTime.now());
  }

  @override
  Future<NativeRecordingSplit> split(
    String nextPath, {
    required String trackingNumber,
  }) async {
    splitCalls++;
    if (failSplit) throw StateError('切段失败');
    if (storageLowSplitsRemaining > 0) {
      storageLowSplitsRemaining--;
      throw PlatformException(
        code: 'storage_low',
        message: '存储空间不足 2GB，无法创建下一段录像',
      );
    }
    final String completedPath = lastPath ?? '';
    await File(nextPath).create(recursive: true);
    lastPath = nextPath;
    final DateTime now = DateTime.now();
    return NativeRecordingSplit(
      completedPath: completedPath,
      nextPath: nextPath,
      completedStartedAt: now.subtract(const Duration(seconds: 1)),
      boundaryAt: now,
      watermarkDisposition: NativeWatermarkDisposition.completed,
    );
  }

  @override
  Future<NativeRecordingStop> stopWork() async {
    stopWorkCalls++;
    final Completer<NativeRecordingStop>? pending = pendingStop;
    if (pending != null) return pending.future;
    return NativeRecordingStop(
      path: lastPath ?? '',
      startedAt: DateTime.now(),
      endedAt: DateTime.now(),
      watermarkDisposition: stopWatermarkDisposition,
    );
  }

  @override
  Future<CameraDiagnosticsSnapshot?> getDiagnostics() async {
    diagnosticsCalls++;
    final Completer<void>? blocker = diagnosticsBlocker;
    diagnosticsBlocker = null;
    await blocker?.future;
    return CameraDiagnosticsSnapshot(
      device: const <String, Object?>{},
      camera: const <String, Object?>{
        'cameraId': 'back0',
        'videoWidth': 1920,
        'videoHeight': 1080,
        'analysisWidth': 1280,
        'analysisHeight': 720,
        'videoMime': 'video/hevc',
        'recordingSpec': 'hd1080p30',
      },
    );
  }

  Map<String, Object?> _identity() => const <String, Object?>{
    'cameraId': 'back0',
    'videoSize': '1920x1080',
    'analysisSize': '1280x720',
    'codec': 'hevc',
    'spec': 'hd1080p30',
    'probeSchemaVersion': 1,
    'cameraPipelineVersion': 1,
  };

  Map<String, Object?> _phase(String phase, String outcome) =>
      <String, Object?>{
        'phase': phase,
        'outcome': outcome,
        'previewFrames': 30,
        'analysisFrames': 30,
        'encoderBuffers': 30,
      };

  @override
  Future<Map<Object?, Object?>?> probeSequence(
    String sequence, {
    required int budgetMs,
  }) async {
    final List<Map<String, Object?>> phases;
    if (sequence == 'alternating' || fullSupported) {
      phases = <Map<String, Object?>>[
        _phase('idle', 'configured'),
        _phase('record', 'configured'),
        _phase('idle', 'configured'),
        _phase('record', 'configured'),
        _phase('idle', 'configured'),
      ];
    } else {
      phases = <Map<String, Object?>>[
        _phase('idle', 'configured'),
        _phase('record', 'configure_failed'),
        _phase('idle', 'configured'),
        _phase('record', 'configure_failed'),
        _phase('idle', 'configured'),
      ];
    }
    return <Object?, Object?>{
      'sequence': sequence,
      'status': 'ok',
      'phases': phases,
      'identity': _identity(),
    };
  }

  @override
  Future<void> setCapabilityMode(String mode) async {
    lastMode = mode;
  }

  @override
  Future<void> setPairingScanEnabled(bool enabled) async {}
  @override
  Future<void> setWorkScanEnabled(bool enabled) async {
    workScanEnabled = enabled;
  }

  @override
  Future<void> setPreviewActive(bool active) async {}
  @override
  Future<bool> setTorchEnabled(bool enabled) async => false;
  @override
  Future<ContinuousCameraInitialization> switchCamera() => initialize();
  @override
  Future<List<NativeCameraLens>> listCameras() async => const [];
  @override
  Future<ContinuousCameraInitialization> switchToCamera(String cameraId) =>
      initialize();
  @override
  Future<void> dispose() async {}
}

class _TrackingSessionRepository extends SessionRepository {
  _TrackingSessionRepository({required super.rootDirectory});

  bool failSave = false;
  Completer<void>? finalizeBlocker;

  @override
  Future<String> finalizeVideo({
    RecordingSession? recoverySession,
    required String sourcePath,
    required String sessionId,
    required DateTime startedAt,
    required String trackingNumber,
    RecordingOperationMode operationMode = RecordingOperationMode.shipping,
  }) async {
    if (failSave) throw const FileSystemException('模拟归档失败');
    await finalizeBlocker?.future;
    return super.finalizeVideo(
      recoverySession: recoverySession,
      sourcePath: sourcePath,
      sessionId: sessionId,
      startedAt: startedAt,
      trackingNumber: trackingNumber,
      operationMode: operationMode,
    );
  }

  bool failNotice = false;

  @override
  Future<void> queueStorageNotice(StorageNotice notice) async {
    if (failNotice) throw const FileSystemException('模拟提醒写入失败');
    await super.queueStorageNotice(notice);
  }

  bool migrationPaused = true;
  final Map<String, Completer<bool>> pendingDuplicateLookups =
      <String, Completer<bool>>{};
  final Map<String, Object> duplicateLookupErrors = <String, Object>{};
  final List<String> duplicateLookupCalls = <String>[];

  @override
  Future<bool> hasRecentTrackingNumber(String trackingNumber) async {
    duplicateLookupCalls.add(trackingNumber);
    final Object? error = duplicateLookupErrors[trackingNumber];
    if (error != null) throw error;
    final Completer<bool>? pending = pendingDuplicateLookups[trackingNumber];
    if (pending != null) return pending.future;
    return false;
  }

  @override
  Future<void> pauseSharedFileMigration() async {
    migrationPaused = true;
    await super.pauseSharedFileMigration();
  }

  @override
  Future<void> resumeSharedFileMigration() async {
    migrationPaused = false;
    await super.resumeSharedFileMigration();
  }
}

class _TrackingDiagnosticsLogService extends DiagnosticsLogService {
  _TrackingDiagnosticsLogService({required Directory root})
    : super(
        rootProvider: () async => root,
        runtimeMetadataLoader: () async => const <String, Object?>{},
      );

  final List<String> kinds = <String>[];
  final List<({String kind, Map<String, Object?> extra})> events =
      <({String kind, Map<String, Object?> extra})>[];

  @override
  Future<void> log({
    required String kind,
    Map<String, Object?> extra = const <String, Object?>{},
  }) async {
    kinds.add(kind);
    events.add((kind: kind, extra: Map<String, Object?>.from(extra)));
  }
}

class _FakeBackupPlatform implements BackupNativePlatform {
  int storageCheckCalls = 0;
  Completer<Map<Object?, Object?>?>? pendingStorageCheck;
  final List<Map<Object?, Object?>> reclaimResults = <Map<Object?, Object?>>[];

  @override
  Future<int?> availableRecordingStorageBytes() async => 1 << 50;
  final BackupSummaryDto backupSummary = BackupSummaryDto(
    schemaVersion: 1,
    revision: 0,
    completedRevision: 0,
    cleanupHighWatermark: 0,
    deviceId: 'test-device',
    deviceName: '测试设备',
    totalCount: 0,
    pendingCount: 0,
    uploadingCount: 0,
    pausedCount: 0,
    completedCount: 0,
    failedCount: 0,
    waitingCleanupCount: 0,
    localDeletedCount: 0,
    unfinishedUploadedBytes: 0,
    unfinishedTotalBytes: 0,
  );

  @override
  void setSummaryListener(void Function(BackupSummaryDto summary)? listener) {}

  @override
  Future<BackupSummaryDto> summary() async => backupSummary;

  @override
  Future<BackupSummaryDto> initialize(Map<Object?, Object?> request) async =>
      backupSummary;

  @override
  Future<void> setAutoEnabled(bool enabled) async {}

  @override
  Future<BackupJobsByPathsDto> jobsForPaths(List<String> paths) async =>
      BackupJobsByPathsDto(
        revision: backupSummary.revision,
        jobs: <BackupJobDto>[],
        missingPaths: paths,
      );

  @override
  Future<BackupCleanupPageDto> cleanupEvents({
    required int afterRevision,
    required int limit,
  }) async => BackupCleanupPageDto(
    latestRevision: afterRevision,
    nextAfterRevision: afterRevision,
    hasMore: false,
    events: <BackupCleanupEventDto>[],
  );

  @override
  Future<void> acknowledgeCleanupEvents(int throughRevision) async {}

  @override
  Future<bool> hasPendingJobsOutsideDestination(String computerId) async =>
      false;

  @override
  Future<String?> loadAccessKey() async => null;

  @override
  Future<bool> isWifiConnected() async => true;

  @override
  Future<void> saveConnection(Map<Object?, Object?> connection) async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> enqueueJob(Map<Object?, Object?> request) async {}

  @override
  Future<void> enqueueJobs(List<Map<Object?, Object?>> requests) async {}

  @override
  Future<void> requeueJob(String jobId, {bool manual = false}) async {}

  @override
  Future<void> cancelJob(String jobId) async {}

  @override
  Future<void> updateRetentionSchedule(Map<Object?, Object?> request) async {}

  @override
  Future<Map<Object?, Object?>?> reclaimStorageIfNeeded() async {
    storageCheckCalls++;
    if (reclaimResults.isNotEmpty) return reclaimResults.removeAt(0);
    final Completer<Map<Object?, Object?>?>? pending = pendingStorageCheck;
    if (pending != null) return pending.future;
    return <Object?, Object?>{
      'availableBytes': 4 * 1024 * 1024 * 1024,
      'availableBytesBefore': 4 * 1024 * 1024 * 1024,
      'freedBytes': 0,
      'deletedCount': 0,
      'warning': false,
      'insufficient': false,
    };
  }

  @override
  Future<Map<Object?, Object?>?> getNetworkDiagnostics() async => null;

  @override
  Future<void> dispose() async {}
}

class _FakeSpeechSink implements SpeechPromptSink {
  bool _enabled = true;
  final List<SpeechPrompt> prompts = <SpeechPrompt>[];
  int get stopCount =>
      prompts.where((p) => p == SpeechPrompt.recordingStopped).length;
  int clears = 0;
  int beeps = 0;

  @override
  bool get enabled => _enabled;
  @override
  Future<void> setEnabled(bool value) async => _enabled = value;
  @override
  void enqueue(SpeechPrompt prompt, {String? incidentKey}) {
    prompts.add(prompt);
  }

  @override
  Future<void> preview() async {}
  @override
  void playShortBeep() => beeps++;
  @override
  void resetIncidents() {}
  @override
  void resolveIncident(String incidentKey) => resolved.add(incidentKey);
  final resolved = <String>[];
  @override
  Future<void> clear() async {
    clears++;
  }
  @override
  Future<void> dispose() async {}
}

class _FakeMaxVolumeSink implements MaxVolumeSink {
  @override
  Future<void> beginSession() async {}
  @override
  Future<void> endSession() async {}
  @override
  Future<void> disable() async {}
  @override
  Future<void> boost() async {}
  @override
  Future<void> dispose() async {}
}

class _FakeOrderReceiverSink implements OrderInfoReceiverSink {
  final Map<String, Completer<OrderInfo?>> pendingLookups =
      <String, Completer<OrderInfo?>>{};
  final Map<String, OrderInfo?> lookupResults = <String, OrderInfo?>{};
  final Map<String, Object> lookupErrors = <String, Object>{};
  final List<String> lookupCalls = <String>[];

  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
  @override
  OrderInfoReceiverSnapshot get snapshot => const OrderInfoReceiverSnapshot();
  @override
  Stream<OrderInfo> get received => pushes.stream;
  final pushes = StreamController<OrderInfo>.broadcast();
  @override
  Future<void> initialize() async {}
  @override
  Future<void> retry() async {}
  @override
  Future<OrderInfo?> lookup(String trackingNumber) async {
    lookupCalls.add(trackingNumber);
    final Object? error = lookupErrors[trackingNumber];
    if (error != null) throw error;
    final Completer<OrderInfo?>? pending = pendingLookups[trackingNumber];
    if (pending != null) return pending.future;
    return lookupResults[trackingNumber];
  }

  @override
  Future<void> setBackgroundKeepAlive(bool enabled) async {
    if (enabled && failKeep) throw PlatformException(code: 'background_error');
  }

  bool failKeep = false;

  @override
  Future<void> dispose() => pushes.close();
}

class _FakeWatermarkSink implements VideoWatermarkSink {
  int applyCalls = 0;

  @override
  Future<String> apply({
    required String inputPath,
    required DateTime startedAt,
    required String trackingNumber,
    RecordingVideoCodec videoCodec = RecordingVideoCodec.hevc,
  }) async {
    applyCalls++;
    return inputPath;
  }
}

class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late _FakeCameraPlatform camera;
  late _FakeBackupPlatform backupPlatform;
  late _TrackingSessionRepository repository;
  late _FakeOrderReceiverSink orderReceiver;
  late _FakeSpeechSink speech;
  late _TrackingDiagnosticsLogService runtimeLog;
  late _FakeWatermarkSink watermarkSink;
  late PackingSessionController controller;

  setUp(() async {
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    root = await Directory.systemTemp.createTemp('packing-proof-alternating-');
    camera = _FakeCameraPlatform();
    backupPlatform = _FakeBackupPlatform();
    repository = _TrackingSessionRepository(rootDirectory: root);
    await repository.saveCourierRules(
      CourierRules(ids: {'sf', 'jd'}, custom: r'^(YT\d{12}|QR\d{11})$', enabled: true),
    );
    camera.sharedFileMigrationPaused = () => repository.migrationPaused;
    orderReceiver = _FakeOrderReceiverSink();
    speech = _FakeSpeechSink();
    runtimeLog = _TrackingDiagnosticsLogService(root: root);
    watermarkSink = _FakeWatermarkSink();
    controller = PackingSessionController(
      repository: repository,
      speechService: speech,
      maxVolumeService: _FakeMaxVolumeSink(),
      lanBackupService: LanBackupService(platform: backupPlatform),
      orderInfoReceiver: orderReceiver,
      videoWatermarkService: watermarkSink,
      runtimeLog: runtimeLog,
      capabilities: const PlatformCapabilities(<PlatformCapability>{
        PlatformCapability.continuousCameraRecording,
        PlatformCapability.orderInfoReceiver,
        PlatformCapability.cameraCapabilityNegotiation,
      }),
      cameraService: ContinuousCameraService(platform: camera),
      cameraServiceFactory: () => ContinuousCameraService(platform: camera),
    );
  });

  tearDown(() async {
    await controller.shutdown();
    controller.dispose();
    WakelockPlusPlatformInterface.instance = MethodChannelWakelockPlus();
    if (await root.exists()) {
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        // 临时目录清理失败不阻塞测试。
      }
    }
  });

  const a = 'YT123456789011', b = 'YT123456789012';
  Future<void> prepare(
    WidgetTester t, {
    WorkMode mode = WorkMode.continuousScan,
  }) async {
    camera.fullSupported = true;
    await t.runAsync(() async {
      await controller.initialize();
      await controller.retryCapabilityProbe();
      await controller.setWorkMode(mode);
    });
    await _waitForStop(t, controller.startWork());
    expect(controller.isWorking, isTrue);
  }

  Future<void> clean(WidgetTester t) async {
    await _stopWorkIfNeeded(t, controller);
    await t.pump(const Duration(seconds: 6));
    await t.runAsync(() => controller.shutdown());
    await t.pump();
  }

  Future<bool> send(WidgetTester t, String code, {bool validate = true}) async {
    final f = controller.submitExternalTrackingNumber(code, validate: validate);
    await _waitForStop(t, f);
    return f;
  }

  Future<void> startA(
    WidgetTester t, {
    WorkMode mode = WorkMode.continuousScan,
  }) async {
    await prepare(t, mode: mode);
    expect(await send(t, a), isTrue);
    expect(controller.currentCode, a);
  }

  testWidgets('R01 快速回前台不应由旧后台任务关闭相机', (t) async {
    await startA(t);
    try {
      final gate = camera.pendingStop = Completer<NativeRecordingStop>();
      final hidden = controller.handleInactive();
      await _waitUntil(t, () => camera.stopWorkCalls == 1);
      await _waitForStop(t, controller.handleResumed());
      await _waitForStop(t, controller.setPreviewActive(true));
      gate.complete(
        NativeRecordingStop(
          path: camera.lastPath!,
          startedAt: DateTime.now(),
          endedAt: DateTime.now(),
          watermarkDisposition: NativeWatermarkDisposition.completed,
        ),
      );
      await _waitForStop(t, hidden);
      await t.pump(const Duration(seconds: 2));
      expect(controller.isCameraReady && !controller.isBusy, true);
      expect(camera.stopWorkCalls, 1);
      expect(controller.sessions, hasLength(1));
      camera.pendingStop = null;
      expect(await send(t, b), isTrue);
      expect(controller.currentCode, b);
    } finally {
      await clean(t);
    }
  });

  testWidgets('R02 后台保存失败后恢复应退出保存中', (t) async {
    await startA(t);
    try {
      repository.failSave = true;
      await _waitForStop(t, controller.handleInactive());
      await _waitForStop(t, controller.handleResumed());
      await _waitForStop(t, controller.setPreviewActive(true));
      expect(controller.isBusy, false);
      expect(controller.cameraNotice, contains('保存失败'));
      expect(controller.isCameraReady, isTrue);
      expect(camera.stopWorkCalls, 1);
      expect(File(camera.lastPath!).existsSync(), isTrue);
    } finally {
      await clean(t);
    }
  });

  testWidgets('R03 原生开录结果迟到不能让已停工的控制器进入录制中', (t) async {
    await prepare(t);
    try {
      final gate = camera.open = Completer<void>();
      final f = controller.submitExternalTrackingNumber(a, validate: true);
      await _waitUntil(t, () => camera.startWorkCalls == 1);
      final inactive = controller.handleInactive();
      await t.pump();
      await t.pump(const Duration(milliseconds: 30));
      gate.complete();
      await _waitForStop(t, inactive);
      await _waitForStop(t, f);
      expect(controller.isRecording, false);
      expect(controller.isWorking, false);
      expect(camera.stopWorkCalls, 1);
      expect(controller.sessions.single.displayCode, a);
      expect(await f, isFalse);
    } finally {
      await clean(t);
    }
  });

  testWidgets('R04 开工空间检查返回之前进入后台不能在后台开工', (t) async {
    await t.runAsync(controller.initialize);
    try {
      final gate = backupPlatform.pendingStorageCheck =
          Completer<Map<Object?, Object?>?>();
      final f = controller.startWork();
      await _waitUntil(t, () => backupPlatform.storageCheckCalls > 0);
      await _waitForStop(t, controller.handleInactive());
      gate.complete({'availableBytes': 4 << 30, 'insufficient': false});
      await _waitForStop(t, f);
      expect(controller.isWorking, false);
      expect(camera.startWorkCalls, 0);
      await _waitForStop(t, controller.handleResumed());
      expect(await send(t, b), isTrue);
    } finally {
      await clean(t);
    }
  });

  testWidgets('R05 收单保活失败不能跳过后台停录', (t) async {
    await startA(t);
    try {
      orderReceiver.failKeep = true;
      Object? failure;
      await _waitForStop(
        t,
        controller.handleInactive().catchError((Object e) {
          failure = e;
        }),
      );
      expect(failure, isNull);
      expect(controller.sessions.single.displayCode, a);
      expect(camera.stopWorkCalls, 1);
    } finally {
      orderReceiver.failKeep = false;
      await clean(t);
    }
  });

  testWidgets('R06 原生切段空间不足且回收无效应及时停录', (t) async {
    await startA(t);
    try {
      camera.storageLowSplitsRemaining = 1;
      backupPlatform.reclaimResults.add({
        'availableBytes': 500 << 20,
        'deletedCount': 0,
        'insufficient': true,
        'warning': true,
      });
      await send(t, b);
      await t.pump(const Duration(seconds: 2));
      expect(camera.stopWorkCalls, 1);
      expect(controller.isRecording, isFalse);
      expect(controller.sessions.single.displayCode, a);
      expect(speech.prompts, isNot(contains(SpeechPrompt.segmentSaveFailed)));
    } finally {
      await clean(t);
    }
  });

  testWidgets('R07 轮换模式完成本单失败不应保留工作和巡检', (t) async {
    await t.runAsync(() async {
      await controller.initialize();
      await controller.retryCapabilityProbe();
    });
    await _waitForStop(t, controller.startWork());
    try {
      await send(t, a);
      expect(controller.canFinishCurrentOrder, true);
      repository.failSave = true;
      await _waitForStop(t, controller.finishCurrentOrder());
      final n = backupPlatform.storageCheckCalls;
      await t.pump(const Duration(seconds: 11));
      expect(controller.isWorking, false);
      expect(backupPlatform.storageCheckCalls, n);
      expect(repository.migrationPaused, isFalse);
    } finally {
      await clean(t);
    }
  });

  final refundA = OrderInfo(
    trackingNumber: a,
    orderId: 'A',
    hasRefund: true,
    pushTime: DateTime(2026, 4),
  );
  testWidgets('R08 首单查完至开录返回间的退款推送必须保留', (t) async {
    await prepare(t);
    try {
      final gate = camera.open = Completer<void>();
      orderReceiver.lookupResults[a] = OrderInfo(
        trackingNumber: a,
        orderId: 'A',
        pushTime: DateTime(2026, 1),
      );
      final f = controller.submitExternalTrackingNumber(a, validate: true);
      await _waitUntil(t, () => camera.startWorkCalls == 1);
      expect(orderReceiver.pushes.hasListener, true);
      orderReceiver.pushes.add(refundA);
      await t.pump();
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      gate.complete();
      await _waitForStop(t, f);
      final live = controller.activeOrderInfo?.hasRefund;
      await _waitForStop(t, controller.stopWork());
      final saved = controller.sessions.single.orderInfo?.hasRefund;
      expect(live, true);
      expect(saved, true);
    } finally {
      await clean(t);
    }
  });

  final refundB = OrderInfo(
    trackingNumber: b,
    orderId: 'B',
    hasRefund: true,
    pushTime: DateTime(2026, 4),
  );
  testWidgets('R09 A 归档失败不能丢掉已开录 B 的退款查询', (t) async {
    await startA(t);
    try {
      orderReceiver.lookupResults[b] = refundB;
      repository.failSave = true;
      await send(t, b);
      repository.failSave = false;
      expect(controller.currentCode, b);
      final active = controller.activeOrderInfo?.hasRefund;
      await _waitForStop(t, controller.stopWork());
      final saved = controller.sessions
          .firstWhere((s) => s.displayCode == b)
          .orderInfo
          ?.hasRefund;
      expect(active, true);
      expect(saved, true);
    } finally {
      await clean(t);
    }
  });

  testWidgets('R10 切段抛出异常时外部提交不应返回成功', (t) async {
    await startA(t);
    try {
      camera.failSplit = true;
      final ok = await send(t, b);
      expect(ok, false);
      expect(controller.currentCode, a);
      camera.failSplit = false;
      repository.failSave = true;
      expect(await send(t, b), isTrue);
      expect(controller.currentCode, b);
      repository.failSave = false;
    } finally {
      await clean(t);
    }
  });

  testWidgets('R11 关闭二维码识别后普通网址不应停录', (t) async {
    await startA(t);
    try {
      expect(controller.scanQrCodes, false);
      controller.handleNativeBarcodeFrameForTesting([
        const NativeBarcodeCandidate(
          value: 'https://example.invalid/bus-stop/123',
          area: 400,
          format: 'qr',
        ),
      ]);
      await t.pump(const Duration(seconds: 2));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      expect(camera.stopWorkCalls, 0);
      expect(controller.isRecording, isTrue);
    } finally {
      await clean(t);
    }
  });

  testWidgets('R12 连续扫码中手输小写与相机大写同号不应切段', (t) async {
    await prepare(t);
    try {
      expect(await send(t, a.toLowerCase(), validate: false), true);
      await _confirmBarcode(t, controller, a);
      await t.pump(const Duration(milliseconds: 100));
      expect(controller.currentCode, a.toLowerCase());
      expect(camera.splitCalls, 0);
    } finally {
      await clean(t);
    }
  });

  testWidgets('R13 结束工作后不能让首单查单阻塞新一轮扫码', (t) async {
    await prepare(t);
    try {
      final gate = orderReceiver.pendingLookups[a] = Completer<OrderInfo?>();
      final f = controller.submitExternalTrackingNumber(a, validate: true);
      await _waitUntil(t, () => orderReceiver.lookupCalls.contains(a));
      await _waitForStop(t, controller.stopWork());
      await _waitForStop(t, controller.startWork());
      final second = orderReceiver.pendingLookups[b] = Completer<OrderInfo?>();
      final next = controller.submitExternalTrackingNumber(b, validate: true);
      await _waitUntil(t, () => orderReceiver.lookupCalls.contains(b));
      gate.complete(null);
      await _waitForStop(t, f);
      expect(await send(t, a), isFalse);
      second.complete(null);
      await _waitForStop(t, next);
      expect(await next, isTrue);
      expect(controller.currentCode, b);
    } finally {
      await clean(t);
    }
  });

  testWidgets('R14 短时间连续两个重复运单告警都应按时解除', (t) async {
    await prepare(t);
    try {
      for (final id in [a, b]) {
        repository.pendingDuplicateLookups[id] = Completer<bool>()
          ..complete(true);
        await send(t, id);
      }
      await t.pump(const Duration(seconds: 4));
      expect(
        speech.resolved,
        containsAll(['duplicate-order-number:$a', 'duplicate-order-number:$b']),
      );
      await send(t, a);
      await t.pump();
      expect(
        speech.prompts.where((p) => p == SpeechPrompt.duplicateOrderWarning),
        hasLength(3),
      );
    } finally {
      await clean(t);
    }
  });

  testWidgets('切段后收到的新订单不应写进上一段的数据库记录', (t) async {
    await prepare(t);
    try {
      await _confirmBarcode(t, controller, a);
      await _waitUntil(t, () => controller.currentCode == a);
      final gate = repository.finalizeBlocker = Completer<void>();
      await _confirmBarcode(t, controller, b);
      await _waitUntil(t, () => controller.currentCode == b);
      orderReceiver.pushes.add(
        const OrderInfo(trackingNumber: b, orderId: 'B-ORDER', hasRefund: true),
      );
      await _waitUntil(
        t,
        () => controller.activeOrderInfo?.trackingNumber == b,
      );
      gate.complete();
      await _waitUntil(t, () => controller.sessions.isNotEmpty);
      final page = await t.runAsync(
        () =>
            repository.querySessions(page: 1, pageSize: 5, keyword: 'B-ORDER'),
      );
      final codes = page!.data.map((s) => s.displayCode).toList();
      expect(codes, isEmpty);
      expect(controller.sessions.single.orderInfo, isNull);
    } finally {
      await clean(t);
    }
  });

  testWidgets('结束工作后迟到的订单查询不得重新开录', (t) async {
    await prepare(t);
    final lookup = Completer<OrderInfo?>();
    orderReceiver.pendingLookups[a] = lookup;
    final submitted = controller.submitExternalTrackingNumber(
      a,
      validate: true,
    );
    await _waitUntil(t, () => orderReceiver.lookupCalls.contains(a));
    await _waitForStop(t, controller.stopWorkManually());
    expect(controller.isWorking, isFalse);
    lookup.complete(null);
    await _waitForStop(t, submitted);
    final starts = camera.startWorkCalls;
    await clean(t);
    expect(starts, 0);
  });

  testWidgets('写通知失败不能取消已确认的空间不足状态', (t) async {
    await prepare(t);
    try {
      await _confirmBarcode(t, controller, a);
      await _waitUntil(
        t,
        () => controller.isRecording && controller.currentCode == a,
      );
      repository.failNotice = true;
      backupPlatform.reclaimResults.add({
        'availableBytes': 500 << 20,
        'warning': true,
        'insufficient': true,
        'deletedCount': 0,
      });
      final checked = controller.checkStorageWhileWorkingForTesting();
      await _waitForStop(t, checked);
      final result = await checked;
      expect(result.availableBytes, 500 << 20);
      expect(result.insufficient, true);
      expect(controller.isRecording, false);
    } finally {
      repository.failNotice = false;
      await clean(t);
    }
  });

  testWidgets('后台生命周期连续回调应复用停录操作', (t) async {
    await prepare(t);
    try {
      await _confirmBarcode(t, controller, a);
      await _waitUntil(t, () => controller.currentCode == a);
      expect(shouldSuspendPackingSession(AppLifecycleState.hidden), isTrue);
      expect(shouldSuspendPackingSession(AppLifecycleState.paused), isTrue);
      final gate = camera.pendingStop = Completer<NativeRecordingStop>();
      final hidden = controller.handleInactive();
      await _waitUntil(t, () => camera.stopWorkCalls == 1);
      final paused = controller.handleInactive();
      await t.pump();
      await t.pump(const Duration(milliseconds: 30));
      final n = camera.stopWorkCalls;
      gate.complete(
        NativeRecordingStop(
          path: camera.lastPath!,
          startedAt: DateTime.now(),
          endedAt: DateTime.now(),
          watermarkDisposition: NativeWatermarkDisposition.completed,
        ),
      );
      await _waitForStop(t, Future.wait([hidden, paused]));
      expect(n, 1);
      expect(camera.stopWorkCalls, 1);
      expect(controller.sessions, hasLength(1));
    } finally {
      await clean(t);
    }
  });

  testWidgets('辅助查单异常不应中断首次开录', (t) async {
    await prepare(t);
    try {
      orderReceiver.lookupErrors[a] = PlatformException(code: 'lookup_failed');
      final f = controller.submitExternalTrackingNumber(a, validate: true);
      await _waitForStop(t, f);
      expect(camera.startWorkCalls, 1);
      expect(await f, true);
      expect(controller.currentCode, a);
      expect(runtimeLog.kinds, contains('barcode_order_lookup_failed'));
    } finally {
      await clean(t);
    }
  });

  testWidgets('手动提交开录失败时不报告成功', (t) async {
    await prepare(t);
    try {
      camera.failStart = true;
      final result = controller.submitExternalTrackingNumber(a, validate: true);
      await _waitForStop(t, result);
      expect(await result, isFalse);
      expect(controller.isRecording, isFalse);
    } finally {
      await clean(t);
    }
  });

  testWidgets('等待扫码时 START 开录异常应回到等待并能重试', (t) async {
    await prepare(t);
    try {
      camera.failStart = true;
      final start = controller.submitExternalTrackingNumber('START', validate: true);
      await _waitForStop(t, start);
      expect(await start, isFalse);
      expect(controller.phase, PackingSessionPhase.waitingForBarcode);
      expect(controller.isBusy, isFalse);
      expect(controller.errorMessage, isNotNull);
      camera.failStart = false;
      final retry = controller.submitExternalTrackingNumber(a, validate: true);
      await _waitForStop(t, retry);
      expect(await retry, isTrue);
      expect(controller.currentCode, a);
      expect(controller.errorMessage, isNull);
    } finally {
      await clean(t);
    }
  });

  testWidgets('收尾失败退出工作应停止空间巡检', (t) async {
    await prepare(t, mode: WorkMode.recordThenScan);
    try {
      await _confirmBarcode(t, controller, 'SKU-RED');
      await _waitUntil(t, () => controller.isRecording);
      repository.failSave = true;
      await _confirmBarcode(t, controller, a);
      await _waitUntil(t, () => !controller.isWorking);
      final n = backupPlatform.storageCheckCalls;
      await t.pump(const Duration(seconds: 11));
      expect(backupPlatform.storageCheckCalls, n);
    } finally {
      await clean(t);
    }
  });

  testWidgets('旧查询结果不应覆盖最新退款推送', (t) async {
    await prepare(t);
    try {
      await _confirmBarcode(t, controller, a);
      await _waitUntil(t, () => controller.currentCode == a);
      final gate = repository.pendingDuplicateLookups[b] = Completer<bool>();
      orderReceiver.lookupResults[b] = OrderInfo(
        trackingNumber: b,
        orderId: 'B',
        hasRefund: false,
        pushTime: DateTime(2026, 1),
      );
      final split = controller.submitExternalTrackingNumber(b, validate: true);
      await _waitUntil(
        t,
        () => controller.currentCode == b && controller.sessions.isNotEmpty,
      );
      orderReceiver.pushes.add(
        OrderInfo(
          trackingNumber: b,
          orderId: 'B',
          hasRefund: true,
          pushTime: DateTime(2026, 2),
        ),
      );
      await _waitUntil(t, () => controller.activeOrderInfo?.hasRefund == true);
      gate.complete(false);
      await _waitForStop(t, split);
      expect(controller.activeOrderInfo?.hasRefund, true);
    } finally {
      await clean(t);
    }
  });

  testWidgets('后置打单关联面单时应保留已有退款信息', (t) async {
    await prepare(t, mode: WorkMode.recordThenScan);
    repository.pendingDuplicateLookups[a] = Completer<bool>()..complete(true);
    orderReceiver.lookupResults[a] = const OrderInfo(
      trackingNumber: a,
      hasRefund: true,
    );
    try {
      await _confirmBarcode(t, controller, 'SKU-RED');
      await _waitUntil(t, () => controller.isRecording);
      await _confirmBarcode(t, controller, a);
      await _waitUntil(
        t,
        () => controller.sessions.isNotEmpty && !controller.isBusy,
      );
      expect(repository.duplicateLookupCalls, [a]);
      expect(orderReceiver.lookupCalls, [a]);
      expect(speech.prompts, contains(SpeechPrompt.duplicateOrderWarning));
      final s = controller.sessions.single;
      expect(s.displayCode, a);
      expect(s.orderInfo?.hasRefund, true);
    } finally {
      await clean(t);
    }
  });

  testWidgets('后置打单查单超时仍按设置停录并保存面单', (t) async {
    await prepare(t, mode: WorkMode.recordThenScan);
    orderReceiver.pendingLookups[a] = Completer<OrderInfo?>();
    try {
      await _confirmBarcode(t, controller, 'SKU-RED');
      await _waitUntil(t, () => controller.isRecording);
      await _confirmBarcode(t, controller, a);
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(camera.stopWorkCalls, 1);
      await t.pump(const Duration(seconds: 1));
      await _waitUntil(t, () => controller.sessions.isNotEmpty);
      expect(controller.sessions.single.displayCode, a);
      expect(controller.sessions.single.orderInfo, isNull);
    } finally {
      await clean(t);
    }
  });

  testWidgets('手动停录后未离开画面的面单不应重新开录', (t) async {
    await prepare(t);
    try {
      await _confirmBarcode(t, controller, a);
      await _waitUntil(t, () => controller.currentCode == a);
      await _waitForStop(t, controller.stopWorkManually());
      expect(controller.isWorking, isFalse);
      await _waitUntil(t, () => camera.workScanEnabled);
      await _confirmBarcode(t, controller, a);
      expect(runtimeLog.kinds, isNot(contains('idle_scan_start_work')));
      expect(camera.startWorkCalls, 1);
      await _confirmBarcode(t, controller, b);
      await _waitUntil(t, () => controller.currentCode == b);
      expect(camera.startWorkCalls, 2);
    } finally {
      await clean(t);
    }
  });

  test('多轮回收应报告累计数量，不能假定所有录像均已备份', () async {
    await controller.initialize();
    backupPlatform.reclaimResults.addAll([
      {
        'availableBytes': 800 << 20,
        'deletedCount': 2,
        'freedBytes': 200 << 20,
        'insufficient': true,
        'warning': true,
      },
      {
        'availableBytes': 4 << 30,
        'deletedCount': 3,
        'freedBytes': 3296 << 20,
        'insufficient': false,
        'warning': false,
      },
    ]);
    await controller.startWork();
    await controller.stopWork();
    final text = controller.takeStorageNoticeForDisplay()!.message;
    expect(text, contains('5 个'));
    expect(text, contains('3.4GB'));
    expect(text, contains('可能包含未备份录像'));
    backupPlatform.reclaimResults.add({
      'availableBytes': 4 << 30,
      'deletedCount': 1,
      'freedBytes': 64 << 20,
    });
    await controller.startWork();
    await controller.stopWork();
    final next = controller.takeStorageNoticeForDisplay()!.message;
    expect(next, contains('1 个录像'));
    expect(next, contains('64MB'));
    expect(text, isNot(contains('5 个已备份录像')));
  });

  test('启动失败的空间提醒不应污染下一次正常工作', () async {
    await repository.saveSettings(
      (await repository.loadSettings()).copyWith(
        storagePressurePolicy: StoragePressurePolicy.preserveFootage,
      ),
    );
    await controller.initialize();
    backupPlatform.reclaimResults.add({
      'availableBytes': 800 << 20,
      'deletedCount': 0,
      'insufficient': true,
      'warning': true,
    });
    await controller.startWork();
    expect(controller.isWorking, isFalse);
    expect(controller.errorMessage, contains('当前无法录制'));
    expect(speech.prompts, isNot(contains(SpeechPrompt.storageInsufficient)));
    expect((await repository.loadSettings()).storageNoticeState.pending, isNull);
    await controller.startWork();
    expect(controller.isWorking, isTrue);
    await controller.stopWork();
    final text = controller.takeStorageNoticeForDisplay()?.message;
    expect(text, isNull);
  });

  test('首次探测锁定轮换模式并下发原生模式与一次性说明', () async {
    await controller.initialize();
    expect(controller.capabilityMode, CameraCapabilityMode.full);

    await controller.retryCapabilityProbe();

    expect(controller.capabilityMode, CameraCapabilityMode.alternating);
    expect(controller.phase, PackingSessionPhase.ready);
    expect(camera.lastMode, 'alternating');
    expect(controller.takeCapabilityNoticeForDisplay(), isNotNull);
    expect(controller.capabilityStatusText, contains('不扫码'));
    expect(controller.capabilityProbedAtMs, greaterThan(0));

    // 未工作时完成本单是安全的空操作。
    await controller.finishCurrentOrder();
    expect(controller.phase, PackingSessionPhase.ready);
    expect(controller.isWorking, isFalse);
  });

  test('手动选择工作模式即时下发并写进设置', () async {
    await controller.initialize();

    await controller.setCameraCapabilityPreference(
      CameraCapabilityPreference.alternating,
    );

    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.alternating,
    );
    expect(controller.capabilityMode, CameraCapabilityMode.alternating);
    expect(camera.lastMode, 'alternating');

    await controller.setCameraCapabilityPreference(
      CameraCapabilityPreference.full,
    );

    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.full,
    );
    expect(camera.lastMode, 'full');
  });

  test('发货和退货分别保存工作模式，切换操作模式时同步原生相机', () async {
    await controller.initialize();

    await controller.setCameraCapabilityPreferenceFor(
      RecordingOperationMode.returnGoods,
      CameraCapabilityPreference.alternating,
    );
    expect(
      controller.cameraCapabilityPreferenceFor(RecordingOperationMode.shipping),
      CameraCapabilityPreference.full,
    );
    expect(
      controller.cameraCapabilityPreferenceFor(
        RecordingOperationMode.returnGoods,
      ),
      CameraCapabilityPreference.alternating,
    );
    expect(controller.capabilityMode, CameraCapabilityMode.full);
    expect(camera.lastMode, 'full');

    await controller.setOperationMode(RecordingOperationMode.returnGoods);
    expect(controller.operationMode, RecordingOperationMode.returnGoods);
    expect(controller.capabilityMode, CameraCapabilityMode.alternating);
    expect(camera.lastMode, 'alternating');

    await controller.setCameraCapabilityPreferenceFor(
      RecordingOperationMode.shipping,
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(controller.capabilityMode, CameraCapabilityMode.alternating);
    expect(camera.lastMode, 'alternating');

    await controller.setOperationMode(RecordingOperationMode.shipping);
    expect(controller.operationMode, RecordingOperationMode.shipping);
    expect(controller.capabilityMode, CameraCapabilityMode.encoderAnalysis);
    expect(camera.lastMode, 'encoder_analysis');

    final AppSettings settings = await repository.loadSettings();
    expect(
      settings.shippingCameraCapabilityPreference,
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(
      settings.returnCameraCapabilityPreference,
      CameraCapabilityPreference.alternating,
    );
  });

  test('指令码切换发货退货时应用各自工作模式', () async {
    await controller.initialize();
    await controller.setCameraCapabilityPreferenceFor(
      RecordingOperationMode.returnGoods,
      CameraCapabilityPreference.alternating,
    );
    await controller.setCameraCapabilityPreferenceFor(
      RecordingOperationMode.shipping,
      CameraCapabilityPreference.full,
    );
    await controller.startWork();

    expect(controller.isWorking, isTrue);
    expect(controller.isRecording, isFalse);
    await controller.setScanBeepEnabled(true);
    await controller.submitExternalTrackingNumber('BACK', validate: false);
    expect(speech.beeps, 0);

    expect(controller.operationMode, RecordingOperationMode.returnGoods);
    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.alternating,
    );
    expect(controller.capabilityMode, CameraCapabilityMode.alternating);
    expect(camera.lastMode, 'alternating');

    await controller.submitExternalTrackingNumber('SHIP', validate: false);
    expect(speech.beeps, 0);

    expect(controller.operationMode, RecordingOperationMode.shipping);
    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.full,
    );
    expect(controller.capabilityMode, CameraCapabilityMode.full);
    expect(camera.lastMode, 'full');
  });

  test('录像期间忽略工作模式切换，避免中断当前录制', () async {
    await controller.initialize();
    await controller.setCameraCapabilityPreference(
      CameraCapabilityPreference.encoderAnalysis,
    );
    await controller.startWork();

    expect(controller.isWorking, isTrue);
    await controller.setCameraCapabilityPreference(
      CameraCapabilityPreference.alternating,
    );

    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(controller.capabilityMode, CameraCapabilityMode.encoderAnalysis);
    expect(camera.lastMode, 'encoder_analysis');
  });

  testWidgets('开始录制入口立即开录，无面单时按日期时间命名', (
    WidgetTester tester,
  ) async {
    try {
      await tester.runAsync(controller.initialize);

      await tester.runAsync(() => controller.setScanBeepEnabled(true));
      final Future<void> starting = controller.startRecording();
      expect(speech.beeps, 0);
      await _waitUntil(
        tester,
        () => controller.isRecording,
        reason: '点击开始录像后应立即进入录制',
      );
      await starting;
      expect(speech.beeps, 1);
      await controller.startRecording();
      expect(speech.beeps, 1);

      expect(controller.isWorking, isTrue);
      expect(controller.currentCode, isEmpty);
      expect(camera.startWorkCalls, 1);

      bool stopped = false;
      final Future<RecordingSession?> stopping = controller.stopWork().whenComplete(
        () => stopped = true,
      );
      await _waitUntil(tester, () => stopped, reason: '录像应能正常停止');
      final RecordingSession? saved = await stopping;
      expect(saved, isNotNull);
      expect(
        saved!.filePath,
      matches(RegExp(r'\d{8}_\d{6}_Ship\.mp4$')),
      );
    } finally {
      await _stopWorkIfNeeded(tester, controller);
    }
  });

  testWidgets('START 指令与开始录制按钮使用同一立即开录语义', (
    WidgetTester tester,
  ) async {
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.setScanBeepEnabled(true);
      });

      controller.handleNativeBarcodeFrameForTesting(<NativeBarcodeCandidate>[
        const NativeBarcodeCandidate(value: 'START', area: 100),
      ]);
      await _waitUntil(
        tester,
        () => controller.isRecording,
        reason: 'START 指令应立即开始录像',
      );
      expect(speech.beeps, 1);
      controller.handleNativeBarcodeFrameForTesting(const []);
      await _confirmBarcode(tester, controller, 'START');
      expect(speech.beeps, 1);
      expect(controller.isWorking, isTrue);
      expect(camera.startWorkCalls, 1);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
    }
  });

  test('并发开始工作只允许一次启动且共用存储检查', () async {
    final Completer<Map<Object?, Object?>?> storageCheck =
        Completer<Map<Object?, Object?>?>();
    backupPlatform.pendingStorageCheck = storageCheck;
    try {
      await controller.initialize();

      final Future<void> first = controller.startWork();
      while (backupPlatform.storageCheckCalls == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(backupPlatform.storageCheckCalls, 1);
      expect(controller.isBusy, isTrue);
      expect(controller.phase, PackingSessionPhase.starting);

      final Future<void> duplicate = controller.startWork();
      await duplicate;
      expect(backupPlatform.storageCheckCalls, 1);
      expect(
        runtimeLog.events.where((event) => event.kind == 'start_work'),
        hasLength(1),
      );

      storageCheck.complete(<Object?, Object?>{
        'availableBytes': 4 * 1024 * 1024 * 1024,
        'availableBytesBefore': 4 * 1024 * 1024 * 1024,
        'freedBytes': 0,
        'deletedCount': 0,
        'warning': false,
        'insufficient': false,
      });
      await first;

      expect(controller.isWorking, isTrue);
      expect(controller.phase, PackingSessionPhase.waitingForBarcode);
      expect(camera.startWorkCalls, 0);
      expect(
        runtimeLog.events.where((event) => event.kind == 'start_work_done'),
        hasLength(1),
      );
    } finally {
      if (!storageCheck.isCompleted) {
        storageCheck.complete(null);
      }
      if (controller.isWorking) await controller.stopWork();
    }
  });

  test('并发存储检查等待同一结果而不是伪造空间充足', () async {
    final Completer<Map<Object?, Object?>?> storageCheck =
        Completer<Map<Object?, Object?>?>();
    backupPlatform.pendingStorageCheck = storageCheck;

    final Future<StorageSpaceResult> first = controller
        .checkStorageForTesting();
    while (backupPlatform.storageCheckCalls == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final Future<StorageSpaceResult> second = controller
        .checkStorageForTesting();

    storageCheck.complete(<Object?, Object?>{
      'availableBytes': 900 * 1024 * 1024,
      'availableBytesBefore': 900 * 1024 * 1024,
      'freedBytes': 0,
      'deletedCount': 0,
      'warning': true,
      'insufficient': true,
    });
    final List<StorageSpaceResult> results = await Future.wait(
      <Future<StorageSpaceResult>>[first, second],
    );

    expect(results.map((result) => result.insufficient), <bool>[true, true]);
    expect(results.map((result) => result.availableBytes), <int>[
      900 * 1024 * 1024,
      900 * 1024 * 1024,
    ]);
    expect(backupPlatform.storageCheckCalls, 1);
  });

  test('工作模式写进设置：新会话沿用用户选过的模式', () async {
    await controller.initialize();
    await controller.setCameraCapabilityPreference(
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.encoderAnalysis,
    );

    camera.lastInitializeMode = 'stale';
    final PackingSessionController second = PackingSessionController(
      repository: testRepository(root),
      speechService: _FakeSpeechSink(),
      maxVolumeService: _FakeMaxVolumeSink(),
      orderInfoReceiver: _FakeOrderReceiverSink(),
      videoWatermarkService: _FakeWatermarkSink(),
      capabilities: const PlatformCapabilities(<PlatformCapability>{
        PlatformCapability.continuousCameraRecording,
        PlatformCapability.cameraCapabilityNegotiation,
      }),
      cameraService: ContinuousCameraService(platform: camera),
    );
    addTearDown(() async {
      await second.shutdown();
      second.dispose();
    });

    await second.initialize();

    expect(
      second.cameraCapabilityPreference,
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(second.capabilityMode, CameraCapabilityMode.encoderAnalysis);
    expect(camera.lastInitializeMode, 'encoder_analysis');
  });

  test('原生自动降级只更新当前业务模式，下次启动沿用该模式设置', () async {
    await controller.initialize();

    controller.handleNativeRecordingFallbackForTesting(<String, Object?>{
      'mode': 'encoder_analysis',
      'phase': 'stall_during_recording',
    });
    await pumpEventQueue();
    expect(controller.capabilityMode, CameraCapabilityMode.encoderAnalysis);
    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(
      (await repository.loadSettings()).cameraCapabilityPreference,
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(
      controller.cameraCapabilityPreferenceFor(
        RecordingOperationMode.returnGoods,
      ),
      CameraCapabilityPreference.full,
    );

    camera.lastInitializeMode = 'stale';
    final PackingSessionController second = PackingSessionController(
      repository: testRepository(root),
      speechService: _FakeSpeechSink(),
      maxVolumeService: _FakeMaxVolumeSink(),
      orderInfoReceiver: _FakeOrderReceiverSink(),
      videoWatermarkService: _FakeWatermarkSink(),
      capabilities: const PlatformCapabilities(<PlatformCapability>{
        PlatformCapability.continuousCameraRecording,
        PlatformCapability.cameraCapabilityNegotiation,
      }),
      cameraService: ContinuousCameraService(platform: camera),
    );
    addTearDown(() async {
      await second.shutdown();
      second.dispose();
    });

    await second.initialize();

    expect(
      second.cameraCapabilityPreference,
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(second.capabilityMode, CameraCapabilityMode.encoderAnalysis);
    expect(camera.lastInitializeMode, 'encoder_analysis');
  });

  test('真降级后选择落到「不预览」，用户还能手动改回完整模式', () async {
    await controller.initialize();
    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.full,
    );

    controller.handleNativeRecordingFallbackForTesting(<String, Object?>{
      'mode': 'encoder_analysis',
      'phase': 'stall_during_recording',
    });
    await pumpEventQueue();

    // 用户要的是完整模式，原生真的降级：选择落到「不预览」，界面和实际一致
    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(controller.capabilityMode, CameraCapabilityMode.encoderAnalysis);
    expect(camera.lastMode, 'encoder_analysis');
    expect(controller.cameraNotice, isNotNull);
    expect(
      (await repository.loadSettings()).cameraCapabilityPreference,
      CameraCapabilityPreference.encoderAnalysis,
    );

    // 误判也不要紧：下拉里直接改回完整模式，下一次工作重新按完整模式试
    await controller.setCameraCapabilityPreference(
      CameraCapabilityPreference.full,
    );

    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.full,
    );
    expect(controller.capabilityMode, CameraCapabilityMode.full);
    expect(camera.lastMode, 'full');
    expect(
      (await repository.loadSettings()).cameraCapabilityPreference,
      CameraCapabilityPreference.full,
    );
  });

  test('用户自己选「不预览」不弹硬件限制提示，选择保持不变', () async {
    await controller.initialize();

    await controller.setCameraCapabilityPreference(
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(controller.capabilityMode, CameraCapabilityMode.encoderAnalysis);
    expect(camera.lastMode, 'encoder_analysis');

    // 手动选中的两路会话同样会让原生回传 recordingFallback，
    // 这条事件只是本机限制的补充说明，不能把用户的主动选择当成硬件结论。
    controller.handleNativeRecordingFallbackForTesting(<String, Object?>{
      'mode': 'encoder_analysis',
    });
    await pumpEventQueue();

    expect(
      controller.cameraCapabilityPreference,
      CameraCapabilityPreference.encoderAnalysis,
    );
    expect(controller.cameraNotice, isNull);
  });

  test('历史探测结论不再决定工作模式', () async {
    await controller.initialize();
    await controller.retryCapabilityProbe();
    expect(controller.capabilityMode, CameraCapabilityMode.alternating);
    final int firstProbedAtMs = controller.capabilityProbedAtMs;

    final PackingSessionController second = PackingSessionController(
      repository: testRepository(root),
      speechService: _FakeSpeechSink(),
      maxVolumeService: _FakeMaxVolumeSink(),
      orderInfoReceiver: _FakeOrderReceiverSink(),
      videoWatermarkService: _FakeWatermarkSink(),
      capabilities: const PlatformCapabilities(<PlatformCapability>{
        PlatformCapability.continuousCameraRecording,
        PlatformCapability.cameraCapabilityNegotiation,
      }),
      cameraService: ContinuousCameraService(platform: camera),
    );
    addTearDown(() async {
      await second.shutdown();
      second.dispose();
    });
    await second.initialize();
    // 探测结论只留作诊断：开机一律按默认的「扫码预览」开始，
    // 不再拿历史结论把明明支持的机型锁在降级模式里
    expect(second.cameraCapabilityPreference, CameraCapabilityPreference.full);
    expect(second.capabilityMode, CameraCapabilityMode.full);
    expect(camera.lastInitializeMode, 'full');
    expect(firstProbedAtMs, greaterThan(0));
  });

  test('诊断采样禁止重入且只补跑最新触发', () async {
    await controller.initialize();
    camera.diagnosticsCalls = 0;
    final Completer<void> blocker = Completer<void>();
    camera.diagnosticsBlocker = blocker;

    final Future<void> first = controller.captureCameraDiagnosticsForTesting(
      'first',
    );
    await Future<void>.delayed(Duration.zero);
    await controller.captureCameraDiagnosticsForTesting('stale');
    await controller.captureCameraDiagnosticsForTesting('latest');

    expect(camera.diagnosticsCalls, 1);
    blocker.complete();
    await first;
    expect(camera.diagnosticsCalls, 2);
  });

  test('关闭期间不补跑等待中的诊断采样', () async {
    await controller.initialize();
    camera.diagnosticsCalls = 0;
    final Completer<void> blocker = Completer<void>();
    camera.diagnosticsBlocker = blocker;

    final Future<void> first = controller.captureCameraDiagnosticsForTesting(
      'first',
    );
    await Future<void>.delayed(Duration.zero);
    await controller.captureCameraDiagnosticsForTesting('pending');
    final Future<void> shutdown = controller.shutdown();
    blocker.complete();

    await first;
    await shutdown;
    expect(camera.diagnosticsCalls, 1);
  });

  test('开始工作前空间不够会继续回收到够用再开录', () async {
    backupPlatform.reclaimResults.addAll(<Map<Object?, Object?>>[
      <Object?, Object?>{
        'availableBytes': 1 << 30,
        'availableBytesBefore': 1 << 30,
        'freedBytes': 8 << 20,
        'deletedCount': 3,
        'warning': true,
        'insufficient': true,
      },
      <Object?, Object?>{
        'availableBytes': 4 << 30,
        'availableBytesBefore': 1 << 30,
        'freedBytes': 3 << 30,
        'deletedCount': 5,
        'warning': false,
        'insufficient': false,
      },
    ]);

    await controller.initialize();
    await controller.startWork();

    expect(backupPlatform.storageCheckCalls, 2);
    expect(controller.isWorking, isTrue);
    expect(controller.errorMessage, isNull);
    expect(
      runtimeLog.events
          .lastWhere((event) => event.kind == 'start_work_stage_timing')
          .extra['outcome'],
      'success',
    );
  });

  testWidgets('未开始工作时扫到面单直接开始工作并录像', (WidgetTester tester) async {
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
      });
      expect(controller.isWorking, isFalse);
      // 待机状态保持面单识别开启。
      expect(camera.workScanEnabled, isTrue);

      // 同码连续两帧确认后自动开始工作。
      for (int i = 0; i < 2; i++) {
        controller.handleNativeBarcodeFrameForTesting(<NativeBarcodeCandidate>[
          const NativeBarcodeCandidate(
            value: 'YT123456789099',
            area: 200,
            format: 'code128',
          ),
        ]);
        await tester.pump();
      }
      await _waitUntil(
        tester,
        () => camera.startWorkCalls == 1,
        reason: '扫到面单后应自动开始录像',
      );

      expect(controller.isWorking, isTrue);
      expect(camera.startWorkCalls, 1);
      expect(controller.currentCode, 'YT123456789099');
      expect(controller.phase, PackingSessionPhase.recording);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  test('开始工作后忽略二维码并从同帧选择 Code128', () async {
    await controller.initialize();
    await controller.startWork();

    controller.handleNativeBarcodeFrameForTesting(<NativeBarcodeCandidate>[
      const NativeBarcodeCandidate(
        value: 'QR12345678901',
        area: 300,
        format: 'qr',
      ),
    ]);
    expect(controller.candidateCode, isEmpty);
    // 二维码在工作识别中完全静默：不弹提示、不出声，只留诊断日志。
    expect(
      runtimeLog.events.where((event) => event.kind == 'barcode_rejected'),
      isEmpty,
      reason: '静默码制不得产生任何用户提示',
    );
    final ({String kind, Map<String, Object?> extra}) silentEvent = runtimeLog
        .events
        .singleWhere((event) => event.kind == 'barcode_silent');
    expect(silentEvent.extra, <String, Object?>{
      'code': 'QR12345678901',
      'format': 'qr',
      'reason': 'unsupportedFormat',
      'count': 1,
      'frames': 1,
    });
    expect(controller.rejectedBarcodeMessage, isNull);

    controller.handleNativeBarcodeFrameForTesting(<NativeBarcodeCandidate>[
      const NativeBarcodeCandidate(
        value: 'QR12345678901',
        area: 300,
        format: 'qr',
      ),
      const NativeBarcodeCandidate(
        value: 'YT123456789012',
        area: 200,
        format: 'code128',
      ),
    ]);
    expect(controller.candidateCode, 'YT123456789012');
  });

  test('二维码停留画面时静默日志按码节流并累计帧数', () async {
    await controller.initialize();
    await controller.startWork();

    // 面单二维码会一直停在画面里等条形码：逐帧写盘会在十几秒内挤掉整个诊断环。
    for (int i = 0; i < 30; i++) {
      controller.handleNativeBarcodeFrameForTesting(<NativeBarcodeCandidate>[
        const NativeBarcodeCandidate(
          value: 'QR12345678901',
          area: 300,
          format: 'qr',
        ),
      ]);
    }
    expect(
      runtimeLog.events.where((event) => event.kind == 'barcode_silent'),
      hasLength(1),
      reason: '同一个二维码 3 秒内只写一条诊断',
    );

    // 换成另一个静默码立即写盘，并把节流掉的帧数一起带出去。
    controller.handleNativeBarcodeFrameForTesting(<NativeBarcodeCandidate>[
      const NativeBarcodeCandidate(
        value: '6901234567890',
        area: 300,
        format: 'ean13',
      ),
    ]);
    final List<({String kind, Map<String, Object?> extra})> silentEvents =
        runtimeLog.events
            .where((event) => event.kind == 'barcode_silent')
            .toList();
    expect(silentEvents, hasLength(2));
    expect(silentEvents.last.extra['code'], '6901234567890');
    expect(silentEvents.last.extra['format'], 'ean13');
    // 首帧写了 1 条，其余 29 帧被节流，加上本帧共 30。
    expect(silentEvents.last.extra['frames'], 30);
  });

  test('配对时同帧有面单条码也优先试电脑二维码', () async {
    await controller.initialize();
    controller.beginComputerPairing();

    // 运单码排在前面时，只试第一个候选会让这一帧被运单码占住。
    controller.handleNativeBarcodeFrameForTesting(<NativeBarcodeCandidate>[
      const NativeBarcodeCandidate(
        value: 'YT123456789012',
        area: 5000,
        format: 'code128',
      ),
      const NativeBarcodeCandidate(
        value: 'http://192.168.1.20:5280/pair?token=abc',
        area: 100,
        format: 'qr',
      ),
    ]);

    expect(controller.pairingMessage, '已识别电脑二维码，正在连接…');
    controller.cancelComputerPairing();
    await Future<void>.delayed(Duration.zero);
  });

  test('同帧二维码排在指令码前面时指令码仍然生效', () async {
    await controller.initialize();

    // 指令码贴在面单旁边很常见：只看第一个候选会让二维码挡住指令码。
    controller.handleNativeBarcodeFrameForTesting(<NativeBarcodeCandidate>[
      const NativeBarcodeCandidate(
        value: 'https://example.com/label',
        area: 5000,
        format: 'qr',
      ),
      const NativeBarcodeCandidate(value: 'BACK', area: 100, format: 'code128'),
    ]);
    await Future<void>.delayed(Duration.zero);

    expect(controller.operationMode, RecordingOperationMode.returnGoods);
  });

  test('京东同帧裸号面积更大时仍选对应多包裹号', () async {
    await controller.initialize();
    await controller.startWork();
    controller.handleNativeBarcodeFrameForTesting(<NativeBarcodeCandidate>[
      const NativeBarcodeCandidate(
        value: 'JD123456789012',
        area: 300,
        format: 'code128',
      ),
      const NativeBarcodeCandidate(
        value: 'JD123456789012-1-2-',
        area: 200,
        format: 'code128',
      ),
    ]);
    expect(controller.candidateCode, 'JD123456789012-1-2-');
  });

  test('开始工作后接受顺丰 Code39 面单码', () async {
    await controller.initialize();
    await controller.startWork();

    controller.handleNativeBarcodeFrameForTesting(<NativeBarcodeCandidate>[
      const NativeBarcodeCandidate(
        value: 'SF6048285539252',
        area: 200,
        format: 'code39',
      ),
    ]);

    expect(controller.candidateCode, 'SF6048285539252');
    expect(controller.rejectedBarcodeMessage, isNull);
  });

  test('待机扫未选快递静默提示设置入口，不启动录像', () async {
    await controller.initialize();
    await controller.setScanBeepEnabled(true);
    await controller.retryCapabilityProbe();
    controller.handleNativeBarcodeFrameForTesting([
      const NativeBarcodeCandidate(
        value: 'JT1234567890123', area: 200, format: 'code128',
      ),
    ]);
    expect(controller.rejectedBarcodeMessage, contains('极兔速递'));
    expect(controller.rejectedBarcodeMessage, contains('选择快递'));
    expect(controller.isWorking, isFalse);
    expect(camera.startWorkCalls, 0);
    expect(speech.beeps, 0);
  });

  testWidgets('扫码候选和相机开录失败都不响成功提示音', (tester) async {
    camera.failStart = true;
    await tester.runAsync(() async {
      await controller.initialize();
      await controller.setScanBeepEnabled(true);
      await controller.startWork();
    });
    const frame = [
      NativeBarcodeCandidate(value: 'SF1234567890123', area: 100, format: 'code128'),
    ];
    controller.handleNativeBarcodeFrameForTesting(frame);
    expect(controller.candidateCode, 'SF1234567890123');
    expect(speech.beeps, 0);
    controller.handleNativeBarcodeFrameForTesting(frame);
    await _waitUntil(
      tester,
      () => speech.prompts.contains(SpeechPrompt.recordingFailed),
    );
    expect(camera.startWorkCalls, 1);
    expect(controller.isRecording, isFalse);
    expect(speech.beeps, 0);
    await _stopWorkIfNeeded(tester, controller);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('后置打单直接开录后手动停止保留商品和待关联状态', (tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.setWorkMode(WorkMode.recordThenScan);
      });
      await _confirmBarcode(tester, controller, 'START');
      await _waitUntil(tester, () => controller.isRecording);
      await _confirmBarcode(tester, controller, 'RED-XL');
      await _stopWorkIfNeeded(tester, controller);
      expect(controller.sessions.single.pendingWaybill, isTrue);
      expect(controller.sessions.single.markers, isEmpty);
      expect(controller.sessions.single.skus, ['RED-XL']);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 6));
    }
  });

  for (final seconds in [0, 2, 3]) {
    testWidgets('后置打单按设置收尾 $seconds 秒', (tester) async {
      camera.fullSupported = true;
      try {
        await tester.runAsync(() async {
          await controller.initialize();
          await controller.retryCapabilityProbe();
          await controller.setWorkMode(WorkMode.recordThenScan);
          await controller.setPostRollSeconds(seconds);
          expect((await repository.loadSettings()).postRollSeconds, seconds);
        });
        await _confirmBarcode(tester, controller, 'SKU-RED');
        await _waitUntil(tester, () => controller.isRecording);
        await _confirmBarcode(tester, controller, 'SF1234567890123');
        if (seconds > 0) {
          expect(controller.activePostRollSeconds, seconds);
          expect(speech.stopCount, 1);
          expect(controller.cameraNotice, isNot(contains('再录')));
          await tester.pump(Duration(milliseconds: seconds * 1000 - 100));
          expect(camera.stopWorkCalls, 0);
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pump();
        expect(camera.stopWorkCalls, 1);
        await _waitUntil(tester, () => controller.sessions.isNotEmpty);
      } finally {
        await _stopWorkIfNeeded(tester, controller);
        await tester.pump(const Duration(seconds: 6));
      }
    });
  }

  testWidgets('面单收尾期间手动停止会立即接管且只保存一次', (tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.setScanBeepEnabled(true);
        await controller.retryCapabilityProbe();
        await controller.setWorkMode(WorkMode.recordThenScan);
      });
      await _confirmBarcode(tester, controller, 'SKU-RED');
      await _waitUntil(tester, () => controller.isRecording);
      await _confirmBarcode(tester, controller, 'SF1234567890123');
      expect(controller.activePostRollSeconds, 1);
      expect(speech.stopCount, 1);
      final beepsBeforeTap = speech.beeps;
      final stop = controller.stopWorkManually();
      await tester.pump();
      expect(controller.phase, PackingSessionPhase.saving);
      await _waitForStop(tester, stop);
      expect(camera.stopWorkCalls, 1);
      await tester.pump(const Duration(seconds: 2));
      expect(camera.stopWorkCalls, 1);
      expect(speech.stopCount, 1);
      expect(speech.beeps, beepsBeforeTap);
      expect(speech.clears, 0);
      expect(controller.sessions.single.displayCode, 'SF1234567890123');
      expect(controller.isWorking, isFalse);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 6));
    }
  });

  testWidgets('后置打单追加 SKU 后用自定义面单完成同一段录像', (tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.setScanBeepEnabled(true);
        await controller.retryCapabilityProbe();
        await controller.setWorkMode(WorkMode.recordThenScan);
        await controller.setCourierRules(
          CourierRules(ids: {'sf'}, custom: r'^6901234567892$', enabled: true),
        );
      });
      await _confirmBarcode(tester, controller, 'SF1234567890123');
      expect(controller.isWorking, isFalse);
      await _confirmBarcode(tester, controller, 'SKU-RED');
      await _waitUntil(tester, () => controller.isRecording);
      expect(controller.currentCode, isEmpty);
      expect(speech.beeps, 1);
      await _confirmBarcode(tester, controller, 'SKU-STOP-BLUE');
      expect(speech.beeps, 2);
      await controller.submitExternalTrackingNumber('SKU-RED', validate: false);
      await _confirmBarcode(tester, controller, 'https://example.com/ignored');
      expect(speech.beeps, 2);
      await _confirmBarcode(tester, controller, '6901234567892');
      expect(speech.beeps, 3);
      expect(controller.activePostRollSeconds, 1);
      await tester.pump(const Duration(milliseconds: 900));
      expect(controller.isRecording, isTrue);
      expect(camera.stopWorkCalls, 0);
      await _waitUntil(tester, () => controller.sessions.isNotEmpty);
      expect(camera.startWorkCalls, 1);
      expect(camera.splitCalls, 0);
      expect(camera.stopWorkCalls, 1);
      expect(controller.sessions.single.displayCode, '6901234567892');
      expect(controller.sessions.single.skus, ['SKU-RED', 'SKU-STOP-BLUE']);
      await tester.runAsync(() async {
        final page = await repository.querySessions(
          page: 1, pageSize: 5, keyword: 'sku-red',
        );
        expect(page.data.single.displayCode, '6901234567892');
      });
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 6));
    }
  });

  testWidgets('轮换完成本单后面单停留不重录，移开后同号可再录', (tester) async {
    const code = 'SF1234567890123';
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, code);
      await _waitUntil(tester, () => controller.canFinishCurrentOrder);
      final finished = controller.finishCurrentOrder();
      expect(speech.stopCount, 1);
      await _waitUntil(
        tester,
        () => controller.phase == PackingSessionPhase.waitingForBarcode,
      );
      await finished;
      expect(speech.stopCount, 1);
      await _confirmBarcode(tester, controller, code);
      expect(camera.startWorkCalls, 1);
      controller.handleNativeBarcodeFrameForTesting(const []);
      await tester.runAsync(
        () => Future<void>.delayed(BarcodeStabilityTracker.rearmDelay),
      );
      await _confirmBarcode(tester, controller, code);
      await _waitUntil(tester, () => camera.startWorkCalls == 2);
      expect(controller.currentCode, code);
      await _stopWorkIfNeeded(tester, controller);
      expect(speech.stopCount, 2);
      expect(
        controller.sessions.where((s) => s.displayCode == code),
        hasLength(2),
      );
      expect(controller.sessions.map((s) => s.id).toSet(), hasLength(2));
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 6));
    }
  });

  testWidgets('轮换完成本单后扫码枪可立即提交同一单号', (tester) async {
    const code = 'SF1234567890123';
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, code);
      await _waitUntil(tester, () => controller.canFinishCurrentOrder);
      final finished = controller.finishCurrentOrder();
      await _waitUntil(
        tester,
        () => controller.phase == PackingSessionPhase.waitingForBarcode,
      );
      await finished;
      final submitted = controller.submitExternalTrackingNumber(
        code,
        validate: true,
      );
      await _waitUntil(tester, () => controller.isRecording);
      expect(await submitted, isTrue);
      expect(camera.startWorkCalls, 2);
      expect(controller.currentCode, code);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 6));
    }
  });

  testWidgets('停止码保留原文，历史扫码过滤并点选，退出后迟到帧不会开录', (tester) async {
    await tester.runAsync(() async {
      await controller.initialize();
      await controller.setScanBeepEnabled(true);
    });
    String? result;
    var purpose = BarcodeCapturePurpose.stopBarcode;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await Navigator.push<String>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => BarcodeCaptureScreen(
                      controller: controller,
                      purpose: purpose,
                    ),
                  ),
                );
              },
              child: const Text('打开扫码'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开扫码'));
    await tester.pumpAndSettle();
    expect(controller.capturingBarcode, isTrue);
    controller.handleNativeBarcodeFrameForTesting(const [
      NativeBarcodeCandidate(value: 'START', area: 100),
      NativeBarcodeCandidate(value: 'a B', area: 20),
    ]);
    await tester.pumpAndSettle();
    expect(camera.startWorkCalls, 0);
    await tester.tap(find.text('a B'));
    await tester.pumpAndSettle();
    expect(result, 'a B');
    expect(controller.capturingBarcode, isFalse);
    await _confirmBarcode(tester, controller, 'SF1234567890123');
    expect(controller.isWorking, isFalse);
    await tester.tap(find.text('打开扫码'));
    await tester.pumpAndSettle();
    controller.handleNativeBarcodeFrameForTesting(const [
      NativeBarcodeCandidate(value: 'SF1234567890123', area: 50),
      NativeBarcodeCandidate(value: 'SF1234567890123', area: 40),
    ]);
    await tester.pumpAndSettle();
    expect(result, 'SF1234567890123');
    expect(controller.stopBarcode, isEmpty);
    expect(camera.startWorkCalls, 0);
    purpose = BarcodeCapturePurpose.history;
    await tester.tap(find.text('打开扫码'));
    await tester.pumpAndSettle();
    expect(find.text('扫码查录像'), findsOneWidget);
    const qr = NativeBarcodeCandidate(
      value: 'QR12345678901',
      area: 300,
      format: 'qr',
    );
    const first = NativeBarcodeCandidate(
      value: 'YT123456789012',
      area: 200,
      format: 'code128',
    );
    const second = NativeBarcodeCandidate(
      value: 'SF999999999999',
      area: 180,
      format: 'code128',
    );
    controller.handleNativeBarcodeFrameForTesting(const [qr]);
    await tester.pump();
    expect(controller.capturingBarcode, isTrue);
    controller.handleNativeBarcodeFrameForTesting(const [qr, first, second]);
    await tester.pumpAndSettle();
    expect(find.text('请选择要查询的条码'), findsOneWidget);
    expect(speech.beeps, 0);
    expect(find.text(qr.value), findsNothing);
    await tester.tap(find.text(second.value));
    await tester.pumpAndSettle();
    expect(result, second.value);
    expect(speech.beeps, 1);
    await tester.tap(find.text('打开扫码'));
    await tester.pumpAndSettle();
    controller.handleNativeBarcodeFrameForTesting(const [qr, first, first]);
    controller.handleNativeBarcodeFrameForTesting(const [second]);
    await tester.pumpAndSettle();
    expect(result, first.value);
    expect(controller.capturingBarcode, isFalse);
    await _confirmBarcode(tester, controller, first.value);
    expect(controller.isWorking, isFalse);
    expect(controller.candidateCode, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('打开扫码'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(controller.capturingBarcode, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(camera.startWorkCalls, 0);
  });

  for (final (mode, seconds) in [
    (WorkMode.continuousScan, 0),
    (WorkMode.continuousScan, 1),
    (WorkMode.sameCodeStop, 2),
    (WorkMode.recordThenScan, 3),
  ]) {
    testWidgets('${mode.label}手动停止按设置收尾 $seconds 秒', (tester) async {
      camera.fullSupported = true;
      try {
        await tester.runAsync(() async {
          await controller.initialize();
          await controller.retryCapabilityProbe();
          await controller.setWorkMode(mode);
          await controller.setScanBeepEnabled(true);
          await controller.setPostRollSeconds(seconds);
        });
        await _confirmBarcode(
          tester,
          controller,
          mode == WorkMode.recordThenScan ? 'SKU-RED' : 'SF1234567890123',
        );
        await _waitUntil(tester, () => controller.isRecording);
        expect(speech.beeps, 1);
        final stop = controller.stopWorkManually();
        expect(speech.beeps, 2);
        expect(speech.stopCount, 1);
        expect(camera.stopWorkCalls, 0);
        expect(controller.activePostRollSeconds, seconds);
        if (seconds > 0) {
          expect(
            await controller.submitExternalTrackingNumber(
              'SF1234567890124',
              validate: false,
            ),
            isFalse,
          );
          await tester.pump(Duration(milliseconds: seconds * 1000 - 1));
          expect(camera.stopWorkCalls, 0);
          await tester.pump(const Duration(milliseconds: 1));
        }
        await tester.pump();
        expect(controller.phase, PackingSessionPhase.saving);
        await _waitForStop(tester, stop);
        expect(camera.stopWorkCalls, 1);
        expect(controller.activePostRollSeconds, 0);
        expect(speech.beeps, 2);
        expect(speech.stopCount, 1);
        expect(speech.clears, 0);
        expect(controller.sessions, hasLength(1));
      } finally {
        await _stopWorkIfNeeded(tester, controller);
        await tester.pump(const Duration(seconds: 6));
      }
    });
  }

  for (final mode in WorkMode.values) {
    testWidgets('${mode.label}停止条码按设置收尾且只保存一次', (tester) async {
      camera.fullSupported = true;
      try {
        await tester.runAsync(() async {
          await controller.initialize();
          await controller.retryCapabilityProbe();
          await controller.setWorkMode(mode);
          await controller.setStopBarcode('END');
          await controller.setScanBeepEnabled(true);
          await controller.setPostRollSeconds(2);
        });
        await _confirmBarcode(
          tester,
          controller,
          mode == WorkMode.recordThenScan ? 'SKU-RED' : 'SF1234567890123',
        );
        await _waitUntil(tester, () => controller.isRecording);
        expect(speech.beeps, 1);
        const frame = [NativeBarcodeCandidate(value: 'END', area: 100)];
        controller.handleNativeBarcodeFrameForTesting(frame);
        expect(speech.stopCount, 1);
        expect(speech.beeps, 2);
        expect(controller.cameraNotice, isNot(contains('再录')));
        await tester.pump(const Duration(milliseconds: 1900));
        controller.handleNativeBarcodeFrameForTesting(frame);
        expect(camera.stopWorkCalls, 0);
        await tester.pump(const Duration(milliseconds: 100));
        await _waitUntil(tester, () => !controller.isWorking && !controller.isBusy);
        expect(camera.stopWorkCalls, 1);
        expect(speech.stopCount, 1);
        expect(speech.beeps, 2);
        expect(controller.sessions, hasLength(1));
      } finally {
        await _stopWorkIfNeeded(tester, controller);
        await tester.pump(const Duration(seconds: 6));
      }
    });
  }

  testWidgets('连续扫码停止条码优先于自定义面单和同帧普通单，停留不会重录', (tester) async {
    const code = 'SF1234567890123';
    const stop = 'SF1234567890124';
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await repository.saveStopBarcode(stop);
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.setCourierRules(
          CourierRules(ids: {'sf'}, custom: '^$stop\$', enabled: true),
        );
      });
      expect(controller.stopBarcode, stop);
      await _confirmBarcode(tester, controller, stop);
      expect(controller.isWorking, isFalse);
      await _confirmBarcode(tester, controller, code);
      await _waitUntil(tester, () => controller.currentCode == code);
      const frame = [
        NativeBarcodeCandidate(value: 'SF1234567890125', area: 500),
        NativeBarcodeCandidate(value: stop, area: 100),
      ];
      controller.handleNativeBarcodeFrameForTesting(frame);
      await _waitUntil(
        tester,
        () => controller.sessions.isNotEmpty && !controller.isBusy,
      );
      await _confirmBarcode(tester, controller, stop);
      expect(controller.isWorking, isFalse);
      expect(controller.sessions.single.displayCode, code);
      expect(camera.startWorkCalls, 1);
      expect(camera.splitCalls, 0);
      expect(camera.stopWorkCalls, 1);
      // 停录后的存储提醒也会写设置，推进帧直到串行写入完成。
      final clear = controller.setStopBarcode('');
      await _waitUntil(tester, () => controller.stopBarcode.isEmpty);
      await clear;
      await _confirmBarcode(tester, controller, stop);
      await _waitUntil(tester, () => controller.currentCode == stop);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 6));
    }
  });

  testWidgets('摄像头 STOP 指令首次命中立即播报，重复帧和保存不重播', (tester) async {
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.setScanBeepEnabled(true);
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, 'SF1234567890123');
      await _waitUntil(tester, () => controller.isRecording);
      const frame = [NativeBarcodeCandidate(value: 'STOP', area: 100)];
      controller.handleNativeBarcodeFrameForTesting(frame);
      expect(speech.stopCount, 1);
      expect(controller.activePostRollSeconds, 1);
      expect(camera.stopWorkCalls, 0);
      controller.handleNativeBarcodeFrameForTesting(frame);
      await tester.pump(const Duration(seconds: 1));
      await _waitUntil(tester, () => !controller.isWorking && !controller.isBusy);
      expect(camera.stopWorkCalls, 1);
      expect(speech.stopCount, 1);
      expect(speech.clears, 0);
      expect(speech.beeps, 2);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 6));
    }
  });

  testWidgets('手动输入面板开录和停录各响一次，提交停止指令立即播报', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.setScanBeepEnabled(true);
        await controller.startWork();
      });
      bool closed = false;
      Future<void> enter(String value) async {
        closed = false;
        unawaited(
          showManualTrackingSheet(
            tester.element(find.byType(Scaffold)),
            onSubmit: controller.submitExternalTrackingNumber,
            initialValidate: false,
          ).whenComplete(() => closed = true),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), value);
        await tester.testTextInput.receiveAction(TextInputAction.done);
      }

      await enter('SF1234567890123');
      await _waitUntil(tester, () => closed);
      await tester.pumpAndSettle();
      expect(controller.isRecording, isTrue);
      expect(speech.beeps, 1);
      await enter('停止录制');
      expect(speech.beeps, 2);
      expect(speech.stopCount, 1);
      expect(camera.stopWorkCalls, 0);
      await tester.pump(const Duration(seconds: 1));
      await _waitUntil(tester, () => closed);
      await tester.pumpAndSettle();
      expect(speech.beeps, 2);
      expect(speech.stopCount, 1);
      expect(camera.stopWorkCalls, 1);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 6));
    }
  });

  for (final validate in [true, false]) {
    final channel = validate ? '扫码枪' : '手动输入免校验';
    testWidgets('$channel 仅在实际开录、添加 SKU 和停录时响一次', (tester) async {
      camera.fullSupported = true;
      try {
        await tester.runAsync(() async {
          await controller.initialize();
          await controller.retryCapabilityProbe();
          await controller.setWorkMode(WorkMode.recordThenScan);
          await controller.setScanBeepEnabled(true);
          await controller.setSpeechEnabled(false);
        });

        Future<void> submit(String code, int beeps) async {
          bool done = false;
          final result = controller.submitExternalTrackingNumber(
            code,
            validate: validate,
          ).whenComplete(() => done = true);
          await _waitUntil(tester, () => done);
          await result;
          expect(speech.beeps, beeps, reason: code);
        }

        await submit('STOP', 0);
        await submit('SF1234567890123', 0);
        await submit('https://example.com/ignored', 0);
        await submit('SKU-RED', 1);
        expect(controller.isRecording, isTrue);
        await submit('SKU-RED', 1);
        await submit('SKU-BLUE', 2);
        await submit('START', 2);
        await submit('SF1234567890123', 3);
        expect(controller.sessions.single.skus, ['SKU-RED', 'SKU-BLUE']);
        expect(camera.startWorkCalls, 1);
        expect(camera.stopWorkCalls, 1);
      } finally {
        await _stopWorkIfNeeded(tester, controller);
        await tester.pump(const Duration(seconds: 6));
      }
    });
  }

  testWidgets('扫码枪停止条码支持短码，只匹配完整内容，设置可清除', (tester) async {
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.setScanBeepEnabled(true);
        await controller.setStopBarcode(' 12 ');
        final settings = await repository.loadSettings();
        expect(settings.stopBarcode, '12');
        expect(settings.toDiagnosticJson()['stopBarcode'], true);
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, 'SF1234567890123');
      await _waitUntil(tester, () => controller.isRecording);
      bool? accepted;
      final stopped = controller
          .submitExternalTrackingNumber('12', validate: true)
          .then((value) => accepted = value);
      expect(speech.stopCount, 1);
      expect(camera.stopWorkCalls, 0);
      expect(speech.beeps, 2);
      await _waitUntil(tester, () => accepted != null);
      expect(speech.stopCount, 1);
      expect(await stopped, isTrue);
      expect(controller.sessions.single.displayCode, 'SF1234567890123');
      expect(camera.stopWorkCalls, 1);
      expect(controller.isWorking, isFalse);
      await tester.runAsync(() async {
        await controller.setStopBarcode('');
        expect((await repository.loadSettings()).stopBarcode, isEmpty);
      });
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 6));
    }
  });

  testWidgets('连续扫码录制中摄像头重新确认当前面单不停止也不切段', (tester) async {
    const code = 'SF1234567890123';
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.setScanBeepEnabled(true);
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, code);
      await _waitUntil(tester, () => controller.currentCode == code);
      // 等面单离开足够久，确保再次识别会经过录制模式判断。
      controller.handleNativeBarcodeFrameForTesting(const []);
      await tester.runAsync(
        () => Future<void>.delayed(BarcodeStabilityTracker.rearmDelay),
      );
      await _confirmBarcode(tester, controller, code);
      expect(controller.isRecording, isTrue);
      expect(controller.currentCode, code);
      expect(camera.startWorkCalls, 1);
      expect(camera.stopWorkCalls, 0);
      expect(camera.splitCalls, 0);
      expect(speech.beeps, 1);
      await _stopWorkIfNeeded(tester, controller);
      expect(controller.sessions.single.displayCode, code);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('连续扫码重复提交当前单号和包裹别名都不中断', (tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.setScanBeepEnabled(true);
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, 'JD123456789012');
      await _waitUntil(tester, () => controller.currentCode == 'JD123456789012');
      for (final code in ['JD123456789012', 'JD123456789012-1-2-']) {
        expect(await controller.submitExternalTrackingNumber(code, validate: true), isTrue);
        expect(controller.isRecording, isTrue);
        expect(camera.stopWorkCalls, 0);
        expect(camera.splitCalls, 0);
        expect(speech.beeps, 1);
      }
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('同码停录在最后一帧补全包裹号且只保存一个视频', (WidgetTester tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.setScanBeepEnabled(true);
        await controller.retryCapabilityProbe();
        await controller.setWorkMode(WorkMode.sameCodeStop);
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, 'JD123456789012');
      await _waitUntil(
        tester,
        () => camera.startWorkCalls == 1 && controller.isRecording,
      );
      // Both aliases remain the same visible label, so this must not stop it.
      await _confirmBarcode(tester, controller, 'JD123456789012-1-2-');
      expect(camera.stopWorkCalls, 0);
      controller.handleNativeBarcodeFrameForTesting([]);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 3100)),
      );
      expect(speech.stopCount, 0);
      expect(speech.beeps, 1);
      await _confirmBarcode(tester, controller, 'JD123456789012-1-2-');
      expect(speech.stopCount, 1);
      await tester.pump(const Duration(milliseconds: 900));
      expect(camera.stopWorkCalls, 0);
      expect(controller.isRecording, isTrue);
      await _waitUntil(tester, () => controller.sessions.isNotEmpty);
      expect(controller.sessions.single.displayCode, 'JD123456789012-1-2-');
      expect(speech.stopCount, 1);
      expect(camera.splitCalls, 0);
      expect(camera.stopWorkCalls, 1);
      expect(speech.beeps, 2);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('原生录像开始前已暂停旧共享文件迁移', (WidgetTester tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        expect(repository.migrationPaused, isFalse);
        await controller.startWork();
      });
      expect(repository.migrationPaused, isTrue);

      await _confirmBarcode(tester, controller, 'YT123456789019');
      await _waitUntil(
        tester,
        () => camera.startWorkCalls == 1,
        reason: 'native recording should start after barcode confirmation',
      );

      expect(camera.migrationPausedWhenRecordingStarted, isTrue);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('工作期间空间不足会继续回收而不是马上停录', (WidgetTester tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, 'YT123456789011');
      await _waitUntil(
        tester,
        () => controller.currentCode == 'YT123456789011',
        reason: 'first barcode should start the native recording',
      );
      // 巡检第一轮只清掉一部分空间：应当继续清理，而不是立刻停止录像。
      backupPlatform.reclaimResults.addAll(<Map<Object?, Object?>>[
        <Object?, Object?>{
          'availableBytes': 1 << 30,
          'availableBytesBefore': 1 << 30,
          'freedBytes': 700 << 20,
          'deletedCount': 12,
          'warning': true,
          'insufficient': true,
        },
        <Object?, Object?>{
          'availableBytes': 4 << 30,
          'availableBytesBefore': 1 << 30,
          'freedBytes': 3 << 30,
          'deletedCount': 6,
          'warning': false,
          'insufficient': false,
        },
      ]);

      await tester.runAsync(controller.checkStorageWhileWorkingForTesting);

      expect(controller.isWorking, isTrue);
      expect(camera.stopWorkCalls, 0);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  test('清理确实没有进展时才按策略停止录像', () async {
    await controller.initialize();
    await controller.retryCapabilityProbe();
    await controller.startWork();
    backupPlatform.reclaimResults.addAll(<Map<Object?, Object?>>[
      <Object?, Object?>{
        'availableBytes': 1 << 30,
        'availableBytesBefore': 1 << 30,
        'freedBytes': 0,
        'deletedCount': 0,
        'warning': true,
        'insufficient': true,
      },
    ]);

    await controller.checkStorageWhileWorkingForTesting();
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 3));
    while (controller.isWorking && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    expect(controller.isWorking, isFalse);
  });

  testWidgets('切段遇到空间不足会先回收再重试，不中断当前录像', (WidgetTester tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, 'YT123456789011');
      await _waitUntil(
        tester,
        () => controller.currentCode == 'YT123456789011',
        reason: 'first barcode should start the native recording',
      );

      // 下一次切段先被空间拦住：回收出空间后应当自动重试成功，而不是停掉录像。
      camera.storageLowSplitsRemaining = 1;
      backupPlatform.reclaimResults.add(<Object?, Object?>{
        'availableBytes': 4 << 30,
        'availableBytesBefore': 1 << 30,
        'freedBytes': 3 << 30,
        'deletedCount': 4,
        'warning': false,
        'insufficient': false,
      });

      await _confirmBarcode(tester, controller, 'YT123456789012');
      await _waitUntil(
        tester,
        () => camera.splitCalls == 2,
        reason: '回收空间后必须重试原生切段',
      );

      expect(controller.isWorking, isTrue);
      expect(controller.errorMessage, isNull);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('切换条码不等待慢速存储回收', (WidgetTester tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, 'YT123456789011');
      await _waitUntil(
        tester,
        () => controller.currentCode == 'YT123456789011',
        reason: 'first barcode should start the native recording',
      );
      final int checksBeforeSplit = backupPlatform.storageCheckCalls;
      backupPlatform.pendingStorageCheck = Completer<Map<Object?, Object?>?>();

      await _confirmBarcode(tester, controller, 'YT123456789012');
      await _waitUntil(
        tester,
        () => camera.splitCalls == 1,
        reason: 'native split must not await storage reclaim',
      );

      expect(backupPlatform.storageCheckCalls, checksBeforeSplit);
    } finally {
      backupPlatform.pendingStorageCheck = null;
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('开始工作与原生切段只记录无业务标识的聚合阶段耗时', (WidgetTester tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });

      final Map<String, Object?> startWorkTiming = runtimeLog.events
          .lastWhere((event) => event.kind == 'start_work_stage_timing')
          .extra;
      expect(startWorkTiming['outcome'], 'success');
      expect(startWorkTiming['totalMs'], isA<int>());
      expect(
        (startWorkTiming['stagesMs']! as Map).keys,
        containsAll(<String>[
          'storageReclaim',
          'maxVolumeBegin',
          'maxVolumeBoost',
          'wakelock',
          'preview',
          'workScan',
          'orderReceiver',
        ]),
      );

      await _confirmBarcode(tester, controller, 'YT123456789071');
      await _waitUntil(
        tester,
        () => controller.currentCode == 'YT123456789071',
        reason: 'first barcode should emit native start timing',
      );
      await _confirmBarcode(tester, controller, 'YT123456789072');
      await _waitUntil(
        tester,
        () => controller.sessions.isNotEmpty,
        reason: 'second barcode should emit native split timing',
      );

      final List<Map<String, Object?>> nativeTimings = runtimeLog.events
          .where((event) => event.kind == 'native_recording_timing')
          .map((event) => event.extra)
          .toList(growable: false);
      expect(
        nativeTimings.map((timing) => timing['operation']),
        containsAll(<String>['start', 'split']),
      );
      final Map<String, Object?> splitTiming = nativeTimings.lastWhere(
        (timing) => timing['operation'] == 'split',
      );
      expect(splitTiming['outcome'], 'success');
      expect(
        (splitTiming['stagesMs']! as Map).keys,
        containsAll(<String>[
          'recordingPath',
          'nativeSplit',
          'finalizeVideo',
          'persistSession',
        ]),
      );

      for (final event in <Map<String, Object?>>[
        startWorkTiming,
        ...nativeTimings,
      ]) {
        final String encoded = event.toString().toLowerCase();
        expect(encoded, isNot(contains('trackingnumber')));
        expect(encoded, isNot(contains('filepath')));
        expect(encoded, isNot(contains('.mp4')));
        expect(encoded, isNot(contains(root.path.toLowerCase())));
        expect(encoded, isNot(contains('yt12345678907')));
      }
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('原生切段不等待重复单号和订单查询', (WidgetTester tester) async {
    camera.fullSupported = true;
    const String firstCode = 'YT123456789031';
    const String nextCode = 'YT123456789032';
    final Completer<bool> duplicateLookup = Completer<bool>();
    final Completer<OrderInfo?> orderLookup = Completer<OrderInfo?>();
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.setScanBeepEnabled(true);
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, firstCode);
      await _waitUntil(
        tester,
        () => controller.currentCode == firstCode,
        reason: 'first barcode should start the native recording',
      );
      final int recordingStartedBeforeSplit = speech.prompts
          .where(
            (SpeechPrompt prompt) => prompt == SpeechPrompt.recordingStarted,
          )
          .length;
      repository.pendingDuplicateLookups[nextCode] = duplicateLookup;
      orderReceiver.pendingLookups[nextCode] = orderLookup;

      await _confirmBarcode(tester, controller, nextCode);
      await _waitUntil(
        tester,
        () =>
            camera.splitCalls == 1 &&
            controller.currentCode == nextCode &&
            controller.sessions.isNotEmpty,
        reason:
            'native split, marker feedback and old segment persistence must finish while both lookups are pending',
      );

      expect(speech.beeps, 2);
      expect(repository.duplicateLookupCalls, contains(nextCode));
      expect(orderReceiver.lookupCalls, contains(nextCode));
      expect(duplicateLookup.isCompleted, isFalse);
      expect(orderLookup.isCompleted, isFalse);
      expect(controller.currentCode, nextCode);
      expect(
        speech.prompts
            .where(
              (SpeechPrompt prompt) => prompt == SpeechPrompt.recordingStarted,
            )
            .length,
        recordingStartedBeforeSplit + 1,
      );

      duplicateLookup.complete(false);
      orderLookup.complete(null);
      await tester.pump();
    } finally {
      if (!duplicateLookup.isCompleted) duplicateLookup.complete(false);
      if (!orderLookup.isCompleted) orderLookup.complete(null);
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('原生切段辅助查询异常独立降级并记录', (WidgetTester tester) async {
    camera.fullSupported = true;
    const String firstCode = 'YT123456789041';
    const String nextCode = 'YT123456789042';
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, firstCode);
      await _waitUntil(
        tester,
        () => controller.currentCode == firstCode,
        reason: 'first barcode should start the native recording',
      );
      repository.duplicateLookupErrors[nextCode] = StateError(
        'duplicate lookup failed',
      );
      orderReceiver.lookupErrors[nextCode] = StateError('order lookup failed');

      await _confirmBarcode(tester, controller, nextCode);
      await _waitUntil(
        tester,
        () => controller.sessions.isNotEmpty,
        reason: 'successful native split must survive auxiliary lookup errors',
      );
      expect(repository.duplicateLookupCalls, contains(nextCode));
      expect(orderReceiver.lookupCalls, contains(nextCode));
      await tester.pump();
      expect(runtimeLog.kinds, contains('barcode_duplicate_lookup_failed'));
      expect(runtimeLog.kinds, contains('barcode_order_lookup_failed'));

      expect(camera.splitCalls, 1);
      expect(controller.currentCode, nextCode);
      expect(controller.errorMessage, isNull);
      expect(speech.prompts, isNot(contains(SpeechPrompt.segmentSaveFailed)));
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('原生切段用旧订单快照保存旧片段并绑定新订单', (WidgetTester tester) async {
    camera.fullSupported = true;
    const String firstCode = 'YT123456789051';
    const String nextCode = 'YT123456789052';
    const OrderInfo oldOrder = OrderInfo(
      trackingNumber: firstCode,
      orderId: 'ORDER-OLD',
    );
    const OrderInfo newOrder = OrderInfo(
      trackingNumber: nextCode,
      orderId: 'ORDER-NEW',
    );
    final Completer<OrderInfo?> orderLookup = Completer<OrderInfo?>();
    orderReceiver.lookupResults[firstCode] = oldOrder;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, firstCode);
      await _waitUntil(
        tester,
        () => controller.activeOrderInfo?.orderId == oldOrder.orderId,
        reason: 'first segment should bind its order before the split',
      );
      orderReceiver.pendingLookups[nextCode] = orderLookup;

      await _confirmBarcode(tester, controller, nextCode);
      await _waitUntil(
        tester,
        () => camera.splitCalls == 1 && controller.sessions.isNotEmpty,
        reason:
            'native split and old segment persistence should finish before the next order lookup',
      );
      expect(controller.activeOrderInfo, isNull);

      orderLookup.complete(newOrder);
      await _waitUntil(
        tester,
        () =>
            controller.activeOrderInfo?.orderId == newOrder.orderId &&
            controller.sessions.isNotEmpty,
        reason: 'new order should bind after the old segment is persisted',
      );
      final RecordingSession completed = controller.sessions.singleWhere(
        (RecordingSession session) =>
            session.markers.isNotEmpty &&
            session.markers.first.code == firstCode,
      );

      expect(completed.orderInfo?.orderId, oldOrder.orderId);
      expect(controller.activeOrderInfo?.orderId, newOrder.orderId);
    } finally {
      if (!orderLookup.isCompleted) orderLookup.complete(newOrder);
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('结束工作后迟到订单结果不覆盖当前活动订单', (WidgetTester tester) async {
    camera.fullSupported = true;
    const String firstCode = 'YT123456789061';
    const String nextCode = 'YT123456789062';
    final Completer<OrderInfo?> orderLookup = Completer<OrderInfo?>();
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });
      await _confirmBarcode(tester, controller, firstCode);
      await _waitUntil(
        tester,
        () => controller.currentCode == firstCode,
        reason: 'first barcode should start the native recording',
      );
      orderReceiver.pendingLookups[nextCode] = orderLookup;

      await _confirmBarcode(tester, controller, nextCode);
      await _waitUntil(
        tester,
        () =>
            camera.splitCalls == 1 &&
            controller.currentCode == nextCode &&
            controller.sessions.isNotEmpty,
        reason:
            'next writer and old segment persistence should finish before the order lookup',
      );

      // 等待查单时，手动停止仍能进入收尾。
      final stop = controller.stopWorkManually();
      expect(controller.activePostRollSeconds, 1);
      await tester.pump(const Duration(seconds: 1));
      await _waitForStop(tester, stop);
      expect(controller.currentCode, isEmpty);
      expect(controller.activeOrderInfo, isNull);

      orderLookup.complete(
        const OrderInfo(trackingNumber: nextCode, orderId: 'LATE-ORDER'),
      );
      await tester.pump();

      expect(controller.currentCode, isEmpty);
      expect(controller.activeOrderInfo, isNull);
    } finally {
      if (!orderLookup.isCompleted) orderLookup.complete(null);
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('原生存储严重告警只停录一次且关闭不等待挂起任务', (WidgetTester tester) async {
    camera.fullSupported = true;
    await tester.runAsync(() async {
      await controller.initialize();
      await controller.retryCapabilityProbe();
      await controller.startWork();
    });
    await _confirmBarcode(tester, controller, 'YT123456789021');
    await _waitUntil(
      tester,
      () => controller.currentCode == 'YT123456789021',
      reason: 'recording should start before storage critical',
    );
    backupPlatform.pendingStorageCheck = Completer<Map<Object?, Object?>?>();
    camera.pendingStop = Completer<NativeRecordingStop>();
    final int checksBeforeCritical = backupPlatform.storageCheckCalls;

    camera.onStorageCritical!.call();
    camera.onStorageCritical!.call();
    await _waitUntil(
      tester,
      () => camera.stopWorkCalls == 1,
      reason: 'duplicate native callbacks must share one stop operation',
    );
    expect(speech.stopCount, 0);

    final Stopwatch shutdownTime = Stopwatch()..start();
    try {
      await tester.runAsync(
        () => controller.shutdown().timeout(const Duration(seconds: 3)),
      );
      shutdownTime.stop();

      expect(camera.stopWorkCalls, 1);
      expect(backupPlatform.storageCheckCalls - checksBeforeCritical, 1);
      expect(shutdownTime.elapsed, lessThan(const Duration(seconds: 3)));
    } finally {
      if (!camera.pendingStop!.isCompleted) {
        camera.pendingStop!.complete(
          NativeRecordingStop(
            path: camera.lastPath ?? '',
            startedAt: DateTime.now(),
            endedAt: DateTime.now(),
            watermarkDisposition: NativeWatermarkDisposition.completed,
          ),
        );
      }
      if (!backupPlatform.pendingStorageCheck!.isCompleted) {
        backupPlatform.pendingStorageCheck!.complete(<Object?, Object?>{
          'availableBytes': 4 * 1024 * 1024 * 1024,
          'availableBytesBefore': 4 * 1024 * 1024 * 1024,
          'freedBytes': 0,
          'deletedCount': 0,
          'warning': false,
          'insufficient': false,
        });
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
  });

  testWidgets('关闭添加水印后原生要求补录也不再烧录水印', (WidgetTester tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await repository.saveWatermarkEnabled(false);
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });

      expect(controller.watermarkEnabled, isFalse);
      expect(camera.lastInitializeWatermarkEnabled, isFalse);

      // 原生即使上报"需要补录水印"，关闭开关后也直接按最终成片处理。
      camera.stopWatermarkDisposition =
          NativeWatermarkDisposition.postProcessRequired;
      await _confirmBarcode(tester, controller, 'JD123456789012');
      await _waitUntil(
        tester,
        () => camera.startWorkCalls == 1 && controller.isRecording,
      );
      await _stopWorkIfNeeded(tester, controller);
      await _waitUntil(tester, () => controller.sessions.isNotEmpty);
      // 补录水印若被触发会异步落库，这里给后台任务留出调度机会。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );

      expect(
        controller.sessions.single.watermarkStatus,
        WatermarkProcessingStatus.completed,
      );
      expect(watermarkSink.applyCalls, 0);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('保留添加水印时原生要求补录会走水印导出', (WidgetTester tester) async {
    camera.fullSupported = true;
    try {
      await tester.runAsync(() async {
        await controller.initialize();
        await controller.retryCapabilityProbe();
        await controller.startWork();
      });

      expect(controller.watermarkEnabled, isTrue);
      expect(camera.lastInitializeWatermarkEnabled, isTrue);

      camera.stopWatermarkDisposition =
          NativeWatermarkDisposition.postProcessRequired;
      await _confirmBarcode(tester, controller, 'JD123456789012');
      await _waitUntil(
        tester,
        () => camera.startWorkCalls == 1 && controller.isRecording,
      );
      await _stopWorkIfNeeded(tester, controller);
      await _waitUntil(tester, () => watermarkSink.applyCalls == 1);

      expect(watermarkSink.applyCalls, 1);
    } finally {
      await _stopWorkIfNeeded(tester, controller);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  test('运行中关闭添加水印后按关闭状态重建相机', () async {
    camera.fullSupported = true;
    // 切换开关会重建相机（先释放再初始化），所以这里要给出可重建的服务工厂。
    final PackingSessionController reconfiguring = PackingSessionController(
      repository: testRepository(root),
      speechService: _FakeSpeechSink(),
      maxVolumeService: _FakeMaxVolumeSink(),
      orderInfoReceiver: _FakeOrderReceiverSink(),
      videoWatermarkService: _FakeWatermarkSink(),
      capabilities: const PlatformCapabilities(<PlatformCapability>{
        PlatformCapability.continuousCameraRecording,
        PlatformCapability.cameraCapabilityNegotiation,
      }),
      cameraService: ContinuousCameraService(platform: camera),
      cameraServiceFactory: () => ContinuousCameraService(platform: camera),
    );
    addTearDown(() async {
      await reconfiguring.shutdown();
      reconfiguring.dispose();
    });
    await reconfiguring.initialize();
    await reconfiguring.retryCapabilityProbe();
    expect(reconfiguring.watermarkEnabled, isTrue);
    expect(camera.lastInitializeWatermarkEnabled, isTrue);

    await reconfiguring.setWatermarkEnabled(false);

    // 开关一旦关闭，重建后的相机必须收到关闭状态：相机初始化会从设置文件回填
    // 这个开关，回填结果不能把用户刚关闭的水印又打开。
    expect(reconfiguring.watermarkEnabled, isFalse);
    expect(camera.lastInitializeWatermarkEnabled, isFalse);
    expect((await repository.loadSettings()).watermarkEnabled, isFalse);

    await reconfiguring.setWatermarkEnabled(true);

    expect(reconfiguring.watermarkEnabled, isTrue);
    expect(camera.lastInitializeWatermarkEnabled, isTrue);
  });
}

Future<void> _confirmBarcode(
  WidgetTester tester,
  PackingSessionController controller,
  String value,
) async {
  final List<NativeBarcodeCandidate> candidates = <NativeBarcodeCandidate>[
    NativeBarcodeCandidate(value: value, area: 200, format: 'code128'),
  ];
  controller.handleNativeBarcodeFrameForTesting(candidates);
  controller.handleNativeBarcodeFrameForTesting(candidates);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 20));
}

Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 3),
  String? reason,
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue, reason: reason);
}

Future<void> _stopWorkIfNeeded(
  WidgetTester tester,
  PackingSessionController controller,
) async {
  if (!controller.isWorking) return;
  await _waitForStop(tester, controller.stopWork());
}

Future<void> _waitForStop(WidgetTester tester, Future<void> stop) async {
  var completed = false;
  final stopped = stop.whenComplete(() => completed = true);
  await _waitUntil(tester, () => completed, reason: 'should stop recording');
  await stopped;
}
