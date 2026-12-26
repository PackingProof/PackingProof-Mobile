part of 'packing_session_controller.dart';

/// 协调摄像头初始化、能力判定、镜头身份与运行诊断。
mixin _PackingSessionCameraCoordinator on _PackingSessionSettingsCoordinator {
  set _hiddenRemoteRecordingIds(Set<int> value);
  set _nativeCamera(ContinuousCameraService? value);
  ContinuousCameraService Function() get _cameraServiceFactory;
  @override
  ContinuousCameraInitialization? get _nativeInitialization;
  set _nativeInitialization(ContinuousCameraInitialization? value);
  set _cameraController(CameraController? value);
  bool get _supportsCameraCapabilityNegotiation;
  @override
  bool get isCameraReady;
  @override
  bool get isWorking;
  @override
  bool get isBusy;
  set _cameraNotice(String? value);
  set _cameraNoticeWarning(bool value);

  Future<void> _reloadRecentSessions();
  Future<void> _initializeBackgroundServices(AppSettings settings);
  Future<void> _resumeSharedFileMigrationIfIdle();
  Future<void> _disposeCamera();
  void _setCameraError(CameraException error);
  void _speakErrorMessage(String message);

  Future<void> _cameraInitializeTail = Future<void>.value();
  int _pendingCameraInitializations = 0;
  bool _appStartLogged = false;
  List<NativeCameraLens> _backCameraLenses = const <NativeCameraLens>[];
  Timer? _cameraNoticeTimer;
  Timer? _diagnosticsTimer;
  Timer? _microphoneBusyRetryTimer;
  int _microphoneBusyRetries = 0;

  /// 麦克风被其他应用占用时的自动重试节奏：先等 2 秒，再等 6 秒。
  static const List<Duration> _microphoneBusyRetryDelays = <Duration>[
    Duration(seconds: 2),
    Duration(seconds: 6),
  ];
  bool _diagnosticsCaptureRunning = false;
  String? _pendingDiagnosticsTrigger;
  @override
  CameraCapabilityMode _capabilityMode = CameraCapabilityMode.unverified;
  Map<String, Object?>? _capabilityState;
  CameraCapabilityPreference _shippingCapabilityPreference =
      CameraCapabilityPreference.full;
  CameraCapabilityPreference _returnCapabilityPreference =
      CameraCapabilityPreference.full;
  CameraCapabilityPreference _capabilityPreference =
      CameraCapabilityPreference.full;
  bool _capabilityProbeRunning = false;
  // Accessed through the app-support mixin's public projection.
  // ignore: unused_field
  String? _capabilityProbeMessage;
  String? _capabilityNoticeMessage;

  Future<void> initialize({bool force = false}) {
    if (!_appStartLogged) {
      _appStartLogged = true;
      unawaited(_runtimeLog.log(kind: 'app_start'));
    }
    _startCameraDiagnosticsTimer();
    _pendingCameraInitializations++;
    final Future<void> next = _cameraInitializeTail.then(
      (_) => _initializeCamera(force: force),
    );
    final Future<void> tracked = next.whenComplete(
      () => _pendingCameraInitializations--,
    );
    _cameraInitializeTail = tracked.catchError((Object _) {});
    return tracked;
  }

  Future<void> _initializeCamera({required bool force}) async {
    if (_disposed || (!force && isCameraReady)) {
      return;
    }
    final Stopwatch totalStopwatch = Stopwatch()..start();
    final Map<String, int> stageDurationsMs = <String, int>{};
    AppSettings? loadedSettings;
    _setPhase(PackingSessionPhase.initializing);
    _errorMessage = null;

    try {
      await _measureCameraPreparationStage(
        stageDurationsMs,
        'repository',
        _repository.initialize,
      );
      await _measureCameraPreparationStage(
        stageDurationsMs,
        'recentSessions',
        _reloadRecentSessions,
      );
      final AppSettings settings = await _measureCameraPreparationStage(
        stageDurationsMs,
        'settings',
        _repository.loadSettings,
      );
      loadedSettings = settings;
      _workMode = settings.workMode;
      _stopBarcode = settings.stopBarcode;
      _autoDimScreen = settings.autoDimScreen;
      _postRollSeconds = settings.postRollSeconds;
      _operationMode = settings.operationMode;
      _speechEnabled = settings.speechEnabled;
      _orderSpeechEnabled = settings.orderSpeechEnabled;
      _maxVolumeEnabled = settings.maxVolumeEnabled;
      _unbackedRetention = settings.unbackedRetention;
      _backedRetention = settings.backedRetention;
      _returnUnbackedRetention = settings.returnUnbackedRetention;
      _returnBackedRetention = settings.returnBackedRetention;
      _storagePressurePolicy = settings.storagePressurePolicy;
      _recordAudioEnabled = settings.recordAudioEnabled;
      // 诊断：相机初始化会从设置文件回填这个开关，如果和内存里的值不同，
      // 说明有人（多半是不该动的）把它改回去了 —— 记一笔好定位。
      final bool watermarkBeforeInit = _watermarkEnabled;
      _watermarkEnabled = settings.watermarkEnabled;
      if (watermarkBeforeInit != _watermarkEnabled) {
        unawaited(
          _runtimeLog.log(
            kind: 'watermark_flag',
            extra: <String, Object?>{
              'where': 'camera_init_refill',
              'before': watermarkBeforeInit,
              'after': _watermarkEnabled,
            },
          ),
        );
      }
      _manualTrackingValidationEnabled =
          settings.manualTrackingValidationEnabled;
      _shippingCapabilityPreference =
          settings.shippingCameraCapabilityPreference;
      _returnCapabilityPreference = settings.returnCameraCapabilityPreference;
      _capabilityPreference = _cameraCapabilityPreferenceFor(_operationMode);
      _capabilityState = settings.cameraCapabilityState;
      _scanBeepEnabled = settings.scanBeepEnabled;
      _scanQrCodes = settings.scanQrCodes;
      _preferredVideoCodec = settings.preferredVideoCodec;
      _recordingSpec = settings.recordingSpec;
      _availableRecordingSpecs = const <RecordingSpecPreset>[
        RecordingSpecPreset.hd1080p30,
        RecordingSpecPreset.smooth720p30,
      ];
      _recordingOrientation = settings.recordingOrientation;
      _courierRules = settings.courierRules ?? CourierRules.regional();
      if (settings.courierRules == null) {
        await _repository.saveCourierRules(_courierRules);
      }
      _historyPageSize = settings.historyPageSize;
      _hiddenRemoteRecordingIds = Set<int>.of(
        settings.hiddenRemoteRecordingIds,
      );
      await _measureCameraPreparationStage(
        stageDurationsMs,
        'speech',
        () => _speechService.setEnabled(_speechEnabled),
      );
      if (_supportsNativeCamera) {
        final ContinuousCameraService nativeCamera =
            _nativeCamera ?? _cameraServiceFactory();
        nativeCamera.onBarcodeFrame = _processNativeBarcodeFrame;
        nativeCamera.onError = (String message) {
          _errorMessage = message;
          _speakErrorMessage(message);
          unawaited(
            _cameraDiagnostics.recordEvent(
              kind: 'native_error',
              extra: <String, Object?>{'message': message},
            ),
          );
          if (!_disposed) {
            notifyListeners();
          }
        };
        nativeCamera.onStorageCritical = () {
          _runInBackground(_handleNativeStorageCritical());
        };
        nativeCamera.onProbeFinished = _handleNativeProbeFinished;
        nativeCamera.onRecordingFallback = _handleNativeRecordingFallback;
        _nativeCamera = nativeCamera;
        final bool nativePermissionsGranted =
            await _measureCameraPreparationStage(
              stageDurationsMs,
              'permissions',
              () => nativeCamera.ensurePermissions(
                recordAudio: _recordAudioEnabled,
              ),
            );
        if (!nativePermissionsGranted) {
          throw PlatformException(
            code: 'permission_denied',
            message: '需要摄像头和麦克风权限才能工作',
          );
        }
        _nativeInitialization = await _measureCameraPreparationStage(
          stageDurationsMs,
          'nativeCamera',
          () => nativeCamera
              .initialize(
                videoCodec: _preferredVideoCodec,
                recordingSpec: _recordingSpec,
                recordingOrientation: _recordingOrientation,
                capabilityMode: _provisionalCapabilityMode().wireValue,
                watermarkEnabled: _watermarkEnabled,
              )
              .timeout(
                const Duration(seconds: 15),
                onTimeout: () => throw TimeoutException('摄像头初始化超过 15 秒'),
              ),
        );
        final String? codecFallbackReason =
            _nativeInitialization?.codecFallbackReason;
        if (codecFallbackReason != null) {
          developer.log(
            _codecFallbackMessage(codecFallbackReason),
            name: 'PackingProof.Codec',
          );
          unawaited(
            _runtimeLog.log(
              kind: 'codec_fallback',
              extra: <String, Object?>{
                'reason': codecFallbackReason,
                'videoMime': _nativeInitialization?.videoMime,
              },
            ),
          );
          if (_preferredVideoCodec == RecordingVideoCodec.hevc) {
            _preferredVideoCodec = RecordingVideoCodec.h264;
            await _repository.savePreferredVideoCodec(RecordingVideoCodec.h264);
            notifyListeners();
          }
        }
        await _measureCameraPreparationStage(
          stageDurationsMs,
          'cameraLenses',
          _refreshBackCameraLenses,
        );
        await _measureCameraPreparationStage(
          stageDurationsMs,
          'capabilityCache',
          _resolveCameraCapability,
        );
        if (_phase == PackingSessionPhase.error) {
          return;
        }
        _microphoneBusyRetries = 0;
        _microphoneBusyRetryTimer?.cancel();
        _speechService.resetIncidents();
        _setPhase(PackingSessionPhase.ready);
        // 待机状态也保持面单识别：扫到面单直接开始工作。
        unawaited(_syncWorkScanForCamera());
        return;
      }
      final List<CameraDescription> cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw CameraException('NoCamera', '没有检测到可用摄像头');
      }
      final CameraDescription selected = cameras.firstWhere(
        (CameraDescription camera) =>
            camera.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final CameraController controller = CameraController(
        selected,
        ResolutionPreset.veryHigh,
        enableAudio: _recordAudioEnabled,
        fps: PackingSessionController.recordingFps,
        imageFormatGroup: _supportsNativeCamera
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );
      _cameraController = controller;
      await controller.initialize().timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw TimeoutException('摄像头初始化超过 15 秒'),
      );
      await controller.lockCaptureOrientation(DeviceOrientation.portraitUp);
      try {
        await controller.setFlashMode(FlashMode.off);
      } on CameraException {
        // Some tablets and emulators expose a camera without a controllable flash.
      }
      _setPhase(PackingSessionPhase.ready);
      _speechService.resetIncidents();
    } on PlatformException catch (error) {
      _recordInitFailure(error.code, error.message ?? '');
      final bool microphoneBusy = MicrophoneBusyPolicy.matches(error);
      if (microphoneBusy) {
        _errorMessage = MicrophoneBusyPolicy.notice;
      } else {
        _errorMessage = error.code == 'permission_denied'
            ? '需要摄像头${_recordAudioEnabled ? '和麦克风' : ''}权限才能工作\n请允许权限后重试'
            : '摄像头初始化失败，请重试\n${error.message ?? error.code}';
      }
      _setPhase(PackingSessionPhase.error);
      if (microphoneBusy) _speakErrorMessage(MicrophoneBusyPolicy.speechText);
      if (microphoneBusy) _scheduleMicrophoneBusyRetry();
    } on CameraException catch (error) {
      _recordInitFailure(error.code, error.description ?? '');
      _setCameraError(error);
    } on Object catch (error) {
      // broad-catch: Repository, speech, and plugin initialization can throw
      // non-camera errors; record them and keep the controller in error state.
      _recordInitFailure('unknown', '$error');
      _errorMessage = '摄像头初始化失败，请重试\n$error';
      _setPhase(PackingSessionPhase.error);
    } finally {
      final bool cameraReadyBeforeBackgroundServices = isCameraReady;
      if (loadedSettings != null) {
        await _resumeSharedFileMigrationIfIdle();
      }
      if (loadedSettings != null) {
        await _measureCameraPreparationStage(
          stageDurationsMs,
          'backgroundServices',
          () => _initializeBackgroundServices(loadedSettings!),
        );
      }
      totalStopwatch.stop();
      await _runtimeLog.log(
        kind: 'camera_prepare_timing',
        extra: <String, Object?>{
          'force': force,
          'phase': _phase.name,
          'readyBeforeBackgroundServices': cameraReadyBeforeBackgroundServices,
          'totalMs': totalStopwatch.elapsedMilliseconds,
          'stagesMs': stageDurationsMs,
        },
      );
    }
  }

  Future<T> _measureCameraPreparationStage<T>(
    Map<String, int> durations,
    String stage,
    Future<T> Function() action,
  ) async {
    final Stopwatch stopwatch = Stopwatch()..start();
    try {
      return await action();
    } finally {
      stopwatch.stop();
      durations[stage] = stopwatch.elapsedMilliseconds;
    }
  }

  @override
  Future<void> retryInitialize() async {
    unawaited(_cameraDiagnostics.recordEvent(kind: 'retry_initialize'));
    await _disposeCamera();
    await initialize(force: true);
  }

  /// 麦克风被其他应用占用时，应用自己按 2 秒、6 秒的节奏再试两次：
  /// 对方一释放音频会话就自动恢复，操作员不用盯着错误页手动重试。
  void _scheduleMicrophoneBusyRetry() {
    if (_disposed || !_supportsNativeCamera) return;
    if (_microphoneBusyRetries >= _microphoneBusyRetryDelays.length) return;
    final Duration delay = _microphoneBusyRetryDelays[_microphoneBusyRetries];
    _microphoneBusyRetries++;
    _microphoneBusyRetryTimer?.cancel();
    _microphoneBusyRetryTimer = Timer(delay, () {
      if (_disposed || isWorking || isBusy) return;
      unawaited(
        _cameraDiagnostics.recordEvent(
          kind: 'microphone_busy_retry',
          extra: <String, Object?>{'delayMs': delay.inMilliseconds},
        ),
      );
      unawaited(retryInitialize());
    });
  }

  /// 设置页「重新检测」：仅空闲时可用，探测期间阻塞开始工作。
  Future<void> retryCapabilityProbe() async {
    if (_disposed ||
        !_supportsNativeCamera ||
        !_supportsCameraCapabilityNegotiation ||
        _nativeCamera == null) {
      return;
    }
    if (isWorking || isBusy || _capabilityProbeRunning) return;
    if (_capabilityPreference != CameraCapabilityPreference.full) {
      // 手动锁定会让探测结果无法生效，重新检测前把当前业务模式恢复到扫码预览。
      _capabilityPreference = CameraCapabilityPreference.full;
      _setCameraCapabilityPreference(
        _operationMode,
        CameraCapabilityPreference.full,
      );
    }
    _errorMessage = null;
    _setPhase(PackingSessionPhase.initializing);
    _capabilityProbeMessage = '正在重新检测摄像头能力';
    notifyListeners();
    final Map<String, Object?> identity = await _currentCameraIdentity();
    await _runCapabilityProbe(
      identity.isEmpty ? const <String, Object?>{} : identity,
      message: '正在重新检测摄像头能力',
    );
    if (_disposed) return;
    if (_phase != PackingSessionPhase.error) {
      _setPhase(PackingSessionPhase.ready);
    }
    notifyListeners();
  }

  /// 设置页：手动选择摄像头工作模式。
  ///
  /// 选择直接锁到对应能力并立即下发原生相机：原生只是记下模式，
  /// 下一次开始工作时按它重建会话，所以不需要退出设置页就能生效。
  Future<void> setCameraCapabilityPreference(
    CameraCapabilityPreference preference,
  ) => setCameraCapabilityPreferenceFor(_operationMode, preference);

  /// 设置页：分别保存发货与退货对应的工作模式。
  Future<void> setCameraCapabilityPreferenceFor(
    RecordingOperationMode mode,
    CameraCapabilityPreference preference,
  ) async {
    final bool currentMode = mode == _operationMode;
    if (_disposed ||
        isWorking ||
        isBusy ||
        _capabilityProbeRunning ||
        _cameraCapabilityPreferenceFor(mode) == preference) {
      return;
    }
    _setCameraCapabilityPreference(mode, preference);
    if (currentMode) {
      _capabilityPreference = preference;
      _capabilityMode = preference.lockedMode;
      notifyListeners();
    }
    await _repository.saveCameraCapabilityPreference(mode, preference);
    if (currentMode) {
      await _pushCapabilityModeToNative();
    }
  }

  @override
  Future<void> _syncCameraPreferenceForOperationMode() async {
    if (_disposed || isRecording || isBusy || _capabilityProbeRunning) return;
    _capabilityPreference = _cameraCapabilityPreferenceFor(_operationMode);
    _capabilityMode = _capabilityPreference.lockedMode;
    notifyListeners();
    if (_supportsCameraCapabilityNegotiation) {
      await _pushCapabilityModeToNative();
    }
  }

  CameraCapabilityPreference _cameraCapabilityPreferenceFor(
    RecordingOperationMode mode,
  ) => mode == RecordingOperationMode.returnGoods
      ? _returnCapabilityPreference
      : _shippingCapabilityPreference;

  void _setCameraCapabilityPreference(
    RecordingOperationMode mode,
    CameraCapabilityPreference preference,
  ) {
    if (mode == RecordingOperationMode.returnGoods) {
      _returnCapabilityPreference = preference;
    } else {
      _shippingCapabilityPreference = preference;
    }
  }

  Future<void> _pushCapabilityModeToNative() async {
    try {
      await _nativeCamera?.setCapabilityMode(_capabilityMode.wireValue);
    } on Object {
      // broad-catch: 下发失败时保留用户选择，原生沿用当前模式继续工作，
      // 下一次开始工作会重新读取能力模式。
    }
  }

  void _handleNativeProbeFinished(Map<Object?, Object?> results) {
    unawaited(
      _cameraDiagnostics.recordEvent(
        kind: 'probe_finished',
        extra: results.cast<String, Object?>(),
      ),
    );
    unawaited(_captureCameraDiagnosticsSnapshot('probe_finished'));
  }

  void _recordInitFailure(String code, String message) {
    unawaited(
      _cameraDiagnostics.recordEvent(
        kind: 'init_failed',
        extra: <String, Object?>{'code': code, 'message': message},
      ),
    );
  }

  void _handleNativeRecordingFallback(
    Map<Object?, Object?> info, {
    bool recordDiagnostics = true,
  }) {
    if (recordDiagnostics) {
      unawaited(
        _cameraDiagnostics.recordEvent(
          kind: 'recording_fallback',
          extra: info.cast<String, Object?>(),
        ),
      );
    }
    final String mode = '${info['mode'] ?? ''}';
    bool degradedFromFull = false;
    if (mode == 'encoder_analysis') {
      _capabilityMode = CameraCapabilityMode.encoderAnalysis;
      if (_capabilityPreference == CameraCapabilityPreference.full) {
        // 用户要的是「扫码预览」，原生真的停摆降级：把当前操作模式落到「不预览」，
        // 让界面和实际跑的一致，并顺手存进设置，下次启动直接按降级后的模式开始。
        // 误判也不要紧：用户在下拉里改回来就会覆盖它。
        degradedFromFull = true;
        _capabilityPreference = CameraCapabilityPreference.encoderAnalysis;
        _setCameraCapabilityPreference(
          _operationMode,
          CameraCapabilityPreference.encoderAnalysis,
        );
        // 降级结论只影响当前发货或退货设置，另一类业务保持用户原来的选择。
        unawaited(
          _repository.saveCameraCapabilityPreference(
            _operationMode,
            _capabilityPreference,
          ),
        );
        unawaited(_pushCapabilityModeToNative());
      }
      if (recordDiagnostics) {
        _runInBackground(_recordCapabilitySuspicion(info));
      }
    }
    notifyListeners();
    if (mode != 'encoder_analysis') {
      _showCameraNotice('已切换录像兼容模式');
      return;
    }
    if (!degradedFromFull) {
      // 用户自己选的「不预览」不是硬件结论，不要谎报成「受硬件限制」。
      return;
    }
    _showCameraNotice('受硬件限制，录像时预览画面会暂停，扫码和录像不受影响');
  }

  CameraCapabilityMode _provisionalCapabilityMode() =>
      _capabilityPreference.lockedMode;

  Future<void> _resolveCameraCapability() async {
    if (_disposed || !_supportsNativeCamera || _nativeCamera == null) {
      return;
    }
    // 先取镜头身份，顺带同步当前镜头的录制规格；不声明能力协商的平台也要走到这里。
    await _currentCameraIdentity();
    if (!_supportsCameraCapabilityNegotiation) return;
    // 工作模式只由用户选择决定。设备能不能三路一起跑，要在真机上跑起来才知道，
    // 所以开机不再套用历史探测结论，避免把明明支持的机型锁在降级模式里；
    // 真跑不动时由原生停摆降级，并把降级后的模式写回设置。
    _capabilityMode = _capabilityPreference.lockedMode;
    await _nativeCamera!.setCapabilityMode(_capabilityMode.wireValue);
  }

  Future<Map<String, Object?>> _currentCameraIdentity() async {
    final ContinuousCameraService? camera = _nativeCamera;
    if (camera == null) return const <String, Object?>{};
    final CameraDiagnosticsSnapshot? snapshot = await camera.getDiagnostics();
    if (snapshot == null) return const <String, Object?>{};
    final Map<String, Object?> cameraState = snapshot.camera;
    await _syncRecordingSpecs(cameraState);
    final String videoMime = '${cameraState['videoMime'] ?? ''}';
    return <String, Object?>{
      'cameraId': '${cameraState['cameraId'] ?? ''}',
      'videoSize':
          '${cameraState['videoWidth'] ?? 0}x${cameraState['videoHeight'] ?? 0}',
      'analysisSize':
          '${cameraState['analysisWidth'] ?? 0}x${cameraState['analysisHeight'] ?? 0}',
      'codec': videoMime.toLowerCase().contains('avc') ? 'h264' : 'hevc',
      'spec': '${cameraState['recordingSpec'] ?? _recordingSpec.storageValue}',
      'probeSchemaVersion': CameraCapabilityPolicy.probeSchemaVersion,
      'cameraPipelineVersion': CameraCapabilityPolicy.cameraPipelineVersion,
    };
  }

  Future<void> _syncRecordingSpecs(Map<String, Object?> cameraState) async {
    final Object? rawSupported = cameraState['supportedRecordingSpecs'];
    final List<RecordingSpecPreset> supported = rawSupported is List
        ? rawSupported
              .map(tryRecordingSpecFromStorage)
              .whereType<RecordingSpecPreset>()
              .toList(growable: false)
        : const <RecordingSpecPreset>[];
    final List<RecordingSpecPreset> available = supported.isEmpty
        ? const <RecordingSpecPreset>[
            RecordingSpecPreset.hd1080p30,
            RecordingSpecPreset.smooth720p30,
          ]
        : RecordingSpecPreset.values
              .where(supported.contains)
              .toList(growable: false);
    final int videoWidth = (cameraState['videoWidth'] as num?)?.toInt() ?? 0;
    final int videoHeight = (cameraState['videoHeight'] as num?)?.toInt() ?? 0;
    final bool activeUhd =
        (videoWidth == RecordingSpecPreset.uhd4k30.videoWidth &&
            videoHeight == RecordingSpecPreset.uhd4k30.videoHeight) ||
        (videoWidth == RecordingSpecPreset.uhd4k30.videoHeight &&
            videoHeight == RecordingSpecPreset.uhd4k30.videoWidth);
    final bool fallbackFromUhd =
        _recordingSpec == RecordingSpecPreset.uhd4k30 &&
        (!available.contains(RecordingSpecPreset.uhd4k30) || !activeUhd);
    _availableRecordingSpecs = fallbackFromUhd
        ? available
              .where((value) => value != RecordingSpecPreset.uhd4k30)
              .toList(growable: false)
        : available;
    if (!fallbackFromUhd) return;
    _recordingSpec = RecordingSpecPreset.hd1080p30;
    await _repository.saveRecordingSpec(_recordingSpec);
    _showCameraNotice('当前镜头不支持 4K，已切换到 1080p');
  }

  Map<String, Object?>? _identityMap(Object? value) {
    if (value is! Map) return null;
    return Map<String, Object?>.from(value);
  }

  Future<void> _runCapabilityProbe(
    Map<String, Object?> identity, {
    String message = '正在检测摄像头能力',
  }) async {
    if (_capabilityProbeRunning) return;
    _capabilityProbeRunning = true;
    _capabilityProbeMessage = message;
    notifyListeners();
    final Stopwatch stopwatch = Stopwatch()..start();
    final Map<String, List<CameraProbePhase>> results =
        <String, List<CameraProbePhase>>{};
    String? infraReason;
    Map<String, Object?>? probedIdentity = identity;
    try {
      for (final String sequence in CameraCapabilityPolicy.sequenceOrder) {
        final int remaining = 30000 - stopwatch.elapsedMilliseconds;
        if (remaining < 10000) {
          infraReason = '检测时间预算不足';
          break;
        }
        final int budgetMs = remaining.clamp(10000, 25000);
        final Map<Object?, Object?>? raw = await _nativeCamera!.probeSequence(
          sequence,
          budgetMs: budgetMs,
        );
        if (raw == null) {
          infraReason = '原生探针没有返回结果';
          break;
        }
        probedIdentity = _identityMap(raw['identity']) ?? probedIdentity;
        final String status = '${raw['status'] ?? 'error'}';
        if (status == 'error' || status == 'budget_exceeded') {
          infraReason = '${raw['probeErrorReason'] ?? status}';
          break;
        }
        final List<Object?> phaseList = List<Object?>.from(
          raw['phases'] as List? ?? const <Object?>[],
        );
        final List<CameraProbePhase> phases = phaseList
            .map(
              (Object? item) => CameraProbePhase.fromMap(
                Map<Object?, Object?>.from(item! as Map),
              ),
            )
            .toList(growable: false);
        results[sequence] = phases;
        final CameraSequenceVerdict verdict =
            CameraCapabilityPolicy.evaluateSequence(
              sequence,
              phases,
              fps: _recordingSpec.fps,
            );
        if (verdict == CameraSequenceVerdict.errorInfra) {
          infraReason = '$sequence 探测阶段发生异常';
          break;
        }
        if (verdict == CameraSequenceVerdict.passed) break;
      }
    } on Object catch (error) {
      // broad-catch: Platform-channel and malformed probe responses are
      // infrastructure failures, not evidence that the camera is unsupported.
      infraReason = '$error';
    } finally {
      _capabilityProbeRunning = false;
      _capabilityProbeMessage = null;
    }
    final CameraCapabilityDecision decision = infraReason != null
        ? CameraCapabilityDecision.unverified(infraReason)
        : CameraCapabilityPolicy.decide(results, fps: _recordingSpec.fps);
    await _applyCapabilityDecision(
      decision,
      identity: probedIdentity,
      phases: <Map<String, Object?>>[
        for (final String sequence in results.keys)
          <String, Object?>{
            'sequence': sequence,
            'phases': results[sequence]!
                .map(
                  (CameraProbePhase phase) => <String, Object?>{
                    'phase': phase.phase,
                    'candidate': phase.candidate,
                    'outcome': phase.outcome,
                    'detail': phase.detail,
                    'previewFrames': phase.previewFrames,
                    'analysisFrames': phase.analysisFrames,
                    'encoderBuffers': phase.encoderBuffers,
                    'durationMs': phase.durationMs,
                  },
                )
                .toList(growable: false),
          },
      ],
    );
  }

  Future<void> _applyCapabilityDecision(
    CameraCapabilityDecision decision, {
    required Map<String, Object?>? identity,
    required List<Map<String, Object?>> phases,
  }) async {
    if (decision.mode == CameraCapabilityMode.unverified) {
      _capabilityMode = _capabilityPreference.lockedMode;
      try {
        await _nativeCamera?.setCapabilityMode(_capabilityMode.wireValue);
      } on Object {
        // broad-catch: Native mode handoff is best-effort here; the unverified
        // state deliberately keeps the regular camera path available.
      }
      final Map<String, Object?> state = <String, Object?>{
        'mode': CameraCapabilityMode.unverified.wireValue,
        'identity': identity,
        'lastProbeErrorAtMs': DateTime.now().millisecondsSinceEpoch,
        'probeErrorReason': decision.infraReason ?? '未知错误',
        'probePhases': phases,
      };
      _capabilityState = state;
      await _repository.saveCameraCapabilityState(state);
      unawaited(
        _cameraDiagnostics.recordEvent(
          kind: 'probe_infra_error',
          extra: <String, Object?>{
            'reason': decision.infraReason ?? '',
            'phases': phases,
          },
        ),
      );
      notifyListeners();
      return;
    }
    _capabilityMode = decision.mode;
    try {
      await _nativeCamera?.setCapabilityMode(decision.mode.wireValue);
    } on Object {
      // broad-catch: A rejected native mode must downgrade the persisted
      // decision to unverified instead of blocking work with a stale mode.
      _capabilityMode = CameraCapabilityMode.unverified;
    }
    final Map<String, Object?> state = <String, Object?>{
      'mode': _capabilityMode.wireValue,
      'identity': identity,
      'probedAtMs': DateTime.now().millisecondsSinceEpoch,
      'probePhases': phases,
    };
    _capabilityState = state;
    await _repository.saveCameraCapabilityState(state);
    unawaited(
      _cameraDiagnostics.recordEvent(
        kind: 'capability_probed',
        extra: <String, Object?>{
          'mode': _capabilityMode.wireValue,
          'identity': identity ?? const <String, Object?>{},
        },
      ),
    );
    if (decision.mode == CameraCapabilityMode.unsupported) {
      _errorMessage = '此设备无法同时提供预览和识别，暂时无法进行打包录像';
      _setPhase(PackingSessionPhase.error);
    } else if (decision.mode != CameraCapabilityMode.full) {
      _capabilityNoticeMessage =
          '该设备无法同时预览、识别和录像，已启用${decision.mode.label}：${decision.mode.description}';
    }
    notifyListeners();
  }

  Future<void> _recordCapabilitySuspicion(Map<Object?, Object?> info) async {
    final String cameraId = _nativeInitialization?.cameraId ?? '';
    String sessionConfigStage = '';
    try {
      final CameraDiagnosticsSnapshot? snapshot = await _nativeCamera
          ?.getDiagnostics();
      sessionConfigStage = '${snapshot?.camera['sessionConfigStage'] ?? ''}';
    } on Object {
      // broad-catch: Session stage is optional diagnostic context; an empty
      // value still allows the recording-fallback suspicion to be persisted.
    }
    final String key = <String>[
      cameraId,
      _capabilityMode.wireValue,
      sessionConfigStage,
      '${info['phase'] ?? ''}',
      '${info['mode'] ?? ''}',
    ].join('|');
    final Map<String, Object?>? state = _capabilityState;
    final List<Object?> existing = List<Object?>.from(
      state?['suspicions'] as List? ?? const <Object?>[],
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    final List<Map<String, Object?>> suspicions = existing
        .map((Object? item) => Map<String, Object?>.from(item! as Map))
        .where(
          (Map<String, Object?> item) =>
              (item['key'] == key) &&
              now - ((item['atMs'] as num?)?.toInt() ?? 0) <
                  const Duration(hours: 24).inMilliseconds,
        )
        .toList(growable: true);
    suspicions.add(<String, Object?>{'key': key, 'atMs': now});
    final bool thresholdReached = suspicions.length >= 2;
    final Map<String, Object?> updated = <String, Object?>{
      ...?_capabilityState,
      'suspicions': suspicions,
      if (thresholdReached) 'stale': true,
    };
    _capabilityState = updated;
    _runInBackground(_repository.saveCameraCapabilityState(updated));
    if (thresholdReached) {
      unawaited(
        _cameraDiagnostics.recordEvent(
          kind: 'capability_suspicion_threshold',
          extra: <String, Object?>{'key': key},
        ),
      );
    }
  }

  @override
  void _showCameraNotice(String message) {
    _applyCameraNotice(message, warning: false);
  }

  /// 硬件限制类提示使用黄色警告横幅。
  void _showCameraNoticeWarning(String message) {
    _applyCameraNotice(message, warning: true);
  }

  void _applyCameraNotice(String message, {required bool warning}) {
    _cameraNotice = message;
    _cameraNoticeWarning = warning;
    _cameraNoticeTimer?.cancel();
    _cameraNoticeTimer = Timer(const Duration(seconds: 5), () {
      _cameraNotice = null;
      _cameraNoticeWarning = false;
      if (!_disposed) {
        notifyListeners();
      }
    });
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _startCameraDiagnosticsTimer() {
    if (!_supportsNativeCamera || _diagnosticsTimer != null) return;
    _diagnosticsTimer = Timer.periodic(
      CameraDiagnosticsService.heartbeatInterval,
      (_) => unawaited(_captureCameraDiagnosticsSnapshot('heartbeat')),
    );
  }

  Future<void> _captureCameraDiagnosticsSnapshot(String trigger) async {
    if (!_supportsNativeCamera || _disposed || _nativeCamera == null) return;
    _pendingDiagnosticsTrigger = trigger;
    if (_diagnosticsCaptureRunning) return;
    _diagnosticsCaptureRunning = true;
    try {
      while (!_disposed && _pendingDiagnosticsTrigger != null) {
        final String currentTrigger = _pendingDiagnosticsTrigger!;
        _pendingDiagnosticsTrigger = null;
        try {
          final CameraDiagnosticsSnapshot? snapshot = await _nativeCamera!
              .getDiagnostics();
          if (_disposed || snapshot == null) continue;
          await _cameraDiagnostics.recordSnapshot(
            trigger: currentTrigger,
            snapshot: snapshot,
          );
        } on Object {
          // broad-catch: Diagnostics are observational only; recording must
          // continue and a newer pending trigger may still be sampled.
        }
      }
    } finally {
      _diagnosticsCaptureRunning = false;
    }
  }

  @visibleForTesting
  Future<void> captureCameraDiagnosticsForTesting(String trigger) =>
      _captureCameraDiagnosticsSnapshot(trigger);

  Future<void> _refreshBackCameraLenses() async {
    final ContinuousCameraService? nativeCamera = _nativeCamera;
    if (nativeCamera == null) return;
    try {
      // 超广角（0.7x/0.5x）档位保持可选：安卓侧在该档位改用 1080p 识别流
      // 补回条码像素密度，不再靠隐藏档位规避「扫不上」。
      _backCameraLenses = await nativeCamera.listCameras();
    } on Object {
      // broad-catch: Failed lens enumeration hides optional switch targets;
      // the already initialized default camera remains usable.
      _backCameraLenses = const <NativeCameraLens>[];
    }
    if (!_disposed) {
      notifyListeners();
    }
  }
}
