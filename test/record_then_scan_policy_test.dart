import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/models/courier_rules.dart';
import 'package:packing_proof_mobile/services/record_then_scan_policy.dart';
import 'package:packing_proof_mobile/services/barcode_candidate_policy.dart';

void main() {
  const ean = '6901234567892';
  final rules = CourierRules(
    ids: {'yunda', 'sf'},
    custom: r'^6901234567892$',
    enabled: true,
    scanProducts: true,
  );
  test('仅真实商品码制优先于自定义面单，校验位推断不能拦截自定义', () {
    expect(BarcodeCandidatePolicy.inferredProduct(ean), isTrue);
    expect(RecordThenScanPolicy.classify(ean, rules)?.sku, isFalse);
    expect(
      RecordThenScanPolicy.classify(ean, rules, format: 'ean13')?.sku,
      isTrue,
    );
    expect(
      RecordThenScanPolicy.classify(
        ean,
        rules.withProducts(scan: false),
        format: 'ean13',
      ),
      isNull,
    );
    expect(
      RecordThenScanPolicy.classify(ean, CourierRules(ids: {'yunda'}))?.sku,
      isTrue,
    );
    expect(
      BarcodeCandidatePolicy.isValidForWorkScan(
        ean,
        rules: rules,
        format: 'code128',
      ),
      isTrue,
    );
  });
  test('四种黑名单和默认网址规则只作用于 SKU', () {
    final restored = CourierRules.fromJson(
      rules
          .withProducts(
            filter: [
              ...SkuRule.defaults,
              SkuRule(SkuMatch.prefix, 'SF'),
              SkuRule(SkuMatch.suffix, '-XX'),
              SkuRule(SkuMatch.contains, 'TEST'),
              SkuRule(SkuMatch.regex, r'^690\d+$'),
            ],
          )
          .toJson(),
    );
    for (final code in [
      'https://example.org',
      'SF-X',
      '12-xx',
      'AtestB',
      '690123',
    ]) {
      expect(RecordThenScanPolicy.classify(code, restored), isNull);
    }
    expect(
      RecordThenScanPolicy.classify('SF1234567890123', restored)?.sku,
      isFalse,
    );
    expect(RecordThenScanPolicy.classify(ean, restored)?.sku, isFalse);
    expect(RecordThenScanPolicy.classify('STOP', restored), isNull);
    expect(RecordThenScanPolicy.classify('BACK-RED', restored)?.sku, isTrue);
    expect(
      CourierRules.fromJson(rules.withProducts(filter: []).toJson()).blockedSku,
      isEmpty,
    );
  });
  test('等待面单时自定义优先于大面积商品与普通面单', () {
    final scan = RecordThenScanPolicy.select(
      [
        (value: '12345678', area: 100.0, format: 'ean8'),
        (value: 'SF1234567890123', area: 20.0, format: 'code128'),
        (value: ean, area: 10.0, format: 'code128'),
      ],
      rules,
      recording: true,
      allowQrCodes: false,
    );
    expect(scan, (code: ean, sku: false));
  });
}
