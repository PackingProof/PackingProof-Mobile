import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:packing_proof_mobile/widgets/about_settings.dart';

void main() {
  test('发布资源包含原生依赖、SDK 和字体许可全文', () async {
    final android = await rootBundle.loadString('assets/licenses/android.txt');
    expect(android, contains('Copyright (c) 2012 - 2016, nanohttpd'));
    expect(android, contains('Neither the name of the nanohttpd'));
    expect(android, contains('Checker Framework qualifiers'));
    expect(android, contains('Abseil'));
    final ios = await rootBundle.loadString('assets/licenses/ios.txt');
    expect(ios, contains('MLKitBarcodeScanning 8.0.0'));
    expect(ios, contains('Petteri Aimonen'));
    expect(ios, contains('Abseil'));
    final common = await rootBundle.loadString('assets/licenses/common.txt');
    expect(common, contains('Material Icons'));
    expect(common, contains('Attribution 4.0 International'));
    expect(common, contains('Apache License'));
  });

  testWidgets('声明按平台提供并可切换至通用许可', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AboutScreen(
          packageInfoLoader: () async => PackageInfo(
            appName: 'PackingProof-Mobile',
            packageName: 'app.packingproof.mobile',
            version: '1.0',
            buildNumber: '1',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final version = find.byKey(const ValueKey('about-version'));
    final source = find.byKey(const ValueKey('about-open-source'));
    expect(
      tester.getBottomLeft(version).dy,
      lessThan(tester.getTopLeft(source).dy),
    );
    for (final title in ['PackingProof-Mobile', '检查更新', '导出诊断日志']) {
      expect(
        find.descendant(of: version, matching: find.text(title)),
        findsOneWidget,
      );
    }
    for (final title in ['源码仓库', '开源许可', '第三方声明', '感谢以下开源项目']) {
      expect(
        find.descendant(of: source, matching: find.text(title)),
        findsOneWidget,
      );
    }
    await tester.ensureVisible(find.text('第三方声明'));
    await tester.tap(find.text('第三方声明'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final ios =
        Theme.of(tester.element(find.byType(TabBar))).platform ==
        TargetPlatform.iOS;
    expect(find.text(ios ? 'iOS 组件' : 'Android 组件'), findsOneWidget);
    await tester.tap(find.text('通用许可与字体'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final tabs = tester.widget<TabBar>(find.byType(TabBar));
    expect(tabs.tabs, hasLength(2));
    expect(
      DefaultTabController.of(tester.element(find.byType(TabBar))).index,
      1,
    );
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.mobile());
}
