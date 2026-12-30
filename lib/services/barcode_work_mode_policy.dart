import '../models/work_mode.dart';
import 'jd_barcode_policy.dart';

enum BarcodeWorkAction { startNextVideo, stopVideo, ignore }

class BarcodeWorkModePolicy {
  const BarcodeWorkModePolicy._();

  static BarcodeWorkAction decide({
    required WorkMode mode,
    required String currentCode,
    required String scannedCode,
  }) {
    if (currentCode.isEmpty && mode != WorkMode.recordThenScan) {
      return BarcodeWorkAction.startNextVideo;
    }
    // 免校验输入保留展示原文，仅在执行录制动作时忽略字母大小写。
    final same = JdBarcodePolicy.sameRecordingCode(
      currentCode.toUpperCase(),
      scannedCode.toUpperCase(),
    );
    return switch (mode) {
      WorkMode.continuousScan =>
        same ? BarcodeWorkAction.ignore : BarcodeWorkAction.startNextVideo,
      WorkMode.recordThenScan => BarcodeWorkAction.stopVideo,
      WorkMode.sameCodeStop =>
        same ? BarcodeWorkAction.stopVideo : BarcodeWorkAction.ignore,
    };
  }
}
