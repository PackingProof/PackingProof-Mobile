import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/app/packing_proof_mobile_app.dart';
import 'package:packing_proof_mobile/app/packing_proof_theme.dart';
import 'package:packing_proof_mobile/controllers/packing_session_controller.dart';
import 'package:packing_proof_mobile/models/recording_operation_mode.dart';
import 'package:packing_proof_mobile/models/recording_orientation.dart';
import 'package:packing_proof_mobile/screens/packing_home_screen.dart';
import 'package:packing_proof_mobile/services/continuous_camera_service.dart';

void main() {
  test('下拉通知栏不会暂停打包录像', () {
    expect(shouldSuspendPackingSession(AppLifecycleState.inactive), isFalse);
    expect(shouldSuspendPackingSession(AppLifecycleState.resumed), isFalse);
    expect(shouldSuspendPackingSession(AppLifecycleState.hidden), isTrue);
    expect(shouldSuspendPackingSession(AppLifecycleState.paused), isTrue);
    expect(shouldSuspendPackingSession(AppLifecycleState.detached), isTrue);
  });

  testWidgets('首页只保留一个主要开始动作', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
              backgroundColor: PackingProofMobileApp.forest,
            ),
          ),
        ),
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          previewOverride: const ColoredBox(color: Color(0xFF313A36)),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.text('开始录制'), findsOneWidget);
    expect(find.text('查看历史'), findsNothing);
    expect(find.text('点击开始录制，或直接扫描面单'), findsOneWidget);
    expect(find.text('摄像头已就绪'), findsNothing);
    expect(find.text('连续录像 · 面单自动标记 · 仅存本机'), findsNothing);
    expect(find.byKey(const Key('scan-guide')), findsOneWidget);
    final ColoredBox backing = tester.widget<ColoredBox>(
      find.byKey(const Key('camera-preview-backing')),
    );
    expect(
      backing.color,
      Theme.of(
        tester.element(find.byKey(const Key('camera-preview-backing'))),
      ).colorScheme.surface,
    );
    final Container controlPanel = tester.widget<Container>(
      find.byKey(const Key('recording-control-panel')),
    );
    expect(controlPanel.color, Colors.transparent);
    final Material statusPill = tester.widget<Material>(
      find.byKey(const Key('control-status-pill')),
    );
    expect(statusPill.color, const Color(0xE6000000));
    expect(statusPill.shape, isA<StadiumBorder>());
    expect(find.byType(TextField), findsNothing);
    expect(find.byKey(const Key('recording-button-shimmer')), findsNothing);
  });

  testWidgets('工作前可选择发货退货且工作中只显示当前模式', (WidgetTester tester) async {
    RecordingOperationMode selected = RecordingOperationMode.shipping;
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          previewOverride: const ColoredBox(color: Colors.black),
          operationMode: selected,
          onOperationModeChanged: (RecordingOperationMode mode) {
            selected = mode;
          },
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(
      find.byKey(const Key('operation-mode-shipping-pill')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('operation-mode-return-pill')), findsOneWidget);
    final Rect readyShippingPill = tester.getRect(
      find.byKey(const Key('operation-mode-shipping-pill')),
    );
    final Rect readyReturnPill = tester.getRect(
      find.byKey(const Key('operation-mode-return-pill')),
    );
    expect(readyShippingPill.width, greaterThanOrEqualTo(96));
    expect(readyShippingPill.height, greaterThanOrEqualTo(48));
    expect(readyReturnPill.width, greaterThanOrEqualTo(96));
    expect(readyReturnPill.height, greaterThanOrEqualTo(48));
    final Rect readyModePills = tester.getRect(
      find.byKey(const Key('recording-operation-mode-pills')),
    );
    final Rect readyControlPanel = tester.getRect(
      find.byKey(const Key('recording-control-panel')),
    );
    expect(readyModePills.bottom, lessThanOrEqualTo(readyControlPanel.top));
    final ColorScheme readyColors = Theme.of(
      tester.element(find.byKey(const Key('operation-mode-shipping-pill'))),
    ).colorScheme;
    final Ink shippingInk = tester.widget<Ink>(
      find.descendant(
        of: find.byKey(const Key('operation-mode-shipping-pill')),
        matching: find.byType(Ink),
      ),
    );
    expect(
      (shippingInk.decoration! as BoxDecoration).color,
      readyColors.primary,
    );
    await tester.tap(find.byKey(const Key('operation-mode-return-pill')));
    expect(selected, RecordingOperationMode.returnGoods);
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          previewOverride: const ColoredBox(color: Colors.black),
          operationMode: selected,
          onOperationModeChanged: (RecordingOperationMode mode) {
            selected = mode;
          },
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );
    final Ink returnInk = tester.widget<Ink>(
      find.descendant(
        of: find.byKey(const Key('operation-mode-return-pill')),
        matching: find.byType(Ink),
      ),
    );
    expect(
      (returnInk.decoration! as BoxDecoration).color,
      const Color(0xFFFFA726),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: const Duration(seconds: 2),
          previewOverride: const ColoredBox(color: Colors.black),
          operationMode: RecordingOperationMode.returnGoods,
          onOperationModeChanged: (RecordingOperationMode mode) {
            selected = mode;
          },
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.byKey(const Key('operation-mode-shipping-pill')), findsNothing);
    expect(find.byKey(const Key('operation-mode-return-pill')), findsOneWidget);
    final Rect workingModePills = tester.getRect(
      find.byKey(const Key('recording-operation-mode-pills')),
    );
    final Rect workingReturnPill = tester.getRect(
      find.byKey(const Key('operation-mode-return-pill')),
    );
    expect(workingReturnPill.width, greaterThanOrEqualTo(96));
    expect(workingReturnPill.height, greaterThanOrEqualTo(48));
    final Rect workingControlPanel = tester.getRect(
      find.byKey(const Key('recording-control-panel')),
    );
    expect(workingModePills.bottom, lessThanOrEqualTo(workingControlPanel.top));
    await tester.tap(find.byKey(const Key('operation-mode-return-pill')));
    expect(selected, RecordingOperationMode.returnGoods);
  });

  testWidgets('电脑配对成功后显示带地址的绿色提示', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          previewOverride: const ColoredBox(color: Colors.black),
          pairingMessage: '电脑连接成功 · 仓库电脑 · 192.168.1.20:5280',
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.text('电脑连接成功 · 仓库电脑 · 192.168.1.20:5280'), findsOneWidget);
    final Material banner = tester.widget<Material>(
      find
          .ancestor(
            of: find.text('电脑连接成功 · 仓库电脑 · 192.168.1.20:5280'),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(banner.color, const Color(0xF0087454));
  });

  testWidgets('支持在预览和录制期间控制闪光灯', (WidgetTester tester) async {
    int toggleCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          flashAvailable: true,
          previewOverride: const ColoredBox(color: Colors.black),
          onTorchPressed: () => toggleCount++,
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.byKey(const Key('torch-button')), findsOneWidget);
    expect(find.byIcon(Icons.flash_off_rounded), findsOneWidget);
    await tester.tap(find.byKey(const Key('torch-button')));
    expect(toggleCount, 1);

    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: const Duration(seconds: 2),
          flashAvailable: true,
          torchEnabled: true,
          previewOverride: const ColoredBox(color: Colors.black),
          onTorchPressed: () => toggleCount++,
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );
    expect(find.byIcon(Icons.flash_on_rounded), findsOneWidget);
  });

  testWidgets('手动输入按钮复用相机控制按钮样式', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
          onManualTrackingPressed: () {},
        ),
      ),
    );

    final Finder button = find.byKey(const Key('manual-tracking-button'));
    expect(button, findsOneWidget);
    final Material background = tester.widget<Material>(
      find.ancestor(of: button, matching: find.byType(Material)).first,
    );
    expect(background.color, const Color(0x99000000));
    expect(background.shape, isA<CircleBorder>());
    expect(tester.widget<IconButton>(button).tooltip, '输入单号');
    expect(
      tester.getRect(find.byKey(const Key('primary-work-button'))).right,
      lessThan(tester.getRect(button).left),
    );
  });

  testWidgets('手动输入单号可通过键盘完成键提交', (WidgetTester tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext value) {
            context = value;
            return const SizedBox();
          },
        ),
      ),
    );

    String? submittedCode;
    bool? submittedValidation;
    final Future<void> dialog = showManualTrackingSheet(
      context,
      onSubmit: (String rawCode, {required bool validate}) async {
        submittedCode = rawCode;
        submittedValidation = validate;
        return true;
      },
    );
    await tester.pumpAndSettle();
    expect(find.text('支持扫码枪输入'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'TRACK-001');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await dialog;

    expect(submittedCode, 'TRACK-001');
    expect(submittedValidation, isTrue);
    expect(find.text('输入单号'), findsNothing);
  });

  testWidgets('手动输入弹窗使用并保存校验开关状态', (WidgetTester tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext value) {
            context = value;
            return const SizedBox();
          },
        ),
      ),
    );

    final List<bool> changes = <bool>[];
    final Future<void> dialog = showManualTrackingSheet(
      context,
      initialValidate: false,
      onValidateChanged: (bool value) async => changes.add(value),
      onSubmit: (String rawCode, {required bool validate}) async => true,
    );
    await tester.pumpAndSettle();

    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(changes, <bool>[true]);

    Navigator.of(context).pop();
    await dialog;
  });

  testWidgets('提交失败后保持输入焦点且支持外接键盘回车', (WidgetTester tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext value) {
            context = value;
            return const SizedBox();
          },
        ),
      ),
    );

    int submitCount = 0;
    final Future<void> dialog = showManualTrackingSheet(
      context,
      onSubmit: (String rawCode, {required bool validate}) async {
        submitCount++;
        return submitCount == 3;
      },
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'INVALID');
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    expect(submitCount, 0);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );

    await tester.tap(find.widgetWithText(FilledButton, '提交'));
    await tester.pump();
    EditableText input = tester.widget<EditableText>(find.byType(EditableText));
    expect(input.focusNode.hasFocus, isTrue);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.numpadEnter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.numpadEnter);
    await tester.pump();
    input = tester.widget<EditableText>(find.byType(EditableText));
    expect(submitCount, 2);
    expect(input.focusNode.hasFocus, isTrue);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await dialog;

    expect(submitCount, 3);
    expect(find.text('输入单号'), findsNothing);
  });

  testWidgets('仅在待机时显示前后摄像头切换按钮', (WidgetTester tester) async {
    int switchCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          cameraSwitchAvailable: true,
          previewOverride: const ColoredBox(color: Colors.black),
          onCameraSwitchPressed: () => switchCount++,
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.byKey(const Key('switch-camera-button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('switch-camera-button')));
    expect(switchCount, 1);

    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: const Duration(seconds: 2),
          cameraSwitchAvailable: true,
          previewOverride: const ColoredBox(color: Colors.black),
          onCameraSwitchPressed: () => switchCount++,
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );
    expect(find.byKey(const Key('switch-camera-button')), findsNothing);
  });

  testWidgets('待机顶部胶囊列出后置镜头且工作中隐藏', (WidgetTester tester) async {
    String? selected;
    const List<NativeCameraLens> lenses = <NativeCameraLens>[
      NativeCameraLens(cameraId: 'ultra', focalLength: 2.2, zoomRatio: 0.4),
      NativeCameraLens(
        cameraId: 'wide',
        focalLength: 5.4,
        zoomRatio: 1.0,
        isMain: true,
      ),
      NativeCameraLens(cameraId: 'tele', focalLength: 6.8, zoomRatio: 1.3),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          backCameraLenses: lenses,
          activeCameraId: 'wide',
          previewOverride: const ColoredBox(color: Colors.black),
          onCameraSelected: (String id) => selected = id,
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.byKey(const Key('camera-lens-capsule')), findsOneWidget);
    expect(find.text('0.4x'), findsOneWidget);
    expect(find.text('1x'), findsOneWidget);
    expect(find.text('1.3x'), findsOneWidget);
    final ColorScheme lensColors = Theme.of(
      tester.element(find.byKey(const Key('camera-lens-capsule'))),
    ).colorScheme;
    final Ink activeLensInk = tester.widget<Ink>(
      find.descendant(
        of: find.byKey(const Key('camera-lens-wide')),
        matching: find.byType(Ink),
      ),
    );
    expect(
      (activeLensInk.decoration! as BoxDecoration).color,
      lensColors.primary,
    );
    final Text activeLensText = tester.widget<Text>(find.text('1x'));
    expect(activeLensText.style?.color, lensColors.onPrimary);
    final Rect activeLensRect = tester.getRect(
      find.byKey(const Key('camera-lens-wide')),
    );
    final Rect activeLensTextRect = tester.getRect(find.text('1x'));
    expect(
      (activeLensRect.center - activeLensTextRect.center).distance,
      lessThanOrEqualTo(2),
    );
    await tester.tap(find.byKey(const Key('camera-lens-tele')));
    expect(selected, 'tele');

    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: const Duration(seconds: 2),
          backCameraLenses: lenses,
          activeCameraId: 'wide',
          previewOverride: const ColoredBox(color: Colors.black),
          onCameraSelected: (String id) => selected = id,
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );
    expect(find.byKey(const Key('camera-lens-capsule')), findsNothing);
  });

  testWidgets('启动录像时保持摄像头预览可见', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.starting,
          elapsed: Duration.zero,
          previewOverride: const ColoredBox(color: Colors.red),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.byKey(const Key('camera-transition-cover')), findsNothing);
    expect(find.byKey(const Key('scan-guide')), findsOneWidget);
    expect(find.text('正在启动录像'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
  });

  testWidgets('保存录像时保持摄像头预览可见', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.saving,
          elapsed: const Duration(seconds: 8),
          previewOverride: const ColoredBox(color: Colors.red),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.byKey(const Key('camera-transition-cover')), findsNothing);
    expect(find.byKey(const Key('scan-guide')), findsOneWidget);
    expect(find.text('正在保存录像'), findsOneWidget);
  });

  testWidgets('开始录制后立即计时并等待面单切单', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: Duration.zero,
          cameraSwitchAvailable: true,
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.text('录制中，等待面单'), findsOneWidget);
    expect(find.text('扫描面单可关联本段录像'), findsOneWidget);
    expect(find.text('停止录制'), findsOneWidget);
    expect(find.byKey(const Key('recording-duration-pill')), findsOneWidget);
    expect(find.byKey(const Key('switch-camera-button')), findsNothing);
  });

  testWidgets('打开底部输入面板时预览视口不缩放', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: const Duration(seconds: 8),
          currentCode: '770017871213193',
          nativePreviewSize: const Size(1080, 1920),
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    final Rect before = tester.getRect(
      find.byKey(const Key('camera-preview-viewport')),
    );

    // 手动输入面板/键盘顶起来：可用高度变小，但预览不该跟着缩，
    // 否则拍摄画面会整体重排重采样，既改变取景也会掉帧。
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    // 录制态有持续动画，这里只泵一帧完成重排，不用 pumpAndSettle。
    await tester.pump();

    final Rect after = tester.getRect(
      find.byKey(const Key('camera-preview-viewport')),
    );
    expect(after, before);
  });

  testWidgets('窗口被键盘缩短时预览取景同样不变', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: const Duration(seconds: 8),
          currentCode: '770017871213193',
          nativePreviewSize: const Size(1080, 1920),
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    final Rect before = tester.getRect(
      find.byKey(const Key('camera-preview-viewport')),
    );

    // adjustResize 的另一种表现：窗口本身变矮，而不是 viewInsets 变大。
    tester.view.physicalSize = const Size(390, 544);
    await tester.pump();

    expect(
      tester.getRect(find.byKey(const Key('camera-preview-viewport'))),
      before,
    );
  });

  testWidgets('手动输入面板与系统键盘都不影响预览取景', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: const Duration(seconds: 8),
          currentCode: '770017871213193',
          nativePreviewSize: const Size(1080, 1920),
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    final Rect viewportBefore = tester.getRect(
      find.byKey(const Key('camera-preview-viewport')),
    );

    // 真实路径：从录制页打开手动输入面板，再等系统软键盘顶起来。
    final BuildContext context = tester.element(
      find.byKey(const Key('camera-preview-viewport')),
    );
    showManualTrackingSheet(
      context,
      onSubmit: (String rawCode, {required bool validate}) async => true,
    ).ignore();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      tester.getRect(find.byKey(const Key('camera-preview-viewport'))),
      viewportBefore,
    );
  });

  for (final theme in [PackingProofTheme.light(), PackingProofTheme.dark()]) {
    testWidgets('收尾进度在原按钮内从左向右扫过 ${theme.brightness}', (tester) async {
      var stops = 0;
      const screen = Key('test-screen');
      Widget view(int seconds, {bool ready = false}) => RepaintBoundary(
        key: screen,
        child: MaterialApp(
          theme: theme,
          home: PackingHomeView(
            phase: ready
                ? PackingSessionPhase.ready
                : PackingSessionPhase.recording,
            elapsed: const Duration(seconds: 8),
            activePostRollSeconds: seconds,
            nativePreviewSize: const Size(1080, 1920),
            previewOverride: const ColoredBox(color: Colors.black),
            onPrimaryPressed: () => stops++,
            onRetryPressed: () {},
          ),
        ),
      );

      final button = find.byKey(const Key('primary-work-button'));
      final surface = find.descendant(of: button, matching: find.byType(Material));
      await tester.pumpWidget(view(0, ready: true));
      final start = tester.widget<Material>(surface);
      await tester.pumpWidget(view(0));
      await tester.pump(const Duration(milliseconds: 300));
      final stop = tester.widget<Material>(surface);
      final bounds = tester.getRect(surface);
      await tester.pumpWidget(view(2));
      expect(find.byKey(const Key('recording-button-shimmer')), findsNothing);
      expect(find.text('正在收尾'), findsOneWidget);
      expect(find.text('停止录制'), findsNothing);
      expect(find.textContaining('再录'), findsNothing);

      // 在文字上方取样，验证真实绘制的分界线、两侧颜色和四角裁剪。
      for (final progress in [0.0, 0.0625, 0.5, 0.9375, 1.0]) {
        if (progress > 0) await tester.pump(const Duration(milliseconds: 500));
        expect(tester.widget<Material>(surface).shape, start.shape);
        expect(tester.getRect(surface), bounds);
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(screen),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          try {
            final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
            Color pixel(double x, double y) {
              final i = (y.floor() * image.width + x.floor()) * 4;
              return Color.fromARGB(
                data.getUint8(i + 3),
                data.getUint8(i),
                data.getUint8(i + 1),
                data.getUint8(i + 2),
              );
            }

            final edge = bounds.left + bounds.width * progress;
            final y = bounds.top + 6;
            if (progress > 0) expect(pixel(edge - 5, y), start.color);
            if (progress < 1) expect(pixel(edge + 5, y), stop.color);
            for (final x in [bounds.left + 1, bounds.right - 1]) {
              for (final y in [bounds.top + 1, bounds.bottom - 1]) {
                expect(pixel(x, y), isNot(isIn([start.color, stop.color])));
              }
            }
          } finally {
            image.dispose();
          }
        });
        if (progress == 0.0625) await tester.pumpWidget(view(2));
      }
      await tester.tap(find.text('正在收尾'));
      expect(stops, 1);
      await tester.pumpWidget(view(0));
      expect(find.text('正在收尾'), findsNothing);
      expect(find.byKey(const Key('recording-button-shimmer')), findsOneWidget);
    });
  }

  testWidgets('录像中显示时长胶囊、加粗单号和红色结束按钮', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: const Duration(seconds: 8),
          currentCode: '770017871213193',
          nativePreviewSize: const Size(1080, 1920),
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.byKey(const Key('recording-duration-pill')), findsOneWidget);
    expect(find.text('00:08'), findsOneWidget);
    expect(find.text('770017871213193'), findsOneWidget);
    expect(find.text('停止录制'), findsOneWidget);
    expect(find.byKey(const Key('recording-button-shimmer')), findsOneWidget);
    expect(find.byKey(const Key('camera-watermark-preview')), findsOneWidget);
    expect(find.textContaining('770017871213193'), findsNWidgets(3));

    final Positioned watermarkPosition = tester.widget<Positioned>(
      find.byKey(const Key('camera-watermark-position')),
    );
    expect(watermarkPosition.top, closeTo(69.333, 0.01));
    expect(watermarkPosition.left, 70);
    expect(watermarkPosition.right, isNull);

    final Text watermarkOutline = tester.widget<Text>(
      find.byKey(const Key('camera-watermark-outline')),
    );
    final Text watermarkFill = tester.widget<Text>(
      find.byKey(const Key('camera-watermark-fill')),
    );
    expect(watermarkOutline.textAlign, TextAlign.center);
    expect(watermarkOutline.style?.foreground?.style, PaintingStyle.stroke);
    expect(watermarkOutline.style?.foreground?.color, Colors.black);
    expect(watermarkOutline.style?.fontSize, closeTo(44 * 390 / 1080, 0.0001));
    expect(
      watermarkOutline.style?.foreground?.strokeWidth,
      closeTo(4.4 * 390 / 1080, 0.0001),
    );
    expect(watermarkFill.textAlign, TextAlign.center);
    expect(watermarkFill.style?.color, Colors.white);
    expect(
      find.descendant(
        of: find.byKey(const Key('camera-watermark-preview')),
        matching: find.byType(DecoratedBox),
      ),
      findsNothing,
    );

    final Rect previewViewport = tester.getRect(
      find.byKey(const Key('camera-preview-viewport')),
    );
    final Rect durationPill = tester.getRect(
      find.byKey(const Key('recording-duration-pill')),
    );
    final Rect operationModePills = tester.getRect(
      find.byKey(const Key('recording-operation-mode-pills')),
    );
    final Rect controlPanel = tester.getRect(
      find.byKey(const Key('recording-control-panel')),
    );
    expect(previewViewport.size.aspectRatio, closeTo(9 / 16, 0.001));
    expect(controlPanel.height, inInclusiveRange(112, 122));
    expect(controlPanel.top, greaterThan(previewViewport.bottom - 24));
    expect(controlPanel.bottom, lessThanOrEqualTo(844 - 36));
    expect(durationPill.bottom, lessThan(controlPanel.top));
    expect(durationPill.center.dx, closeTo(previewViewport.center.dx, 1));
    expect(
      durationPill.center.dy,
      lessThan(previewViewport.top + previewViewport.height * 0.2),
    );
    expect(operationModePills.bottom, lessThanOrEqualTo(controlPanel.top));
    expect(
      operationModePills.center.dy,
      greaterThan(previewViewport.top + previewViewport.height * 0.65),
    );
    expect(durationPill.bottom, lessThan(operationModePills.top));

    final Text shippingCode = tester.widget<Text>(
      find.byKey(const Key('current-shipping-code')),
    );
    expect(shippingCode.style?.fontWeight, FontWeight.w800);

    final FilledButton stopButton = tester.widget<FilledButton>(
      find.byKey(const Key('primary-work-button')),
    );
    expect(
      tester.getSize(find.byKey(const Key('primary-work-button'))).height,
      greaterThanOrEqualTo(54),
    );
    expect(
      stopButton.style?.backgroundColor?.resolve(<WidgetState>{}),
      Theme.of(
            tester.element(find.byKey(const Key('primary-work-button'))),
          ).extension<PackingProofSemanticColors>()?.dangerAction ??
          PackingProofTheme.semanticColors.dangerAction,
    );
  });

  testWidgets('横屏预览水印使用成片比例且不随系统文字缩放', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.2)),
          child: child!,
        ),
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: const Duration(seconds: 8),
          currentCode: '770017871213193',
          recordingOrientation: RecordingOrientation.landscapeLeft,
          nativePreviewSize: const Size(1080, 1920),
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    final Text outline = tester.widget<Text>(
      find.byKey(const Key('camera-watermark-outline')),
    );
    final Text fill = tester.widget<Text>(
      find.byKey(const Key('camera-watermark-fill')),
    );
    expect(outline.textScaler, TextScaler.noScaling);
    expect(fill.textScaler, TextScaler.noScaling);
    expect(outline.style?.fontSize, closeTo(44 * 390 / 1080, 0.0001));
    expect(
      outline.style?.foreground?.strokeWidth,
      closeTo(4.4 * 390 / 1080, 0.0001),
    );
  });

  testWidgets('扫码时隐藏模式选择且小屏录像覆盖层不重叠', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          pairingScanActive: true,
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );
    expect(
      find.byKey(const Key('recording-operation-mode-pills')),
      findsNothing,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: const Duration(seconds: 8),
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    final Rect durationPill = tester.getRect(
      find.byKey(const Key('recording-duration-pill')),
    );
    final Rect operationModePills = tester.getRect(
      find.byKey(const Key('recording-operation-mode-pills')),
    );
    final Rect controlPanel = tester.getRect(
      find.byKey(const Key('recording-control-panel')),
    );
    expect(durationPill.bottom, lessThan(operationModePills.top));
    expect(operationModePills.bottom, lessThanOrEqualTo(controlPanel.top));
    expect(operationModePills.width, lessThanOrEqualTo(320));
    expect(operationModePills.height, greaterThanOrEqualTo(48));
    expect(controlPanel.bottom, lessThanOrEqualTo(640 - 36));
  });

  testWidgets('电脑配对条幅落在下方提示区', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<void> pumpScanBanner({
      bool pairing = false,
    }) => tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          pairingScanActive: pairing,
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    const double screenMiddle = 844 / 2;
    await pumpScanBanner(pairing: true);
    expect(
      tester.getCenter(find.byKey(const Key('computer-pairing-banner'))).dy,
      greaterThan(screenMiddle),
      reason: '电脑配对条幅要和其它提示一样落在下方',
    );
  });

  testWidgets('实时水印预览和录像始终只显示原生纹理中的水印', (WidgetTester tester) async {
    Future<void> pumpPhase(PackingSessionPhase phase) async {
      await tester.pumpWidget(
        MaterialApp(
          home: PackingHomeView(
            phase: phase,
            elapsed: const Duration(seconds: 8),
            currentCode: phase == PackingSessionPhase.recording
                ? 'TRACK-001'
                : '',
            nativeLiveWatermark: true,
            previewOverride: const ColoredBox(color: Colors.black),
            onPrimaryPressed: () {},
            onRetryPressed: () {},
          ),
        ),
      );
    }

    await pumpPhase(PackingSessionPhase.ready);
    expect(find.byKey(const Key('camera-watermark-preview')), findsNothing);

    await pumpPhase(PackingSessionPhase.recording);
    expect(find.byKey(const Key('camera-watermark-preview')), findsNothing);
    expect(find.byKey(const Key('recording-duration-pill')), findsOneWidget);
    expect(find.text('停止录制'), findsOneWidget);

    await pumpPhase(PackingSessionPhase.ready);
    expect(find.byKey(const Key('camera-watermark-preview')), findsNothing);
  });

  testWidgets('非实时水印平台仍显示 Flutter 预览水印', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: const Duration(seconds: 8),
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.byKey(const Key('camera-watermark-preview')), findsOneWidget);
  });

  testWidgets('关闭添加水印后回退预览也不显示水印', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: const Duration(seconds: 8),
          watermarkEnabled: false,
          previewOverride: const ColoredBox(color: Colors.black),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.byKey(const Key('camera-watermark-preview')), findsNothing);
  });

  testWidgets('水印时钟只重建水印而不重建相机预览', (WidgetTester tester) async {
    int previewBuilds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.ready,
          elapsed: Duration.zero,
          previewOverride: _BuildCounter(onBuild: () => previewBuilds++),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    final Text initial = tester.widget<Text>(
      find.byKey(const Key('camera-watermark-fill')),
    );
    expect(previewBuilds, 1);

    await tester.pump(const Duration(seconds: 2));

    final Text updated = tester.widget<Text>(
      find.byKey(const Key('camera-watermark-fill')),
    );
    expect(identical(updated, initial), isFalse);
    expect(previewBuilds, 1);
  });

  testWidgets('录制计时只重建计时胶囊而不重建相机预览', (WidgetTester tester) async {
    final ValueNotifier<Duration> elapsed = ValueNotifier<Duration>(
      const Duration(seconds: 8),
    );
    addTearDown(elapsed.dispose);
    int previewBuilds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: PackingHomeView(
          phase: PackingSessionPhase.recording,
          elapsed: Duration.zero,
          elapsedListenable: elapsed,
          nativeLiveWatermark: true,
          previewOverride: _BuildCounter(onBuild: () => previewBuilds++),
          onPrimaryPressed: () {},
          onRetryPressed: () {},
        ),
      ),
    );

    expect(find.text('00:08'), findsOneWidget);
    expect(previewBuilds, 1);

    elapsed.value = const Duration(seconds: 9);
    await tester.pump();

    expect(find.text('00:09'), findsOneWidget);
    expect(previewBuilds, 1);
    expect(find.byKey(const Key('camera-watermark-preview')), findsNothing);
  });
}

class _BuildCounter extends StatelessWidget {
  const _BuildCounter({required this.onBuild});

  final VoidCallback onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return const ColoredBox(color: Colors.black);
  }
}
