import '../models/courier_rules.dart';
import 'barcode_candidate_policy.dart';
import 'jd_barcode_policy.dart';

typedef ScanCandidate = ({String value, double area, String? format});
typedef WorkScan = ({String code, bool sku});

class RecordThenScanPolicy {
  const RecordThenScanPolicy._();

  static final _controls = RegExp(r'[\x00-\x1f\x7f]');
  static WorkScan? classify(
    String raw,
    CourierRules rules, {
    String? format,
    bool allowQrCodes = false,
  }) {
    final code = BarcodeCandidatePolicy.normalize(raw);
    if (code.isEmpty ||
        code.length > 128 ||
        _controls.hasMatch(raw) ||
        BarcodeCandidatePolicy.mobileCommandFor(code, exact: true) != null) {
      return null;
    }
    final product = BarcodeCandidatePolicy.productFormats.contains(format);
    if (product && !rules.scanProducts) return null;
    if (format != null &&
        !product &&
        !BarcodeCandidatePolicy.workScanFormats.contains(format) &&
        !(allowQrCodes && BarcodeCandidatePolicy.qrFormats.contains(format))) {
      return null;
    }
    final retail = product && format != 'itf';
    if (!retail &&
        (rules.customMatches(code) ||
            (!BarcodeCandidatePolicy.inferredProduct(code) &&
                rules.presetMatches(code)))) {
      return (code: code, sku: false);
    }
    if (code.length < 3 || rules.blockedSku.any((r) => r.matches(code))) {
      return null;
    }
    return (code: code, sku: true);
  }

  static WorkScan? select(
    Iterable<ScanCandidate> candidates,
    CourierRules rules, {
    required bool allowQrCodes,
    required bool recording,
  }) {
    final ranked = <({WorkScan scan, int priority, double area})>[];
    for (final c in candidates) {
      final scan = classify(
        c.value,
        rules,
        format: c.format,
        allowQrCodes: allowQrCodes,
      );
      if (scan == null) continue;
      // 空闲时商品开录，录制时面单优先，避免同框商品挡住收尾。
      final priority = scan.sku
          ? (recording ? 0 : 3)
          : rules.customMatches(scan.code)
          ? 2
          : 1;
      final index = ranked.indexWhere(
        (e) =>
            priority > e.priority ||
            (priority == e.priority && c.area > e.area),
      );
      ranked.insert(index < 0 ? ranked.length : index, (
        scan: scan,
        priority: priority,
        area: c.area,
      ));
    }
    if (ranked.isEmpty) return null;
    final first = ranked.first;
    if (first.scan.sku) return first.scan;
    final code = JdBarcodePolicy.select(
      ranked.where((e) => e.priority == first.priority).map((e) => e.scan.code),
    )!;
    return (code: code, sku: false);
  }
}
