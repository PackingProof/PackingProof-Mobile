import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/models/app_settings.dart';
import 'package:packing_proof_mobile/widgets/idle_screen_dimmer.dart';

void main() {
  const channel = MethodChannel('app.packingproof.mobile/screen_dim');
  const minute = Duration(minutes: 1);
  final calls = <String>[];
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('旧设置默认调暗，关闭后保存', () {
    final settings = AppSettings.fromJson({});
    expect(settings.autoDimScreen, isTrue);
    final saved = settings.copyWith(autoDimScreen: false).toJson();
    expect(AppSettings.fromJson(saved).autoDimScreen, isFalse);
  });

  testWidgets('连续开录切单不唤醒，第一次触摸只恢复亮度', (tester) async {
    var taps = 0;
    Widget view(String label) => MaterialApp(
      home: IdleScreenDimmer(
        enabled: true,
        child: Scaffold(
          body: Center(
            child: TextButton(onPressed: () => taps++, child: Text(label)),
          ),
        ),
      ),
    );
    await tester.pumpWidget(view('扫码'));
    await tester.pump(const Duration(seconds: 59));
    await tester.pumpWidget(view('开录'));
    expect(calls, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(view('停止'));
    expect(calls, ['dim']);
    final target = tester.getCenter(find.text('停止'));
    await tester.tapAt(target);
    await tester.pump();
    expect(taps, 0);
    expect(calls.last, 'restore');
    await tester.tapAt(target);
    expect(taps, 1);
    await tester.pumpWidget(const SizedBox());
    expect(calls, ['dim', 'restore']);
  });

  testWidgets('调暗提示与扫码提示上下排列，唤醒后释放空间', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: IdleScreenDimmer(
          enabled: true,
          child: Scaffold(
            body: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [IdleScreenHint(), Text('可扫码录制下一单')],
            ),
          ),
        ),
      ),
    );
    final scan = find.text('可扫码录制下一单');
    final hint = find.text('省电中 · 轻点恢复亮度');
    final before = tester.getRect(scan);
    await tester.pump(minute);
    await tester.pump();
    expect(tester.getRect(hint).bottom, lessThan(before.top));
    expect(tester.getRect(scan), before);
    await tester.tapAt(before.center);
    await tester.pump();
    expect(hint, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('切到后台或离开录像页时恢复亮度', (tester) async {
    Widget view(bool enabled) => MaterialApp(
      home: IdleScreenDimmer(enabled: enabled, child: const SizedBox()),
    );
    await tester.pumpWidget(view(true));
    await tester.pump(minute);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(calls, ['dim', 'restore']);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(minute);
    await tester.pumpWidget(view(false));
    await tester.pump(minute);
    expect(calls, ['dim', 'restore', 'dim', 'restore']);
  });
}
