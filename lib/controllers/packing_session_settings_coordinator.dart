part of 'packing_session_controller.dart';

/// 协调运行设置变更、服务同步、持久化与必要的相机重建。
mixin _PackingSessionSettingsCoordinator on _PackingSessionPairingCoordinator {
  PackingSessionPhase get _phase;

  Future<void> retryInitialize();
  Future<void> _beginMaxVolumeIfNeeded();
  Future<void> _disableMaxVolume();
  Future<void> _syncCameraPreferenceForOperationMode();

  @override
  WorkMode _workMode = WorkMode.continuousScan;
  @override
  String _stopBarcode = '';
  String get stopBarcode => _stopBarcode;
  bool _autoDimScreen = true;
  bool get autoDimScreen => _autoDimScreen;
  int _postRollSeconds = AppSettings.defaultPostRollSeconds;
  int get postRollSeconds => _postRollSeconds;

  RecordingOperationMode _operationMode = RecordingOperationMode.shipping;
  @override
  bool _speechEnabled = true;
  @override
  bool _orderSpeechEnabled = true;
  bool _maxVolumeEnabled = true;
  bool _recordAudioEnabled = true;

  /// 关闭后既不在预览里画水印，也不给成片烧录水印；默认开启。
  bool _watermarkEnabled = true;
  bool _manualTrackingValidationEnabled = true;
  @override
  RecordingVideoCodec _preferredVideoCodec = RecordingVideoCodec.h264;
  RecordingSpecPreset _recordingSpec = RecordingSpecPreset.hd1080p30;
  List<RecordingSpecPreset> _availableRecordingSpecs =
      const <RecordingSpecPreset>[
        RecordingSpecPreset.hd1080p30,
        RecordingSpecPreset.smooth720p30,
      ];
  RecordingOrientation _recordingOrientation = RecordingOrientation.portrait;
  @override
  CourierRules _courierRules = CourierRules.regional();
  int _historyPageSize = AppSettings.defaultHistoryPageSize;
  @override
  bool _scanBeepEnabled = false;
  @override
  bool _scanQrCodes = false;

  bool get orderSpeechEnabled => _orderSpeechEnabled;
  bool get scanBeepEnabled => _scanBeepEnabled;
  bool get scanQrCodes => _scanQrCodes;
  bool get manualTrackingValidationEnabled => _manualTrackingValidationEnabled;

  Future<void> setManualTrackingValidationEnabled(bool enabled) async {
    if (_manualTrackingValidationEnabled == enabled) return;
    _manualTrackingValidationEnabled = enabled;
    notifyListeners();
    await _repository.saveManualTrackingValidationEnabled(enabled);
  }

  Future<void> setScanBeepEnabled(bool enabled) async {
    if (_scanBeepEnabled == enabled) return;
    _scanBeepEnabled = enabled;
    notifyListeners();
    await _repository.saveScanBeepEnabled(enabled);
  }

  Future<void> setScanQrCodes(bool enabled) async {
    if (_scanQrCodes == enabled) return;
    _scanQrCodes = enabled;
    notifyListeners();
    await _repository.saveScanQrCodes(enabled);
  }

  Future<void> setAutoDimScreen(bool enabled) async {
    if (_autoDimScreen == enabled) return;
    _autoDimScreen = enabled;
    notifyListeners();
    await _repository.saveAutoDimScreen(enabled);
  }

  Future<void> setStopBarcode(String value) async {
    final code = value.trim();
    if (_stopBarcode == code) return;
    await _repository.saveStopBarcode(code);
    _stopBarcode = code;
    if (!_disposed) notifyListeners();
  }

  Future<void> setPostRollSeconds(int seconds) async {
    if (!AppSettings.postRollOptions.contains(seconds) ||
        seconds == _postRollSeconds ||
        isWorking ||
        isBusy) {
      return;
    }
    _postRollSeconds = seconds;
    notifyListeners();
    await _repository.savePostRollSeconds(seconds);
  }

  Future<void> setWorkMode(WorkMode mode) async {
    if (_workMode == mode || isWorking || isBusy) {
      return;
    }
    _workMode = mode;
    notifyListeners();
    await _repository.saveWorkMode(mode);
  }

  @override
  Future<void> setOperationMode(RecordingOperationMode mode) async {
    // 操作模式选择不依赖相机就绪；初始化期间先更新并保存选择，相机同步仍由
    // _syncCameraPreferenceForOperationMode 根据 isBusy 自行跳过。
    if (_operationMode == mode ||
        isRecording ||
        (isBusy && _phase != PackingSessionPhase.initializing)) {
      return;
    }
    _operationMode = mode;
    notifyListeners();
    _speechService.enqueue(_speechForOperationMode(mode));
    await _repository.saveOperationMode(mode);
    await _syncCameraPreferenceForOperationMode();
  }

  SpeechPrompt _speechForOperationMode(RecordingOperationMode mode) =>
      mode == RecordingOperationMode.returnGoods
      ? SpeechPrompt.returnMode
      : SpeechPrompt.shippingMode;

  Future<void> setSpeechEnabled(bool enabled) async {
    if (_speechEnabled == enabled) {
      return;
    }
    _speechEnabled = enabled;
    notifyListeners();
    await _speechService.setEnabled(enabled);
    await _repository.saveSpeechEnabled(enabled);
  }

  Future<void> setOrderSpeechEnabled(bool enabled) async {
    if (_orderSpeechEnabled == enabled) return;
    _orderSpeechEnabled = enabled;
    notifyListeners();
    await _repository.saveOrderSpeechEnabled(enabled);
  }

  Future<void> setMaxVolumeEnabled(bool enabled) async {
    if (_maxVolumeEnabled == enabled) {
      return;
    }
    _maxVolumeEnabled = enabled;
    notifyListeners();
    if (enabled) {
      if (isWorking) {
        await _beginMaxVolumeIfNeeded();
      }
    } else {
      await _disableMaxVolume();
    }
    await _repository.saveMaxVolumeEnabled(enabled);
  }

  Future<void> setRecordAudioEnabled(bool enabled) async {
    if (_recordAudioEnabled == enabled) {
      return;
    }
    _recordAudioEnabled = enabled;
    notifyListeners();
    if (enabled) {
      unawaited(_requestRecordingAudioPermission());
    }
    await _repository.saveRecordAudioEnabled(enabled);
  }

  /// 水印由相机在采集时烧录，所以切换后要重建相机；
  /// 正在录制的片段会先正常保存结束，与切换编码/方向的处理一致。
  Future<void> setWatermarkEnabled(bool enabled) async {
    if (_watermarkEnabled == enabled) {
      return;
    }
    _watermarkEnabled = enabled;
    unawaited(
      _runtimeLog.log(
        kind: 'watermark_flag',
        extra: <String, Object?>{'where': 'user_toggle', 'after': enabled},
      ),
    );
    notifyListeners();
    await _repository.saveWatermarkEnabled(enabled);
    if (_supportsNativeCamera && _phase != PackingSessionPhase.saving) {
      if (isWorking) {
        await stopWork();
      }
      await retryInitialize();
      unawaited(
        _runtimeLog.log(
          kind: 'watermark_flag',
          extra: <String, Object?>{
            'where': 'toggle_reinit_done',
            'flag': _watermarkEnabled,
          },
        ),
      );
      // 相机初始化会从设置文件回填这个开关（见 _initializeCamera）。如果在途的那次
      // 初始化是在我们存盘之前读的配置，就会把刚关掉的水印又打开 —— 预览会跟着
      // 显示水印，而成片里没有（录制走的是存盘后的值）。重建完按用户意图确认一次。
      if (_watermarkEnabled != enabled) {
        unawaited(
          _runtimeLog.log(
            kind: 'watermark_flag',
            extra: <String, Object?>{
              'where': 'toggle_reassert',
              'before': _watermarkEnabled,
              'after': enabled,
            },
          ),
        );
        _watermarkEnabled = enabled;
        notifyListeners();
      }
    }
  }

  Future<void> setPreferredVideoCodec(RecordingVideoCodec codec) async {
    if (_preferredVideoCodec == codec) {
      return;
    }
    _preferredVideoCodec = codec;
    notifyListeners();
    await _repository.savePreferredVideoCodec(codec);
    if (_supportsNativeCamera && _phase != PackingSessionPhase.saving) {
      // 编码器在相机初始化时创建，切换后必须重建相机才会生效；
      // 若正在工作，先安全结束当前工作（正在录的片段会正常保存）。
      if (isWorking) {
        await stopWork();
      }
      await retryInitialize();
    }
  }

  Future<void> setRecordingSpec(RecordingSpecPreset spec) async {
    if (_recordingSpec == spec || !_availableRecordingSpecs.contains(spec)) {
      return;
    }
    _recordingSpec = spec;
    notifyListeners();
    await _repository.saveRecordingSpec(spec);
    if (_supportsNativeCamera && _phase != PackingSessionPhase.saving) {
      // 编码器在相机初始化时创建，切换规格后必须重建相机才会生效；
      // 若正在工作，先安全结束当前工作（正在录的片段会正常保存）。
      if (isWorking) {
        await stopWork();
      }
      await retryInitialize();
    }
  }

  Future<void> setRecordingOrientation(RecordingOrientation orientation) async {
    if (_recordingOrientation == orientation) return;
    _recordingOrientation = orientation;
    notifyListeners();
    await _repository.saveRecordingOrientation(orientation);
    if (_supportsNativeCamera && _phase != PackingSessionPhase.saving) {
      // 原生写入器在相机初始化时读取方向；工作中切换时必须先等待当前
      // 录像完成保存，再重建相机，避免未完成文件被 dispose 截断。
      if (isWorking) {
        await stopWork();
      }
      await retryInitialize();
    }
  }

  Future<void> setCourierRules(CourierRules value) async {
    if (isWorking || isBusy) return;
    _courierRules = value;
    notifyListeners();
    await _repository.saveCourierRules(value);
  }

  Future<void> setHistoryPageSize(int value) async {
    final int normalized = AppSettings.normalizeHistoryPageSize(value);
    if (_historyPageSize == normalized) {
      return;
    }
    _historyPageSize = normalized;
    notifyListeners();
    await _repository.saveHistoryPageSize(normalized);
  }

  Future<void> _requestRecordingAudioPermission() async {
    try {
      await _nativeCamera?.ensurePermissions(recordAudio: true);
    } on Object {
      // broad-catch: 这里只做尽力而为的权限预请求；实际开始录像时，
      // startWork 会报告可操作的麦克风错误。
    }
  }
}
