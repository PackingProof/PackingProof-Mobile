import '../models/courier_rules.dart';
import 'jd_barcode_policy.dart';

class BarcodeCandidatePolicy {
  const BarcodeCandidatePolicy._();

  static final _retail = RegExp(r'^(?:\d{8}|0\d{11}|0\d{12}|69\d{11})$');

  static bool inferredProduct(String code) {
    if (!_retail.hasMatch(code)) return false;
    var sum = 0;
    for (var i = 0; i < code.length; i++) {
      sum += (code.codeUnitAt(i) - 48) * ((code.length - i).isEven ? 3 : 1);
    }
    return sum % 10 == 0;
  }

  static final _allRules = CourierRules(ids: couriers.map((c) => c.id).toSet());

  static final RegExp _allowed = RegExp(r'^[A-Z0-9-]{8,40}$');
  static const List<String> _blockedWords = <String>[
    'CLEAR',
    'SHIP',
    'FAHUO',
    'BACK',
    'TUIHUO',
    'START',
    'STOP',
    'HTTP',
  ];

  /// 面单识别**唯一**接受的码制集合：只有一维码。
  ///
  /// 与电脑端 `CameraBarcodeRecognitionService.AllowedFormats` 严格一致
  /// （CODE_128 / CODE_39 / CODE_93 / CODABAR）。两端必须同时修改，
  /// `barcode_scan_format_guard_test.dart` 会锁死这份清单。
  ///
  /// 二维码（qr / dataMatrix / pdf417 / aztec）一律不参与面单识别：
  /// 面单上的二维码面积远大于条形码，一旦被当作有效单号就会先被确认并加锁，
  /// 用户随后扫条形码只会命中同一个值而被静默忽略，表现为"扫不动"。
  /// 手机端二维码只服务于扫码连接电脑（见 `packing_session_pairing_coordinator.dart`）。
  static const Set<String> workScanFormats = <String>{
    'code128',
    'code39',
    'code93',
    'codabar',
  };

  /// 商品零售条码码制：工作识别时忽略，避免把商品条码当成面单号。
  /// 这些是 Dart 与原生通道共用的内部稳定标识，不是界面文案；
  /// 后续切换英文界面时不需要修改这里。
  static const Set<String> productFormats = <String>{
    'ean13',
    'ean8',
    'upca',
    'upce',
    'itf',
  };

  /// 二维码码制。默认不参与面单识别；用户打开「扫二维码」后才接受，
  /// 用于面单上只有二维码、没有一维条码的场景。
  static const Set<String> qrFormats = <String>{
    'qr',
    'dataMatrix',
    'pdf417',
    'aztec',
  };

  /// 工作识别中**完全静默**、不给任何用户反馈的码制。
  ///
  /// 面单二维码在等待条形码时一直停在画面里，每帧都提示会淹没真正的错误提示，
  /// 因此二维码与商品码只写诊断日志，不弹提示、不出声、不播报。
  /// 只有内容形态明显不对的一维码（长度不符等）才值得打扰操作员。
  static const Set<String> silentWorkScanFormats = <String>{
    'qr',
    'dataMatrix',
    'pdf417',
    'aztec',
    'ean13',
    'ean8',
    'upca',
    'upce',
    'itf',
  };

  /// 这个码制是否需要给操作员可见/可听的反馈。
  ///
  /// [format] 为空表示调用点没有提供码制信息（例如手动输入），按需要反馈处理。
  static bool acknowledgesScanFeedback(
    String? format, {
    bool allowQrCodes = false,
  }) {
    if (format == null) return true;
    if (allowQrCodes && qrFormats.contains(format)) return true;
    return !silentWorkScanFormats.contains(format);
  }

  static String normalize(String? value) {
    return normalizeRaw(value);
  }

  static String waybill(String code) =>
      JdBarcodePolicy.waybill(normalizeRaw(code));

  static String normalizeRaw(String? value) =>
      (value ?? '').trim().replaceAll(' ', '').toUpperCase();

  /// Both native and Flutter image paths use the same same-frame ranking.
  static String? selectForWorkScan(
    Iterable<({String value, double area, String? format})> candidates, {
    CourierRules? rules,
    bool allowQrCodes = false,
  }) {
    final ranked = candidates
        .where(
          (candidate) => isValidForWorkScan(
            candidate.value,
            format: candidate.format,
            rules: rules,
            allowQrCodes: allowQrCodes,
          ),
        )
        .toList();
    // Insertion keeps the original ordering for equal areas.
    for (int i = 1; i < ranked.length; i++) {
      final candidate = ranked[i];
      int j = i;
      while (j > 0 && ranked[j - 1].area < candidate.area) {
        ranked[j] = ranked[j - 1];
        j--;
      }
      ranked[j] = candidate;
    }
    if (rules?.enabled == true) {
      final custom = ranked
          .map((c) => normalize(c.value))
          .where(rules!.customMatches);
      if (custom.isNotEmpty) return JdBarcodePolicy.select(custom);
    }
    return JdBarcodePolicy.select(ranked.map((c) => normalizeRaw(c.value)));
  }

  /// 手机版支持的指令码。提交内容只要包含指令词，就按指令处理。
  static MobileBarcodeCommand? mobileCommandFor(
    String? value, {
    CourierRules? rules,
    bool exact = false,
  }) {
    final String normalized = normalize(value);
    if (normalized.isEmpty) {
      return null;
    }
    // 面单上的物流网址常带有 ship、back 或 stop，不能当作控制指令。
    if (normalized.contains('://') ||
        normalized.startsWith('WWW.') ||
        normalized.startsWith('//')) {
      return null;
    }
    final whole = exact || rules?.customMatches(normalized) == true;
    bool matches(String word) =>
        whole ? normalized == word : normalized.contains(word);
    if (matches('FLASH')) {
      return MobileBarcodeCommand.openFlash;
    }
    if (matches('CLEAR') || matches('CLEAN') || matches('清除')) {
      return MobileBarcodeCommand.clearInput;
    }
    if (matches('SHIP') || matches('发货') || matches('FAHUO')) {
      return MobileBarcodeCommand.switchShipping;
    }
    if (matches('BACK') || matches('退货') || matches('TUIHUO')) {
      return MobileBarcodeCommand.switchReturn;
    }
    if (matches('START') || matches('开始工作') || matches('开始录制')) {
      return MobileBarcodeCommand.startRecording;
    }
    if (matches('STOP') || matches('停止工作') || matches('停止录制')) {
      return MobileBarcodeCommand.stopRecording;
    }
    return null;
  }

  static bool isValid(String? value) {
    final String normalized = normalize(value);
    if (!_allowed.hasMatch(normalized)) {
      return false;
    }
    return !_blockedWords.any(normalized.contains);
  }

  /// 工作识别只接受 [workScanFormats] 里的一维码制；商品零售码制与二维码
  /// 都严格拒绝，不受单号内容形态影响。
  static bool isValidForWorkScan(
    String? value, {
    String? format,
    CourierRules? rules,
    bool allowQrCodes = false,
  }) =>
      rejectionForWorkScan(
        value,
        format: format,
        rules: rules,
        allowQrCodes: allowQrCodes,
      ) ==
      null;

  static bool isValidForHistoryScan(
    String? value, {
    String? format,
    CourierRules? rules,
    bool allowQrCodes = false,
  }) =>
      (workScanFormats.contains(format) ||
          (allowQrCodes && qrFormats.contains(format))) &&
      (isValid(value) ||
          rules?.customMatches(normalize(value)) == true ||
          _allRules.presetMatches(normalize(value)));

  /// 工作识别被拒绝的原因；返回 null 表示可接受。
  static WorkScanRejection? rejectionForWorkScan(
    String? value, {
    String? format,
    CourierRules? rules,
    bool allowQrCodes = false,
  }) {
    return rejectionForShippingScan(
      value,
      format: format,
      rules: rules,
      allowQrCodes: allowQrCodes,
    );
  }

  static WorkScanRejection? rejectionForShippingScan(
    String? value, {
    String? format,
    CourierRules? rules,
    bool allowQrCodes = false,
  }) {
    final String normalized = normalize(value);
    final active = rules ?? _allRules;
    if (!active.customMatches(normalized) &&
        (inferredProduct(normalized) || !active.presetMatches(normalized))) {
      return WorkScanRejection.invalid;
    }
    if (productFormats.contains(format)) {
      return WorkScanRejection.productFormat;
    }
    if (workScanFormats.contains(format)) {
      return null;
    }
    if (allowQrCodes && qrFormats.contains(format)) {
      return null;
    }
    return WorkScanRejection.unsupportedFormat;
  }
}

enum WorkScanRejection { productFormat, unsupportedFormat, invalid }

/// 手机版摄像头可执行的指令码动作。
enum MobileBarcodeCommand {
  clearInput,
  openFlash,
  switchShipping,
  switchReturn,
  startRecording,
  stopRecording,
}
