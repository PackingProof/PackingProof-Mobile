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
    return switch (mode) {
      WorkMode.continuousScan =>
        JdBarcodePolicy.sameRecordingCode(currentCode, scannedCode)
            ? BarcodeWorkAction.ignore
            : BarcodeWorkAction.startNextVideo,
      WorkMode.recordThenScan => BarcodeWorkAction.stopVideo,
      WorkMode.sameCodeStop =>
        JdBarcodePolicy.sameRecordingCode(currentCode, scannedCode)
            ? BarcodeWorkAction.stopVideo
            : BarcodeWorkAction.ignore,
    };
  }
}
