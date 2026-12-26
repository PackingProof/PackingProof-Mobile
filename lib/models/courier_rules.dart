import 'dart:ui';

import '../services/jd_barcode_policy.dart';

class Courier {
  Courier(this.id, this.name, String pattern, {this.overseas = false})
    : pattern = RegExp('^(?:$pattern)\$');

  final String id;
  final String name;
  final RegExp pattern;
  final bool overseas;

  bool matches(String code) =>
      pattern.hasMatch(code) ||
      (id == 'jd' && JdBarcodePolicy.parse(code) != null);
}

final couriers = <Courier>[
  Courier('sf', '顺丰速运', r'\d{12}|SF\d{13}|9901\d{11}'),
  Courier(
    'yto',
    '圆通速递',
    r'[68]\d{17}|(?:DD|G8|99|7[0189])\d{16}|M\d{14}|YT\d{13}|YT[DGHZ]\d{12}|(?:DD|DB|JY)\d{10}|[25678GVMBCDFHZ]\d{11}|DD\d{8}|GD6\d{9}',
  ),
  Courier('zto', '中通快递', r'(?:7[3-9]|ZT)\d{12}'),
  Courier(
    'sto',
    '申通快递',
    r'(?:[2356789]68|688|888|588)\d{9}|(?:11|22|4[0-35-9]|66[0-79]|88[0-24679])\d{10}|(?:33|37|44|55|77|99)\d{11}|77\d{13}',
  ),
  Courier('yunda', '韵达快递', r'\d{13}|\d{15}'),
  Courier('jnt', '极兔速递', r'(?:[JU]T)?\d{13}'),
  Courier('jd', '京东物流', r'JD[A-Z0-9]{8,40}'),
  Courier('ems', '邮政 EMS', r'\d{13}|[A-Z]{2}\d{9}[A-Z]{2}'),
  Courier('china_post', '中国邮政', r'[A-Z]{2}\d{9}CN|1\d{12}'),
  Courier('deppon', '德邦快递', r'DP[KL]?\d{8,15}'),
  Courier('international', '国际面单', r'[A-Z]{2}\d{9}[A-Z]{2}', overseas: true),
  Courier('poste_it', '意大利邮政', r'3?UW[A-Z0-9]{10}', overseas: true),
  Courier('fedex', '联邦快递', r'\d{12}|1\d{19}00\d{12}', overseas: true),
  Courier(
    'spx',
    'SPX Express',
    r'SPX[A-Z]{2}\d{12}|SPXID\d{11}[A-Z]',
    overseas: true,
  ),
];

class CourierRules {
  CourierRules({
    required Set<String> ids,
    this.custom = '',
    this.enabled = false,
  }) : ids = Set.unmodifiable(ids);

  factory CourierRules.regional() {
    final overseas = PlatformDispatcher.instance.locale.countryCode != 'CN';
    return CourierRules(
      ids: {
        for (final c in couriers)
          if (c.overseas == overseas) c.id,
      },
    );
  }

  factory CourierRules.fromJson(Object? json) {
    if (json is! Map || json['ids'] is! List) return CourierRules.regional();
    return CourierRules(
      ids: (json['ids'] as List).whereType<String>().toSet(),
      custom: json['custom'] as String? ?? '',
      enabled: json['enabled'] == true,
    );
  }

  final Set<String> ids;
  final String custom;
  final bool enabled;

  late final RegExp? _pattern = enabled ? compile(custom) : null;
  static RegExp? compile(String text) {
    if (text.trim().isEmpty) return null;
    try {
      final regex = RegExp(text.trim(), caseSensitive: false);
      return regex.hasMatch('') ? null : regex;
    } on FormatException {
      return null;
    }
  }

  bool customMatches(String code) =>
      code.length <= 128 && (_pattern?.hasMatch(code) ?? false);
  bool presetMatches(String code) =>
      couriers.any((c) => ids.contains(c.id) && c.matches(code));
  Map<String, Object> toJson() => {
    'ids': ids.toList(),
    'custom': custom,
    'enabled': enabled,
  };
}
