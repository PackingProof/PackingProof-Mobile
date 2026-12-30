part of 'packing_session_controller.dart';

mixin _PackingSessionStorageCoordinator on _PackingSessionBackupCoordinator {
  bool get isWorking;
  bool get isRecording;
  bool get isBusy;
  CameraDiagnosticsService get _cameraDiagnostics;

  int _storagePolicyHintRevision = 0;
  bool _storagePolicyHintPending = false;

  /// 空间不足且当前是「优先保留录像」时递增，界面据此弹出改策略的横幅。
  int get storagePolicyHintRevision => _storagePolicyHintRevision;

  bool get storagePolicyHintPending => _storagePolicyHintPending;

  void clearStoragePolicyHint() {
    if (!_storagePolicyHintPending) return;
    _storagePolicyHintPending = false;
    if (!_disposed) notifyListeners();
  }

  Future<RecordingSession?> stopWork();
  Future<void> _syncWorkScanForCamera();

  Timer? _storageMonitorTimer;
  String? _storageWarningMessage;
  Future<StorageSpaceResult>? _storageCheckFuture;
  StorageSpaceResult? _lastStorageResult;
  bool _storageReclaimInProgress = false;
  Timer? _storageReclaimProgressTimer;
  static const String _storageReclaimProgressMessage = '正在清理存储空间，请稍候';
  static const Duration _storageReclaimProgressDelay = Duration(
    milliseconds: 300,
  );
  int _queuedStorageNoticePriority = -1;
  int _reclaimedCount = 0;
  int _reclaimedBytes = 0;

  String get _reclaimSummary {
    if (_reclaimedCount == 0) return '';
    final caution = _storagePressurePolicy.deletesUnbacked ? '，可能包含未备份录像' : '';
    return '已清理 $_reclaimedCount 个录像，释放 '
        '${BackupStoragePolicy.label(_reclaimedBytes)}$caution';
  }

  StorageNotice? _storageNoticeToShow;
  int _storageNoticeRevision = 0;
  bool _storageStopRequested = false;
  Future<void>? _storageStopFuture;

  /// 回收检查每十秒一次，可用空间每秒都在变；内容不变时十分钟留一条采样。
  static const Duration _storageReclaimLogInterval = Duration(minutes: 10);
  final RepeatLogGate _storageReclaimLogGate = RepeatLogGate(
    window: _storageReclaimLogInterval,
  );

  bool get _cachedStorageInsufficient =>
      _lastStorageResult?.insufficient == true;

  StorageNotice? takeStorageNoticeForDisplay() {
    final StorageNotice? notice = _storageNoticeToShow;
    _storageNoticeToShow = null;
    return notice;
  }

  void _startStorageMonitor() {
    _storageMonitorTimer?.cancel();
    _storageMonitorTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) {
        if (isWorking && !_disposed) {
          _runInBackground(_checkStorageWhileWorking());
        }
      },
    );
  }

  void _stopStorageMonitor() {
    _storageMonitorTimer?.cancel();
    _storageMonitorTimer = null;
  }

  /// 工作期间巡检：先尽力回收，确实腾不出空间才停止录像。
  Future<StorageSpaceResult> _checkStorageWhileWorking() async {
    final StorageSpaceResult result = await _reclaimStorage();
    if (result.insufficient && isWorking) {
      await _requestStorageStopWhenIdle();
    }
    return result;
  }

  /// 回收空间：一次没清够就继续清，直到够用、没有进展或达到轮次上限。录像普遍只有
  /// 几十兆，单次回收常常只能腾出一部分；确实腾不出空间时才提示人工处理。
  Future<StorageSpaceResult> _reclaimStorage() async {
    StorageSpaceResult result = await _reclaimStorageOnce();
    for (
      int round = 1;
      round < 3 && result.insufficient && result.deletedCount > 0;
      round++
    ) {
      result = await _reclaimStorageOnce();
    }
    if (result.insufficient) {
      if (_storagePressurePolicy == StoragePressurePolicy.preserveFootage) {
        // 老用户默认「优先保留录像」：只能删电脑确认过的备份，腾不出空间就
        // 停录。这是唯一能让他继续打包的设置改动，所以必须主动引导。
        _storagePolicyHintPending = true;
        _storagePolicyHintRevision++;
      }
      _storageWarningMessage = isRecording
          ? '存储空间不足，正在停止录制'
          : result.insufficientMessage;
      if (!_disposed) notifyListeners();
    }
    return result;
  }

  /// 已知空间不足时先回收，回收不出空间才放弃当前切段。
  Future<bool> _ensureStorageForSegment() async {
    if (!_cachedStorageInsufficient) return true;
    return !(await _checkStorageWhileWorking()).insufficient;
  }

  /// 相机在剩余空间不足时拒绝切段。这里先立即回收空间再重试一次，避免因为一次
  /// 存储抖动就丢掉这一段；回收不出空间时把原错误交回上层处理。
  Future<NativeRecordingSplit?> _splitNativeWithStorageRecovery(
    ContinuousCameraService camera,
    String nextPath,
    String code,
  ) async {
    try {
      return await camera.split(nextPath, trackingNumber: code);
    } on PlatformException catch (error) {
      if (error.code != 'storage_low') rethrow;
      final result = await _checkStorageWhileWorking();
      if (result.insufficient || !isWorking) return null;
      try {
        return await camera.split(nextPath, trackingNumber: code);
      } on PlatformException catch (retry) {
        if (retry.code != 'storage_low') rethrow;
        await _requestStorageStopWhenIdle();
        return null;
      }
    }
  }

  /// 单次检查与回收；不做停止决定，空间是否够用、要不要停由调用方判断。
  Future<StorageSpaceResult> _reclaimStorageOnce() {
    if (_disposed) {
      return Future<StorageSpaceResult>.value(_storageNotApplicable);
    }
    final Future<StorageSpaceResult>? running = _storageCheckFuture;
    if (running != null) return running;

    _storageReclaimProgressTimer?.cancel();
    _storageReclaimProgressTimer = Timer(_storageReclaimProgressDelay, () {
      if (_disposed || _storageCheckFuture == null) return;
      _storageReclaimInProgress = true;
      _storageWarningMessage = _storageReclaimProgressMessage;
      notifyListeners();
    });

    late final Future<StorageSpaceResult> task;
    task = _performStorageReclaimOnce().whenComplete(() {
      _storageReclaimProgressTimer?.cancel();
      _storageReclaimProgressTimer = null;
      if (identical(_storageCheckFuture, task)) {
        _storageCheckFuture = null;
      }
      final bool progressWasVisible = _storageReclaimInProgress;
      _storageReclaimInProgress = false;
      if (_storageWarningMessage == _storageReclaimProgressMessage) {
        _storageWarningMessage = null;
      }
      if (!_disposed && progressWasVisible) notifyListeners();
    });
    _storageCheckFuture = task;
    return task;
  }

  Future<StorageSpaceResult> _performStorageReclaimOnce() async {
    try {
      final StorageSpaceResult result = await _lanBackupService
          .checkAndReclaimStorage();
      _lastStorageResult = result;
      // 用户报「空间不足」时，必须能回答"到底清理没有、清了多少、为什么
      // 腾不出来"。这里把回收结果和当时的清理策略一起落盘，但可用空间每十秒
      // 变一次，只有清理、告警、策略或工作状态变化才值得单独一条。
      final Map<String, Object?> storageLogFields = <String, Object?>{
        'policy': _storagePressurePolicy.storageValue,
        'availableBytes': result.availableBytes,
        'availableBeforeBytes': result.availableBytesBefore,
        'freedBytes': result.freedBytes,
        'deletedCount': result.deletedCount,
        'warning': result.warning,
        'insufficient': result.insufficient,
        'working': isWorking,
      };
      if (_storageReclaimLogGate.shouldEmit(
        Map<String, Object?>.of(storageLogFields)
          ..remove('availableBytes')
          ..remove('availableBeforeBytes'),
      )) {
        unawaited(
          _runtimeLog.log(
            kind: 'storage_reclaim',
            extra: <String, Object?>{
              ...storageLogFields,
              'suppressed': _storageReclaimLogGate.takeSuppressedCount(),
            },
          ),
        );
      }
      if (result.deletedCount > 0) {
        _reclaimedCount += result.deletedCount;
        _reclaimedBytes += result.freedBytes;
      }
      // 启动前可以连续回收多轮，确认可开工后再保存本轮的延迟提醒。
      if (!isWorking && result.insufficient) return result;
      if (result.deletedCount > 0 || (!isWorking && _reclaimedCount > 0)) {
        await _queueStorageNotice(
          StorageNotice(
            severity: StorageNoticeSeverity.reclaimed,
            message: '存储空间不足，$_reclaimSummary。建议缩短本机保留时间',
          ),
        );
        _storageWarningMessage = _reclaimSummary;
      } else if (result.warning) {
        await _queueStorageNotice(
          StorageNotice(
            severity: StorageNoticeSeverity.warning,
            message:
                '手机剩余空间不足 ${BackupStoragePolicy.warningLabel}，'
                '建议连接电脑备份或缩短本机录像保留时间',
          ),
        );
        _storageWarningMessage = '手机存储空间不足 ${BackupStoragePolicy.warningLabel}';
      }
      if (!result.insufficient &&
          !_disposed &&
          (result.deletedCount > 0 || result.warning)) {
        notifyListeners();
      }
      return result;
    } on Object {
      // broad-catch: Storage inspection failure must not delete files or stop
      // an otherwise healthy recording; the next periodic check retries it.
      return _storageNotApplicable;
    }
  }

  static const StorageSpaceResult _storageNotApplicable = StorageSpaceResult(
    availableBytes: 1 << 62,
    availableBytesBefore: 1 << 62,
    freedBytes: 0,
    deletedCount: 0,
    warning: false,
    insufficient: false,
  );

  Future<void> _queueStorageNotice(StorageNotice notice) async {
    if (notice.priority < _queuedStorageNoticePriority) return;
    if (notice.priority == _queuedStorageNoticePriority &&
        notice.severity != StorageNoticeSeverity.reclaimed) {
      return;
    }
    _queuedStorageNoticePriority = notice.priority;
    try {
      await _repository.queueStorageNotice(notice);
    } on Object catch (error) {
      // broad-catch: A failed reminder must never override a low-space result.
      if (_queuedStorageNoticePriority == notice.priority) {
        _queuedStorageNoticePriority = -1;
      }
      developer.log('Storage notice write failed', error: error);
    }
  }

  Future<void> _handleNativeStorageCritical() async {
    unawaited(_cameraDiagnostics.recordEvent(kind: 'storage_critical'));
    _runInBackground(_reclaimStorage());
    await _queueStorageNotice(
      const StorageNotice(
        severity: StorageNoticeSeverity.stopped,
        message: '存储空间不足导致录像写入失败，当前录像已停止。请清理手机空间或连接电脑完成备份',
      ),
    );
    _storageWarningMessage = '存储空间不足，正在停止录制';
    if (!_disposed) notifyListeners();
    if (isWorking) await _requestStorageStopWhenIdle();
  }

  Future<void> _requestStorageStopWhenIdle() {
    final Future<void>? pending = _storageStopFuture;
    if (pending != null) return pending;
    late final Future<void> task;
    task = _stopForStorageWhenIdle().whenComplete(() {
      if (identical(_storageStopFuture, task)) _storageStopFuture = null;
    });
    _storageStopFuture = task;
    return task;
  }

  Future<void> _stopForStorageWhenIdle() async {
    if (_disposed || !isWorking) return;
    while (!_disposed && isWorking && isBusy) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (_disposed || !isWorking || _storageStopRequested) return;
    _storageStopRequested = true;
    try {
      if (isRecording) {
        final summary = _reclaimSummary;
        await _queueStorageNotice(
          StorageNotice(
            severity: StorageNoticeSeverity.stopped,
            message: [
              if (summary.isNotEmpty) summary,
              '空间不足，录像已停止',
              '请清理手机空间或连接电脑完成备份',
            ].join('。'),
          ),
        );
      }
      await stopWork();
    } finally {
      _storageStopRequested = false;
    }
  }

  Future<void> _releaseStorageNoticeAfterWork() async {
    // 结束工作回到待机后重新开启空闲扫码：扫到下一张面单直接开始工作。
    unawaited(_syncWorkScanForCamera());
    _storageWarningMessage = null;
    final StorageNotice? notice;
    try {
      notice = await _repository.takeStorageNoticeAfterWork(DateTime.now());
    } on Object catch (error) {
      // broad-catch: The recording has already been saved.
      developer.log('Storage notice read failed', error: error);
      return;
    }
    if (notice == null || _disposed) return;
    _storageNoticeToShow = notice;
    _storageNoticeRevision++;
    notifyListeners();
  }

  @visibleForTesting
  Future<StorageSpaceResult> checkStorageForTesting() => _reclaimStorageOnce();

  @visibleForTesting
  Future<StorageSpaceResult> checkStorageWhileWorkingForTesting() =>
      _checkStorageWhileWorking();
}
