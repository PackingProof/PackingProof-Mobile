import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/floating_dock.dart';
import '../app/app_build_config.dart';
import '../app/app_update_links.dart';
import '../app/packing_proof_theme.dart';
import '../controllers/packing_session_controller.dart';
import '../models/barcode_marker.dart';
import '../models/recording_operation_mode.dart';
import '../models/recording_orientation.dart';
import '../models/work_mode.dart';
import '../platform/platform_capabilities.dart';
import '../widgets/idle_screen_dimmer.dart';
import '../models/order_info.dart';
import '../models/storage_notice.dart';
import '../models/lan_backup.dart';
import '../services/preview_cover_transform.dart';
import '../services/scan_guide_geometry.dart';
import '../services/lan_backup_discovery_service.dart';
import '../services/lan_backup_host_file_cache.dart';
import '../services/continuous_camera_service.dart';
import '../services/camera_capability_policy.dart';
import '../services/session_repository.dart';
import '../services/speech_prompt_service.dart';
import '../services/watermark_geometry.dart';
import '../widgets/order_info_sheet.dart';
import '../widgets/text_selection_menu.dart';
import '../widgets/tracking_number_keypad.dart';
import '../widgets/two_button_confirm_dialog.dart';
import 'recordings_screen.dart';

@visibleForTesting
bool shouldSuspendPackingSession(AppLifecycleState state) {
  return state == AppLifecycleState.hidden ||
      state == AppLifecycleState.paused ||
      state == AppLifecycleState.detached;
}

enum PackingBackAction {
  cancelPairing,
  keepWorking,
  showHome,
  armExit,
  exitApp,
}

@visibleForTesting
PackingBackAction resolvePackingBackAction({
  required bool pairingActive,
  required bool pairingMessageVisible,
  required bool workInProgress,
  required int selectedTab,
  required DateTime now,
  DateTime? exitArmedAt,
}) {
  if (pairingActive || pairingMessageVisible) {
    return PackingBackAction.cancelPairing;
  }
  if (workInProgress) return PackingBackAction.keepWorking;
  if (selectedTab != 1) return PackingBackAction.showHome;
  if (exitArmedAt != null) {
    final Duration elapsed = now.difference(exitArmedAt);
    if (!elapsed.isNegative && elapsed <= const Duration(seconds: 2)) {
      return PackingBackAction.exitApp;
    }
  }
  return PackingBackAction.armExit;
}

@visibleForTesting
bool shouldBlockTabSwitch({
  required bool workInProgress,
  required bool busy,
  required int from,
  required int to,
}) => (workInProgress || busy) && to != 1;

@visibleForTesting
bool shouldHideMainBottomNavigation({
  required bool pairingScanActive,
  required bool working,
  bool historyManaging = false,
}) => pairingScanActive || working || historyManaging;

@visibleForTesting
Future<void> showComputerPairingFailureDialog(
  BuildContext context,
  String message,
) {
  return showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: const Text('连接电脑失败'),
      content: Text(message),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}

@visibleForTesting
Future<bool> showComputerReplacementDialog(
  BuildContext context,
  ComputerReplacementPrompt prompt,
) async {
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext dialogContext) => TwoButtonConfirmDialog(
          title: '更换备份电脑？',
          message:
              '当前：${prompt.currentComputer}\n新的电脑：${prompt.newComputer}\n\n更换后，后续录像将备份到新的电脑',
          confirmLabel: '继续绑定',
        ),
      ) ??
      false;
}

const String mobileAppDownloadUrl = packingProofAndroidReleasesUrl;

/// 提示条上的版本号带构建号，跟「关于」页的 v1.2.3+11045 写法保持一致
String _noticeVersionLabel(String version, int buildNumber) =>
    buildNumber > 0 ? 'v$version+$buildNumber' : 'v$version';

/// 更新提示条就一两行：第一行直接说要更新到哪个版本（含构建号）。
/// 提示条本身就是"手机 App 更新"这件事，不用再写一遍；只有需要更新时，
/// 才补一行电脑端给的原因。
@visibleForTesting
String mobileUpdateNoticeText(MobileAppUpdateNotice notice) {
  if (notice.updateRequired) {
    final String required =
        _noticeVersionLabel(notice.minimumVersion, notice.minimumBuildNumber);
    return notice.message.isEmpty
        ? '电脑端要求 $required 或更高\n请更新后再继续使用'
        : '最低 $required\n${notice.message}';
  }
  // 建议更新时不再复述"发现新版手机 App"：那正是提示条本身在说的事
  return '最新 ${_noticeVersionLabel(notice.latestVersion, notice.latestBuildNumber)}';
}

@visibleForTesting
Future<void> showMobileAppUpdateNotice(
  BuildContext context,
  MobileAppUpdateNotice notice, {
  Future<bool> Function(Uri uri)? openUrl,
}) {
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentMaterialBanner();
  final ScaffoldFeatureController<MaterialBanner, MaterialBannerClosedReason>
  controller = messenger.showMaterialBanner(
    MaterialBanner(
      leading: const Icon(Icons.system_update_rounded),
      // 就两行：合并了原来的标题行，高度也就降下来了
      content: Text(
        mobileUpdateNoticeText(notice),
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: messenger.hideCurrentMaterialBanner,
          child: const Text('稍后'),
        ),
        TextButton(
          onPressed: () {
            messenger.hideCurrentMaterialBanner();
            unawaited(
              _showMobileUpdateInstructions(
                context,
                Uri.parse(packingProofAppUpdateUrl()),
                openUrl,
              ),
            );
          },
          child: const Text('打开下载页面'),
        ),
      ],
    ),
  );
  return controller.closed.then<void>((_) {});
}

Future<void> _showMobileUpdateInstructions(
  BuildContext context,
  Uri uri,
  Future<bool> Function(Uri uri)? openUrl,
) async {
  final bool ios = defaultTargetPlatform == TargetPlatform.iOS;
  final bool? confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) => TwoButtonConfirmDialog(
      title: '更新说明',
      message: ios
          ? '即将打开 TestFlight。请在 TestFlight 中完成更新；如果尚未安装 TestFlight，请先按系统提示安装'
          : '即将打开 Gitee 下载页面。下载 APK 后，如果文件被自动追加了其他后缀，请删除多余后缀并恢复为 .apk，再覆盖安装。请勿卸载应用，以免影响本机录像和设置',
      confirmLabel: '继续',
    ),
  );
  if (confirmed != true) return;
  await (openUrl ??
          (Uri value) => launchUrl(value, mode: LaunchMode.externalApplication))
      .call(uri);
}

/// 手动补录单号的输入面板。
///
/// 用底部面板而不是对话框：应用内键盘要占满整屏宽度才放得下 QWERTY 键位。
@visibleForTesting
Future<void> showManualTrackingSheet(
  BuildContext context, {
  required Future<bool> Function(String rawCode, {required bool validate})
  onSubmit,
  bool initialValidate = true,
  bool recordThenScan = false,
  Future<void> Function(bool enabled)? onValidateChanged,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (BuildContext sheetContext) => _ManualTrackingSheet(
    onSubmit: onSubmit,
    initialValidate: initialValidate,
    recordThenScan: recordThenScan,
    onValidateChanged: onValidateChanged,
  ),
);

class _ManualTrackingSheet extends StatefulWidget {
  const _ManualTrackingSheet({
    required this.onSubmit,
    required this.initialValidate,
    required this.recordThenScan,
    this.onValidateChanged,
  });

  final Future<bool> Function(String rawCode, {required bool validate})
  onSubmit;
  final bool initialValidate;
  final bool recordThenScan;
  final Future<void> Function(bool enabled)? onValidateChanged;

  @override
  State<_ManualTrackingSheet> createState() => _ManualTrackingSheetState();
}

class _ManualTrackingSheetState extends State<_ManualTrackingSheet> {
  final TextEditingController _input = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  late bool _validate;
  bool _submitting = false;
  String? _errorMessage;
  Timer? _keyboardProbe;
  bool _systemKeyboardProbed = false;
  bool _hasInput = false;

  /// 应用内键盘的显示意图：null 表示交给自动判断，非空表示用户手动指定过。
  bool? _keypadOverride;

  /// 请求显示系统键盘后给它一点时间弹出来。
  static const Duration _systemKeyboardProbeDelay = Duration(milliseconds: 450);

  @override
  void initState() {
    super.initState();
    _validate = widget.initialValidate;
    // 清除按钮要随“有没有内容”出现和消失。
    _input.addListener(_handleInputChanged);
    // 主页扫码枪焦点会主动隐藏键盘；面板打开后才恢复软键盘输入。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showKeyboard();
    });
  }

  void _handleInputChanged() {
    final bool hasText = _input.text.isNotEmpty;
    if (hasText == _hasInput) return;
    setState(() => _hasInput = hasText);
  }

  /// 面板一打开就把焦点交给输入框，系统键盘交给框架在拿到焦点时自己拉起。
  ///
  /// 这里再补一条 `TextInput.show`，会让引擎在键盘弹出的过程中重复调用
  /// `becomeFirstResponder`，iOS 上会崩在 UIKit 内部。
  /// 接了扫码枪或外接键盘时系统会抑制软键盘，这里不去猜有没有外设，
  /// 只看请求之后键盘到底有没有顶起来，没有才交给应用内键盘。
  void _showKeyboard() {
    _inputFocus.requestFocus();
    _keyboardProbe?.cancel();
    _keyboardProbe = Timer(_systemKeyboardProbeDelay, () {
      if (!mounted || _systemKeyboardProbed) return;
      setState(() => _systemKeyboardProbed = true);
    });
  }

  bool get _keypadVisible =>
      _keypadOverride ??
      (_systemKeyboardProbed && MediaQuery.viewInsetsOf(context).bottom <= 0);

  /// 输入框上的键盘按钮：手动收起后还能再叫回来，两套键盘始终只留一套。
  void _toggleKeypad() {
    final bool show = !_keypadVisible;
    setState(() => _keypadOverride = show);
    if (show) {
      _inputFocus.requestFocus();
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
      return;
    }
    // 输入框还握着焦点时框架不会再发一次 show（平台侧收起键盘不一定会断开
    // 框架连接，例如安卓），这里补一条。焦点已经交出去时 requestFocus 会让
    // 框架带着新连接自己拉起键盘，再补一条就是重复拉起了。
    final bool frameworkHoldsConnection = _inputFocus.hasFocus;
    _inputFocus.requestFocus();
    if (frameworkHoldsConnection) {
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
    }
  }

  Future<void> _pasteFromClipboard() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    final String value = data?.text?.trim() ?? '';
    if (!mounted) return;
    if (value.isEmpty) {
      setState(() => _errorMessage = '剪贴板里没有可用文本');
      return;
    }
    setState(() => _errorMessage = null);
    _input.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  void _insertText(String text) {
    final TextEditingValue value = _input.value;
    final TextSelection selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final String updated = value.text.replaceRange(
      selection.start,
      selection.end,
      text,
    );
    _input.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: selection.start + text.length),
    );
  }

  void _backspace() {
    final TextEditingValue value = _input.value;
    if (value.text.isEmpty) return;
    final TextSelection selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    if (selection.start != selection.end) {
      _insertText('');
      return;
    }
    if (selection.start == 0) return;
    _input.value = TextEditingValue(
      text: value.text.replaceRange(selection.start - 1, selection.start, ''),
      selection: TextSelection.collapsed(offset: selection.start - 1),
    );
  }

  void _clearInput() {
    _input.value = TextEditingValue.empty;
  }

  @override
  void dispose() {
    _keyboardProbe?.cancel();
    _input.removeListener(_handleInputChanged);
    _inputFocus.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _submit([String? submittedValue]) async {
    if (_submitting) return;
    if (submittedValue != null && submittedValue != _input.text) {
      _input.text = submittedValue;
    }
    setState(() {
      _submitting = true;
      _errorMessage = null;
    });
    final bool ok = await widget.onSubmit(_input.text, validate: _validate);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _submitting = false;
      _errorMessage = _input.text.trim().isEmpty
          ? '请输入单号'
          : widget.recordThenScan
          ? '请先扫商品开录，再提交面单。请检查 SKU 黑名单'
          : _validate
          ? '请到「扫码设置 → 选择快递」检查面单规则'
          : '当前无法提交，请稍后重试';
    });
    _inputFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Padding(
      // 系统键盘弹出时把面板顶上去，别盖住输入框。
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Padding(
          // 全面屏机型底部要留出手势区之外的余量，键盘不贴着屏幕下沿。
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text(
                '输入单号',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 2),
              const Text(
                '支持扫码枪输入',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 12),
              Focus(
                onKeyEvent: (FocusNode node, KeyEvent event) {
                  if (event is KeyDownEvent &&
                      (event.logicalKey == LogicalKeyboardKey.enter ||
                          event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
                    unawaited(_submit());
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                // 与历史页搜索框保持一致：同样的外观、粘贴按钮和清除按钮。
                child: SearchBar(
                  key: const Key('manual-tracking-input'),
                  controller: _input,
                  focusNode: _inputFocus,
                  autoFocus: true,
                  contextMenuBuilder: buildFlutterTextSelectionMenu,
                  hintText: widget.recordThenScan ? '输入商品码或面单号' : '输入或粘贴单号',
                  leading: const Icon(Icons.local_shipping_rounded),
                  onSubmitted: (String value) => unawaited(_submit(value)),
                  trailing: <Widget>[
                    IconButton(
                      key: const Key('manual-tracking-keyboard-button'),
                      tooltip: _keypadVisible ? '收起键盘' : '呼出键盘',
                      onPressed: _toggleKeypad,
                      icon: Icon(
                        _keypadVisible
                            ? Icons.keyboard_hide_rounded
                            : Icons.keyboard_rounded,
                      ),
                    ),
                    IconButton(
                      key: const Key('manual-tracking-paste-button'),
                      tooltip: '粘贴单号',
                      onPressed: _pasteFromClipboard,
                      icon: const Icon(Icons.content_paste_rounded),
                    ),
                    if (_hasInput)
                      IconButton(
                        key: const Key('manual-tracking-clear-button'),
                        tooltip: '清除输入',
                        onPressed: _clearInput,
                        icon: const Icon(Icons.close_rounded),
                      ),
                  ],
                ),
              ),
              if (_errorMessage != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _errorMessage!,
                    style: TextStyle(color: colors.error),
                  ),
                ),
              if (!widget.recordThenScan)
                CheckboxListTile(
                  value: _validate,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('校验单号'),
                  onChanged: _submitting
                      ? null
                      : (bool? value) {
                          final bool enabled = value ?? true;
                          setState(() => _validate = enabled);
                          final Future<void> Function(bool enabled)? callback =
                              widget.onValidateChanged;
                          if (callback != null) unawaited(callback(enabled));
                        },
                ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        padding: EdgeInsets.zero,
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _submitting
                          ? null
                          : () => Navigator.pop(context),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        padding: EdgeInsets.zero,
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _submitting ? null : _submit,
                      child: const Text('提交'),
                    ),
                  ),
                ],
              ),
              if (_keypadVisible)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: TrackingNumberKeypad(
                    hint: '外接设备占用了系统键盘，可用下方键盘输入',
                    onInsert: _insertText,
                    onBackspace: _backspace,
                    onClear: _clearInput,
                    onSubmit: _submitting ? null : () => unawaited(_submit()),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class PackingHomeScreen extends StatefulWidget {
  const PackingHomeScreen({
    this.repository,
    this.buildConfig = AppBuildConfig.environment,
    super.key,
  });

  final SessionRepository? repository;
  final AppBuildConfig buildConfig;

  @override
  State<PackingHomeScreen> createState() => _PackingHomeScreenState();
}

class _PackingHomeScreenState extends State<PackingHomeScreen>
    with WidgetsBindingObserver {
  late final PackingSessionController _controller;
  late final LanBackupHostDiscoveryService _backupHostDiscovery;
  int _selectedTab = 1;
  bool _historyManaging = false;
  int _handledPairingSuccessRevision = 0;
  int _handledPairingFailureRevision = 0;
  int _handledPairingReplacementRevision = 0;
  String _handledMobileUpdateSignature = '';
  bool _mobileUpdateNoticeScheduled = false;
  bool _autoOpenCleanup = false;
  int _handledStoragePolicyHintRevision = 0;
  int _handledStorageNoticeRevision = 0;
  bool _capabilityNoticeDialogShown = false;
  int _transientReturnTab = 1;
  DateTime? _exitArmedAt;
  String _scanInput = '';
  String _lastCameraCandidateCode = '';
  final FocusNode _scanInputFocus = FocusNode();
  bool _scanSubmitting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = PackingSessionController(
      repository: widget.repository,
      speechService: SpeechPromptService(),
    );
    _controller.addListener(_handleControllerChanged);
    _backupHostDiscovery = LanBackupHostDiscoveryService(
      cache: LanBackupHostFileCache(),
    );
    unawaited(_controller.initialize());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusScanInputSilently();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_resumeSession());
    } else if (shouldSuspendPackingSession(state)) {
      unawaited(_controller.handleInactive());
    }
  }

  Future<void> _resumeSession() async {
    await _controller.handleResumed();
    await _controller.setPreviewActive(
      _selectedTab == 1 || _controller.capturingBarcode,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_handleControllerChanged);
    _controller.dispose();
    _backupHostDiscovery.dispose();
    _scanInputFocus.dispose();
    super.dispose();
  }

  /// 丢弃外接键盘／扫码枪敲了一半的缓冲。
  /// 焦点离开过扫码框之后，这截内容不能再和下一次输入拼在一起。
  void _clearScanInput() {
    if (!mounted || _scanInput.isEmpty) return;
    setState(() => _scanInput = '');
  }

  void _focusScanInputSilently() {
    if (!mounted || _selectedTab != 1) return;
    _clearScanInput();
    _scanInputFocus.requestFocus();
    unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
  }

  Future<void> _submitScanInput() async {
    if (_scanSubmitting) return;
    final String value = _scanInput;
    if (value.trim().isEmpty) return;
    setState(() {
      _scanSubmitting = true;
      _scanInput = '';
    });
    await _controller.submitExternalTrackingNumber(value, validate: true);
    if (!mounted) return;
    setState(() => _scanSubmitting = false);
    _focusScanInputSilently();
  }

  void _handleControllerChanged() {
    if (!mounted) return;
    final String cameraCandidate = _controller.candidateCode;
    if (cameraCandidate != _lastCameraCandidateCode) {
      final bool hadCameraCandidate = _lastCameraCandidateCode.isNotEmpty;
      _lastCameraCandidateCode = cameraCandidate;
      if ((cameraCandidate.isNotEmpty || hadCameraCandidate) &&
          _scanInput.isNotEmpty) {
        setState(() => _scanInput = '');
      }
    }
    if (_capabilityNoticeDialogShown) return;
    final String? notice = _controller.takeCapabilityNoticeForDisplay();
    if (notice == null || _controller.phase != PackingSessionPhase.ready) {
      return;
    }
    _capabilityNoticeDialogShown = true;
    unawaited(_showCapabilityNoticeDialog(notice));
  }

  Future<void> _showCapabilityNoticeDialog(String notice) {
    return showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('摄像头兼容模式'),
        content: Text(notice),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _showManualTrackingSheet() async {
    // 外接键盘敲了一半又改用弹窗时，残留的缓冲会和之后的扫码内容拼在一起。
    _clearScanInput();
    await showManualTrackingSheet(
      context,
      onSubmit: _controller.submitExternalTrackingNumber,
      initialValidate: _controller.manualTrackingValidationEnabled,
      recordThenScan: _controller.workMode == WorkMode.recordThenScan,
      onValidateChanged: _controller.setManualTrackingValidationEnabled,
    );
    _focusScanInputSilently();
  }

  Future<void> _toggleWork() async {
    _resetExitIntent();
    if (_controller.isWorking) {
      await _controller.stopWorkManually();
      return;
    }
    await _controller.startRecording();
  }

  void _selectTab(int value) {
    if (shouldBlockTabSwitch(
      workInProgress: _controller.isWorking,
      busy: _controller.isBusy,
      from: _selectedTab,
      to: value,
    )) {
      _resetExitIntent();
      _showBackMessage('录制中，请先停止录制');
      return;
    }
    _resetExitIntent();
    setState(() => _selectedTab = value);
    if (value == 1) {
      _focusScanInputSilently();
    }
    unawaited(_controller.setPreviewActive(value == 1));
    if (value == 0) unawaited(_controller.refreshSessions());
  }

  void _beginComputerPairing() {
    _resetExitIntent();
    setState(() {
      _transientReturnTab = _selectedTab;
      _selectedTab = 1;
    });
    unawaited(_controller.setPreviewActive(true));
    _controller.beginComputerPairing();
  }

  void _cancelComputerPairingAndReturn() {
    _controller.cancelComputerPairing();
    _returnFromTransientScan();
  }

  void _returnFromTransientScan() {
    final int targetTab = _transientReturnTab;
    _resetExitIntent();
    setState(() {
      _selectedTab = targetTab;
      _transientReturnTab = 1;
    });
    unawaited(_controller.setPreviewActive(targetTab == 1));
    if (targetTab == 0) unawaited(_controller.refreshSessions());
  }

  Future<void> _returnToHistoryAndShowPairingFailure(String message) async {
    setState(() {
      _selectedTab = 0;
      _transientReturnTab = 1;
    });
    _resetExitIntent();
    await _controller.setPreviewActive(false);
    await _controller.refreshSessions();
    if (!mounted) return;
    await showComputerPairingFailureDialog(context, message);
  }

  Future<void> _returnToHistoryAndConfirmComputerReplacement(
    ComputerReplacementPrompt prompt,
  ) async {
    setState(() {
      _selectedTab = 0;
      _transientReturnTab = 1;
    });
    _resetExitIntent();
    await _controller.setPreviewActive(false);
    await _controller.refreshSessions();
    if (!mounted) return;
    final bool confirmed = await showComputerReplacementDialog(context, prompt);
    if (!mounted) return;
    if (confirmed) {
      await _controller.confirmPendingComputerReplacement();
    } else {
      _controller.cancelPendingComputerReplacement();
    }
  }

  void _resetExitIntent() {
    _exitArmedAt = null;
  }

  void _showBackMessage(String message) {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
      );
  }

  void _handleSystemBack() {
    if (_historyManaging) {
      return;
    }
    final DateTime now = DateTime.now();
    final PackingBackAction action = resolvePackingBackAction(
      pairingActive: _controller.pairingScanActive,
      pairingMessageVisible:
          _controller.pairingMessage != null && _transientReturnTab != 1,
      workInProgress:
          _controller.isWorking ||
          _controller.phase == PackingSessionPhase.starting ||
          _controller.phase == PackingSessionPhase.saving,
      selectedTab: _selectedTab,
      now: now,
      exitArmedAt: _exitArmedAt,
    );
    switch (action) {
      case PackingBackAction.cancelPairing:
        _cancelComputerPairingAndReturn();
        return;
      case PackingBackAction.keepWorking:
        _resetExitIntent();
        _showBackMessage('录制中，请先停止录制');
        return;
      case PackingBackAction.showHome:
        _selectTab(1);
        return;
      case PackingBackAction.armExit:
        _exitArmedAt = now;
        _showBackMessage('再按一次返回退出应用');
        return;
      case PackingBackAction.exitApp:
        _resetExitIntent();
        unawaited(_shutdownAndExit());
        return;
    }
  }

  Future<void> _shutdownAndExit() async {
    await _controller.shutdown();
    await SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (BuildContext context, Widget? child) {
        final int pairingSuccessRevision = _controller.pairingSuccessRevision;
        if (pairingSuccessRevision > _handledPairingSuccessRevision) {
          _handledPairingSuccessRevision = pairingSuccessRevision;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            setState(() {
              _selectedTab = 0;
              _transientReturnTab = 1;
            });
            _resetExitIntent();
            unawaited(_controller.setPreviewActive(false));
          });
        }
        final int pairingFailureRevision = _controller.pairingFailureRevision;
        if (pairingFailureRevision > _handledPairingFailureRevision) {
          _handledPairingFailureRevision = pairingFailureRevision;
          final String? message = _controller.takePairingFailureForDisplay();
          if (message != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              unawaited(_returnToHistoryAndShowPairingFailure(message));
            });
          }
        }
        final int pairingReplacementRevision =
            _controller.pairingReplacementRevision;
        if (pairingReplacementRevision > _handledPairingReplacementRevision) {
          _handledPairingReplacementRevision = pairingReplacementRevision;
          final ComputerReplacementPrompt? prompt = _controller
              .takeComputerReplacementPrompt();
          if (prompt != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              unawaited(_returnToHistoryAndConfirmComputerReplacement(prompt));
            });
          }
        }
        final int storageNoticeRevision = _controller.storageNoticeRevision;
        final int storagePolicyHintRevision =
            _controller.storagePolicyHintRevision;
        if (storagePolicyHintRevision > _handledStoragePolicyHintRevision &&
            _controller.storagePolicyHintPending &&
            !_controller.isWorking &&
            _controller.storagePressurePolicy ==
                StoragePressurePolicy.preserveFootage) {
          _handledStoragePolicyHintRevision = storagePolicyHintRevision;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _showStoragePolicyHintBanner();
          });
        }
        if (storageNoticeRevision > _handledStorageNoticeRevision) {
          _handledStorageNoticeRevision = storageNoticeRevision;
          final StorageNotice? notice = _controller
              .takeStorageNoticeForDisplay();
          if (notice != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || _controller.isWorking) return;
              unawaited(_showStorageNotice(notice));
            });
          }
        }
        final MobileAppUpdateNotice? mobileAppUpdate =
            _controller.backupSnapshot.mobileAppUpdate;
        if (mobileAppUpdate != null &&
            mobileAppUpdate.signature != _handledMobileUpdateSignature &&
            !_mobileUpdateNoticeScheduled) {
          _mobileUpdateNoticeScheduled = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            unawaited(
              _controller
                  .reserveMobileUpdatePrompt()
                  .then<void>((bool allowed) async {
                    if (!context.mounted || !allowed) return;
                    _handledMobileUpdateSignature = mobileAppUpdate.signature;
                    await showMobileAppUpdateNotice(context, mobileAppUpdate);
                  })
                  .whenComplete(() => _mobileUpdateNoticeScheduled = false),
            );
          });
        }
        final home = PopScope<Object?>(
          canPop: false,
          onPopInvokedWithResult: (bool didPop, Object? result) {
            if (!didPop) _handleSystemBack();
          },
          child: Scaffold(
            extendBody: true,
            body: Stack(
              children: <Widget>[
                IndexedStack(
                  index: _selectedTab,
                  children: <Widget>[
                    _buildRecordingsScreen(RecordingsScreenMode.history),
                    PackingHomeView(
                      cameraController: _controller.cameraController,
                      nativeTextureId: _controller.nativeTextureId,
                      nativePreviewSize: _controller.nativePreviewSize,
                      phase: _controller.phase,
                      elapsed: _controller.elapsed,
                      elapsedListenable: _controller.elapsedListenable,
                      lastMarker: _controller.lastMarker,
                      courierLabel: _controller.lastMarker == null
                          ? null
                          : _controller.courierRules.labelFor(_controller.lastMarker!.code),
                      candidateCode: _controller.candidateCode.isNotEmpty
                          ? _controller.candidateCode
                          : _scanInput,
                      currentCode: _controller.currentCode,
                      orderInfo: _controller.activeOrderInfo,
                      workMode: _controller.workMode,
                      operationMode: _controller.operationMode,
                      recordingOrientation: _controller.recordingOrientation,
                      nativeLiveWatermark: _controller.capabilities.supports(
                        PlatformCapability.liveRecordingWatermark,
                      ),
                      watermarkEnabled: _controller.watermarkEnabled,
                      capabilityMode: _controller.capabilityMode,
                      capabilityProbeMessage:
                          _controller.capabilityProbeMessage,
                      canFinishCurrentOrder: _controller.canFinishCurrentOrder,
                      errorMessage: _controller.errorMessage,
                      scanWarningMessage: _controller.scanWarningMessage,
                      activePostRollSeconds: _controller.activePostRollSeconds,
                      cameraNotice: _controller.cameraNotice,
                      cameraNoticeWarning: _controller.cameraNoticeWarning,
                      rejectedBarcodeMessage:
                          _controller.rejectedBarcodeMessage,
                      pairingScanActive: _controller.pairingScanActive,
                      pairingMessage: _controller.pairingMessage,
                      flashAvailable: _controller.flashAvailable,
                      torchEnabled: _controller.torchEnabled,
                      cameraSwitchAvailable: _controller.cameraSwitchAvailable,
                      frontCameraActive: _controller.frontCameraActive,
                      backCameraLenses: _controller.backCameraLenses,
                      activeCameraId: _controller.activeCameraId,
                      onCameraSelected: _controller.switchToCamera,
                      onPairingCancel: _cancelComputerPairingAndReturn,
                      onTorchPressed: () => _controller.toggleTorch(),
                      onCameraSwitchPressed: _controller.switchCamera,
                      onOperationModeChanged: _controller.setOperationMode,
                      onFinishOrder: _controller.finishCurrentOrder,
                      onPrimaryPressed: _toggleWork,
                      onManualTrackingPressed: _showManualTrackingSheet,
                      onRetryPressed: _controller.retryInitialize,
                    ),
                    _buildRecordingsScreen(RecordingsScreenMode.settings),
                  ],
                ),
                if (_selectedTab == 1)
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 2,
                    child: Focus(
                      focusNode: _scanInputFocus,
                      autofocus: true,
                      onKeyEvent: (FocusNode node, KeyEvent event) {
                        if (event is! KeyDownEvent) {
                          return KeyEventResult.ignored;
                        }
                        if (event.logicalKey == LogicalKeyboardKey.enter ||
                            event.logicalKey ==
                                LogicalKeyboardKey.numpadEnter) {
                          unawaited(_submitScanInput());
                          return KeyEventResult.handled;
                        }
                        if (event.logicalKey == LogicalKeyboardKey.backspace) {
                          if (_scanInput.isNotEmpty) {
                            setState(() {
                              _scanInput = _scanInput.substring(
                                0,
                                _scanInput.length - 1,
                              );
                            });
                          }
                          return KeyEventResult.handled;
                        }
                        final String character = event.character ?? '';
                        if (character.isEmpty ||
                            event.logicalKey == LogicalKeyboardKey.shiftLeft ||
                            event.logicalKey == LogicalKeyboardKey.shiftRight ||
                            event.logicalKey ==
                                LogicalKeyboardKey.controlLeft ||
                            event.logicalKey ==
                                LogicalKeyboardKey.controlRight ||
                            event.logicalKey == LogicalKeyboardKey.altLeft ||
                            event.logicalKey == LogicalKeyboardKey.altRight) {
                          return KeyEventResult.ignored;
                        }
                        setState(() => _scanInput += character);
                        return KeyEventResult.handled;
                      },
                      child: const SizedBox(width: 1, height: 1),
                    ),
                  ),
              ],
            ),
            bottomNavigationBar:
                shouldHideMainBottomNavigation(
                  pairingScanActive: _controller.pairingScanActive,
                  working: _controller.isWorking,
                  historyManaging: _selectedTab == 0 && _historyManaging,
                )
                ? null
                : _PackingBottomNavigation(
                    selectedIndex: _selectedTab,
                    onSelected: _selectTab,
                  ),
          ),
        );
        return IdleScreenDimmer(
          enabled: _selectedTab == 1 &&
              _controller.autoDimScreen &&
              _controller.capabilities.supports(PlatformCapability.screenDimming) &&
              !_controller.pairingScanActive &&
              _controller.phase != PackingSessionPhase.initializing &&
              _controller.phase != PackingSessionPhase.error,
          child: home,
        );
      },
    );
  }

  /// 空间不足且当前仍是「优先保留录像」：持久横幅引导去改成「优先继续录制」，
  /// 点「去设置」直接跳到「设置 → 录像清理」。
  void _showStoragePolicyHintBanner() {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentMaterialBanner();
    messenger.showMaterialBanner(
      MaterialBanner(
        key: const Key('storage-policy-hint-banner'),
        leading: const Icon(Icons.cleaning_services_rounded),
        content: const Text(
          BackupStoragePolicy.preserveFootageInsufficientNotice,
        ),
        actions: <Widget>[
          TextButton(
            key: const Key('storage-policy-hint-dismiss'),
            onPressed: () {
              messenger.hideCurrentMaterialBanner();
              _controller.clearStoragePolicyHint();
            },
            child: const Text('知道了'),
          ),
          TextButton(
            key: const Key('storage-policy-hint-open-settings'),
            onPressed: () {
              messenger.hideCurrentMaterialBanner();
              _controller.clearStoragePolicyHint();
              _openCleanupSettings();
            },
            child: const Text('去设置'),
          ),
        ],
      ),
    );
  }

  void _openCleanupSettings() {
    _resetExitIntent();
    setState(() {
      _selectedTab = 2;
      _autoOpenCleanup = true;
    });
  }

  Future<void> _showStorageNotice(StorageNotice notice) => showDialog<void>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: const Text('手机存储空间提醒'),
      content: Text(notice.message),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('知道了'),
        ),
      ],
    ),
  );

  Widget _buildRecordingsScreen(RecordingsScreenMode mode) {
    return RecordingsScreen(
      mode: mode,
      embedded: true,
      active: mode == RecordingsScreenMode.history
          ? _selectedTab == 0
          : _selectedTab == 2,
      focusBackupRevision: mode == RecordingsScreenMode.history
          ? _controller.pairingSuccessRevision
          : 0,
      capabilities: _controller.capabilities,
      sessions: _controller.sessions,
      recordingStatistics: _controller.localRecordingStatistics,
      workMode: _controller.workMode,
      speechEnabled: _controller.speechEnabled,
      orderSpeechEnabled: _controller.orderSpeechEnabled,
      orderReceiverSnapshot: _controller.orderReceiverSnapshot,
      maxVolumeEnabled: _controller.maxVolumeEnabled,
      recordAudioEnabled: _controller.recordAudioEnabled,
      watermarkEnabled: _controller.watermarkEnabled,
      galleryAutoBackupEnabled: _controller.galleryAutoBackupEnabled,
      galleryAutoBackupSupported: _controller.galleryAutoBackupSupported,
      preferredVideoCodec: _controller.preferredVideoCodec,
      recordingSpec: _controller.recordingSpec,
      availableRecordingSpecs: _controller.availableRecordingSpecs,
      showUhd4kOption: _controller.capabilities.supports(
        PlatformCapability.continuousCameraRecording,
      ),
      recordingOrientation: _controller.recordingOrientation,
      courierRules: _controller.courierRules,
      historyPageSize: _controller.historyPageSize,
      unbackedRetention: _controller.unbackedRetention,
      backedRetention: _controller.backedRetention,
      returnUnbackedRetention: _controller.returnUnbackedRetention,
      returnBackedRetention: _controller.returnBackedRetention,
      storagePressurePolicy: _controller.storagePressurePolicy,
      autoOpenCleanup: mode == RecordingsScreenMode.settings && _autoOpenCleanup,
      onCleanupOpened: () {
        if (_autoOpenCleanup) setState(() => _autoOpenCleanup = false);
      },
      backupSnapshot: _controller.backupSnapshot,
      backupListenable: _controller,
      backupSnapshotProvider: () => _controller.backupSnapshot,
      onWorkModeChanged: _controller.setWorkMode,
      autoDimScreen: _controller.autoDimScreen,
      onAutoDimChanged: _controller.setAutoDimScreen,
      stopBarcode: _controller.stopBarcode,
      onStopBarcodeChanged: _controller.setStopBarcode,
      stopBarcodeScanner: _controller.capabilities.supports(
        PlatformCapability.continuousCameraRecording,
      )
          ? (_) => BarcodeCaptureScreen(
              controller: _controller,
              purpose: BarcodeCapturePurpose.stopBarcode,
            )
          : null,
      postRollSeconds: _controller.postRollSeconds,
      onPostRollChanged: _controller.setPostRollSeconds,
      onSpeechEnabledChanged: _controller.setSpeechEnabled,
      onOrderSpeechEnabledChanged: _controller.setOrderSpeechEnabled,
      onRetryOrderReceiver: _controller.retryOrderReceiver,
      onMaxVolumeEnabledChanged: _controller.setMaxVolumeEnabled,
      onRecordAudioEnabledChanged: _controller.setRecordAudioEnabled,
      onWatermarkEnabledChanged: _controller.setWatermarkEnabled,
      onGalleryAutoBackupChanged: _controller.setGalleryAutoBackupEnabled,
      onPreferredVideoCodecChanged: _controller.setPreferredVideoCodec,
      onRecordingSpecChanged: _controller.setRecordingSpec,
      onRecordingOrientationChanged: _controller.setRecordingOrientation,
      onCourierRulesChanged: _controller.setCourierRules,
      onHistoryPageSizeChanged: _controller.setHistoryPageSize,
      onLoadAdjacentLocalRecordings: _controller.loadAdjacentLocalRecordings,
      onAutoBackupChanged: _controller.setLanBackupAutoEnabled,
      onBackupRetentionChanged: _controller.setBackupRetention,
      onBackupNow: _controller.backupAllSessions,
      onDisconnectBackup: _controller.disconnectBackup,
      onRetryConnection: _controller.retryBackupConnection,
      onRetryBackup: _controller.retryBackup,
      onUploadRecording: _controller.uploadSessionNow,
      onLoadBackupJobsForPaths: _controller.loadBackupJobsForPaths,
      onRefreshHistory: _controller.refreshSessions,
      onManagingChanged: (bool managing) {
        if (mounted) setState(() => _historyManaging = managing);
      },
      cameraCapability:
          _controller.capabilities.supports(
            PlatformCapability.continuousCameraRecording,
          )
          ? CameraCapabilitySettings(
              shippingPreference: _controller.cameraCapabilityPreferenceFor(
                RecordingOperationMode.shipping,
              ),
              returnPreference: _controller.cameraCapabilityPreferenceFor(
                RecordingOperationMode.returnGoods,
              ),
              onPreferenceChanged:
                  _controller.setCameraCapabilityPreferenceFor,
              showCard: _controller.showCameraCapabilityCard,
            )
          : null,
      scanBeepEnabled: _controller.scanBeepEnabled,
      scanQrCodes: _controller.scanQrCodes,
      onScanBeepEnabledChanged: _controller.setScanBeepEnabled,
      onScanQrCodesChanged: _controller.setScanQrCodes,
      onLoadRemoteRecordings: _controller.fetchRemoteRecordings,
      onLoadLocalRecordings: _controller.loadLocalRecordings,
      onLoadAvailableLocalIds: _controller.availableLocalIds,
      onLoadRemoteRecordingStatuses: _controller.fetchRemoteRecordingStatuses,
      onResolveRemoteUri: _controller.resolveRemoteRecordingUri,
      remoteConnectionNeedsRepair: () => _controller.remotePlaybackNeedsRepair,
      remotePlaybackHeaders: _controller.remotePlaybackHeaders,
      remoteClipServiceFactory: _controller.createRemoteVideoClipService,
      onNetworkDiagnostics: _controller.fetchNetworkDiagnostics,
      onConnectComputer: _beginComputerPairing,
      onCancelBackupPairing: _controller.cancelComputerPairing,
      onConnectBackupHost: (host, confirmation) =>
          _controller.connectBackupHost(
            host.baseUri,
            replacementConfirmation: confirmation,
          ),
      backupHostDiscovery: _backupHostDiscovery,
      historyScanner: _controller.capabilities.supports(
        PlatformCapability.continuousCameraRecording,
      )
          ? (_) => BarcodeCaptureScreen(
              controller: _controller,
              purpose: BarcodeCapturePurpose.history,
            )
          : null,
      onSpeechPreview: _controller.previewSpeech,
      onSessionUpdated: _controller.updateSession,
      onPrepareLocalPlayback: _controller.prepareSessionFileForPlayback,
      onDeleteSessions: _controller.deleteSessions,
      hiddenRemoteRecordingIds: _controller.hiddenRemoteRecordingIds,
      onHideRemoteRecordings: _controller.hideRemoteRecordings,
    );
  }
}

class _PackingBottomNavigation extends StatelessWidget {
  const _PackingBottomNavigation({
    required this.selectedIndex,
    required this.onSelected,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return FloatingDock(
      child: DockNavigationBar(
        key: const Key('main-bottom-navigation'),
        selectedIndex: selectedIndex,
        onSelected: onSelected,
        destinations: const <DockDestination>[
          DockDestination(
            icon: Icons.history_rounded,
            selectedIcon: Icons.history_rounded,
            label: '历史',
          ),
          DockDestination(
            icon: Icons.videocam_outlined,
            selectedIcon: Icons.videocam_rounded,
            label: '录制',
          ),
          DockDestination(
            icon: Icons.settings_outlined,
            selectedIcon: Icons.settings_rounded,
            label: '设置',
          ),
        ],
      ),
    );
  }
}

class PackingHomeView extends StatelessWidget {
  const PackingHomeView({
    required this.phase,
    required this.elapsed,
    required this.onPrimaryPressed,
    required this.onRetryPressed,
    this.onManualTrackingPressed,
    this.cameraController,
    this.nativeTextureId,
    this.nativePreviewSize,
    this.lastMarker,
    this.courierLabel,
    this.candidateCode = '',
    this.currentCode = '',
    this.orderInfo,
    this.workMode = WorkMode.continuousScan,
    this.operationMode = RecordingOperationMode.shipping,
    this.recordingOrientation = RecordingOrientation.portrait,
    this.nativeLiveWatermark = false,
    this.capabilityMode,
    this.capabilityProbeMessage,
    this.canFinishCurrentOrder = false,
    this.errorMessage,
    this.scanWarningMessage,
    this.activePostRollSeconds = 0,
    this.cameraNotice,
    this.cameraNoticeWarning = false,
    this.rejectedBarcodeMessage,
    this.pairingScanActive = false,
    this.pairingMessage,
    this.flashAvailable = false,
    this.torchEnabled = false,
    this.cameraSwitchAvailable = false,
    this.frontCameraActive = false,
    this.backCameraLenses = const <NativeCameraLens>[],
    this.activeCameraId,
    this.onCameraSelected,
    this.onPairingCancel,
    this.onTorchPressed,
    this.onCameraSwitchPressed,
    this.onOperationModeChanged,
    this.onFinishOrder,
    this.previewOverride,
    this.watermarkTimestamp,
    this.watermarkEnabled = true,
    this.elapsedListenable,
    super.key,
  });

  final CameraController? cameraController;
  final int? nativeTextureId;
  final Size? nativePreviewSize;
  final PackingSessionPhase phase;
  final Duration elapsed;
  final BarcodeMarker? lastMarker;
  final String? courierLabel;
  final String candidateCode;
  final String currentCode;
  final OrderInfo? orderInfo;
  final WorkMode workMode;
  final RecordingOperationMode operationMode;
  final RecordingOrientation recordingOrientation;
  final bool nativeLiveWatermark;

  /// 关闭「添加水印」后，Flutter 回退水印也不再绘制。
  final bool watermarkEnabled;
  final CameraCapabilityMode? capabilityMode;
  final String? capabilityProbeMessage;
  final bool canFinishCurrentOrder;
  final String? errorMessage;
  final String? scanWarningMessage;
  final int activePostRollSeconds;
  final String? cameraNotice;
  final bool cameraNoticeWarning;
  final String? rejectedBarcodeMessage;
  final bool pairingScanActive;
  final String? pairingMessage;
  final bool flashAvailable;
  final bool torchEnabled;
  final bool cameraSwitchAvailable;
  final bool frontCameraActive;
  final List<NativeCameraLens> backCameraLenses;
  final String? activeCameraId;
  final ValueChanged<String>? onCameraSelected;
  final VoidCallback? onPairingCancel;
  final VoidCallback? onTorchPressed;
  final VoidCallback? onCameraSwitchPressed;
  final ValueChanged<RecordingOperationMode>? onOperationModeChanged;
  final VoidCallback? onFinishOrder;
  final VoidCallback onPrimaryPressed;
  final VoidCallback onRetryPressed;
  final VoidCallback? onManualTrackingPressed;
  final Widget? previewOverride;
  final DateTime? watermarkTimestamp;
  final ValueListenable<Duration>? elapsedListenable;

  static const double workingBottomGap = 40;

  bool get _isRecording => phase == PackingSessionPhase.recording;
  bool get _isWorking =>
      phase == PackingSessionPhase.waitingForBarcode ||
      phase == PackingSessionPhase.starting ||
      phase == PackingSessionPhase.recording ||
      phase == PackingSessionPhase.saving;
  bool get _isBusy =>
      phase == PackingSessionPhase.initializing ||
      phase == PackingSessionPhase.starting ||
      phase == PackingSessionPhase.saving;
  bool get _alternatingRecording =>
      capabilityMode == CameraCapabilityMode.alternating && _isRecording;

  @override
  Widget build(BuildContext context) {
    // 忽略键盘与底部弹板带来的 viewInsets：预览视口只跟屏幕宽度有关。
    // 不这么做时，手动输入面板一弹出，Scaffold 先按键盘缩短可用高度，预览
    // 跟着整体缩一圈，拍摄画面会重排重采样（旗舰机上也能看出掉帧）。
    // 手动输入面板是 Navigator 的模态路由，仍拿得到真实 viewInsets，
    // 依旧会正确抬到键盘之上。
    return MediaQuery.removeViewInsets(
      context: context,
      removeBottom: true,
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double bottomInset = MediaQuery.paddingOf(context).bottom;
              final double bottomGap = _isWorking
                  ? PackingHomeView.workingBottomGap
                  : 0;
              final double minimumPanelHeight = _isWorking
                  ? (constraints.maxHeight * 0.14).clamp(112.0, 122.0)
                  : (constraints.maxHeight * 0.18).clamp(136.0, 156.0);
              final double previewAspectRatio = _portraitPreviewAspectRatio;
              // 预览高度只由宽度和画面比例决定，不再按当前可用高度截断：
              // 软键盘顶起来时 Android 会直接缩短窗口（adjustResize），
              // 一旦按可用高度 clamp，取景就会跟着缩一圈。
              final double cameraHeight =
                  constraints.maxWidth / previewAspectRatio;
              final double panelTop =
                  constraints.maxHeight -
                  bottomInset -
                  bottomGap -
                  minimumPanelHeight;
              final double panelHeight = minimumPanelHeight;
              final double cameraPanelOverlap = (cameraHeight - panelTop).clamp(
                0.0,
                cameraHeight,
              );
              return Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  Positioned(
                    key: const Key('camera-preview-viewport'),
                    left: 0,
                    right: 0,
                    top: 0,
                    height: cameraHeight,
                    child: _CameraArea(
                      this,
                      bottomOcclusion: cameraPanelOverlap,
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: EdgeInsets.only(bottom: bottomInset + bottomGap),
                      child: _ControlPanel(view: this, height: panelHeight),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  double get _portraitPreviewAspectRatio {
    final Size? sourceSize =
        nativePreviewSize ??
        (cameraController?.value.isInitialized == true
            ? cameraController?.value.previewSize
            : null);
    if (sourceSize == null || sourceSize.width <= 0 || sourceSize.height <= 0) {
      return 9 / 16;
    }
    return sourceSize.width <= sourceSize.height
        ? sourceSize.width / sourceSize.height
        : sourceSize.height / sourceSize.width;
  }
}

Size _previewSourceSize(PackingHomeView view) {
  final Size? native = view.nativePreviewSize;
  if (native != null && native.width > 0 && native.height > 0) {
    return native;
  }
  final Size? preview = view.cameraController?.value.previewSize;
  if (preview != null && preview.width > 0 && preview.height > 0) {
    return preview.width > preview.height
        ? Size(preview.height, preview.width)
        : preview;
  }
  return Size.zero;
}

double _activeLensZoomRatio(PackingHomeView view) {
  final String? activeCameraId = view.activeCameraId;
  if (activeCameraId != null) {
    for (final NativeCameraLens lens in view.backCameraLenses) {
      if (lens.cameraId == activeCameraId) {
        return lens.zoomRatio;
      }
    }
  }
  return 1.0;
}

class _CameraArea extends StatelessWidget {
  const _CameraArea(this.view, {required this.bottomOcclusion});

  final PackingHomeView view;
  final double bottomOcclusion;

  @override
  Widget build(BuildContext context) {
    final double lowerOverlayInset = bottomOcclusion + 18;
    Widget preview;
    final CameraController? camera = view.cameraController;
    if (view.previewOverride != null) {
      preview = view.previewOverride!;
    } else if (view.nativeTextureId != null && view.nativePreviewSize != null) {
      preview = NativeCameraPreviewCover(
        textureId: view.nativeTextureId!,
        sourceSize: view.nativePreviewSize!,
      );
    } else if (camera?.value.isInitialized == true) {
      preview = CameraPreviewCover(
        controller: camera!,
        mirrored: view.frontCameraActive,
      );
    } else {
      preview = Center(
        child: Image.asset(
          'assets/images/app-icon.png',
          key: const Key('camera-loading-app-icon'),
          width: 96,
          height: 96,
          fit: BoxFit.contain,
        ),
      );
    }

    return ColoredBox(
      key: const Key('camera-preview-backing'),
      color: Theme.of(context).colorScheme.surface,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Positioned.fill(child: preview),
          if (!view.nativeLiveWatermark && view.watermarkEnabled)
            Positioned.fill(child: _CameraWatermarkPlacement(view: view)),
          Positioned.fill(
            child: IgnorePointer(
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  return CustomPaint(
                    key: const Key('scan-guide'),
                    painter: _ScanGuidePainter(
                      rect: scanGuideSquareRect(
                        sourceSize: _previewSourceSize(view),
                        canvasSize: Size(
                          constraints.maxWidth,
                          constraints.maxHeight,
                        ),
                        coverage: scanGuideCoverageForLens(
                          _activeLensZoomRatio(view),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          if (view.backCameraLenses.length >= 2 &&
              !view._isWorking &&
              !view._isBusy &&
              !view.pairingScanActive)
            Positioned(
              left: 18,
              right: 18,
              top: 64,
              child: Align(
                alignment: Alignment.topCenter,
                child: _CameraLensCapsule(
                  lenses: view.backCameraLenses,
                  activeCameraId: view.activeCameraId,
                  onSelected: view.onCameraSelected,
                ),
              ),
            ),
          if (!view.pairingScanActive)
            Positioned(
              left: 0,
              right: 0,
              bottom: lowerOverlayInset,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    _OperationModePills(
                      mode: view.operationMode,
                      working: view._isWorking,
                      enabled: !view._isBusy,
                      onChanged: view.onOperationModeChanged,
                    ),
                    if (view.canFinishCurrentOrder)
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.icon(
                          key: const Key('finish-current-order-button'),
                          onPressed: view.onFinishOrder,
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFFFA726),
                            foregroundColor: const Color(0xFF3E2723),
                            minimumSize: const Size(0, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          icon: const Icon(Icons.check_circle_outline_rounded),
                          label: const Text('完成本单'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          if (view._isRecording)
            Positioned(
              left: 0,
              right: 0,
              top: 20,
              child: Align(
                alignment: Alignment.topCenter,
                child: ValueListenableBuilder<Duration>(
                  valueListenable:
                      view.elapsedListenable ??
                      AlwaysStoppedAnimation<Duration>(view.elapsed),
                  builder: (BuildContext context, Duration elapsed, _) =>
                      _RecordingDurationPill(elapsed: elapsed),
                ),
              ),
            ),
          Positioned(
            left: 18,
            right: 18,
            bottom: lowerOverlayInset + 48,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const IdleScreenHint(),
                // 扫码类黑色条幅也落在下方，和常驻提醒、识别提示保持同一位置
                if (view.pairingScanActive ||
                    view.pairingMessage != null) ...<Widget>[
                  _ComputerPairingBanner(
                    key: const Key('computer-pairing-banner'),
                    message: view.pairingMessage ?? '扫描电脑二维码',
                    onCancel: view.onPairingCancel,
                  ),
                  const SizedBox(height: 8),
                ],
                // 常驻提醒和大屏提示一样落在下方，不要跑到画面上方去
                if (view._alternatingRecording) ...<Widget>[
                  const _AlternatingBanner(),
                  const SizedBox(height: 8),
                ],
                if (view.scanWarningMessage != null)
                  _StatusBanner(
                    containerKey: const Key('scan-warning-toast'),
                    message: view.scanWarningMessage!,
                    tone: _StatusBannerTone.warning,
                  )
                else if (view.cameraNotice != null)
                  _StatusBanner(
                    containerKey: const Key('camera-notice-banner'),
                    message: view.cameraNotice!,
                    tone: view.cameraNoticeWarning
                        ? _StatusBannerTone.warning
                        : _StatusBannerTone.info,
                  )
                else if (view.lastMarker != null)
                  _RecognitionToast(marker: view.lastMarker!, label: view.courierLabel),
                if (view.rejectedBarcodeMessage != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 340),
                      child: _StatusBanner(
                        containerKey: const Key('rejected-barcode-toast'),
                        message: view.rejectedBarcodeMessage!,
                        tone: _StatusBannerTone.warning,
                      ),
                    ),
                  ),
                ],
                if (view.candidateCode.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      '正在确认 · ${view.candidateCode}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        shadows: <Shadow>[
                          Shadow(color: Color(0x88000000), blurRadius: 8),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (view.flashAvailable &&
              !view.pairingScanActive)
            Positioned(
              right: 18,
              top: 20,
              child: _CameraControlButton(
                buttonKey: const Key('torch-button'),
                tooltip: view.torchEnabled ? '关闭闪光灯' : '打开闪光灯',
                onPressed: view.onTorchPressed,
                color: view.torchEnabled
                    ? const Color(0xFFFFD54F)
                    : Colors.white,
                icon: Icon(
                  view.torchEnabled
                      ? Icons.flash_on_rounded
                      : Icons.flash_off_rounded,
                ),
              ),
            ),
          if (view.cameraSwitchAvailable &&
              !view._isWorking &&
              !view._isBusy &&
              !view.pairingScanActive)
            Positioned(
              left: 18,
              top: 20,
              child: _CameraControlButton(
                buttonKey: const Key('switch-camera-button'),
                tooltip: view.frontCameraActive ? '切换到后置摄像头' : '切换到前置摄像头',
                onPressed: view.onCameraSwitchPressed,
                icon: const Icon(Icons.cameraswitch_rounded),
              ),
            ),
        ],
      ),
    );
  }
}

class _CameraControlButton extends StatelessWidget {
  const _CameraControlButton({
    required this.buttonKey,
    required this.tooltip,
    required this.onPressed,
    required this.icon,
    this.color = Colors.white,
  });

  final Key buttonKey;
  final String tooltip;
  final VoidCallback? onPressed;
  final Widget icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0x99000000),
      shape: const CircleBorder(),
      child: IconButton(
        key: buttonKey,
        tooltip: tooltip,
        onPressed: onPressed,
        color: color,
        icon: icon,
      ),
    );
  }
}

class _OperationModePills extends StatelessWidget {
  const _OperationModePills({
    required this.mode,
    required this.working,
    required this.enabled,
    required this.onChanged,
  });

  final RecordingOperationMode mode;
  final bool working;
  final bool enabled;
  final ValueChanged<RecordingOperationMode>? onChanged;

  @override
  Widget build(BuildContext context) {
    final List<RecordingOperationMode> modes = working
        ? <RecordingOperationMode>[mode]
        : RecordingOperationMode.values;
    return Semantics(
      container: true,
      label: '当前${mode.label}模式',
      child: Material(
        key: const Key('recording-operation-mode-pills'),
        color: const Color(0xB3000000),
        borderRadius: BorderRadius.circular(999),
        clipBehavior: Clip.antiAlias,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: modes
              .map(
                (RecordingOperationMode value) => _OperationModePill(
                  mode: value,
                  selected: value == mode,
                  enabled: enabled && !working && onChanged != null,
                  onPressed: () => onChanged?.call(value),
                ),
              )
              .toList(growable: false),
        ),
      ),
    );
  }
}

class _OperationModePill extends StatelessWidget {
  const _OperationModePill({
    required this.mode,
    required this.selected,
    required this.enabled,
    required this.onPressed,
  });

  final RecordingOperationMode mode;
  final bool selected;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool returning = mode == RecordingOperationMode.returnGoods;
    final Color accent = returning ? const Color(0xFFFFA726) : colors.primary;
    final Color contentColor = selected && !returning
        ? colors.onPrimary
        : Colors.white;
    return InkWell(
      key: Key('operation-mode-${mode.storageValue}-pill'),
      onTap: enabled ? onPressed : null,
      child: Ink(
        color: selected ? accent : Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 96, minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(
                  returning
                      ? Icons.keyboard_return_rounded
                      : Icons.local_shipping_rounded,
                  size: 18,
                  color: contentColor,
                ),
                const SizedBox(width: 7),
                Text(
                  mode.label,
                  style: TextStyle(
                    color: contentColor,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CameraLensCapsule extends StatelessWidget {
  const _CameraLensCapsule({
    required this.lenses,
    required this.activeCameraId,
    required this.onSelected,
  });

  final List<NativeCameraLens> lenses;
  final String? activeCameraId;
  final ValueChanged<String>? onSelected;

  @override
  Widget build(BuildContext context) {
    final String active =
        activeCameraId ??
        lenses
            .firstWhere(
              (NativeCameraLens lens) => lens.isMain,
              orElse: () => lenses.first,
            )
            .cameraId;
    return Semantics(
      container: true,
      label: '选择后置镜头',
      child: Material(
        key: const Key('camera-lens-capsule'),
        color: const Color(0xB3000000),
        borderRadius: BorderRadius.circular(999),
        clipBehavior: Clip.antiAlias,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final NativeCameraLens lens in lenses)
              _CameraLensPill(
                lens: lens,
                selected: lens.cameraId == active,
                onPressed: () => onSelected?.call(lens.cameraId),
              ),
          ],
        ),
      ),
    );
  }
}

class _CameraLensPill extends StatelessWidget {
  const _CameraLensPill({
    required this.lens,
    required this.selected,
    required this.onPressed,
  });

  final NativeCameraLens lens;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return InkWell(
      key: Key('camera-lens-${lens.cameraId}'),
      onTap: onPressed,
      child: Ink(
        color: selected ? colors.primary : Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 40),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                lens.label,
                style: TextStyle(
                  color: selected ? colors.onPrimary : Colors.white,
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CameraWatermarkPreview extends StatefulWidget {
  const _CameraWatermarkPreview({
    required this.timestamp,
    required this.trackingNumber,
    required this.orientation,
    required this.fontSize,
    required this.strokeWidth,
  });

  final DateTime? timestamp;
  final String trackingNumber;
  final RecordingOrientation orientation;
  final double fontSize;
  final double strokeWidth;

  @override
  State<_CameraWatermarkPreview> createState() =>
      _CameraWatermarkPreviewState();
}

class _CameraWatermarkPreviewState extends State<_CameraWatermarkPreview> {
  Timer? _clock;
  late DateTime _timestamp;

  @override
  void initState() {
    super.initState();
    _timestamp = widget.timestamp ?? DateTime.now();
    _startClockIfNeeded();
  }

  @override
  void didUpdateWidget(covariant _CameraWatermarkPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.timestamp != null) {
      _timestamp = widget.timestamp!;
    }
    _startClockIfNeeded();
  }

  void _startClockIfNeeded() {
    if (widget.timestamp != null) {
      _clock?.cancel();
      _clock = null;
      return;
    }
    if (_clock != null) return;
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _timestamp = DateTime.now());
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String text = <String>[
      _watermarkTimestamp(_timestamp),
      if (widget.trackingNumber.isNotEmpty) widget.trackingNumber,
    ].join('\n');
    final TextStyle baseStyle = TextStyle(
      fontSize: widget.fontSize,
      height: 1.25,
      fontWeight: FontWeight.w700,
    );

    return Semantics(
      label: '录像水印',
      child: RotatedBox(
        quarterTurns: widget.orientation == RecordingOrientation.landscapeLeft
            ? 3
            : widget.orientation == RecordingOrientation.landscapeRight
            ? 1
            : 0,
        child: SizedBox(
          key: const Key('camera-watermark-preview'),
          width: 250,
          child: Stack(
            alignment: Alignment.topCenter,
            children: <Widget>[
              Text(
                text,
                key: const Key('camera-watermark-outline'),
                textAlign: TextAlign.center,
                textScaler: TextScaler.noScaling,
                style: baseStyle.copyWith(
                  foreground: Paint()
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = widget.strokeWidth
                    ..strokeJoin = StrokeJoin.round
                    ..color = Colors.black,
                ),
              ),
              Text(
                text,
                key: const Key('camera-watermark-fill'),
                textAlign: TextAlign.center,
                textScaler: TextScaler.noScaling,
                style: baseStyle.copyWith(color: Colors.white),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CameraWatermarkPlacement extends StatelessWidget {
  const _CameraWatermarkPlacement({required this.view});

  final PackingHomeView view;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size viewport = constraints.biggest;
        final Size watermarkSize = const Size(250, 44);
        final WatermarkPreviewMetrics metrics = watermarkPreviewMetrics(
          orientation: view.recordingOrientation,
          viewportWidth: viewport.width,
          sourceVideoSize: view.nativePreviewSize ?? const Size(1080, 1920),
        );
        final WatermarkGeometry geometry = watermarkGeometry(
          orientation: view.recordingOrientation,
          videoSize: viewport,
          watermarkSize: watermarkSize,
        );
        return Stack(
          children: <Widget>[
            Positioned(
              key: const Key('camera-watermark-position'),
              left: geometry.sourceOffset.dx,
              top: geometry.sourceOffset.dy,
              child: _CameraWatermarkPreview(
                timestamp: view.watermarkTimestamp,
                trackingNumber: view.currentCode,
                orientation: view.recordingOrientation,
                fontSize: metrics.fontSize,
                strokeWidth: metrics.strokeWidth,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ComputerPairingBanner extends StatelessWidget {
  const _ComputerPairingBanner({super.key, required this.message, this.onCancel});

  final String message;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: onCancel == null
          ? const Color(0xF0087454)
          : const Color(0xE6000000),
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: <Widget>[
            const Icon(Icons.qr_code_scanner_rounded, color: Colors.white),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (onCancel != null)
              TextButton(
                onPressed: onCancel,
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                child: const Text('取消'),
              ),
          ],
        ),
      ),
    );
  }
}

class _RecordingDurationPill extends StatelessWidget {
  const _RecordingDurationPill({required this.elapsed});

  final Duration elapsed;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('recording-duration-pill'),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xB8000000),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(
              color: Color(0xFFFF453A),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            _duration(elapsed),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class BarcodeCaptureScreen extends StatefulWidget {
  const BarcodeCaptureScreen({
    required this.controller,
    required this.purpose,
    super.key,
  });

  final BarcodeCapturePurpose purpose;

  final PackingSessionController controller;

  @override
  State<BarcodeCaptureScreen> createState() => _BarcodeCaptureScreenState();
}

class _BarcodeCaptureScreenState extends State<BarcodeCaptureScreen> {
  late final bool _started;
  List<String> _choices = const [];

  @override
  void initState() {
    super.initState();
    _started = widget.controller.beginBarcodeCapture(widget.purpose, _receive);
  }

  void _selectCode(String code) {
    widget.controller.confirmBarcodeCapture();
    Navigator.pop(context, code);
  }

  void _receive(List<String> codes) {
    if (_choices.isNotEmpty || ModalRoute.of(context)?.isCurrent != true) return;
    if (codes.length == 1) {
      _selectCode(codes.single);
    } else {
      setState(() => _choices = codes);
    }
  }

  @override
  void dispose() {
    if (_started) widget.controller.endBarcodeCapture();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final history = widget.purpose == BarcodeCapturePurpose.history;
    return Scaffold(
      appBar: AppBar(title: Text(history ? '扫码查录像' : '扫描停止条码')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final texture = controller.nativeTextureId;
            final size = controller.nativePreviewSize;
            if (!_started || controller.phase == PackingSessionPhase.error) {
              return const Center(child: Text('相机暂不可用，请返回手动填写'));
            }
            if (_choices.isNotEmpty) {
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(
                    history ? '请选择要查询的条码' : '请选择停止条码',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 12),
                  for (final code in _choices)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.barcode_reader),
                        title: Text(code),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => _selectCode(code),
                      ),
                    ),
                  TextButton.icon(
                    onPressed: () => setState(() => _choices = const []),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('重新扫描'),
                  ),
                ],
              );
            }
            if (texture == null || size == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return Column(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => CustomPaint(
                      foregroundPainter: _ScanGuidePainter(
                        rect: scanGuideSquareRect(
                          sourceSize: size,
                          canvasSize: constraints.biggest,
                        ),
                      ),
                      child: NativeCameraPreviewCover(
                        textureId: texture,
                        sourceSize: size,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    history ? '将条码对准框内，识别后自动搜索录像' : '将条码对准框内，扫到后请确认并保存',
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class NativeCameraPreviewCover extends StatelessWidget {
  const NativeCameraPreviewCover({
    required this.textureId,
    required this.sourceSize,
    super.key,
  });

  final int textureId;
  final Size sourceSize;

  @override
  Widget build(BuildContext context) {
    final Widget viewport = RepaintBoundary(
      child: _PreviewCoverViewport(
        sourceSize: sourceSize,
        previewKey: const Key('native-camera-preview-natural-size'),
        child: Texture(textureId: textureId, filterQuality: FilterQuality.low),
      ),
    );
    return Transform(
      key: const Key('native-camera-preview-mirror'),
      alignment: Alignment.center,
      // Camera2 already mirrors the front preview stream on Android. Applying
      // another Flutter transform would turn it back into a non-mirrored view.
      transform: Matrix4.identity(),
      child: viewport,
    );
  }
}

class _ScanGuidePainter extends CustomPainter {
  const _ScanGuidePainter({required this.rect});

  final Rect rect;

  @override
  void paint(Canvas canvas, Size size) {
    if (rect.width <= 0 || rect.height <= 0) return;
    const double inset = 1;
    final double cornerLength = math.min(
      28,
      math.min(rect.width, rect.height) / 3,
    );
    final double left = rect.left + inset;
    final double top = rect.top + inset;
    final double right = rect.right - inset;
    final double bottom = rect.bottom - inset;
    final Paint paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.92)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final double radius = math.min(12.0, cornerLength / 2);
    final Radius cornerRadius = Radius.circular(radius);
    final Path path = Path()
      ..moveTo(left, top + cornerLength)
      ..lineTo(left, top + radius)
      ..arcToPoint(
        Offset(left + radius, top),
        radius: cornerRadius,
        clockwise: true,
      )
      ..lineTo(left + cornerLength, top)
      ..moveTo(right - cornerLength, top)
      ..lineTo(right - radius, top)
      ..arcToPoint(
        Offset(right, top + radius),
        radius: cornerRadius,
        clockwise: true,
      )
      ..lineTo(right, top + cornerLength)
      ..moveTo(right, bottom - cornerLength)
      ..lineTo(right, bottom - radius)
      ..arcToPoint(
        Offset(right - radius, bottom),
        radius: cornerRadius,
        clockwise: true,
      )
      ..lineTo(right - cornerLength, bottom)
      ..moveTo(left + cornerLength, bottom)
      ..lineTo(left + radius, bottom)
      ..arcToPoint(
        Offset(left, bottom - radius),
        radius: cornerRadius,
        clockwise: true,
      )
      ..lineTo(left, bottom - cornerLength);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_ScanGuidePainter oldDelegate) => oldDelegate.rect != rect;
}

class CameraPreviewCover extends StatelessWidget {
  const CameraPreviewCover({
    required this.controller,
    this.mirrored = false,
    super.key,
  });

  final CameraController controller;
  final bool mirrored;

  @override
  Widget build(BuildContext context) {
    return Transform(
      key: const Key('flutter-camera-preview-mirror'),
      alignment: Alignment.center,
      transform: mirrored ? Matrix4.rotationY(math.pi) : Matrix4.identity(),
      child: CameraPreviewCoverLayout(
        cameraValue: controller,
        preview: controller.buildPreview(),
      ),
    );
  }
}

class CameraPreviewCoverLayout extends StatelessWidget {
  const CameraPreviewCoverLayout({
    required this.cameraValue,
    required this.preview,
    super.key,
  });

  final ValueListenable<CameraValue> cameraValue;
  final Widget preview;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CameraValue>(
      valueListenable: cameraValue,
      builder: (BuildContext context, CameraValue value, Widget? child) {
        if (!value.isInitialized || value.previewSize == null) {
          return const SizedBox.expand();
        }

        final Size previewSize = value.previewSize!;
        final Size portraitSize = previewSize.width > previewSize.height
            ? Size(previewSize.height, previewSize.width)
            : previewSize;
        return _PreviewCoverViewport(
          sourceSize: portraitSize,
          previewKey: const Key('camera-preview-natural-size'),
          child: child!,
        );
      },
      child: preview,
    );
  }
}

class _PreviewCoverViewport extends StatelessWidget {
  const _PreviewCoverViewport({
    required this.sourceSize,
    required this.previewKey,
    required this.child,
  });

  final Size sourceSize;
  final Key previewKey;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final PreviewCoverTransform transform = PreviewCoverTransform.contain(
          sourceSize: sourceSize,
          canvasSize: Size(constraints.maxWidth, constraints.maxHeight),
        );
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.hardEdge,
            children: <Widget>[
              Positioned.fromRect(
                rect: transform.sourceDestinationRect,
                child: SizedBox(key: previewKey, child: child),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _RecognitionToast extends StatelessWidget {
  const _RecognitionToast({required this.marker, this.label});

  final String? label;

  final BarcodeMarker marker;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xEB087454),
        borderRadius: BorderRadius.circular(16),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 20,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: <Widget>[
          const Icon(Icons.check_circle_rounded, color: Colors.white),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  label == null ? '已识别面单，当前录像已绑定' : '$label · 已绑定',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  marker.code,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFD8F3E9),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _StatusBannerTone { info, warning, error }

/// 统一的状态条幅：信息（深灰）、警告（黄色）、错误（红色）。
class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.message,
    required this.tone,
    this.containerKey,
    this.dense = false,
  });

  final String message;
  final _StatusBannerTone tone;
  final Key? containerKey;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final (Color background, Color foreground, IconData icon) = switch (tone) {
      _StatusBannerTone.info => (
        const Color(0xE6323940),
        Colors.white,
        Icons.info_outline_rounded,
      ),
      _StatusBannerTone.warning => (
        const Color(0xFFFFC107),
        const Color(0xFF3E2723),
        Icons.warning_amber_rounded,
      ),
      _StatusBannerTone.error => (
        const Color(0xFFB3261E),
        Colors.white,
        Icons.error_outline_rounded,
      ),
    };
    final Widget banner = Container(
      key: containerKey,
      padding: dense
          ? const EdgeInsets.symmetric(horizontal: 8, vertical: 1)
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(dense ? 7 : 16),
        boxShadow: dense
            ? null
            : const <BoxShadow>[
                BoxShadow(
                  color: Color(0x44000000),
                  blurRadius: 20,
                  offset: Offset(0, 8),
                ),
              ],
      ),
      child: Row(
        mainAxisSize: dense ? MainAxisSize.min : MainAxisSize.max,
        children: <Widget>[
          Icon(icon, color: foreground, size: dense ? 12 : null),
          SizedBox(width: dense ? 4 : 10),
          Flexible(
            child: Text(
              message,
              maxLines: dense ? 1 : null,
              overflow: dense ? TextOverflow.ellipsis : null,
              textAlign: dense ? TextAlign.center : TextAlign.start,
              style: TextStyle(
                color: foreground,
                fontSize: dense ? 11 : null,
                height: dense ? 1.2 : null,
                fontWeight: dense ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    return banner;
  }
}

class _ControlPanel extends StatelessWidget {
  const _ControlPanel({required this.view, required this.height});

  final PackingHomeView view;
  final double height;

  @override
  Widget build(BuildContext context) {
    final bool isError = view.phase == PackingSessionPhase.error;
    return Container(
      key: const Key('recording-control-panel'),
      color: Colors.transparent,
      child: SizedBox(
        height: height,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            24,
            view._isWorking ? 6 : 17,
            24,
            view._isWorking ? 4 : 8,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (view._isWorking) ...<Widget>[
                _ControlStatusPill(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        view.workMode == WorkMode.recordThenScan &&
                                view.phase == PackingSessionPhase.waitingForBarcode
                            ? '等待下一件商品'
                            : view.currentCode.isEmpty
                            ? '录制中，等待面单'
                            : view.currentCode,
                        key: const Key('current-shipping-code'),
                        maxLines: 1,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 1),
                      if (view.orderInfo?.hasRefundWarning == true)
                        GestureDetector(
                          key: const Key('active-order-summary'),
                          onTap: () =>
                              showOrderInfoSheet(context, view.orderInfo!),
                          child: _StatusBanner(
                            containerKey: const Key('refund-order-banner'),
                            message: view.orderInfo!.summary,
                            tone: _StatusBannerTone.error,
                            dense: true,
                          ),
                        )
                      else
                        GestureDetector(
                          key: const Key('active-order-summary'),
                          onTap: view.orderInfo == null
                              ? null
                              : () => showOrderInfoSheet(
                                  context,
                                  view.orderInfo!,
                                ),
                          child: Text(
                            view.orderInfo?.summary ?? _recordingHint(view),
                            maxLines: 1,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              height: 1.25,
                              fontWeight: view.orderInfo == null
                                  ? FontWeight.normal
                                  : FontWeight.w700,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 3),
              ] else ...<Widget>[
                _ControlStatusPill(
                  child: Text(
                    view.pairingScanActive
                        ? '正在连接电脑'
                        : isError
                        ? (view.errorMessage ?? '请重新检查摄像头权限')
                        : view.workMode == WorkMode.recordThenScan
                        ? '扫描商品或点击开始录制'
                        : '点击开始录制，或直接扫描面单',
                    maxLines: 1,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      height: 1.3,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
              ],
              Row(
                children: <Widget>[
                  const SizedBox(width: 56, height: 48),
                  Expanded(
                    child: _PrimaryWorkButton(view: view, isError: isError),
                  ),
                  const SizedBox(width: 8),
                  _CameraControlButton(
                    buttonKey: const Key('manual-tracking-button'),
                    tooltip: '输入单号',
                    onPressed: view.onManualTrackingPressed,
                    icon: const Icon(Icons.keyboard_alt_outlined),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ControlStatusPill extends StatelessWidget {
  const _ControlStatusPill({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const Key('control-status-pill'),
      color: const Color(0xE6000000),
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
        child: child,
      ),
    );
  }
}

class _AlternatingBanner extends StatelessWidget {
  const _AlternatingBanner();

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const Key('alternating-recording-banner'),
      color: const Color(0xE6000000),
      borderRadius: BorderRadius.circular(16),
      child: const Padding(
        padding: EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Row(
          children: <Widget>[
            Icon(Icons.swap_horiz_rounded, color: Colors.white),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                '轮换模式：录完请点「完成本单」恢复扫码',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PrimaryWorkButton extends StatefulWidget {
  const _PrimaryWorkButton({required this.view, required this.isError});

  final PackingHomeView view;
  final bool isError;

  @override
  State<_PrimaryWorkButton> createState() => _PrimaryWorkButtonState();
}

class _PrimaryWorkButtonState extends State<_PrimaryWorkButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation;

  @override
  void initState() {
    super.initState();
    _animation = AnimationController(
      vsync: this,
      animationBehavior: AnimationBehavior.preserve,
    );
    _syncAnimation();
  }

  @override
  void didUpdateWidget(_PrimaryWorkButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.view._isWorking != widget.view._isWorking ||
        oldWidget.view.activePostRollSeconds != widget.view.activePostRollSeconds) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    final seconds = widget.view.activePostRollSeconds;
    if (seconds > 0) {
      _animation.duration = Duration(seconds: seconds);
      unawaited(_animation.forward(from: 0));
    } else if (widget.view._isWorking) {
      _animation.duration = const Duration(seconds: 2);
      unawaited(_animation.repeat());
    } else {
      _animation.stop();
      _animation.value = 0;
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  Widget _postRollBackground(
    BuildContext context,
    Set<WidgetState> states,
    Widget? child,
  ) {
    final theme = Theme.of(context);
    final colors = theme.extension<PackingProofSemanticColors>() ??
        PackingProofTheme.semanticColors;
    final startStyle = FilledButtonTheme.of(context).style;
    final green = startStyle?.backgroundColor?.resolve(const {}) ??
        theme.colorScheme.primary;
    final onGreen = startStyle?.foregroundColor?.resolve(const {}) ??
        theme.colorScheme.onPrimary;

    return AnimatedBuilder(
      animation: _animation,
      child: child,
      builder: (context, content) {
        // 与电脑版一致，三次缓入缓出推动两个重合的渐变色标。
        final t = _animation.value;
        final x = t < 0.5 ? t : 1 - t;
        final eased = 4 * x * x * x;
        final progress = t < 0.5 ? eased : 1 - eased;
        LinearGradient sweep(Color left, Color right) => LinearGradient(
          colors: [left, left, right, right],
          stops: [0, progress, progress, 1],
        );

        return DecoratedBox(
          decoration: BoxDecoration(gradient: sweep(green, colors.dangerAction)),
          // 深色主题中，扫过的文字和图标同步切换为开始按钮的深色前景。
          child: onGreen == colors.onDangerAction
              ? content
              : ShaderMask(
                  blendMode: BlendMode.srcIn,
                  shaderCallback: sweep(onGreen, colors.onDangerAction).createShader,
                  child: content,
                ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final colors = Theme.of(context).extension<PackingProofSemanticColors>() ??
        PackingProofTheme.semanticColors;
    final closing = view.activePostRollSeconds > 0;
    return FilledButton(
      key: const Key('primary-work-button'),
      clipBehavior: Clip.antiAlias,
      onPressed: view._isBusy || view.pairingScanActive
          ? null
          : widget.isError
          ? view.onRetryPressed
          : view.onPrimaryPressed,
      style: view._isWorking
          ? FilledButton.styleFrom(
              backgroundColor: closing ? Colors.transparent : colors.dangerAction,
              foregroundColor: colors.onDangerAction,
              minimumSize: const Size.fromHeight(54),
              backgroundBuilder: closing ? _postRollBackground : null,
              animationDuration: closing ? Duration.zero : null,
            )
          : null,
      child: SizedBox(
        width: double.infinity,
        height: 24,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: <Widget>[
            if (view._isWorking && !closing)
              Positioned(
                key: const Key('recording-button-shimmer'),
                left: -24,
                right: -24,
                top: -17,
                bottom: -17,
                child: AnimatedBuilder(
                  animation: _animation,
                  builder: (BuildContext context, Widget? child) {
                    return CustomPaint(
                      painter: _RecordingButtonShimmerPainter(
                        Curves.easeInOutQuad.transform(_animation.value),
                      ),
                    );
                  },
                ),
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (view._isBusy)
                  const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2.4,
                    ),
                  )
                else
                  Icon(
                    widget.isError
                        ? Icons.refresh_rounded
                        : view._isWorking
                        ? Icons.stop_circle_outlined
                        : Icons.videocam_outlined,
                  ),
                const SizedBox(width: 8),
                Text(
                  view.phase == PackingSessionPhase.initializing
                      ? (view.capabilityProbeMessage ?? '正在准备摄像头')
                      : view.phase == PackingSessionPhase.starting
                      ? '正在启动录像'
                      : view.phase == PackingSessionPhase.saving
                      ? '正在保存录像'
                      : widget.isError
                      ? '重新检查'
                      : closing
                      ? '正在收尾'
                      : view._isWorking
                      ? '停止录制'
                      : '开始录制',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _RecordingButtonShimmerPainter extends CustomPainter {
  const _RecordingButtonShimmerPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final double bandWidth = size.width * 0.55;
    final double left = -bandWidth + progress * (size.width + bandWidth * 2);
    final Rect band = Rect.fromLTWH(left, 0, bandWidth, size.height);
    final Paint paint = Paint()
      ..shader = const LinearGradient(
        colors: <Color>[
          Colors.transparent,
          Color(0x10FFFFFF),
          Color(0x78FFFFFF),
          Color(0x10FFFFFF),
          Colors.transparent,
        ],
        stops: <double>[0, 0.3, 0.5, 0.7, 1],
      ).createShader(band);
    canvas.drawRect(band, paint);
  }

  @override
  bool shouldRepaint(_RecordingButtonShimmerPainter oldDelegate) =>
      oldDelegate.progress != progress;
}

String _recordingHint(PackingHomeView view) {
  if (view.workMode == WorkMode.recordThenScan) {
    if (view.phase == PackingSessionPhase.waitingForBarcode) {
      return '扫描商品或 START 开始录制';
    }
    return view._alternatingRecording
        ? '请用扫码枪或手动输入面单结束'
        : '可继续扫商品，扫面单自动保存';
  }
  if (view.currentCode.isEmpty) {
    return '扫描面单可关联本段录像';
  }
  if (view._alternatingRecording) {
    // 轮换模式录像时识别是关掉的，不能提示用户去扫下一张
    return '本次录像请点「完成本单」结束';
  }
  return switch (view.workMode) {
    WorkMode.recordThenScan => '扫描面单结束录像',
    WorkMode.continuousScan => '扫描下一张面单自动分段',
    WorkMode.sameCodeStop => '再次扫描相同面单后结束',
  };
}

String _duration(Duration value) {
  String two(int number) => number.toString().padLeft(2, '0');
  final int hours = value.inHours;
  final int minutes = value.inMinutes.remainder(60);
  final int seconds = value.inSeconds.remainder(60);
  return hours > 0
      ? '${two(hours)}:${two(minutes)}:${two(seconds)}'
      : '${two(minutes)}:${two(seconds)}';
}

String _watermarkTimestamp(DateTime value) {
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.year}/${two(value.month)}/${two(value.day)} '
      '${two(value.hour)}:${two(value.minute)}:${two(value.second)}';
}
