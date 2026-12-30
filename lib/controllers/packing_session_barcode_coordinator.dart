part of 'packing_session_controller.dart';

/// 统一原生与 ML Kit 条码观察、稳定判定及工作模式动作。
mixin _PackingSessionBarcodeCoordinator on _PackingSessionWatermarkCoordinator {
  // 只在扫码动作被接纳后调用。重复帧、识别候选和失败的动作都不出声。
  void _beepForScanAction(String action) {
    if (!_scanBeepEnabled || _disposed) return;
    _speechService.playShortBeep();
    unawaited(
      _runtimeLog.log(
        kind: 'recognized_beep',
        extra: <String, Object?>{
          'source': action == 'history' || action == 'pairing' ? action : 'work',
          'action': action,
        },
      ),
    );
  }

  void _showSkuFeedback(String code) {
    _beepForScanAction('sku');
    final names = BarcodeCandidatePolicy.inferredProduct(code)
        ? ''
        : CourierRules.suggestedCouriers(code);
    if (names.isEmpty) {
      _showCameraNotice('已添加商品 · ${_timeline.skus.length}');
    } else {
      _showCameraNotice('已按商品记录。如为 $names，请在「选择快递」勾选');
    }
  }

  String get _stopBarcode;

  bool get _stopBarcodeEnabled => _stopBarcode.isNotEmpty;

  bool _matchesStopBarcode(String? value) =>
      value?.trim() == _stopBarcode;

  // 手动和停止条码共用收尾流程，期间忽略新面单和重复的停止条码。
  Future<void> _stopByBarcode() async {
    if (!isWorking || isBusy || _barcodeBlocked) return;
    _handlingBarcode = true;
    try {
      await _stopAfterPostRoll();
    } finally {
      _handlingBarcode = false;
    }
  }

  Future<void>? _boundOrderLookup;

  // 查单与收尾并行。相机按设置停录，生成入库快照前才等待有时限的查单。
  Future<void> _loadBoundOrder(
    String code, {
    Future<bool>? duplicateLookup,
    Future<OrderInfo?>? orderLookup,
  }) async {
    final generation = _operationGeneration;
    final startedAt = _timeline.segmentStartedAt;
    bool stillBound() =>
        !_disposed && generation == _operationGeneration && _isCurrentSegmentCode(code);

    _runInBackground(
      (duplicateLookup ?? _hasRecentTrackingNumber(code)).then((duplicate) {
        if (duplicate &&
            stillBound() &&
            _timeline.segmentStartedAt == startedAt) {
          _showDuplicateOrderWarning(code);
        }
      }),
    );
    final info = await (orderLookup ?? _lookupOrderInfoSafely(code)).timeout(
      const Duration(seconds: 2),
      onTimeout: () => null,
    );
    if (stillBound()) _applyOrderLookup(info);
  }

  bool get _postPrint => _workMode == WorkMode.recordThenScan;

  WorkScan? _selectScan(Iterable<ScanCandidate> candidates) {
    if (_postPrint) {
      return RecordThenScanPolicy.select(
        candidates,
        _courierRules,
        allowQrCodes: _scanQrCodes,
        recording: isRecording,
      );
    }
    final code = BarcodeCandidatePolicy.selectForWorkScan(
      candidates,
      rules: _courierRules,
      allowQrCodes: _scanQrCodes,
    );
    return code == null ? null : (code: code, sku: false);
  }

  bool get isCameraReady;
  SpeechPromptSink get _speechService;
  Future<void> _setNativeWorkScanEnabled(bool enabled);
  ContinuousCameraService? get _nativeCamera;
  CameraCapabilityMode get _capabilityMode;
  CameraController? get _cameraController;
  BarcodeScanner get _barcodeScanner;
  bool get _supportsNativeCamera;
  RecordingTimeline get _timeline;
  OrderInfoReceiverSink get _orderInfoReceiver;
  set _errorMessage(String? value);
  WorkMode get _workMode;
  Future<void> setOperationMode(RecordingOperationMode mode);
  CourierRules get _courierRules;
  bool get _scanBeepEnabled;
  bool get _scanQrCodes;
  Duration get _analysisInterval;
  bool get _pairingScanActive;
  bool get _pairingBusy;
  Future<void> _tryPairComputer(String value);
  void _showRejectedBarcodeNotice(
    RejectedBarcodeDecision decision,
    DateTime now,
  );
  void _showCameraNotice(String message);
  Future<bool> _hasRecentTrackingNumber(String trackingNumber);
  void _setActiveOrderInfo(OrderInfo? value, {required bool announce});
  Future<void> _startRecording(String trackingNumber);
  void _bindCurrentCode(String code, DateTime now);
  void _showDuplicateOrderWarning(String trackingNumber);
  void _announceSkuStarted();
  void _announceOrderInfo(OrderInfo? info);
  void _applyOrderLookup(OrderInfo? info, {bool announce = true});
  OrderInfo? get activeOrderInfo;
  ({int generation, String waybill})? _openingOrder;
  void _setPhase(PackingSessionPhase value);
  int get activePostRollSeconds;
  Future<void> _stopAfterPostRoll();
  Future<RecordingSession?> _saveCurrentVideoAndWait();
  void _showMarkerFeedback(BarcodeMarker marker);
  Future<BarcodeMarker?> _splitNativeRecording(
    String code, {
    required void Function(BarcodeMarker marker) onSegmentStarted,
  });
  Future<BarcodeMarker?> _splitCameraRecording(
    String code, {
    required OrderInfo? nextOrderInfo,
    required void Function(BarcodeMarker marker) onSegmentStarted,
  });
  Future<void> startWork({bool startRecordingImmediately = false});
  Future<void> startRecording();
  Future<void> toggleTorch();

  final BarcodeStabilityTracker _stabilityTracker = BarcodeStabilityTracker();
  DateTime _lastAnalysisAt = DateTime.fromMillisecondsSinceEpoch(0);
  String _candidateCode = '';
  String _lastRejectedBarcodeCode = '';
  DateTime? _lastRejectedBarcodeAt;
  String? _lastSilentBarcodeCode;
  DateTime? _lastSilentBarcodeAt;
  int _silentBarcodeFrames = 0;
  String? _lastTriggeredCommandCode;
  bool _processingFrame = false;
  bool get _appIsActive;
  int _operationGeneration = 0;

  bool _canStartScannedOrder(int generation) =>
      generation == _operationGeneration &&
      !_disposed &&
      _appIsActive &&
      isWorking &&
      !isBusy &&
      !isRecording &&
      !_storageStopRequested;

  bool _handlingBarcode = false;
  int? _openingScanGeneration;
  bool get _barcodeBlocked =>
      _handlingBarcode ||
      _openingScanGeneration == _operationGeneration ||
      activePostRollSeconds > 0;
  ({BarcodeCapturePurpose purpose, ValueChanged<List<String>> receive})? _capture;
  bool _ignoreAfterCapture = false;
  bool _idleAutoStartRunning = false;
  ContinuousCameraService? _workScanOwner;
  bool _workScanEnabled = false;

  /// 摄像头就绪后始终保持原生面单识别：待机时扫到面单直接开始工作，工作中正常扫码。
  @override
  Future<void> _syncWorkScanForCamera() async {
    if (!_supportsNativeCamera) return;
    final bool enabled = isCameraReady;
    final ContinuousCameraService? camera = _nativeCamera;
    if (camera == null) return;
    // 摄像头实例重建后原生识别状态归零，缓存按实例失效。
    if (identical(_workScanOwner, camera) && enabled == _workScanEnabled) {
      return;
    }
    try {
      await _setNativeWorkScanEnabled(enabled);
      _workScanOwner = camera;
      _workScanEnabled = enabled;
    } on Object {
      if (enabled) rethrow;
    }
  }

  /// 关闭原生面单识别并同步缓存，避免停止或重建设备后状态不一致。
  Future<void> _disableWorkScan() async {
    _workScanOwner = _nativeCamera;
    _workScanEnabled = false;
    try {
      await _setNativeWorkScanEnabled(false);
    } on Object {
      // 关闭失败不影响录像主流程，下一次就绪同步会纠正。
    }
  }

  void _logRejectedBarcode(RejectedBarcodeDecision decision) {
    unawaited(
      _runtimeLog.log(
        kind: 'barcode_rejected',
        extra: <String, Object?>{
          'code': decision.code,
          'format': decision.format,
          'reason': decision.reason.name,
        },
      ),
    );
  }

  /// 静默码制（面单二维码、商品码）不打扰操作员，但必须能在导出日志里查到，
  /// 否则"二维码扫不动条形码"这类现场问题将没有任何痕迹。
  ///
  /// 与被拒提示一样按码节流（[RejectedBarcodePolicy.perCodeThrottle]）：面单
  /// 二维码会一直停在画面里等条形码，逐帧写盘会在十几秒内把 500 条诊断环全部
  /// 挤掉，还要在录像期间持续做文件追加。节流期间只累计帧数，下次写盘带出去。
  void _logSilentBarcodeFrame(
    List<RejectedBarcodeCandidate> candidates,
    DateTime now,
  ) {
    if (candidates.isEmpty) return;
    final bool allSilent = candidates.every(
      (RejectedBarcodeCandidate candidate) =>
          !BarcodeCandidatePolicy.acknowledgesScanFeedback(
            candidate.format,
            allowQrCodes: _scanQrCodes,
          ),
    );
    if (!allSilent) return;
    final RejectedBarcodeCandidate largest = candidates.reduce(
      (RejectedBarcodeCandidate a, RejectedBarcodeCandidate b) =>
          b.area > a.area ? b : a,
    );
    final String code = BarcodeCandidatePolicy.normalize(largest.value);
    _silentBarcodeFrames++;
    if (code == _lastSilentBarcodeCode &&
        _lastSilentBarcodeAt != null &&
        now.difference(_lastSilentBarcodeAt!) <
            RejectedBarcodePolicy.perCodeThrottle) {
      return;
    }
    final int frames = _silentBarcodeFrames;
    _silentBarcodeFrames = 0;
    _lastSilentBarcodeCode = code;
    _lastSilentBarcodeAt = now;
    unawaited(
      _runtimeLog.log(
        kind: 'barcode_silent',
        extra: <String, Object?>{
          'code': code,
          'format': largest.format,
          'reason': BarcodeCandidatePolicy.rejectionForWorkScan(
            largest.value,
            format: largest.format,
            rules: _courierRules,
            allowQrCodes: _scanQrCodes,
          )?.name,
          'count': candidates.length,
          // 上次写盘以来（含本帧）被静默忽略的帧数，节流掉的帧不会凭空消失。
          'frames': frames,
        },
      ),
    );
  }

  /// 识别到候选码时请求原生提速确认；确认成功后立即回到默认节奏。
  ///
  /// 候选码长时间没确认时，原生侧 2 秒提速窗口会自动回落，不会一直高频。
  void _syncAnalysisBoost(BarcodeObservation observation) {
    final ContinuousCameraService? camera = _nativeCamera;
    if (camera == null) return;
    if (observation.confirmedCode.isNotEmpty) {
      unawaited(camera.setAnalysisBoost(false));
    } else if (observation.candidateCode.isNotEmpty) {
      unawaited(camera.setAnalysisBoost(true));
    }
  }

  void _processNativeBarcodeFrame(List<NativeBarcodeCandidate> candidates) {
    // 两种取码都独占当前帧，不执行录制、配对或其它指令。
    if (_ignoreAfterCapture) return;
    final capture = _capture;
    if (capture != null && capture.purpose == BarcodeCapturePurpose.stopBarcode) {
      final values = <String>{
        for (final candidate in candidates)
          if (candidate.value.trim().isNotEmpty) candidate.value.trim(),
      };
      if (values.isNotEmpty) capture.receive(values.toList(growable: false));
      return;
    }
    if (capture != null) {
      final values = <String>{
        for (final candidate in candidates)
          if (BarcodeCandidatePolicy.isValidForHistoryScan(
            candidate.value,
            rules: _courierRules,
            format: candidate.format,
            allowQrCodes: _scanQrCodes,
          ))
            BarcodeCandidatePolicy.normalize(candidate.value),
      };
      if (values.isNotEmpty) capture.receive(values.toList(growable: false));
      return;
    }
    if (_stopBarcodeEnabled &&
        !_pairingScanActive &&
        candidates.any((candidate) => _matchesStopBarcode(candidate.value))) {
      if (isWorking && !_barcodeBlocked && !isBusy) {
        _runInBackground(_stopByBarcode());
      }
      return;
    }
    // 指令码要在整帧里找：面单二维码、商品码或运单条码可能排在指令码前面，
    // 只看第一个候选会让指令码被同帧的其他码挡住，表现为"指令码扫不动"。
    String? commandCode;
    MobileBarcodeCommand? command;
    for (final NativeBarcodeCandidate candidate in candidates) {
      final String normalized = BarcodeCandidatePolicy.normalize(
        candidate.value,
      );
      if (normalized.isEmpty) {
        continue;
      }
      final MobileBarcodeCommand? found =
          BarcodeCandidatePolicy.mobileCommandFor(
            normalized,
            rules: _courierRules,
            exact: _postPrint || (!_scanQrCodes && candidate.format == 'qr'),
          );
      if (found != null) {
        commandCode = normalized;
        command = found;
        break;
      }
    }
    if (command != null && commandCode != null) {
      if (!_pairingScanActive &&
          !_barcodeBlocked &&
          commandCode != _lastTriggeredCommandCode) {
        _lastTriggeredCommandCode = commandCode;
        _handlingBarcode = true;
        _runInBackground(
          _handleMobileBarcodeCommand(
            command,
            waitForOperationMode: false,
          ).whenComplete(() {
            _handlingBarcode = false;
          }),
        );
      }
    } else if (_lastTriggeredCommandCode != null) {
      // 整帧都没有指令码（空帧或只剩普通码）后，允许同一条指令再次触发。
      _lastTriggeredCommandCode = null;
    }
    if (_pairingScanActive) {
      if (!_pairingBusy) {
        // 配对时画面里常常同时有面单条码：取第一个像电脑配对二维码的候选，
        // 否则运单码会先占住这一帧（配对尝试期间 _pairingBusy 为真），
        // 表现为"二维码怎么都连不上电脑"。都不像时保持原行为，试第一个候选。
        String? pairingValue;
        for (final NativeBarcodeCandidate candidate in candidates) {
          if (_looksLikeComputerPairingQr(candidate.value)) {
            pairingValue = candidate.value;
            break;
          }
        }
        if (pairingValue == null && candidates.isNotEmpty) {
          pairingValue = candidates.first.value;
        }
        if (pairingValue != null) {
          unawaited(_tryPairComputer(pairingValue));
        }
      }
      return;
    }
    // 还没开始工作时也允许扫码：扫到面单直接开始工作并开始录像，
    // 这样操作员不用先点一次「开始工作」。
    if (!isWorking) {
      _handleIdleWorkScanFrame(candidates);
      return;
    }
    if (isBusy || _barcodeBlocked) {
      return;
    }
    final List<RejectedBarcodeCandidate> rejectedCandidates = candidates
        .map(
          (NativeBarcodeCandidate candidate) => RejectedBarcodeCandidate(
            value: candidate.value,
            area: candidate.area.toDouble(),
            format: candidate.format,
          ),
        )
        .toList(growable: false);
    final selected = _selectScan(
      candidates.map(
        (c) => (value: c.value, area: c.area.toDouble(), format: c.format),
      ),
    );
    final validCode = selected?.code;
    final DateTime now = DateTime.now();
    final RejectedBarcodeDecision? rejected = _postPrint
        ? null
        : RejectedBarcodePolicy.decide(
            candidates: rejectedCandidates,
            rules: _courierRules,
            now: now,
            lastCode: _lastRejectedBarcodeCode,
            lastShownAt: _lastRejectedBarcodeAt,
            allowQrCodes: _scanQrCodes,
          );
    if (rejected != null) {
      _logRejectedBarcode(rejected);
      _showRejectedBarcodeNotice(rejected, now);
    } else {
      _logSilentBarcodeFrame(rejectedCandidates, now);
    }
    final BarcodeObservation observation = _stabilityTracker.observe(
      validCode,
      now,
    );
    _syncAnalysisBoost(observation);
    if (observation.confirmedCode.isNotEmpty) {
      _candidateCode = '';
      final int receivedAtMs = now.millisecondsSinceEpoch;
      int? nativeToDartMs;
      for (final NativeBarcodeCandidate candidate in candidates) {
        if (BarcodeCandidatePolicy.normalize(candidate.value) ==
                observation.confirmedCode &&
            candidate.detectedAtMs > 0) {
          nativeToDartMs = receivedAtMs - candidate.detectedAtMs;
          break;
        }
      }
      if (nativeToDartMs != null) {
        unawaited(
          _runtimeLog.log(
            kind: 'barcode_native_to_dart',
            extra: <String, Object?>{
              'code': observation.confirmedCode,
              'ms': nativeToDartMs,
              'negative': nativeToDartMs < 0,
            },
          ),
        );
      }
      _runInBackground(
        _handleConfirmedBarcode(
          observation.confirmedCode,
          now,
          sku: selected?.sku ?? false,
        ),
      );
    } else if (observation.candidateCode != _candidateCode) {
      _candidateCode = observation.candidateCode;
      notifyListeners();
    }
  }

  @visibleForTesting
  void handleNativeBarcodeFrameForTesting(
    List<NativeBarcodeCandidate> candidates,
  ) {
    _processNativeBarcodeFrame(candidates);
  }

  /// 未开始工作时的扫码处理：确认一个面单条码后自动开始工作。
  ///
  /// 指令码仍然走上方的指令处理分支，这里只处理普通面单条码。
  void _handleIdleWorkScanFrame(List<NativeBarcodeCandidate> candidates) {
    final selected = _selectScan(
      candidates.map(
        (NativeBarcodeCandidate candidate) => (
          value: candidate.value,
          area: candidate.area.toDouble(),
          format: candidate.format,
        ),
      ),
    );
    final validCode = selected?.code;
    if (!_postPrint && validCode == null && candidates.isNotEmpty) {
      final now = DateTime.now();
      final rejected = RejectedBarcodePolicy.decide(
        candidates: [
          for (final c in candidates)
            RejectedBarcodeCandidate(value: c.value, area: c.area.toDouble(), format: c.format),
        ],
        rules: _courierRules,
        allowQrCodes: _scanQrCodes,
        now: now,
        lastCode: _lastRejectedBarcodeCode,
        lastShownAt: _lastRejectedBarcodeAt,
      );
      if (rejected != null) _showRejectedBarcodeNotice(rejected, now);
    }
    if (validCode != null &&
        BarcodeCandidatePolicy.mobileCommandFor(
              validCode,
              rules: _courierRules,
              exact: _postPrint,
            ) !=
            null) {
      return;
    }
    final DateTime now = DateTime.now();
    final BarcodeObservation observation = _stabilityTracker.observe(
      validCode,
      now,
    );
    _syncAnalysisBoost(observation);
    if (observation.confirmedCode.isNotEmpty &&
        !_idleAutoStartRunning &&
        !isBusy) {
      _idleAutoStartRunning = true;
      _runInBackground(
        _startWorkFromIdleScan(
          observation.confirmedCode,
          now,
          sku: selected?.sku ?? false,
        ).whenComplete(() {
          _idleAutoStartRunning = false;
        }),
      );
      return;
    }
    if (observation.candidateCode != _candidateCode) {
      _candidateCode = observation.candidateCode;
      notifyListeners();
    }
  }

  /// 扫到面单就直接开始工作，并把该单号作为第一段录像的单号。
  Future<void> _startWorkFromIdleScan(
    String code,
    DateTime now, {
    required bool sku,
  }) async {
    if (_postPrint && !sku) {
      _showCameraNotice('${_courierRules.labelFor(code)} · 请先扫商品或开始录制');
      return;
    }
    if (_disposed || isWorking) return;
    unawaited(
      _runtimeLog.log(
        kind: 'idle_scan_start_work',
        extra: <String, Object?>{'code': code},
      ),
    );
    await startWork();
    if (_disposed) return;
    if (!isWorking) {
      // 自动开始失败（例如空间不足）时恢复待机扫码，操作员可以直接重扫。
      await _syncWorkScanForCamera();
      return;
    }
    // 开始工作会重置跟踪器；补回锁定，避免同一张面单被立刻当成第二段。
    _stabilityTracker.lockConfirmed(code);
    await _handleConfirmedBarcode(code, now, sku: sku);
  }

  Future<void> _processFrame(CameraImage image) async {
    if (_processingFrame || !isWorking || isBusy || _barcodeBlocked) {
      return;
    }
    final DateTime now = DateTime.now();
    if (now.difference(_lastAnalysisAt) < _analysisInterval) {
      return;
    }
    _lastAnalysisAt = now;
    _processingFrame = true;

    try {
      final InputImageRotation? rotation = _inputImageRotation(
        _cameraController!.description,
        _cameraController!.value.deviceOrientation,
      );
      if (rotation == null) {
        return;
      }
      final InputImage? inputImage = _toInputImage(image, rotation: rotation);
      if (inputImage == null) {
        return;
      }
      List<Barcode> barcodes = await _barcodeScanner.processImage(inputImage);
      if (barcodes.isEmpty && _supportsNativeCamera) {
        final InputImage? croppedInput = _toCroppedInputImage(
          image,
          rotation: rotation,
        );
        if (croppedInput != null) {
          barcodes = await _barcodeScanner.processImage(croppedInput);
        }
      }
      if (_stopBarcodeEnabled &&
          barcodes.any((barcode) => _matchesStopBarcode(barcode.rawValue))) {
        await _stopByBarcode();
        return;
      }
      final List<RejectedBarcodeCandidate> rejectedCandidates = barcodes
          .map(
            (Barcode barcode) => RejectedBarcodeCandidate(
              value: barcode.rawValue ?? '',
              area:
                  barcode.boundingBox.width.abs() *
                  barcode.boundingBox.height.abs(),
              format: barcode.format.name,
            ),
          )
          .toList(growable: false);
      final selected = _selectScan(
        barcodes.map(
          (b) => (
            value: b.rawValue ?? '',
            area: b.boundingBox.width.abs() * b.boundingBox.height.abs(),
            format: b.format.name,
          ),
        ),
      );
      final validCode = selected?.code;

      final RejectedBarcodeDecision? rejected = _postPrint
          ? null
          : RejectedBarcodePolicy.decide(
              candidates: rejectedCandidates,
              rules: _courierRules,
              now: now,
              lastCode: _lastRejectedBarcodeCode,
              lastShownAt: _lastRejectedBarcodeAt,
              allowQrCodes: _scanQrCodes,
            );
      if (rejected != null) {
        _logRejectedBarcode(rejected);
        _showRejectedBarcodeNotice(rejected, now);
      } else {
        _logSilentBarcodeFrame(rejectedCandidates, now);
      }
      final BarcodeObservation observation = _stabilityTracker.observe(
        validCode,
        now,
      );
      _syncAnalysisBoost(observation);
      if (observation.confirmedCode.isNotEmpty) {
        _candidateCode = '';
        _runInBackground(
          _handleConfirmedBarcode(
            observation.confirmedCode,
            now,
            sku: selected?.sku ?? false,
          ),
        );
      } else if (observation.candidateCode != _candidateCode) {
        _candidateCode = observation.candidateCode;
        notifyListeners();
      }
    } on Object {
      // broad-catch: A malformed analysis frame is isolated so it cannot
      // interrupt the active recording.
    } finally {
      _processingFrame = false;
    }
  }

  InputImage? _toInputImage(
    CameraImage image, {
    required InputImageRotation rotation,
  }) {
    if (image.planes.length != 1) {
      return null;
    }

    final Plane plane = image.planes.first;
    return InputImage.fromBytes(
      bytes: plane.bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: _supportsNativeCamera
            ? InputImageFormat.nv21
            : InputImageFormat.bgra8888,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
  }

  InputImage? _toCroppedInputImage(
    CameraImage image, {
    required InputImageRotation rotation,
  }) {
    if (image.planes.length != 1) {
      return null;
    }
    final Plane plane = image.planes.first;
    final Nv21CropResult? crop = cropNv21Center(
      bytes: plane.bytes,
      width: image.width,
      height: image.height,
      bytesPerRow: plane.bytesPerRow,
    );
    if (crop == null) {
      return null;
    }
    return InputImage.fromBytes(
      bytes: crop.bytes,
      metadata: InputImageMetadata(
        size: Size(crop.width.toDouble(), crop.height.toDouble()),
        rotation: rotation,
        format: InputImageFormat.nv21,
        bytesPerRow: crop.width,
      ),
    );
  }

  InputImageRotation? _inputImageRotation(
    CameraDescription camera,
    DeviceOrientation orientation,
  ) {
    if (!_supportsNativeCamera) {
      return InputImageRotationValue.fromRawValue(camera.sensorOrientation);
    }

    const Map<DeviceOrientation, int> compensations = <DeviceOrientation, int>{
      DeviceOrientation.portraitUp: 0,
      DeviceOrientation.landscapeLeft: 90,
      DeviceOrientation.portraitDown: 180,
      DeviceOrientation.landscapeRight: 270,
    };
    final int? compensation = compensations[orientation];
    if (compensation == null) {
      return null;
    }
    final int rotation = camera.lensDirection == CameraLensDirection.front
        ? (camera.sensorOrientation + compensation) % 360
        : (camera.sensorOrientation - compensation + 360) % 360;
    return InputImageRotationValue.fromRawValue(rotation);
  }

  Future<bool> _handleConfirmedBarcode(
    String code,
    DateTime now, {
    required bool sku,
  }) async {
    if (_barcodeBlocked || !isWorking || isBusy) {
      return false;
    }
    final MobileBarcodeCommand? command =
        BarcodeCandidatePolicy.mobileCommandFor(
          code,
          rules: _courierRules,
          exact: _postPrint,
        );
    if (command != null) {
      _handlingBarcode = true;
      try {
        await _handleMobileBarcodeCommand(command);
      } finally {
        _handlingBarcode = false;
      }
      return true;
    }
    if (_postPrint) {
      if (isRecording && _timeline.isActive) {
        if (sku) {
          if (_timeline.addSku(code)) {
            _showSkuFeedback(code);
            notifyListeners();
          }
          return true;
        }
        _handlingBarcode = true;
        try {
          if (_timeline.bindCode(code, now) == null) return true;
          _boundOrderLookup = _loadBoundOrder(code);
          final saved = await _saveCurrentVideoAndWait();
          if (saved != null && !_disposed) {
            _showCameraNotice('${_courierRules.labelFor(code)} · 已保存');
          }
        } finally {
          _boundOrderLookup = null;
          _handlingBarcode = false;
        }
        return true;
      }
      if (!sku) {
        _showCameraNotice('${_courierRules.labelFor(code)} · 请先扫商品或开始录制');
        return true;
      }
    }
    if (!isRecording || !_timeline.isActive) {
      final generation = _operationGeneration;
      _openingScanGeneration = generation;
      try {
        final int t0 = DateTime.now().millisecondsSinceEpoch;
        final bool duplicate = !sku && await _hasRecentTrackingNumber(code);
        if (!_canStartScannedOrder(generation)) return false;
        final int t1 = DateTime.now().millisecondsSinceEpoch;
        _setActiveOrderInfo(null, announce: false);
        if (!sku) {
          _openingOrder = (
            generation: generation,
            waybill: BarcodeCandidatePolicy.waybill(code),
          );
        }
        final OrderInfo? orderInfo = sku
            ? null
            : await _lookupOrderInfoSafely(
                code,
              ).timeout(const Duration(seconds: 2), onTimeout: () => null);
        if (!_canStartScannedOrder(generation)) return false;
        final int t2 = DateTime.now().millisecondsSinceEpoch;
        _applyOrderLookup(orderInfo, announce: false);
        await _startRecording(sku ? '' : code);
        if (_disposed || generation != _operationGeneration || !isRecording) {
          return false;
        }
        if (sku) {
          if (_timeline.addSku(code)) _showSkuFeedback(code);
          _announceSkuStarted();
          notifyListeners();
          return true;
        }
        final int t3 = DateTime.now().millisecondsSinceEpoch;
        unawaited(
          _runtimeLog.log(
            kind: 'barcode_stage_timing',
            extra: <String, Object?>{
              'code': code,
              'duplicateMs': t1 - t0,
              'lookupMs': t2 - t1,
              'startRecordingMs': t3 - t2,
            },
          ),
        );
        _bindCurrentCode(code, _timeline.segmentStartedAt ?? now);
        if (duplicate) _showDuplicateOrderWarning(code);
        _announceOrderInfo(activeOrderInfo);
      } on Object catch (error) {
        if (_disposed || generation != _operationGeneration) return false;
        _recoverStartFailure(error, code);
        return false;
      } finally {
        if (_openingOrder?.generation == generation) _openingOrder = null;
        if (_openingScanGeneration == generation) _openingScanGeneration = null;
      }
      return true;
    }
    final BarcodeWorkAction action = BarcodeWorkModePolicy.decide(
      mode: _workMode,
      currentCode: _timeline.currentCode,
      scannedCode: code,
    );
    switch (action) {
      case BarcodeWorkAction.ignore:
        _candidateCode = '';
        if (_workMode == WorkMode.sameCodeStop &&
            _timeline.currentCode.isNotEmpty &&
            !JdBarcodePolicy.sameRecordingCode(
              _timeline.currentCode.toUpperCase(),
              code.toUpperCase(),
            )) {
          _showCameraNotice('单号不一致：$code');
          final String incidentKey = 'recording-order-mismatch:$code';
          _speechService.enqueue(
            SpeechPrompt.trackingNumberMismatch,
            incidentKey: incidentKey,
          );
          Timer(const Duration(seconds: 3), () {
            _speechService.resolveIncident(incidentKey);
          });
        }
        notifyListeners();
        return true;
      case BarcodeWorkAction.stopVideo:
        _handlingBarcode = true;
        try {
          final BarcodeMarker? completed = _timeline.completePackageIdentity(
            code,
          );
          if (completed != null) _showMarkerFeedback(completed);
          await _saveCurrentVideoAndWait();
        } finally {
          _handlingBarcode = false;
        }
        return true;
      case BarcodeWorkAction.startNextVideo:
        var started = false;
        _handlingBarcode = true;
        try {
          final generation = _operationGeneration;
          void announceSegmentStarted(BarcodeMarker marker) {
            started = true;
            _beepForScanAction('next');
            _speechService.resolveIncident(SpeechPrompt.segmentSaveFailed.name);
            _speechService.enqueue(SpeechPrompt.recordingStarted);
            _showMarkerFeedback(marker);
          }

          if (_supportsNativeCamera) {
            final duplicate = _hasRecentTrackingNumber(code);
            final order = _lookupOrderInfoSafely(code);
            Future<void>? binding;
            try {
              await _splitNativeRecording(
                code,
                onSegmentStarted: (marker) {
                  // 新录像已生效。上一单归档无论成功或失败都要应用本单查询。
                  binding = _loadBoundOrder(
                    code,
                    duplicateLookup: duplicate,
                    orderLookup: order,
                  );
                  _boundOrderLookup = binding;
                  announceSegmentStarted(marker);
                },
              );
            } finally {
              await binding;
              if (identical(_boundOrderLookup, binding)) {
                _boundOrderLookup = null;
              }
            }
            return started;
          }
          final duplicate = await _hasRecentTrackingNumber(code);
          final nextOrderInfo = await _lookupOrderInfoSafely(code);
          final marker = await _splitCameraRecording(
            code,
            nextOrderInfo: nextOrderInfo,
            onSegmentStarted: announceSegmentStarted,
          );
          if (marker != null &&
              !_disposed &&
              generation == _operationGeneration &&
              _isCurrentSegmentCode(code)) {
            if (duplicate) _showDuplicateOrderWarning(code);
            _applyOrderLookup(nextOrderInfo);
          }
        } on Object catch (error) {
          // broad-catch: Split failures keep the current recording recoverable
          // and surface both UI and offline speech errors below.
          _errorMessage = '录像分段保存失败\n$error';
          _speechService.enqueue(
            SpeechPrompt.segmentSaveFailed,
            incidentKey: SpeechPrompt.segmentSaveFailed.name,
          );
          if (!_disposed) {
            notifyListeners();
          }
        } finally {
          _handlingBarcode = false;
        }
        return started;
    }
  }

  void _recoverStartFailure(Object error, String code) {
    // broad-catch: Start failures are converted to visible error state and
    // a fixed offline speech incident below.
    unawaited(
      _runtimeLog.log(
        kind: 'recording_start_failed',
        extra: <String, Object?>{
          'code': code,
          'error': '$error',
          'recording': isRecording,
          'working': isWorking,
          'busy': isBusy,
          'cameraReady': isCameraReady,
          'capabilityMode': _capabilityMode.wireValue,
          'microphoneBusy': MicrophoneBusyPolicy.matches(error),
        },
      ),
    );
    _timeline.reset();
    _setActiveOrderInfo(null, announce: false);
    if (MicrophoneBusyPolicy.matches(error)) {
      // 麦克风被通话/其他应用占用时，直接告诉操作员原因和动作，
      // 不要只说一句「录制失败」。
      _errorMessage = MicrophoneBusyPolicy.notice;
      _speechService.enqueue(
        SpeechPrompt.microphoneBusy,
        incidentKey: SpeechPrompt.microphoneBusy.name,
      );
    } else {
      final String text = '$error';
      final bool cameraTornDown =
          text.contains('摄像头已经关闭') || text.contains('摄像头尚未准备完成');
      if (cameraTornDown) {
        // 切后台/锁屏会把原生摄像头拆掉，这种"开始失败"不是软件出错，
        // 不能播报「录制失败」，否则用户会以为软件有问题。
        _errorMessage = '录像已终止：应用切到后台或锁屏\n请保持屏幕常亮后重新开始';
      } else {
        _errorMessage = '无法开始录制，请重新对准面单\n$error';
        _speechService.enqueue(
          SpeechPrompt.recordingFailed,
          incidentKey: SpeechPrompt.recordingFailed.name,
        );
      }
    }
    _setPhase(PackingSessionPhase.waitingForBarcode);
  }

  /// 手动输入和扫码枪共用确认流程。提交成功也可能只是重复单号，
  /// 提示音由开录、停录和添加 SKU 各自触发，不在提交时播放。
  Future<bool> submitExternalTrackingNumber(
    String rawCode, {
    required bool validate,
  }) async {
    if (_barcodeBlocked ||
        isBusy ||
        _capture != null ||
        _pairingScanActive) {
      return false;
    }
    final String code = validate
        ? BarcodeCandidatePolicy.normalize(rawCode)
        : rawCode.trim();
    if (code.isEmpty) return false;

    if (_stopBarcodeEnabled && _matchesStopBarcode(rawCode)) {
      await _stopByBarcode();
      return true;
    }

    // 手动输入和扫码枪也支持与摄像头相同的包含式指令码。
    final MobileBarcodeCommand? command =
        BarcodeCandidatePolicy.mobileCommandFor(
          code,
          rules: _courierRules,
          exact: _postPrint,
        );
    if (command != null) {
      _handlingBarcode = true;
      try {
        await _handleMobileBarcodeCommand(command);
      } finally {
        _handlingBarcode = false;
      }
      return command != MobileBarcodeCommand.startRecording || isRecording;
    }

    final scan = _postPrint
        ? RecordThenScanPolicy.classify(code, _courierRules)
        : null;
    if (_postPrint && scan == null) return false;
    if (_postPrint && !isRecording && !scan!.sku) {
      _showCameraNotice('${_courierRules.labelFor(code)} · 请先扫商品或开始录制');
      return false;
    }
    if (validate && !_postPrint) {
      final DateTime now = DateTime.now();
      final RejectedBarcodeDecision? rejected = RejectedBarcodePolicy.decide(
        candidates: <RejectedBarcodeCandidate>[
          RejectedBarcodeCandidate(value: code, area: 1, format: 'code128'),
        ],
        rules: _courierRules,
        now: now,
        lastCode: _lastRejectedBarcodeCode,
        lastShownAt: _lastRejectedBarcodeAt,
        // 摄像头提示需要节流，提交结果不能因重复回车被节流而放行。
        throttle: false,
        allowQrCodes: _scanQrCodes,
      );
      if (rejected != null) {
        _showRejectedBarcodeNotice(rejected, now);
        return false;
      }
    }
    if (!isWorking) {
      await startWork();
      if (!isWorking) return false;
    }
    final opening = !isRecording;
    final generation = _operationGeneration;
    final accepted = await _handleConfirmedBarcode(
      scan?.code ?? code,
      DateTime.now(),
      sku: scan?.sku ?? false,
    );
    if (!accepted) return false;
    return !opening ||
        (generation == _operationGeneration && isWorking && isRecording);
  }

  Future<OrderInfo?> _lookupOrderInfoSafely(String code) async {
    try {
      return await _orderInfoReceiver.lookup(code);
    } on Object catch (error) {
      unawaited(
        _runtimeLog.log(
          kind: 'barcode_order_lookup_failed',
          extra: <String, Object?>{'error': '$error'},
        ),
      );
      return null;
    }
  }

  bool _isCurrentSegmentCode(String code) =>
      _timeline.currentCode.trim().toUpperCase() == code.trim().toUpperCase();

  /// 手机版指令码执行：清除输入、切发货/切退货、开始/停止工作。
  Future<void> _handleMobileBarcodeCommand(
    MobileBarcodeCommand command, {
    bool waitForOperationMode = true,
  }) async {
    switch (command) {
      case MobileBarcodeCommand.clearInput:
        _candidateCode = '';
        _showCameraNotice('扫码框已清除');
        break;
      case MobileBarcodeCommand.openFlash:
        await toggleTorch();
        break;
      case MobileBarcodeCommand.switchShipping:
      case MobileBarcodeCommand.switchReturn:
        final mode = command == MobileBarcodeCommand.switchShipping
            ? RecordingOperationMode.shipping
            : RecordingOperationMode.returnGoods;
        final operationModeUpdate = setOperationMode(mode);
        if (waitForOperationMode) {
          await operationModeUpdate;
        } else {
          _runInBackground(operationModeUpdate);
        }
        break;
      case MobileBarcodeCommand.startRecording:
        await startRecording();
        break;
      case MobileBarcodeCommand.stopRecording:
        await _stopAfterPostRoll();
        break;
    }
  }
}
