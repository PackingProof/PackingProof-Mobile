import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/app/packing_proof_theme.dart';
import 'package:packing_proof_mobile/models/barcode_marker.dart';
import 'package:packing_proof_mobile/models/backup_retention_policy.dart';
import 'package:packing_proof_mobile/models/lan_backup.dart';
import 'package:packing_proof_mobile/models/recording_session.dart';
import 'package:packing_proof_mobile/models/recording_operation_mode.dart';
import 'package:packing_proof_mobile/models/recording_orientation.dart';
import 'package:packing_proof_mobile/models/recording_spec.dart';
import 'package:packing_proof_mobile/models/recording_video_codec.dart';
import 'package:packing_proof_mobile/models/work_mode.dart';
import 'package:packing_proof_mobile/platform/platform_capabilities.dart';
import 'package:packing_proof_mobile/screens/recordings_screen.dart';
import 'package:packing_proof_mobile/services/camera_capability_policy.dart';
import 'package:packing_proof_mobile/services/recording_database.dart';
import 'package:packing_proof_mobile/services/session_repository.dart';
import 'package:packing_proof_mobile/services/order_info_receiver_service.dart';
import 'package:packing_proof_mobile/services/lan_backup_discovery_service.dart';
import 'package:packing_proof_mobile/services/lan_backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('历史页标题显示当前录像设备名称', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(
            deviceId: 'android-1234567890a1b2c3',
            deviceName: '设备 A1B2C3',
          ),
          orderReceiverSnapshot: const OrderInfoReceiverSnapshot(
            ipAddress: '192.168.1.25',
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.text('设备 A1B2C3'), findsOneWidget);
    final Text ip = tester.widget<Text>(
      find.byKey(const Key('recordings-history-ip')),
    );
    expect(ip.data, ' · 192.168.1.25');
    expect(ip.style?.fontSize, 12);
    expect(ip.style?.fontWeight, FontWeight.w400);
    expect(find.text('订单历史'), findsNothing);
  });

  test('历史页标题在局域网地址不可用时只显示手机昵称', () {
    expect(recordingsHistoryTitle('手机1', ''), '手机1');
    expect(
      recordingsHistoryTitle('  手机2  ', ' 192.168.1.26 '),
      '手机2 · 192.168.1.26',
    );
  });

  testWidgets('自动备份到相册开关仅在支持时显示并说明额外占用存储', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    bool? requestedValue;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          galleryAutoBackupSupported: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onGalleryAutoBackupChanged: (bool enabled) async {
            requestedValue = enabled;
            return true;
          },
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await _openSettingsEntry(tester, 'recording-settings-open');
    final Finder setting = find.byKey(
      const Key('gallery-auto-backup-settings'),
    );
    expect(setting, findsOneWidget);
    expect(find.text('每段新录像完成后复制一份到系统相册，会额外占用一份存储空间'), findsOneWidget);

    final Switch toggle = tester.widget<Switch>(
      find.descendant(of: setting, matching: find.byType(Switch)),
    );
    toggle.onChanged?.call(true);
    await tester.pumpAndSettle();
    expect(requestedValue, isTrue);
  });

  testWidgets('待处理和失败水印录像显示状态且失败原片可播放', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 8, 21, 10);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            children: <Widget>[
              RecordingWatermarkStatusChip(
                status: WatermarkProcessingStatus.pending,
              ),
              RecordingWatermarkStatusChip(
                status: WatermarkProcessingStatus.failed,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const Key('recording-watermark-pending-chip')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('recording-watermark-failed-chip')),
      findsOneWidget,
    );
    expect(
      recordingWatermarkPlaybackBlockMessage(
        RecordingSession(
          id: 'processing',
          filePath: '/recordings/processing.mp4',
          startedAt: startedAt,
          endedAt: startedAt.add(const Duration(seconds: 5)),
          markers: const <BarcodeMarker>[],
          watermarkStatus: WatermarkProcessingStatus.processing,
        ),
        localAvailable: true,
      ),
      '水印处理中，完成后即可播放',
    );
    expect(
      recordingWatermarkPlaybackBlockMessage(
        RecordingSession(
          id: 'pending',
          filePath: '/recordings/pending.mp4',
          startedAt: startedAt,
          endedAt: startedAt.add(const Duration(seconds: 5)),
          markers: const <BarcodeMarker>[],
          watermarkStatus: WatermarkProcessingStatus.pending,
        ),
        localAvailable: true,
      ),
      '水印处理中，完成后即可播放',
    );
    expect(
      recordingWatermarkPlaybackBlockMessage(
        RecordingSession(
          id: 'failed',
          filePath: '/recordings/failed.mp4',
          startedAt: startedAt,
          endedAt: startedAt.add(const Duration(seconds: 5)),
          markers: const <BarcodeMarker>[],
          watermarkStatus: WatermarkProcessingStatus.failed,
        ),
        localAvailable: true,
      ),
      isNull,
    );
    expect(
      recordingWatermarkPlaybackBlockMessage(
        RecordingSession(
          id: 'completed',
          filePath: '/recordings/completed.mp4',
          startedAt: startedAt,
          endedAt: startedAt.add(const Duration(seconds: 5)),
          markers: const <BarcodeMarker>[],
        ),
        localAvailable: true,
      ),
      isNull,
    );
  });

  test('条码按宽度精确省略并保留末尾', () {
    const TextStyle style = TextStyle(fontSize: 16);
    expect(
      fitTrackingNumber('JT1234567890123456', 480, style),
      'JT1234567890123456',
    );
    expect(fitTrackingNumber('JT1234567890123456', 160, style), 'JT123…3456');
    expect(fitTrackingNumber('JT1234567890123456', 64, style), '3456');
    expect(
      fitTrackingNumber(RecordingSession.unrecognizedLabel, 100, style),
      RecordingSession.unrecognizedLabel,
    );
  });

  test('未知连接错误不会向用户暴露状态码或异常类型', () {
    final String message = friendlyBackupConnectionError(
      const HttpException('电脑连接失败（426）'),
    );
    expect(message, '暂时无法连接保存主机，请稍后再试');
    expect(message, isNot(contains('426')));
    expect(message, isNot(contains('Exception')));
  });

  testWidgets('历史录像用颜色条和语义区分发货退货', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 7, 31, 10);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            RecordingSession(
              id: 'return-session',
              filePath: 'return.mp4',
              startedAt: startedAt,
              endedAt: startedAt.add(const Duration(seconds: 8)),
              markers: const <BarcodeMarker>[],
              operationMode: RecordingOperationMode.returnGoods,
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(
      find.byKey(const Key('recording-operation-mode-strip')),
      findsOneWidget,
    );
    final Positioned stripPosition = tester.widget<Positioned>(
      find.byKey(const Key('recording-operation-mode-strip')),
    );
    expect(stripPosition.left, 0);
    expect(stripPosition.right, isNull);
    final Semantics semantics = tester.widget<Semantics>(
      find.descendant(
        of: find.byKey(const Key('recording-operation-mode-strip')),
        matching: find.byType(Semantics),
      ),
    );
    expect(semantics.properties.label, '退货录像');
    final DecoratedBox strip = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byKey(const Key('recording-operation-mode-strip')),
        matching: find.byType(DecoratedBox),
      ),
    );
    final BoxDecoration stripDecoration = strip.decoration as BoxDecoration;
    expect(stripDecoration.color, const Color(0xFFFF9800));
    expect(
      stripDecoration.borderRadius,
      const BorderRadius.horizontal(right: Radius.circular(4)),
    );
  });

  testWidgets('设置卡片按工作和语音关系排列', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    final double scanEntryY = tester
        .getTopLeft(find.byKey(const Key('scan-settings-open')))
        .dy;
    final double cleanupEntryY = tester
        .getTopLeft(find.byKey(const Key('cleanup-settings-open')))
        .dy;
    final double recordingEntryY = tester
        .getTopLeft(find.byKey(const Key('recording-settings-open')))
        .dy;
    final double orderEntryY = tester
        .getTopLeft(find.byKey(const Key('order-receiver-open')))
        .dy;

    // 一级只剩入口卡片：扫码设置 → 提示音 → 录像清理 → 录像设置 → 订单接收。
    expect(scanEntryY, lessThan(cleanupEntryY));
    expect(cleanupEntryY, lessThan(recordingEntryY));
    expect(recordingEntryY, lessThan(orderEntryY));
    expect(find.byKey(const Key('speech-prompt-settings')), findsNothing);
    expect(find.byKey(const Key('max-volume-settings')), findsNothing);
    expect(find.textContaining('不会自动删除未备份录像'), findsNothing);
    expect(find.byKey(const Key('retention-info-button')), findsNothing);
    expect(find.text('超过保留时间且仍未完成电脑备份的录像将从本机永久删除'), findsNothing);

    // 保留时间与清理说明都在二级页里；说明单独成卡并带标题。
    await _openSettingsEntry(tester, 'cleanup-settings-open');
    expect(find.text('发货录像清理'), findsOneWidget);
    expect(find.text('退货录像清理'), findsOneWidget);
    expect(find.byKey(const Key('cleanup-notes-card')), findsOneWidget);
    expect(find.text('清理说明'), findsOneWidget);
    // 发货与退货保留时间不同，说明按当前选择分别给出发货与退货提示。
    expect(find.textContaining('1. 发货录像：未备份满 30 天后从本机删除'), findsOneWidget);
    expect(
      find.textContaining('2. 发货录像：电脑校验完成后满 7 天删除，删除前会向电脑确认'),
      findsOneWidget,
    );
    expect(find.textContaining('3. 退货录像：未备份满 3 天后从本机删除'), findsOneWidget);
    expect(find.textContaining('5. 空间不足时按最老的优先删除'), findsOneWidget);
    expect(find.textContaining('6. 正在上传的录像不会清理'), findsOneWidget);
    // 发货与退货之间有一条分割线。
    expect(
      find.descendant(
        of: find.byKey(const Key('cleanup-settings-detail-card')),
        matching: find.byType(Divider),
      ),
      findsNWidgets(2),
    );

    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openSettingsEntry(tester, 'scan-settings-open');
    expect(find.text('扫码设置'), findsWidgets);
    expect(find.byKey(const Key('work-mode-settings')), findsOneWidget);
    expect(find.byKey(const Key('speech-prompt-settings')), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openSettingsEntry(tester, 'sound-settings-open');
    expect(find.byKey(const Key('work-mode-settings')), findsNothing);
    expect(find.byKey(const Key('speech-prompt-settings')), findsOneWidget);
    expect(find.byKey(const Key('max-volume-settings')), findsOneWidget);
  });

  testWidgets('清理说明随保留时间与清理策略变化', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await _openSettingsEntry(tester, 'cleanup-settings-open');

    expect(find.textContaining('未备份满 30 天后从本机删除'), findsOneWidget);
    expect(find.textContaining('5. 空间不足时按最老的优先删除'), findsOneWidget);
    expect(find.textContaining('删掉的未备份录像无法恢复'), findsOneWidget);

    await tester.tap(find.byKey(const Key('unbacked-retention-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('不清除').last);
    await tester.pumpAndSettle();

    expect(find.textContaining('发货录像：未备份的不会自动清理'), findsOneWidget);

    await tester.tap(find.text('优先保留录像'));
    await tester.pumpAndSettle();

    expect(find.textContaining('5. 空间不足时只清理电脑确认过的备份'), findsOneWidget);
  });

  testWidgets('设置页保留标题栏', (WidgetTester tester) async {
    Future<void> pump({required bool embedded}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            mode: RecordingsScreenMode.settings,
            embedded: embedded,
            sessions: const [],
            workMode: WorkMode.continuousScan,
            speechEnabled: true,
            maxVolumeEnabled: true,
            onWorkModeChanged: (_) async {},
            onSpeechEnabledChanged: (_) async {},
            onMaxVolumeEnabledChanged: (_) async {},
            onSpeechPreview: () async {},
            onSessionUpdated: (_) async {},
            onDeleteSessions: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pump(embedded: true);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.byKey(const Key('scan-settings-card')), findsOneWidget);

    await pump(embedded: false);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
  });

  testWidgets('选择快递可保存', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Set<String>? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onCourierRulesChanged: (value) async {
            changed = value.ids;
          },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    final Finder scanCard = find.byKey(const Key('scan-settings-card'));
    // 工作模式与条码长度都收进「扫码设置」二级页，一级只留入口。
    expect(
      find.descendant(
        of: scanCard,
        matching: find.byKey(const Key('minimum-barcode-length-settings')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: scanCard,
        matching: find.byKey(const Key('work-mode-settings')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: scanCard,
        matching: find.byKey(const Key('scan-settings-open')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: scanCard,
        matching: find.byKey(const Key('video-codec-settings')),
      ),
      findsNothing,
    );
    expect(find.byKey(const Key('minimum-barcode-length-card')), findsNothing);
    await _openSettingsEntry(tester, 'scan-settings-open');
    expect(find.byKey(const Key('work-mode-settings')), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('选择快递')).dx,
      tester.getTopLeft(find.text('识别二维码')).dx,
    );
    await tester.tap(find.text('后置打单'));
    await tester.pumpAndSettle();
    expect(find.text('扫面单保存'), findsOneWidget);
    final titles = ['选择快递', 'SKU 黑名单', '识别商品条码', '识别二维码'];
    double previous = 0;
    for (final title in titles) {
      final label = find.text(title);
      final position = tester.getTopLeft(label);
      expect(position.dy, greaterThan(previous));
      previous = position.dy;
      expect(position.dx, tester.getTopLeft(find.text('选择快递')).dx);
      expect(tester.widget<Text>(label).style?.fontWeight, FontWeight.w800);
    }
    await tester.tap(find.text('SKU 黑名单'));
    await tester.pumpAndSettle();
    expect(find.text('https://'), findsOneWidget);
    await tester.tap(find.text('添加规则'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('后缀'));
    await tester.enterText(find.byType(TextFormField), '-IGNORE');
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('-IGNORE'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('已设置 4 条规则'), findsOneWidget);
    await tester.tap(find.text('选择快递'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('顺丰速运'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(changed, isNotNull);
  });

  testWidgets('订单接收重试按钮仅在未启动时显示', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Widget build({required bool running}) => MaterialApp(
      home: RecordingsScreen(
        mode: RecordingsScreenMode.settings,
        sessions: const [],
        workMode: WorkMode.continuousScan,
        speechEnabled: true,
        maxVolumeEnabled: true,
        orderReceiverSnapshot: OrderInfoReceiverSnapshot(
          running: running,
          url: running ? 'http://192.168.1.10:5280' : '',
        ),
        onRetryOrderReceiver: () async {},
        onWorkModeChanged: (_) async {},
        onSpeechEnabledChanged: (_) async {},
        onMaxVolumeEnabledChanged: (_) async {},
        onSpeechPreview: () async {},
        onSessionUpdated: (_) async {},
        onDeleteSessions: (_) async {},
      ),
    );

    await tester.pumpWidget(build(running: false));
    await _openSettingsEntry(tester, 'order-receiver-open');
    expect(find.text('重试'), findsOneWidget);

    await tester.pumpWidget(build(running: true));
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('设置按录像、语音、接收分组为独立卡片', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    final Finder scanCard = find.byKey(const Key('scan-settings-card'));
    final Finder cleanupCard = find.byKey(const Key('cleanup-settings-card'));
    final Finder recordingCard = find.byKey(
      const Key('recording-settings-card'),
    );
    expect(scanCard, findsOneWidget);
    expect(cleanupCard, findsOneWidget);
    expect(recordingCard, findsOneWidget);
    // 语音与音量在「提示音」二级页，一级不再有语音卡片。
    expect(find.byKey(const Key('voice-settings-card')), findsNothing);

    expect(
      find.descendant(
        of: scanCard,
        matching: find.byKey(const Key('scan-settings-open')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: scanCard, matching: find.text('录像清理')),
      findsNothing,
    );
    // 一级菜单只留入口卡片；二级页才放具体设置。
    expect(
      find.descendant(
        of: cleanupCard,
        matching: find.byKey(const Key('cleanup-settings-open')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: cleanupCard, matching: find.text('发货录像清理')),
      findsNothing,
    );
    expect(
      find.descendant(of: cleanupCard, matching: find.text('退货录像清理')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: cleanupCard,
        matching: find.byKey(const Key('storage-pressure-settings')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: cleanupCard,
        matching: find.byKey(const Key('cleanup-notes')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: recordingCard,
        matching: find.byKey(const Key('storage-pressure-settings')),
      ),
      findsNothing,
    );
    // 录像设置收进二级页，卡片里只留入口。
    expect(
      find.descendant(
        of: recordingCard,
        matching: find.byKey(const Key('recording-settings-open')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: recordingCard,
        matching: find.byKey(const Key('video-codec-settings')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: recordingCard,
        matching: find.byKey(const Key('recording-spec-settings')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: recordingCard,
        matching: find.byKey(const Key('record-audio-settings')),
      ),
      findsNothing,
    );

    // 进入二级页后五项设置齐全。
    await tester.tap(find.byKey(const Key('recording-settings-open')));
    await tester.pumpAndSettle();
    expect(find.text('录像设置'), findsOneWidget);
    expect(find.byKey(const Key('video-codec-settings')), findsOneWidget);
    expect(find.byKey(const Key('recording-spec-settings')), findsOneWidget);
    expect(find.byKey(const Key('record-audio-settings')), findsOneWidget);
    expect(find.byKey(const Key('watermark-settings')), findsOneWidget);
    expect(find.byKey(const Key('gallery-auto-backup-settings')), findsNothing);
    expect(
      find.byKey(const Key('recording-orientation-settings')),
      findsOneWidget,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();

    // 清理二级页含保留时间、清理策略入口与独立的清理说明卡片。
    await tester.tap(find.byKey(const Key('cleanup-settings-open')));
    await tester.pumpAndSettle();
    expect(find.text('发货录像清理'), findsOneWidget);
    expect(find.text('退货录像清理'), findsOneWidget);
    expect(find.byKey(const Key('cleanup-notes-card')), findsOneWidget);
    expect(find.text('清理说明'), findsOneWidget);
    // 清理策略就在这一层，不再有第三层入口。
    expect(find.byKey(const Key('storage-pressure-settings')), findsOneWidget);
    expect(find.text('录像清理策略'), findsOneWidget);
    expect(find.byKey(const Key('cleanup-policy-entry')), findsNothing);

    // 回到一级设置页，后面的卡片断言才在树里。
    await tester.pageBack();
    await tester.pumpAndSettle();

    // 扫码卡片只留入口；语音提示与最大音量同卡。
    expect(
      find.descendant(
        of: scanCard,
        matching: find.byKey(const Key('scan-settings-open')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: scanCard,
        matching: find.byKey(const Key('work-mode-settings')),
      ),
      findsNothing,
    );
    expect(find.byKey(const Key('speech-prompt-settings')), findsNothing);
    expect(find.byKey(const Key('max-volume-settings')), findsNothing);

    // 订单接收与播报收进二级页，一级只留入口。
    final Finder orderReceiverCard = find.byKey(
      const Key('order-receiver-settings'),
    );
    expect(orderReceiverCard, findsOneWidget);
    expect(
      find.descendant(
        of: orderReceiverCard,
        matching: find.byKey(const Key('order-receiver-open')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: orderReceiverCard,
        matching: find.byKey(const Key('order-speech-settings')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: recordingCard,
        matching: find.byKey(const Key('order-receiver-settings')),
      ),
      findsNothing,
    );
    expect(find.byKey(const Key('about-settings-open')), findsOneWidget);
    expect(
      find.descendant(
        of: recordingCard,
        matching: find.byKey(const Key('about-settings-open')),
      ),
      findsNothing,
    );

    // 进入订单接收二级页后，订单播报与接收地址都在里面。
    await tester.tap(find.byKey(const Key('order-receiver-open')));
    await tester.pumpAndSettle();
    expect(find.text('订单接收'), findsWidgets);
    expect(find.byKey(const Key('order-speech-settings')), findsOneWidget);
    expect(find.byKey(const Key('order-receiver-address')), findsOneWidget);
  });

  testWidgets('录像方向胶囊按横左竖屏横右排列', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('recording-settings-open')));
    await tester.pumpAndSettle();

    final SegmentedButton<RecordingOrientation> button = tester.widget(
      find.byType(SegmentedButton<RecordingOrientation>),
    );
    expect(
      button.segments.map((segment) => segment.value),
      <RecordingOrientation>[
        RecordingOrientation.landscapeRight,
        RecordingOrientation.portrait,
        RecordingOrientation.landscapeLeft,
      ],
    );
    expect(
      button.segments.map((segment) => (segment.label as Text).data),
      <String>['横左', '竖屏', '横右'],
    );
  });

  testWidgets('录像页面可切换工作模式', (WidgetTester tester) async {
    WorkMode selected = WorkMode.continuousScan;
    int? postRoll;
    String? stopBarcode;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: selected,
          onCourierRulesChanged: (_) async {},
          capabilities: const PlatformCapabilities(<PlatformCapability>{
            PlatformCapability.screenDimming,
          }),
          onAutoDimChanged: (_) {},
          stopBarcodeScanner: (context) => Scaffold(
            appBar: AppBar(),
            body: TextButton(
              onPressed: () => Navigator.pop(context, 'SF1234567890123'),
              child: const Text('模拟扫码'),
            ),
          ),
          onStopBarcodeChanged: (code) async {
            stopBarcode = code;
          },
          onPostRollChanged: (seconds) async {
            postRoll = seconds;
          },
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (WorkMode mode) async {
            selected = mode;
          },
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    // 工作模式在「扫码设置」二级页里。
    await _openSettingsEntry(tester, 'scan-settings-open');
    expect(find.byKey(const Key('work-mode-settings')), findsOneWidget);
    expect(find.text('连续扫码'), findsOneWidget);
    expect(find.text('同码停录'), findsOneWidget);

    final stop = find.byKey(const Key('stop-barcode'));
    expect(find.text('扫下一单'), findsOneWidget);
    await tester.tap(find.text('同码停录'));
    await tester.pumpAndSettle();
    expect(selected, WorkMode.sameCodeStop);
    expect(find.text('再扫同一单'), findsOneWidget);
    await tester.scrollUntilVisible(
      stop,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(stop);
    await tester.pumpAndSettle();
    final input = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextFormField),
    );
    await tester.enterText(input, 'A1');
    await tester.tap(find.byTooltip('扫码录入'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.text('A1'), findsOneWidget);
    await tester.tap(find.byTooltip('扫码录入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模拟扫码'));
    await tester.pumpAndSettle();
    expect(find.text('SF1234567890123'), findsOneWidget);
    expect(stopBarcode, isNull);
    await tester.enterText(input, '  A1 ');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(stopBarcode, 'A1');
    expect(find.text('A1'), findsOneWidget);
    await tester.tap(stop);
    await tester.pumpAndSettle();
    final cancel = find.byKey(const Key('confirm-dialog-cancel'));
    final save = find.byKey(const Key('confirm-dialog-confirm'));
    expect(tester.getSize(cancel), tester.getSize(save));
    expect(tester.getTopLeft(cancel).dy, tester.getTopLeft(save).dy);
    await tester.tap(find.byTooltip('清除'));
    await tester.pumpAndSettle();
    expect(stopBarcode, 'A1');
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(find.text('A1'), findsOneWidget);
    await tester.tap(stop);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('清除'));
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(stopBarcode, '');
    final dropdown = find.byKey(const Key('post-roll-seconds'));
    final card = find.byKey(const Key('scan-stop-settings'));
    expect(find.byKey(const Key('auto-dim-screen')), findsNothing);
    expect(
      tester.getTopLeft(card).dy,
      greaterThan(tester.getTopLeft(find.text('识别二维码')).dy),
    );
    expect(find.descendant(of: card, matching: stop), findsOneWidget);
    expect(find.descendant(of: card, matching: dropdown), findsOneWidget);
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('停录收尾')).dx,
      tester.getTopLeft(find.text('停止条码')).dx,
    );
    final menu = tester.widget<DropdownButton<int>>(dropdown);
    expect(menu.value, 1);
    expect(menu.items!.map((item) => item.value), [0, 1, 2, 3]);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭').last);
    await tester.pumpAndSettle();
    expect(postRoll, 0);
    expect(tester.widget<DropdownButton<int>>(dropdown).value, 0);
    expect(
      find.descendant(of: dropdown, matching: find.text('关闭')),
      findsOneWidget,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openSettingsEntry(tester, 'recording-settings-open');
    await tester.scrollUntilVisible(
      find.byKey(const Key('auto-dim-screen')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(stop, findsNothing);
    expect(dropdown, findsNothing);
  });

  testWidgets('清理策略使用胶囊选择并显示对应说明', (WidgetTester tester) async {
    StoragePressurePolicy selected = StoragePressurePolicy.preserveRecording;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
          onBackupRetentionChanged:
              ({
                required UnbackedRetentionPolicy unbacked,
                required BackedRetentionPolicy backed,
                required UnbackedRetentionPolicy returnUnbacked,
                required BackedRetentionPolicy returnBacked,
                required StoragePressurePolicy storagePressurePolicy,
              }) async {
                selected = storagePressurePolicy;
              },
        ),
      ),
    );

    await _openSettingsEntry(tester, 'cleanup-settings-open');

    final SegmentedButton<StoragePressurePolicy> button = tester.widget(
      find.byType(SegmentedButton<StoragePressurePolicy>),
    );
    expect(
      button.segments.map((segment) => (segment.label as Text).data),
      <String>['优先保留录像', '优先继续录制'],
    );
    expect(button.selected, <StoragePressurePolicy>{
      StoragePressurePolicy.preserveRecording,
    });
    expect(find.text('录像清理策略'), findsWidgets);
    expect(find.byKey(const Key('storage-pressure-settings')), findsOneWidget);
    final Text warning = tester.widget<Text>(find.text('电脑可有可无，可能删除未备份录像'));
    expect(
      warning.style?.color,
      Theme.of(tester.element(find.text('录像清理策略').first)).colorScheme.error,
    );

    await tester.tap(find.text('优先保留录像'));
    await tester.pump();

    expect(selected, StoragePressurePolicy.preserveFootage);
    expect(find.text('只清理电脑确认过的备份，腾不出空间就停止录制'), findsOneWidget);
  });

  testWidgets('空间不足引导横幅的「去设置」会自动打开录像清理页', (WidgetTester tester) async {
    bool cleanupOpened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          autoOpenCleanup: true,
          onCleanupOpened: () => cleanupOpened = true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(cleanupOpened, isTrue);
    expect(find.text('录像清理策略'), findsOneWidget);
  });

  testWidgets('语音设置可关闭并在开启时试听', (WidgetTester tester) async {
    bool enabled = true;
    int previewCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: enabled,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (bool value) async {
            enabled = value;
          },
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {
            previewCount++;
          },
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    // 语音提示在「提示音」二级页里。
    await _openSettingsEntry(tester, 'sound-settings-open');
    expect(find.byKey(const Key('speech-prompt-settings')), findsOneWidget);
    expect(find.text('离线自动使用系统语音'), findsOneWidget);
    await tester.tap(find.text('试听'));
    await tester.pump();
    expect(previewCount, 1);

    await tester.tap(find.byKey(const Key('speech-enabled-switch')));
    await tester.pump();
    expect(enabled, isFalse);
    expect(
      tester
          .widget<TextButton>(find.byKey(const Key('speech-preview-button')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('最大音量默认开启且可关闭', (WidgetTester tester) async {
    bool enabled = true;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: enabled,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (bool value) async {
            enabled = value;
          },
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await _openSettingsEntry(tester, 'sound-settings-open');
    expect(find.text('最大音量'), findsOneWidget);
    expect(find.text('工作时自动提高媒体音量'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const Key('max-volume-enabled-switch')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('max-volume-enabled-switch')));
    await tester.pump();
    expect(enabled, isFalse);
  });

  testWidgets('平台不支持音量提升时隐藏最大音量设置', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          capabilities: const PlatformCapabilities(<PlatformCapability>{
            PlatformCapability.alertAudioSession,
          }),
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await _openSettingsEntry(tester, 'sound-settings-open');
    await tester.pump();
    expect(find.byKey(const Key('max-volume-settings')), findsNothing);
  });

  testWidgets('能力矩阵同步控制工作模式、订单和电脑备份入口', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    RecordingsScreen settings(PlatformCapabilities capabilities) =>
        RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          capabilities: capabilities,
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          cameraCapability: CameraCapabilitySettings(
            shippingPreference: CameraCapabilityPreference.full,
            returnPreference: CameraCapabilityPreference.full,
            onPreferenceChanged: (_, _) async {},
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        );

    await tester.pumpWidget(
      MaterialApp(
        home: settings(const PlatformCapabilities(<PlatformCapability>{})),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('order-receiver-settings')), findsNothing);
    await _openSettingsEntry(tester, 'scan-settings-open');
    expect(find.byKey(const Key('camera-work-mode-settings')), findsNothing);

    // 换能力矩阵前先卸载整棵树，避免上一次压栈的二级页留在 Navigator 里
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      MaterialApp(
        home: settings(
          const PlatformCapabilities(<PlatformCapability>{
            PlatformCapability.continuousCameraRecording,
          }),
        ),
      ),
    );
    await tester.pump();
    await _openSettingsEntry(tester, 'scan-settings-open');
    expect(find.byKey(const Key('camera-work-mode-settings')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      MaterialApp(
        home: settings(
          const PlatformCapabilities(<PlatformCapability>{
            PlatformCapability.continuousCameraRecording,
            PlatformCapability.cameraCapabilityNegotiation,
            PlatformCapability.orderInfoReceiver,
          }),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('order-receiver-settings')), findsOneWidget);
    await _openSettingsEntry(tester, 'scan-settings-open');
    expect(find.byKey(const Key('camera-work-mode-settings')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    final _FakeBackupHostDiscovery unsupportedDiscovery =
        _FakeBackupHostDiscovery();
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          capabilities: const PlatformCapabilities(<PlatformCapability>{}),
          backupHostDiscovery: unsupportedDiscovery,
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('computer-backup-settings')), findsNothing);
    expect(unsupportedDiscovery.searchCount, 0);

    await tester.pumpWidget(const SizedBox.shrink());
    final _FakeBackupHostDiscovery supportedDiscovery =
        _FakeBackupHostDiscovery(hosts: const <LanBackupDiscoveredHost>[]);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          capabilities: const PlatformCapabilities(<PlatformCapability>{
            PlatformCapability.lanBackup,
          }),
          backupHostDiscovery: supportedDiscovery,
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('computer-backup-settings')), findsOneWidget);
    expect(supportedDiscovery.searchCount, 1);
  });

  testWidgets('扫码设置里的工作模式可手动选择并回调', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    (RecordingOperationMode, CameraCapabilityPreference)? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          capabilities: const PlatformCapabilities(<PlatformCapability>{
            PlatformCapability.continuousCameraRecording,
            PlatformCapability.cameraCapabilityNegotiation,
          }),
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          cameraCapability: CameraCapabilitySettings(
            shippingPreference: CameraCapabilityPreference.full,
            returnPreference: CameraCapabilityPreference.full,
            onPreferenceChanged:
                (
                  RecordingOperationMode mode,
                  CameraCapabilityPreference value,
                ) async {
                  selected = (mode, value);
                },
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('scan-settings-card')), findsOneWidget);
    await _openSettingsEntry(tester, 'scan-settings-open');
    expect(find.byKey(const Key('camera-work-mode-settings')), findsOneWidget);
    // 工作模式卡片放最上面，扫码卡片在它下面
    expect(find.byKey(const Key('camera-work-mode-card')), findsOneWidget);
    expect(find.byKey(const Key('scan-settings-card-body')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('camera-work-mode-card'))).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const Key('scan-settings-card-body'))).dy,
      ),
    );
    expect(find.text('扫码模式'), findsOneWidget);
    expect(find.text('摄像头工作模式'), findsNothing);

    final Finder dropdown = find.byKey(
      const Key('shipping-camera-work-mode-dropdown'),
    );
    expect(dropdown, findsOneWidget);
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(CameraCapabilityPreference.alternating.label).last,
    );
    await tester.pumpAndSettle();

    expect(selected, (
      RecordingOperationMode.shipping,
      CameraCapabilityPreference.alternating,
    ));
    // 选完立即在页面上体现，不需要退出重进
    expect(
      find.byKey(const Key('shipping-camera-work-mode-description')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const Key('shipping-camera-work-mode-description')),
          )
          .data,
      CameraCapabilityPreference.alternating.description,
    );
    expect(
      find.descendant(
        of: dropdown,
        matching: find.text(CameraCapabilityPreference.alternating.label),
      ),
      findsOneWidget,
    );
  });

  testWidgets('发货和退货工作模式使用独立下拉框并分别回调', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final List<(RecordingOperationMode, CameraCapabilityPreference)> selected =
        <(RecordingOperationMode, CameraCapabilityPreference)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          capabilities: const PlatformCapabilities(<PlatformCapability>{
            PlatformCapability.continuousCameraRecording,
            PlatformCapability.cameraCapabilityNegotiation,
          }),
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          cameraCapability: CameraCapabilitySettings(
            shippingPreference: CameraCapabilityPreference.encoderAnalysis,
            returnPreference: CameraCapabilityPreference.alternating,
            onPreferenceChanged:
                (
                  RecordingOperationMode mode,
                  CameraCapabilityPreference value,
                ) async {
                  selected.add((mode, value));
                },
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await _openSettingsEntry(tester, 'scan-settings-open');

    final Finder shippingDropdown = find.byKey(
      const Key('shipping-camera-work-mode-dropdown'),
    );
    final Finder returnDropdown = find.byKey(
      const Key('return-camera-work-mode-dropdown'),
    );
    final Finder shippingDescription = find.byKey(
      const Key('shipping-camera-work-mode-description'),
    );
    final Finder returnDescription = find.byKey(
      const Key('return-camera-work-mode-description'),
    );
    expect(find.text('摄像头工作模式'), findsNothing);
    expect(find.text('发货工作模式'), findsOneWidget);
    expect(find.text('退货工作模式'), findsOneWidget);
    expect(shippingDropdown, findsOneWidget);
    expect(returnDropdown, findsOneWidget);
    final Rect shippingLabelRect = tester.getRect(find.text('发货工作模式'));
    final Rect returnLabelRect = tester.getRect(find.text('退货工作模式'));
    final Rect shippingDropdownRect = tester.getRect(shippingDropdown);
    final Rect returnDropdownRect = tester.getRect(returnDropdown);
    expect(
      find.descendant(
        of: find
            .ancestor(of: shippingDropdown, matching: find.byType(Row))
            .first,
        matching: find.text('发货工作模式'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find
            .ancestor(of: returnDropdown, matching: find.byType(Row))
            .first,
        matching: find.text('退货工作模式'),
      ),
      findsOneWidget,
    );
    expect(shippingLabelRect.right, lessThan(shippingDropdownRect.left));
    expect(returnLabelRect.right, lessThan(returnDropdownRect.left));
    expect(
      tester.widget<Text>(shippingDescription).data,
      CameraCapabilityPreference.encoderAnalysis.description,
    );
    expect(
      tester.widget<Text>(returnDescription).data,
      CameraCapabilityPreference.alternating.description,
    );

    await tester.ensureVisible(shippingDropdown);
    await tester.tap(shippingDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(CameraCapabilityPreference.full.label).last);
    await tester.pumpAndSettle();

    await tester.ensureVisible(returnDropdown);
    await tester.tap(returnDropdown);
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(CameraCapabilityPreference.encoderAnalysis.label).last,
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: shippingDropdown,
        matching: find.text(CameraCapabilityPreference.full.label),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: returnDropdown,
        matching: find.text(CameraCapabilityPreference.encoderAnalysis.label),
      ),
      findsOneWidget,
    );
    expect(selected, <(RecordingOperationMode, CameraCapabilityPreference)>[
      (RecordingOperationMode.shipping, CameraCapabilityPreference.full),
      (
        RecordingOperationMode.returnGoods,
        CameraCapabilityPreference.encoderAnalysis,
      ),
    ]);
  });

  testWidgets('扫二维码与扫码提示音开关默认关闭并可切换', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    bool? qrChanged;
    bool? beepChanged;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          capabilities: const PlatformCapabilities(<PlatformCapability>{}),
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          scanQrCodes: false,
          scanBeepEnabled: false,
          onScanQrCodesChanged: (bool value) async => qrChanged = value,
          onScanBeepEnabledChanged: (bool value) async => beepChanged = value,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await _openSettingsEntry(tester, 'scan-settings-open');

    final Finder qrSwitch = find.byKey(const Key('scan-qr-codes-switch'));
    final Finder beepSwitch = find.byKey(const Key('scan-beep-switch'));
    expect(qrSwitch, findsOneWidget);
    expect(beepSwitch, findsNothing);

    Switch switchOf(Finder row) => tester.widget<Switch>(
      find.descendant(of: row, matching: find.byType(Switch)),
    );
    expect(switchOf(qrSwitch).value, isFalse);

    await tester.ensureVisible(qrSwitch);
    await tester.tap(
      find.descendant(of: qrSwitch, matching: find.byType(Switch)),
    );
    await tester.pump();
    expect(qrChanged, isTrue);
    expect(switchOf(qrSwitch).value, isTrue);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openSettingsEntry(tester, 'sound-settings-open');
    expect(switchOf(beepSwitch).value, isFalse);
    await tester.ensureVisible(beepSwitch);
    await tester.tap(
      find.descendant(of: beepSwitch, matching: find.byType(Switch)),
    );
    await tester.pump();
    expect(beepChanged, isTrue);
  });

  testWidgets('录制声音默认开启且可关闭', (WidgetTester tester) async {
    bool enabled = true;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          recordAudioEnabled: enabled,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onRecordAudioEnabledChanged: (bool value) async {
            enabled = value;
          },
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await _openSettingsEntry(tester, 'recording-settings-open');
    expect(find.text('录制声音'), findsOneWidget);
    expect(find.text('关闭后录像不带声音'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const Key('record-audio-enabled-switch')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('record-audio-enabled-switch')));
    await tester.pump();
    expect(enabled, isFalse);
  });

  testWidgets('添加水印默认开启且可关闭', (WidgetTester tester) async {
    bool enabled = true;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          watermarkEnabled: enabled,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onWatermarkEnabledChanged: (bool value) async {
            enabled = value;
          },
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await _openSettingsEntry(tester, 'recording-settings-open');
    expect(find.text('添加水印'), findsOneWidget);
    expect(find.text('关闭后录像不带时间和单号水印'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const Key('watermark-enabled-switch')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('watermark-enabled-switch')));
    await tester.pump();
    expect(enabled, isFalse);
  });

  testWidgets('切换录像编码会回调并提示已生效', (WidgetTester tester) async {
    RecordingVideoCodec? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          preferredVideoCodec: RecordingVideoCodec.hevc,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onPreferredVideoCodecChanged: (RecordingVideoCodec codec) async {
            changed = codec;
          },
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await _openSettingsEntry(tester, 'recording-settings-open');
    await tester.tap(find.text('H.264 兼容优先'));
    await tester.pumpAndSettle();

    expect(changed, RecordingVideoCodec.h264);
    expect(find.text('录像编码已切换，新录像将使用所选编码'), findsOneWidget);
  });

  testWidgets('切换录像规格会回调并提示已生效', (WidgetTester tester) async {
    RecordingSpecPreset? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onRecordingSpecChanged: (RecordingSpecPreset spec) async {
            changed = spec;
          },
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await _openSettingsEntry(tester, 'recording-settings-open');
    expect(find.text('4K'), findsNothing);
    expect(find.text('1920 × 1080 · 30 帧 · 日常推荐'), findsOneWidget);
    await tester.tap(find.text('720p'));
    await tester.pumpAndSettle();

    expect(changed, RecordingSpecPreset.smooth720p30);
    expect(find.text('1280 × 720 · 30 帧 · 更省空间、更流畅'), findsOneWidget);
    expect(find.text('录像规格已切换，新录像将使用所选规格'), findsOneWidget);
  });

  testWidgets('当前镜头支持时显示并可选择 4K', (WidgetTester tester) async {
    RecordingSpecPreset? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          availableRecordingSpecs: RecordingSpecPreset.values,
          showUhd4kOption: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onRecordingSpecChanged: (RecordingSpecPreset spec) async {
            changed = spec;
          },
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await _openSettingsEntry(tester, 'recording-settings-open');
    await tester.tap(find.text('4K'));
    await tester.pumpAndSettle();

    expect(changed, RecordingSpecPreset.uhd4k30);
    expect(find.text('3840 × 2160 · 最高 30 帧 · 设备自动适配'), findsOneWidget);
  });

  testWidgets('当前镜头不支持 4K 时保持三个按钮并拦截切换', (WidgetTester tester) async {
    RecordingSpecPreset? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          showUhd4kOption: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onRecordingSpecChanged: (RecordingSpecPreset spec) async {
            changed = spec;
          },
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await _openSettingsEntry(tester, 'recording-settings-open');

    expect(find.text('4K'), findsOneWidget);
    expect(find.text('1080p'), findsOneWidget);
    expect(find.text('720p'), findsOneWidget);
    await tester.tap(find.text('4K'));
    await tester.pumpAndSettle();

    expect(changed, isNull);
    expect(find.text('1920 × 1080 · 30 帧 · 日常推荐'), findsOneWidget);
    expect(find.text('当前摄像头不支持录制 4K'), findsOneWidget);
  });

  testWidgets('电脑备份未连接时提供扫码入口', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          if (call.method == 'Clipboard.getData') {
            return <String, Object?>{'text': 'SF1234567890'};
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(58),
            ),
          ),
        ),
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(),
          historyScanner: (context) => Scaffold(
            appBar: AppBar(),
            body: TextButton(
              onPressed: () => Navigator.pop(context, 'YT123456789012'),
              child: const Text('模拟历史扫码'),
            ),
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.byKey(const Key('computer-backup-settings')), findsOneWidget);
    expect(find.text('电脑备份'), findsOneWidget);
    expect(find.text('扫码连接'), findsOneWidget);
    expect(find.text('重新搜索'), findsOneWidget);
    expect(find.text('全部完成'), findsOneWidget);
    expect(find.text(' · 连接后自动备份'), findsOneWidget);
    expect(find.text('未连接'), findsOneWidget);
    expect(find.byKey(const Key('computer-backup-state-text')), findsOneWidget);
    expect(find.byKey(const Key('computer-backup-state-pill')), findsNothing);
    expect(find.byIcon(Icons.cloud_upload_rounded), findsNothing);
    expect(find.text('总占用'), findsOneWidget);
    expect(find.text('0 MB'), findsOneWidget);
    expect(
      tester.getCenter(find.text('本机今日')).dx,
      lessThan(tester.getCenter(find.text('本地全部')).dx),
    );
    final Text totalSizeText = tester.widget<Text>(find.text('0 MB'));
    final List<InlineSpan> totalSizeParts =
        (totalSizeText.textSpan! as TextSpan).children!;
    expect(
      (totalSizeParts[1] as TextSpan).style!.fontSize,
      lessThan((totalSizeParts[0] as TextSpan).style!.fontSize!),
    );
    expect(tester.getSize(find.text('电脑备份')).height, lessThan(32));
    final Rect connectButtonRect = tester.getRect(
      find.byKey(const Key('connect-computer-button')),
    );
    final Rect backupCountRect = tester.getRect(find.text('全部完成'));
    expect(connectButtonRect.height, greaterThanOrEqualTo(48));
    expect(connectButtonRect.top, greaterThan(backupCountRect.bottom));
    final Rect backupCardRect = tester.getRect(
      find.byKey(const Key('computer-backup-settings')),
    );
    expect(connectButtonRect.left, greaterThan(backupCardRect.left + 16));
    expect(connectButtonRect.right, backupCardRect.right - 14);
    expect(
      tester.widget(find.byKey(const Key('connect-computer-button'))),
      isA<FilledButton>(),
    );
    expect(
      tester
          .widget(find.byKey(const Key('search-backup-host-button')))
          .runtimeType,
      tester
          .widget(find.byKey(const Key('connect-computer-button')))
          .runtimeType,
    );
    expect(
      tester.getSize(find.byKey(const Key('search-backup-host-button'))).height,
      connectButtonRect.height,
    );
    expect(find.byKey(const Key('scan-search-button')), findsOneWidget);
    expect(find.byKey(const Key('paste-search-button')), findsOneWidget);
    expect(find.byKey(const Key('recording-source-filter')), findsOneWidget);

    await tester.tap(find.byKey(const Key('scan-search-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模拟历史扫码'));
    await tester.pumpAndSettle();
    expect(find.text('YT123456789012'), findsOneWidget);

    await tester.tap(find.byKey(const Key('paste-search-button')));
    await tester.pump();
    expect(find.text('SF1234567890'), findsOneWidget);
    await tester.tap(find.byKey(const Key('scan-search-button')));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('SF1234567890'), findsOneWidget);
    await tester.tap(find.byKey(const Key('scan-search-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模拟历史扫码'));
    await tester.pumpAndSettle();
    expect(find.text('YT123456789012'), findsOneWidget);

    await tester.tap(find.byKey(const Key('recording-source-filter')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('本地'), findsOneWidget);
  });

  testWidgets('电脑备份未连接时同时提供搜索和扫码入口', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onConnectComputer: () {},
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('backup-host-search-progress')), findsNothing);
    expect(find.text('正在搜索'), findsNothing);
    expect(find.text('扫码连接'), findsOneWidget);
    expect(find.text('重新搜索'), findsOneWidget);
  });

  testWidgets('只找到一台主机时自动申请但仍显示电脑允许提示', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery();
    int connectCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupHostDiscovery: discovery,
          onConnectBackupHost: (host, confirmation) async {
            connectCount++;
            expect(host.nodeId, 'host-1');
            expect(confirmation, isNull);
          },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(discovery.searchCount, 1);
    expect(connectCount, 1);
    expect(find.textContaining('电脑上点击允许'), findsOneWidget);
  });

  testWidgets('找到多台主机时保留简洁列表并由用户选择连接', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery(
      hosts: const <LanBackupDiscoveredHost>[
        LanBackupDiscoveredHost(
          nodeId: 'host-1',
          name: '电脑1',
          address: '192.168.1.10:5280',
        ),
        LanBackupDiscoveredHost(
          nodeId: 'host-2',
          name: '电脑2',
          address: '192.168.1.20:5280',
        ),
      ],
    );
    String? selectedHost;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(preferredHostId: 'host-1'),
          backupHostDiscovery: discovery,
          onConnectBackupHost: (host, confirmation) async {
            selectedHost = host.nodeId;
          },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(selectedHost, isNull);
    expect(find.text('找到的电脑'), findsOneWidget);
    expect(find.text('电脑1'), findsOneWidget);
    expect(find.text('电脑2'), findsOneWidget);
    expect(find.text('连接'), findsNWidgets(2));

    await tester.tap(
      find.byKey(const ValueKey<String>('discovered-backup-host-host-2')),
    );
    await tester.pump();
    expect(selectedHost, 'host-2');
  });

  testWidgets('搜索进行中已发现的主机仍可点击连接', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery(
      hosts: const <LanBackupDiscoveredHost>[
        LanBackupDiscoveredHost(
          nodeId: 'host-1',
          name: '电脑1',
          address: '192.168.1.10:5280',
        ),
      ],
      searching: true,
    );
    String? selectedHost;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupHostDiscovery: discovery,
          onConnectBackupHost: (host, confirmation) async {
            selectedHost = host.nodeId;
          },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('电脑1'), findsOneWidget);
    expect(find.text('连接'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('discovered-backup-host-host-1')),
    );
    await tester.pump();
    expect(selectedHost, 'host-1');
  });

  testWidgets('主机掉线后状态显示离线且不再显示连接', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery(
      hosts: const <LanBackupDiscoveredHost>[
        LanBackupDiscoveredHost(
          nodeId: 'host-1',
          name: '电脑1',
          address: '192.168.1.10:5280',
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(
            connectionStatus: LanConnectionStatus.offline,
            message: '无法通过局域网连接电脑，请确认手机和电脑连接了同一个 Wi-Fi',
          ),
          backupHostDiscovery: discovery,
          onConnectBackupHost: (host, confirmation) async {},
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('离线'), findsNWidgets(2));
    expect(find.text('连接'), findsNothing);
    expect(find.text('重新搜索'), findsOneWidget);
    expect(find.text('再次申请'), findsNothing);
    expect(find.text('无法通过局域网连接电脑，请确认手机和电脑连接了同一个 Wi-Fi'), findsOneWidget);
    final InkWell button = tester.widget<InkWell>(
      find.byKey(const ValueKey<String>('discovered-backup-host-host-1')),
    );
    expect(button.onTap, isNull);
  });

  testWidgets('申请超时后主按钮回到重新搜索而非再次申请', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery();
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(
            connectionStatus: LanConnectionStatus.approvalUnavailable,
          ),
          backupHostDiscovery: discovery,
          onConnectBackupHost: (host, confirmation) async {},
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('重新搜索'), findsOneWidget);
    expect(find.text('再次申请'), findsNothing);
  });

  testWidgets('主机明确拒绝后主按钮保留再次申请', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery();
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(
            connectionStatus: LanConnectionStatus.approvalDenied,
          ),
          backupHostDiscovery: discovery,
          onConnectBackupHost: (host, confirmation) async {},
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('再次申请'), findsOneWidget);
  });

  testWidgets('缓存主机保持显示但未重新发现前不可连接', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery(
      hosts: const <LanBackupDiscoveredHost>[
        LanBackupDiscoveredHost(
          nodeId: 'host-cache',
          name: '电脑1',
          address: '192.168.1.10:5280',
          compatible: false,
          compatibilityMessage: '保存主机版本过低',
          reachable: false,
        ),
      ],
    );
    int connectCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupHostDiscovery: discovery,
          onConnectBackupHost: (host, confirmation) async => connectCount++,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(connectCount, 0);
    expect(find.text('电脑1'), findsOneWidget);
    expect(find.textContaining('上次找到'), findsOneWidget);
    expect(find.text('未在线'), findsOneWidget);
    expect(find.textContaining('电脑端需更新'), findsNothing);
    expect(find.text('需更新'), findsNothing);
    expect(find.text('暂不兼容'), findsNothing);
    final InkWell button = tester.widget<InkWell>(
      find.byKey(const ValueKey<String>('discovered-backup-host-host-cache')),
    );
    expect(button.onTap, isNull);
  });

  testWidgets('共享发现服务时隐藏的设置页不会重复申请', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery();
    int connectCount = 0;
    RecordingsScreen buildScreen({
      required RecordingsScreenMode mode,
      required bool active,
    }) => RecordingsScreen(
      mode: mode,
      active: active,
      sessions: const <RecordingSession>[],
      workMode: WorkMode.continuousScan,
      speechEnabled: true,
      maxVolumeEnabled: true,
      backupHostDiscovery: discovery,
      onConnectBackupHost: (host, confirmation) async => connectCount++,
      onWorkModeChanged: (_) async {},
      onSpeechEnabledChanged: (_) async {},
      onMaxVolumeEnabledChanged: (_) async {},
      onSpeechPreview: () async {},
      onSessionUpdated: (_) async {},
      onDeleteSessions: (_) async {},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: IndexedStack(
          index: 0,
          children: <Widget>[
            buildScreen(mode: RecordingsScreenMode.history, active: true),
            buildScreen(mode: RecordingsScreenMode.settings, active: false),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(discovery.searchCount, 1);
    expect(connectCount, 1);
  });

  testWidgets('切换到历史页后才启动保存主机搜索', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery();
    late StateSetter setHostState;
    bool active = false;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            setHostState = setState;
            return RecordingsScreen(
              active: active,
              sessions: const <RecordingSession>[],
              workMode: WorkMode.continuousScan,
              speechEnabled: true,
              maxVolumeEnabled: true,
              backupHostDiscovery: discovery,
              onConnectBackupHost: (host, confirmation) async {},
              onWorkModeChanged: (_) async {},
              onSpeechEnabledChanged: (_) async {},
              onMaxVolumeEnabledChanged: (_) async {},
              onSpeechPreview: () async {},
              onSessionUpdated: (_) async {},
              onDeleteSessions: (_) async {},
            );
          },
        ),
      ),
    );
    await tester.pump();
    expect(discovery.searchCount, 0);

    setHostState(() => active = true);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(discovery.searchCount, 1);
  });

  testWidgets('等待电脑允许时显示醒目状态并只允许取消等待', (WidgetTester tester) async {
    int cancelCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(
            connectionStatus: LanConnectionStatus.awaitingApproval,
            message: '已向“仓库电脑”发送连接申请，请在电脑上点击“允许连接”',
          ),
          onCancelBackupPairing: () => cancelCount++,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.byKey(const Key('backup-approval-status')), findsOneWidget);
    expect(find.textContaining('仓库电脑'), findsOneWidget);
    expect(find.text('重新搜索'), findsNothing);
    expect(find.text('扫码连接'), findsNothing);
    await tester.tap(find.byKey(const Key('cancel-backup-approval-button')));
    expect(cancelCount, 1);
  });

  testWidgets('自动申请期间立即显示等待状态并在拒绝后刷新', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery();
    final Completer<void> approval = Completer<void>();
    final ValueNotifier<LanBackupSnapshot> snapshots =
        ValueNotifier<LanBackupSnapshot>(const LanBackupSnapshot());
    addTearDown(snapshots.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupListenable: snapshots,
          backupSnapshotProvider: () => snapshots.value,
          backupHostDiscovery: discovery,
          onConnectBackupHost: (host, confirmation) => approval.future,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('电脑上点击“允许连接”'), findsOneWidget);
    expect(find.text('取消等待'), findsOneWidget);

    snapshots.value = const LanBackupSnapshot(
      connectionStatus: LanConnectionStatus.disconnected,
      message: '尚未连接保存主机',
    );
    await tester.pump();

    expect(find.textContaining('电脑上点击“允许连接”'), findsOneWidget);
    expect(find.text('取消等待'), findsOneWidget);
    expect(find.text('重新搜索'), findsNothing);

    snapshots.value = const LanBackupSnapshot(
      connectionStatus: LanConnectionStatus.approvalDenied,
      message: '电脑端已拒绝本次连接',
    );
    approval.completeError(const LanBackupApprovalDeniedException());
    await tester.pump();
    await tester.pump();

    expect(find.text('电脑端已拒绝本次连接'), findsWidgets);
    expect(find.text('再次申请'), findsOneWidget);
    expect(find.textContaining('403'), findsNothing);
  });

  testWidgets('审批失败后直接提供再次申请且不要求重新搜索', (WidgetTester tester) async {
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery();
    int requestCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(
            connectionStatus: LanConnectionStatus.approvalDenied,
            message: '电脑端已拒绝本次连接',
          ),
          backupHostDiscovery: discovery,
          onConnectBackupHost: (host, confirmation) async => requestCount++,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('电脑端已拒绝本次连接'), findsOneWidget);
    expect(find.text('再次申请'), findsOneWidget);
    expect(find.textContaining('403'), findsNothing);
    await tester.tap(find.text('再次申请'));
    await tester.pump();
    expect(requestCount, 2);
  });

  testWidgets('电脑清理本地录像后立即刷新历史统计', (WidgetTester tester) async {
    const MethodChannel thumbnailChannel = MethodChannel(
      'app.packingproof.mobile/recording_thumbnail',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(thumbnailChannel, (_) async => null);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(thumbnailChannel, null),
    );
    final Directory directory = Directory.systemTemp.createTempSync(
      'packing-proof-cleanup-stats-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final File video = File('${directory.path}/cleaned.mp4')
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final ValueNotifier<LanBackupSnapshot> snapshots =
        ValueNotifier<LanBackupSnapshot>(const LanBackupSnapshot());
    addTearDown(snapshots.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session(
              'local-cleanup',
              'SF-CLEANUP',
              DateTime.now(),
              filePath: video.path,
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: snapshots.value,
          backupListenable: snapshots,
          backupSnapshotProvider: () => snapshots.value,
          onLoadBackupJobsForPaths: (Iterable<String> paths) async =>
              _backupJobsForPaths(
                revision: snapshots.value.summary.revision,
                requestedPaths: paths,
                jobs: <LanBackupJob>[
                  LanBackupJob(
                    id: 'job-cleanup',
                    filePath: video.path,
                    state: LanBackupJobState.completed,
                    uploadedBytes: 3,
                    totalBytes: 3,
                    localDeletedAt: video.existsSync() ? null : DateTime.now(),
                  ),
                ],
              ),
          localRecordingFileProbe: (String path) async => (
            exists: video.existsSync(),
            bytes: video.existsSync() ? video.lengthSync() : 0,
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('<1 MB'), findsOneWidget);
    video.deleteSync();
    snapshots.value = const LanBackupSnapshot(
      summary: LanBackupSummary(revision: 1, cleanupHighWatermark: 1),
    );
    await tester.pumpAndSettle();

    expect(find.text('0 MB'), findsOneWidget);
    expect(find.text('<1 MB'), findsNothing);
  });

  testWidgets('连接后持续显示电脑名称和局域网地址', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.byKey(const Key('connected-computer-summary')), findsOneWidget);
    expect(find.byKey(const Key('connected-computer-address')), findsNothing);
    expect(find.text('仓库电脑 · 192.168.1.20'), findsOneWidget);
  });

  testWidgets('电脑备份卡片统计全部未完成任务', (WidgetTester tester) async {
    final String videoPath = File('pubspec.yaml').absolute.path;
    final DateTime startedAt = DateTime(2026, 8, 23, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            RecordingSession(
              id: 'local-1',
              filePath: videoPath,
              startedAt: startedAt,
              endedAt: startedAt.add(const Duration(seconds: 5)),
              markers: const <BarcodeMarker>[],
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
            summary: const LanBackupSummary(
              pendingCount: 1,
              uploadingCount: 1,
              pausedCount: 1,
              failedCount: 1,
            ),
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
          localRecordingFileProbe: (String path) async =>
              (exists: path == videoPath, bytes: path == videoPath ? 1 : 0),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还有 4 个录像等待备份'), findsOneWidget);
  });

  testWidgets('未连接电脑时从数据库统计显示未备份总数', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 8, 23, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            RecordingSession(
              id: 'loaded-page-row',
              filePath: File('pubspec.yaml').absolute.path,
              startedAt: startedAt,
              endedAt: startedAt.add(const Duration(seconds: 5)),
              markers: const <BarcodeMarker>[],
            ),
          ],
          recordingStatistics: const LocalRecordingStatistics(total: 10000),
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('10000 个未备份'), findsOneWidget);
    expect(find.text('1 个未备份'), findsNothing);
  });

  testWidgets('本机录像全部备份后只显示完成状态', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final String videoPath = File('pubspec.yaml').absolute.path;
    final DateTime startedAt = DateTime(2026, 7, 19, 12);
    int backupCount = 0;
    bool? autoBackupEnabled;

    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            RecordingSession(
              id: 'local-1',
              filePath: videoPath,
              startedAt: startedAt,
              endedAt: startedAt.add(const Duration(seconds: 5)),
              markers: const <BarcodeMarker>[],
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            summary: const LanBackupSummary(totalCount: 1, completedCount: 1),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadBackupJobsForPaths: (Iterable<String> paths) async =>
              _backupJobsForPaths(
                requestedPaths: paths,
                jobs: <LanBackupJob>[
                  LanBackupJob(
                    id: 'job-1',
                    filePath: videoPath,
                    state: LanBackupJobState.completed,
                    uploadedBytes: 1,
                    totalBytes: 1,
                    destinationComputerId: 'computer-1',
                    remoteRecordId: 1,
                  ),
                ],
              ),
          onBackupNow: () async => backupCount++,
          onAutoBackupChanged: (bool enabled) async {
            autoBackupEnabled = enabled;
          },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('备份完成'), findsOneWidget);
    expect(find.byKey(const Key('backup-now-button')), findsOneWidget);
    expect(find.byKey(const Key('auto-backup-button')), findsOneWidget);
    expect(find.text('暂停上传'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    final Rect backupCardRect = tester.getRect(
      find.byKey(const Key('computer-backup-settings')),
    );
    expect(backupCardRect.height, lessThanOrEqualTo(190));
    final Rect backupNowRect = tester.getRect(
      find.byKey(const Key('backup-now-button')),
    );
    final Rect autoBackupRect = tester.getRect(
      find.byKey(const Key('auto-backup-button')),
    );
    expect(backupNowRect.height, autoBackupRect.height);
    expect(backupNowRect.width, autoBackupRect.width);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('backup-now-button')))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const Key('auto-backup-button')));
    await tester.pump();
    expect(autoBackupEnabled, isFalse);
    expect(backupCount, 0);

    await tester.drag(find.byType(ListView), const Offset(0, -460));
    await tester.pump();
    expect(find.text('已备份'), findsOneWidget);
    expect(
      tester.getCenter(find.byKey(const Key('recording-backed-up-chip'))).dy,
      closeTo(
        tester.getCenter(find.byKey(const Key('recording-date-duration'))).dy,
        1,
      ),
    );
  });

  testWidgets('未连接当前电脑时显示剩余数量并保留已备份标签', (WidgetTester tester) async {
    final String videoPath = File('pubspec.yaml').absolute.path;
    final DateTime startedAt = DateTime(2026, 7, 19, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            RecordingSession(
              id: 'local-1',
              filePath: videoPath,
              startedAt: startedAt,
              endedAt: startedAt.add(const Duration(seconds: 5)),
              markers: const <BarcodeMarker>[],
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(
            summary: LanBackupSummary(totalCount: 1, completedCount: 1),
          ),
          onLoadBackupJobsForPaths: (Iterable<String> paths) async =>
              _backupJobsForPaths(
                requestedPaths: paths,
                jobs: <LanBackupJob>[
                  LanBackupJob(
                    id: 'job-1',
                    filePath: videoPath,
                    state: LanBackupJobState.completed,
                    uploadedBytes: 1,
                    totalBytes: 1,
                    destinationComputerId: 'previous-computer',
                    remoteRecordId: 1,
                  ),
                ],
              ),
          localRecordingFileProbe: (String path) async =>
              (exists: true, bytes: 1),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('1 个未备份'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -460));
    await tester.pump();
    expect(find.text('已备份'), findsOneWidget);
    expect(
      tester.getCenter(find.byKey(const Key('recording-backed-up-chip'))).dy,
      closeTo(
        tester.getCenter(find.byKey(const Key('recording-date-duration'))).dy,
        1,
      ),
    );
  });

  testWidgets('电脑离线时使用中性状态且不请求远程历史', (WidgetTester tester) async {
    int loadCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.offline,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async {
                loadCount++;
                return const RemoteRecordingPage.empty();
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onAutoBackupChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();

    expect(find.text('离线'), findsOneWidget);
    expect(find.text('电脑离线，备份已暂停'), findsOneWidget);
    expect(loadCount, 0);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const Key('auto-backup-button')), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('delete-computer-button')))
          .tooltip,
      '删除电脑',
    );
    final IconButton deleteButton = tester.widget<IconButton>(
      find.byKey(const Key('delete-computer-button')),
    );
    expect(
      deleteButton.style?.shape?.resolve(<WidgetState>{}),
      isA<CircleBorder>(),
    );
    expect(
      deleteButton.style?.foregroundColor?.resolve(<WidgetState>{}),
      Theme.of(
        tester.element(find.byKey(const Key('delete-computer-button'))),
      ).colorScheme.error,
    );
  });

  testWidgets('电脑离线时仍显示本地页码并能翻页', (WidgetTester tester) async {
    int loadCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: List.generate(
            21,
            (i) => _session(
              'local-$i',
              'CODE-$i',
              DateTime(2026, 9, 12).subtract(Duration(minutes: i)),
              filePath: 'pubspec.yaml',
            ),
          ),
          historyPageSize: 20,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.offline,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async {
                loadCount++;
                return const RemoteRecordingPage.empty();
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onAutoBackupChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();

    await tester.scrollUntilVisible(
      find.byKey(const Key('recording-page-next')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('1 / 2 页'), findsOneWidget);
    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2 页'), findsOneWidget);
    expect(loadCount, 0);
  });

  testWidgets('历史扫码立即更新本地与主机查询，清空时不等待上一笔返回', (WidgetTester tester) async {
    final pending = Completer<void>();
    final localQueries = <String>[];
    final remoteQueries = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          historyScanner: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.pop(context, 'YT123456789012'),
              child: const Text('识别条码'),
            ),
          ),
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                start,
                end,
              }) async {
                localQueries.add(keyword);
                if (keyword.isNotEmpty) await pending.future;
                return LocalRecordingPage(
                  data: const [],
                  page: page,
                  pageSize: pageSize,
                  total: 0,
                );
              },
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async {
                remoteQueries.add(keyword);
                if (keyword.isNotEmpty) await pending.future;
                return const RemoteRecordingPage.empty();
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onAutoBackupChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('scan-search-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('识别条码'));
    await tester.pump();
    expect(localQueries.last, 'YT123456789012');
    expect(remoteQueries.last, 'YT123456789012');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pump();
    expect(localQueries.last, isEmpty);
    expect(remoteQueries.last, isEmpty);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('YT123456789012'), findsNothing);
  });

  testWidgets('业务类型筛选同步传给本地和电脑查询，取消恢复全部', (WidgetTester tester) async {
    final localModes = <RecordingOperationMode?>[];
    final remoteModes = <RecordingOperationMode?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          historyPageSize: 20,
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                start,
                end,
              }) async {
                localModes.add(operationMode);
                return LocalRecordingPage(
                  data: const [],
                  page: page,
                  pageSize: pageSize,
                  total: 0,
                );
              },
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async {
                remoteModes.add(operationMode);
                return const RemoteRecordingPage.empty();
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onAutoBackupChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();

    await tester.ensureVisible(
      find.byKey(const Key('recording-source-filter')),
    );
    await tester.tap(find.byKey(const Key('recording-source-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '退货'));
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(localModes.last, RecordingOperationMode.returnGoods);
    expect(remoteModes.last, RecordingOperationMode.returnGoods);
    expect(find.text('全部来源 · 退货'), findsOneWidget);
    await tester.tap(find.byKey(const Key('recording-source-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '全部类型'));
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(localModes.last, isNull);
    expect(remoteModes.last, isNull);
  });

  testWidgets('来源设备名换页后仍记得，改名后立即显示新名字', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 9, 13, 10);
    RemoteRecording slaveRecording(String name) => RemoteRecording(
      id: 21,
      trackingNumber: 'S-1',
      startedAt: startedAt,
      duration: const Duration(seconds: 5),
      sourceType: 'external',
      sourceDeviceId: 'slave-1',
      sourceDeviceName: name,
      sourceSessionId: '',
      contentSha256: 'sha',
      playUri: Uri.parse('http://192.168.1.20/video/21'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            deviceId: 'this-phone',
            deviceName: '手机3',
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: switch (keyword) {
                  '没有这台设备' => const <RemoteRecording>[],
                  '改名后' => <RemoteRecording>[slaveRecording('安卓5')],
                  _ => <RemoteRecording>[slaveRecording('从机2')],
                },
                page: page,
                pageSize: pageSize,
                total: 1,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    Finder filterLabel(String text) => find.descendant(
      of: find.byKey(const Key('recording-source-filter')),
      matching: find.text(text),
    );

    await tester.ensureVisible(
      find.byKey(const Key('recording-source-filter')),
    );
    await tester.tap(find.byKey(const Key('recording-source-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '从机2'));
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(filterLabel('从机2'), findsOneWidget);

    // 换一次搜索条件后这台设备的录像页已经不在当前列表里，名字仍然记着。
    await tester.enterText(find.byKey(const Key('recording-search')), '没有这台设备');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(filterLabel('从机2'), findsOneWidget);
    expect(filterLabel('其他设备'), findsNothing);

    // 设备改名后必须显示新名字，记住的旧名字不能压过刚刚观测到的名字。
    await tester.enterText(find.byKey(const Key('recording-search')), '改名后');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(filterLabel('安卓5'), findsOneWidget);
    expect(filterLabel('从机2'), findsNothing);
  });

  testWidgets('删除电脑需要两次确认并显示名称与地址', (WidgetTester tester) async {
    int deleteCount = 0;
    final _FakeBackupHostDiscovery discovery = _FakeBackupHostDiscovery();
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupHostDiscovery: discovery,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onDisconnectBackup: () async => deleteCount++,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('delete-computer-button')));
    await tester.pumpAndSettle();
    expect(find.text('删除这台电脑？'), findsOneWidget);
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(find.text('再次确认删除'), findsOneWidget);
    expect(find.textContaining('仓库电脑'), findsWidgets);
    expect(find.textContaining('192.168.1.20:5280'), findsWidgets);
    expect(deleteCount, 0);
    await tester.tap(find.text('确认删除'));
    await tester.pumpAndSettle();
    expect(deleteCount, 1);
    expect(discovery.forgetCount, 1);
    expect(discovery.forgottenNodeId, 'computer-1');
    expect(discovery.forgottenAddress, '192.168.1.20:5280');
  });

  testWidgets('等待续传不会误显示为正在备份', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            autoEnabled: false,
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            summary: const LanBackupSummary(
              totalCount: 1,
              pausedCount: 1,
              problemJob: LanBackupJob(
                id: 'job-1',
                filePath: 'video.mp4',
                state: LanBackupJobState.paused,
                uploadedBytes: 0,
                totalBytes: 1024,
                errorMessage: '网络中断，等待自动续传',
              ),
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.text('网络中断，等待自动续传'), findsOneWidget);
    expect(find.textContaining('正在备份'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.scrollUntilVisible(
      find.byKey(const Key('auto-backup-button')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('继续上传'), findsOneWidget);
    final FilledButton autoButton = tester.widget<FilledButton>(
      find.byKey(const Key('auto-backup-button')),
    );
    final PackingProofSemanticColors semanticColors =
        Theme.of(
          tester.element(find.byKey(const Key('auto-backup-button'))),
        ).extension<PackingProofSemanticColors>() ??
        PackingProofTheme.semanticColors;
    expect(
      autoButton.style?.backgroundColor?.resolve(const <WidgetState>{}),
      semanticColors.dangerAction,
    );
    expect(
      autoButton.style?.foregroundColor?.resolve(const <WidgetState>{}),
      semanticColors.onDangerAction,
    );
  });

  testWidgets('校时提示覆盖旧任务的凭据错误并允许直接重试', (WidgetTester tester) async {
    int retryCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            summary: const LanBackupSummary(
              totalCount: 2,
              failedCount: 1,
              pausedCount: 1,
              dominantFailureKind: LanBackupFailureKind.credentialInvalid,
              problemJob: LanBackupJob(
                id: 'credential-job',
                filePath: 'video.mp4',
                state: LanBackupJobState.paused,
                uploadedBytes: 0,
                totalBytes: 1024,
                errorMessage: '设备连接已失效',
                failureKind: LanBackupFailureKind.credentialInvalid,
              ),
            ),
            connectionStatus: LanConnectionStatus.requestRejected,
            message: '请开启两端自动校时后重试',
          ),
          onRetryConnection: () async => retryCount++,
          onAutoBackupChanged: (_) async {},
          onBackupNow: () async {},
          onRetryBackup: (_) async {},
          onDisconnectBackup: () async {},
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.text('请开启两端自动校时后重试'), findsOneWidget);
    expect(find.text('重新申请'), findsNothing);
    await tester.tap(find.text('重试连接'));
    expect(retryCount, 1);
  });

  testWidgets('设备令牌失效时只显示重新申请并保留原电脑', (WidgetTester tester) async {
    int approvalCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            summary: const LanBackupSummary(
              totalCount: 2,
              failedCount: 1,
              pausedCount: 1,
              dominantFailureKind: LanBackupFailureKind.credentialInvalid,
              problemJob: LanBackupJob(
                id: 'credential-job',
                filePath: 'video.mp4',
                state: LanBackupJobState.paused,
                uploadedBytes: 0,
                totalBytes: 1024,
                errorMessage: '设备连接已失效',
                failureKind: LanBackupFailureKind.credentialInvalid,
              ),
            ),
            connectionStatus: LanConnectionStatus.rePair,
          ),
          onConnectBackupHost: (host, confirmation) async => approvalCount++,
          onAutoBackupChanged: (_) async {},
          onBackupNow: () async {},
          onRetryBackup: (_) async {},
          onDisconnectBackup: () async {},
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.text('仓库电脑 · 192.168.1.20'), findsOneWidget);
    expect(find.text('需允许'), findsOneWidget);
    expect(find.text('重新申请'), findsOneWidget);
    expect(find.byKey(const Key('delete-computer-button')), findsOneWidget);
    expect(find.byKey(const Key('backup-now-button')), findsNothing);
    expect(find.byKey(const Key('auto-backup-button')), findsNothing);
    expect(find.text('重试失败任务'), findsNothing);

    await tester.tap(find.byKey(const Key('backup-failure-action-button')));
    expect(approvalCount, 1);
  });

  testWidgets('正常上传时历史令牌错误不覆盖当前状态', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            summary: const LanBackupSummary(
              totalCount: 2,
              uploadingCount: 1,
              pausedCount: 1,
              dominantFailureKind: LanBackupFailureKind.credentialInvalid,
              activeJob: LanBackupJob(
                id: 'active-job',
                filePath: 'active.mp4',
                state: LanBackupJobState.uploading,
                uploadedBytes: 512,
                totalBytes: 1024,
              ),
              problemJob: LanBackupJob(
                id: 'historical-job',
                filePath: 'old.mp4',
                state: LanBackupJobState.paused,
                uploadedBytes: 0,
                totalBytes: 1024,
                errorMessage: '设备连接已失效',
                failureKind: LanBackupFailureKind.credentialInvalid,
              ),
            ),
            connectionStatus: LanConnectionStatus.rePair,
          ),
          onAutoBackupChanged: (_) async {},
          onBackupNow: () async {},
          onDisconnectBackup: () async {},
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.text('在线'), findsOneWidget);
    expect(find.text('正在备份 · 50%'), findsOneWidget);
    expect(find.byKey(const Key('backup-progress-slot')), findsOneWidget);
    expect(find.text('重新申请'), findsNothing);
    expect(find.text('检查电脑后重试'), findsNothing);
  });

  testWidgets('待上传任务存在时文件异常不覆盖全局备份状态', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            autoEnabled: true,
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            summary: const LanBackupSummary(
              totalCount: 11,
              pendingCount: 10,
              pausedCount: 1,
              problemJob: LanBackupJob(
                id: 'old-container-job',
                filePath: '/old/Documents/recordings/video.mp4',
                state: LanBackupJobState.paused,
                uploadedBytes: 0,
                totalBytes: 1024,
                errorMessage: '无法读取录像文件信息',
                failureKind: LanBackupFailureKind.storageUnavailable,
              ),
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onAutoBackupChanged: (_) async {},
          onBackupNow: () async {},
          onDisconnectBackup: () async {},
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.text('在线'), findsOneWidget);
    expect(find.text('还有 11 个录像等待备份'), findsOneWidget);
    expect(find.text('无法读取录像文件信息'), findsNothing);
    expect(find.text('部分录像暂时无法读取，不影响其余录像继续备份'), findsOneWidget);
    expect(find.text('检查电脑后重试'), findsNothing);
  });

  testWidgets('只有文件异常任务时仍如实显示错误', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            summary: const LanBackupSummary(
              totalCount: 1,
              pausedCount: 1,
              problemJob: LanBackupJob(
                id: 'unreadable-job',
                filePath: '/old/Documents/recordings/video.mp4',
                state: LanBackupJobState.paused,
                uploadedBytes: 0,
                totalBytes: 1024,
                errorMessage: '无法读取录像文件信息',
                failureKind: LanBackupFailureKind.storageUnavailable,
              ),
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onDisconnectBackup: () async {},
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.text('无法读取录像文件信息'), findsOneWidget);
    expect(
      find.byKey(const Key('backup-nonblocking-storage-warning')),
      findsNothing,
    );
    expect(find.text('备份完成'), findsNothing);
  });

  testWidgets('电脑不是备份主机时扫码选择主机并覆盖旧版本失败提示', (WidgetTester tester) async {
    var scanning = false;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          onConnectComputer: () => scanning = true,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '录像电脑',
            ),
            summary: const LanBackupSummary(
              totalCount: 1,
              failedCount: 1,
              dominantFailureKind: LanBackupFailureKind.incompatibleVersion,
              problemJob: LanBackupJob(
                id: 'legacy-404',
                filePath: 'video.mp4',
                state: LanBackupJobState.failed,
                uploadedBytes: 0,
                totalBytes: 1024,
                errorMessage: '电脑端版本不兼容',
                failureKind: LanBackupFailureKind.incompatibleVersion,
              ),
            ),
            connectionStatus: LanConnectionStatus.notBackupHost,
          ),
          onDisconnectBackup: () async {},
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.text('用途不符'), findsOneWidget);
    expect(find.text('重新申请'), findsNothing);
    await tester.tap(find.text('扫码选择主机'));
    expect(scanning, isTrue);
    expect(find.textContaining('不是录像备份主机'), findsOneWidget);
    expect(find.text('请更新电脑端'), findsNothing);
    expect(find.byKey(const Key('backup-now-button')), findsNothing);
    expect(find.byKey(const Key('auto-backup-button')), findsNothing);
  });

  testWidgets('后置打单未扫面单只显示自动命名和已有 SKU', (tester) async {
    final start = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: [
            RecordingSession(
              id: 'sku-only',
              filePath: 'sku-only.mp4',
              startedAt: start,
              endedAt: start.add(const Duration(seconds: 8)),
              markers: const [],
              skus: const ['SKU-A', 'SKU-B'],
              recordThenScan: true,
            ),
          ],
          workMode: WorkMode.recordThenScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    expect(find.text(RecordingSession.automaticName(start)), findsOneWidget);
    expect(find.text('SKU-A · SKU-B'), findsOneWidget);
    expect(find.textContaining('未扫面单'), findsNothing);
  });

  testWidgets('录像卡片不重复显示内部识别标记数量', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            RecordingSession(
              id: 'recording-1',
              filePath: 'legacy.mp4',
              startedAt: startedAt,
              endedAt: startedAt.add(const Duration(seconds: 8)),
              markers: <BarcodeMarker>[
                BarcodeMarker(
                  code: 'CODE-001',
                  occurredAt: startedAt,
                  offset: Duration.zero,
                ),
              ],
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pump();
    expect(find.text('CODE-001'), findsOneWidget);
    expect(find.textContaining('00:08'), findsOneWidget);
    expect(find.textContaining('个标记'), findsNothing);
  });

  testWidgets('可按面单号搜索录像', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'JT1234567890', startedAt),
            _session('clip-2', 'SF9876543210', startedAt),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await tester.drag(find.byType(ListView), const Offset(0, -520));
    await tester.pump();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('recording-search')),
        matching: find.byType(EditableText),
      ),
      'SF9876',
    );
    await tester.pump();
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pump();

    expect(find.text('SF9876543210'), findsOneWidget);
    expect(find.text('JT1234567890'), findsNothing);
  });

  testWidgets('录像记录每页显示五条并可翻页', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: List<RecordingSession>.generate(
            11,
            (int index) => _session(
              'clip-$index',
              'CODE-${index.toString().padLeft(2, '0')}',
              startedAt.subtract(Duration(minutes: index)),
            ),
          ),
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.text('CODE-00'), findsOneWidget);
    expect(find.text('CODE-10'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('CODE-04'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('CODE-04'), findsOneWidget);
    expect(find.text('CODE-10'), findsNothing);

    await tester.scrollUntilVisible(
      find.byKey(const Key('recording-page-next')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.drag(find.byType(ListView), const Offset(0, -160));
    await tester.pump();
    expect(find.text('1 / 3 页'), findsOneWidget);
    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pump();

    expect(find.text('CODE-00'), findsNothing);
    expect(find.text('CODE-05'), findsOneWidget);
    expect(find.text('CODE-10'), findsNothing);
    expect(find.text('2 / 3 页'), findsOneWidget);
  });

  testWidgets('切换每页条数后按新条数重新加载', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<RecordingSession> all = List<RecordingSession>.generate(
      12,
      (int index) => _session(
        'clip-$index',
        'NO-${index + 1}',
        startedAt.subtract(Duration(minutes: index)),
        filePath: 'pubspec.yaml',
      ),
    );
    final List<int> requestedPageSizes = <int>[];
    final List<int> changedPageSizes = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: all,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onHistoryPageSizeChanged: (int value) {
            changedPageSizes.add(value);
          },
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                DateTime? start,
                DateTime? end,
              }) async {
                requestedPageSizes.add(pageSize);
                final int start = (page - 1) * pageSize;
                return LocalRecordingPage(
                  data: start >= all.length
                      ? const <RecordingSession>[]
                      : all.skip(start).take(pageSize).toList(growable: false),
                  page: page,
                  pageSize: pageSize,
                  total: all.length,
                );
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 3 页'), findsOneWidget);

    await tester.tap(find.byKey(const Key('recording-page-size-selector')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('10').last);
    await tester.pumpAndSettle();

    expect(requestedPageSizes, contains(10));
    expect(changedPageSizes, <int>[10]);
    expect(find.text('1 / 2 页'), findsOneWidget);
  });

  testWidgets('加载五页历史使用数据库文件元数据且不探测文件系统', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<RecordingSession> all = List<RecordingSession>.generate(
      25,
      (int index) => _session(
        'metadata-$index',
        'META-${index + 1}',
        startedAt.subtract(Duration(minutes: index)),
        filePath: '/recordings/metadata-$index.mp4',
      ),
    );
    var fileProbeCalls = 0;
    Future<LocalRecordingPage> loadPage({
      required int page,
      required int pageSize,
    }) async {
      final int start = (page - 1) * pageSize;
      final List<RecordingSession> data = all
          .skip(start)
          .take(pageSize)
          .toList(growable: false);
      return LocalRecordingPage(
        data: data,
        page: page,
        pageSize: pageSize,
        total: all.length,
        availableFileBytesById: <String, int>{
          for (final RecordingSession session in data) session.id: 1024,
        },
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: all,
          historyPageSize: 5,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          localRecordingFileProbe: (String path) async {
            fileProbeCalls++;
            return (exists: true, bytes: 1024);
          },
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                DateTime? start,
                DateTime? end,
              }) => loadPage(page: page, pageSize: pageSize),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (var page = 2; page <= 5; page++) {
      await tester.tap(find.byKey(const Key('recording-page-next')));
      await tester.pumpAndSettle();
    }

    expect(find.text('5 / 5 页'), findsOneWidget);
    expect(fileProbeCalls, 0);
  });

  testWidgets('每页条数使用保存的初始值', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<RecordingSession> all = List<RecordingSession>.generate(
      12,
      (int index) => _session(
        'clip-$index',
        'NO-${index + 1}',
        startedAt.subtract(Duration(minutes: index)),
        filePath: 'pubspec.yaml',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: all,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          historyPageSize: 10,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 2 页'), findsOneWidget);
  });

  testWidgets('管理模式页码与普通模式一致', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<RecordingSession> all = List<RecordingSession>.generate(
      12,
      (int index) => _session(
        'clip-$index',
        'NO-${index + 1}',
        startedAt.subtract(Duration(minutes: index)),
        filePath: 'pubspec.yaml',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: all,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                DateTime? start,
                DateTime? end,
              }) async {
                final int start = (page - 1) * pageSize;
                return LocalRecordingPage(
                  data: start >= all.length
                      ? const <RecordingSession>[]
                      : all.skip(start).take(pageSize).toList(growable: false),
                  page: page,
                  pageSize: pageSize,
                  total: all.length,
                );
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 3 页'), findsOneWidget);

    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    expect(find.text('1 / 3 页'), findsOneWidget);

    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3 页'), findsOneWidget);

    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3 页'), findsOneWidget);
  });

  testWidgets('本机录像从数据库分页并用关键词重新查询', (WidgetTester tester) async {
    final List<int> requestedPages = <int>[];
    final List<String> requestedKeywords = <String>[];
    Future<LocalRecordingPage> loadLocal({
      required int page,
      required int pageSize,
      String keyword = '',
      operationMode,
      DateTime? start,
      DateTime? end,
    }) async {
      requestedPages.add(page);
      requestedKeywords.add(keyword);
      final int start = (page - 1) * pageSize;
      final DateTime startedAt = DateTime(2026, 7, 23, 12);
      return LocalRecordingPage(
        data: List<RecordingSession>.generate(
          keyword.isEmpty ? pageSize : 1,
          (int index) => _session(
            keyword.isEmpty ? 'local-${start + index}' : 'local-search',
            keyword.isEmpty ? 'LOCAL-${start + index}' : 'LOCAL-SEARCHED',
            startedAt.subtract(Duration(minutes: start + index)),
          ),
        ),
        page: page,
        pageSize: pageSize,
        total: keyword.isEmpty ? 20 : 1,
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onLoadLocalRecordings: loadLocal,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(requestedPages, <int>[1, 2]);
    expect(find.text('LOCAL-0'), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('recording-search')),
        matching: find.byType(EditableText),
      ),
      'SEARCHED',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    expect(requestedKeywords.last, 'SEARCHED');
    expect(find.text('LOCAL-SEARCHED'), findsOneWidget);
    expect(find.text('LOCAL-0'), findsNothing);
  });

  testWidgets('电脑录像首次缓存两页且搜索重置分页', (WidgetTester tester) async {
    final List<int> requestedPages = <int>[];
    final List<String> requestedKeywords = <String>[];
    Future<RemoteRecordingPage> loadRemote({
      required int page,
      required int pageSize,
      String keyword = '',
      operationMode,
    }) async {
      requestedPages.add(page);
      requestedKeywords.add(keyword);
      final int start = (page - 1) * pageSize;
      return RemoteRecordingPage(
        data: List<RemoteRecording>.generate(
          keyword.isEmpty ? 10 : 1,
          (int index) => RemoteRecording(
            id: start + index + 1,
            trackingNumber: keyword.isEmpty
                ? 'REMOTE-${start + index}'
                : 'SEARCHED',
            startedAt: DateTime(
              2026,
              7,
              19,
              12,
            ).subtract(Duration(minutes: start + index)),
            duration: const Duration(seconds: 5),
            sourceType: 'pc',
            sourceDeviceId: '',
            sourceDeviceName: '',
            sourceSessionId: '',
            contentSha256: '',
            playUri: Uri.parse('http://192.168.1.20/video'),
          ),
        ),
        page: page,
        pageSize: pageSize,
        total: keyword.isEmpty ? 20 : 1,
        deviceTotal: 0,
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings: loadRemote,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requestedPages, <int>[1, 2]);

    await tester.drag(find.byType(ListView), const Offset(0, -1000));
    await tester.pumpAndSettle();
    expect(requestedPages, <int>[1, 2]);

    await tester.scrollUntilVisible(
      find.byKey(const Key('recording-page-next')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pumpAndSettle();
    expect(requestedPages, <int>[1, 2, 3]);

    await tester.tap(find.byKey(const Key('recording-page-previous')));
    await tester.pump();
    expect(requestedPages, <int>[1, 2, 3]);

    await tester.drag(find.byType(ListView), const Offset(0, 1800));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('recording-search')),
        matching: find.byType(EditableText),
      ),
      'SEARCH',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(requestedPages.last, 1);
    expect(requestedKeywords.last, 'SEARCH');
    expect(find.text('SEARCHED'), findsOneWidget);
  });

  testWidgets('离线时已确认的备份仍保留，本机文件缺失不等于两端已清理', (tester) async {
    final session = _session('saved', 'OFFLINE-001', DateTime(2026, 7, 19));
    await tester.pumpWidget(MaterialApp(
      home: RecordingsScreen(
        sessions: [session],
        workMode: WorkMode.continuousScan,
        speechEnabled: true,
        maxVolumeEnabled: true,
        localRecordingFileProbe: (_) async => (exists: false, bytes: 0),
        onLoadBackupJobsForPaths: (paths) async => _backupJobsForPaths(
          requestedPaths: paths,
          jobs: [
            LanBackupJob(
              id: 'saved-job',
              filePath: session.filePath,
              state: LanBackupJobState.completed,
              uploadedBytes: 100,
              totalBytes: 100,
              destinationComputerId: 'previous-computer',
              remoteRecordId: 7,
            ),
          ],
        ),
        onWorkModeChanged: (_) async {},
        onSpeechEnabledChanged: (_) async {},
        onMaxVolumeEnabledChanged: (_) async {},
        onSpeechPreview: () async {},
        onSessionUpdated: (_) async {},
        onDeleteSessions: (_) async {},
      ),
    ));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -460));
    await tester.pump();
    expect(find.text('OFFLINE-001'), findsOneWidget);
    expect(find.text('已备份，本地已清理'), findsOneWidget);
    expect(find.text('视频已清理'), findsNothing);
  });

  testWidgets('连续多页已清理时补齐可用录像且不占页码，搜索仍显示记录', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final all = [
      for (int i = 0; i < 17; i++)
        _session('id-$i', 'PARCEL-$i', DateTime(2026, 7, 20, 12, 59 - i),
            filePath: '/recordings/$i.mp4'),
    ];
    await tester.pumpWidget(MaterialApp(
      home: RecordingsScreen(
        sessions: const [],
        workMode: WorkMode.continuousScan,
        speechEnabled: true,
        maxVolumeEnabled: true,
        onLoadLocalRecordings: ({
          required page, required pageSize, keyword = '', operationMode, start, end,
        }) async {
          final matches = all.where((s) => s.displayCode.contains(keyword));
          final data = matches.skip((page - 1) * pageSize).take(pageSize).toList();
          return LocalRecordingPage(
            data: data, page: page, pageSize: pageSize, total: matches.length,
            availableFileBytesById: {
              for (final s in data)
                if (s.id == 'id-16') s.id: 100,
            },
          );
        },
        onWorkModeChanged: (_) async {},
        onSpeechEnabledChanged: (_) async {},
        onMaxVolumeEnabledChanged: (_) async {},
        onSpeechPreview: () async {},
        onSessionUpdated: (_) async {},
        onDeleteSessions: (_) async {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('PARCEL-16'), findsOneWidget);
    expect(find.text('PARCEL-0'), findsNothing);
    expect(find.byKey(const Key('recording-page-next')), findsNothing);
    await tester.enterText(find.byKey(const Key('recording-search')), 'PARCEL-0');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('视频已清理'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('recording-search')), '');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('视频已清理'), findsNothing);
    expect(find.text('PARCEL-16'), findsOneWidget);
  });

  testWidgets('切换已连接的电脑时不等待旧主机，也不接受它迟到的录像', (tester) async {
    LanBackupSnapshot connected(String id) => LanBackupSnapshot(
      endpoint: LanBackupEndpoint(
        baseUri: Uri.parse('http://192.168.1.20:5280'),
        accessKey: '',
        computerId: id,
        computerName: id,
      ),
      connectionStatus: LanConnectionStatus.connected,
    );
    final hosts = ValueNotifier(connected('A'));
    addTearDown(hosts.dispose);
    final pending = Completer<void>();
    final requests = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: hosts.value,
          backupSnapshotProvider: () => hosts.value,
          backupListenable: hosts,
          onLoadRemoteRecordings: ({
            required page,
            required pageSize,
            keyword = '',
            operationMode,
          }) async {
            final id = hosts.value.endpoint!.computerId;
            requests.add(id);
            if (id == 'A') await pending.future;
            return RemoteRecordingPage(
              data: [
                RemoteRecording(
                  id: 7,
                  trackingNumber: 'ORDER-$id',
                  startedAt: DateTime(2026, 7, 19, 12),
                  duration: const Duration(seconds: 5),
                  sourceType: 'external',
                  sourceDeviceId: 'phone-1',
                  sourceDeviceName: '手机',
                  sourceSessionId: 'session-1',
                  contentSha256: 'sha',
                  playUri: Uri.parse('http://192.168.1.20/api/videos/7/play'),
                ),
              ],
              page: page,
              pageSize: pageSize,
              total: 1,
              deviceTotal: 1,
            );
          },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    expect(requests, ['A']);
    hosts.value = connected('B');
    await tester.pump();
    expect(requests, ['A', 'B']);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('ORDER-B'), findsOneWidget);
    expect(find.text('ORDER-A'), findsNothing);
  });

  testWidgets('电脑已清理且本机无原片时默认隐藏，搜索显示清理状态并禁止播放', (WidgetTester tester) async {
    final RemoteRecording remote = RemoteRecording(
      id: 7,
      trackingNumber: 'CLEANED-001',
      startedAt: DateTime(2026, 7, 19, 12),
      duration: const Duration(seconds: 5),
      sourceType: 'external',
      sourceDeviceId: 'phone-1',
      sourceDeviceName: '手机2',
      sourceSessionId: 'session-1',
      contentSha256: 'sha',
      playUri: Uri.parse('http://192.168.1.20/api/videos/7/play'),
    );
    final stale = Completer<void>();
    var delayNextStatus = false;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1 ? <RemoteRecording>[remote] : const [],
                page: page,
                pageSize: pageSize,
                total: 1,
                deviceTotal: 1,
              ),
          onLoadRemoteRecordingStatuses: (ids) async {
            if (delayNextStatus) {
              delayNextStatus = false;
              await stale.future;
              return {
                7: (
                  status: RemoteRecordingStatus.available,
                  exists: true,
                  reason: '',
                ),
              };
            }
            return {
              7: (
                status: RemoteRecordingStatus.deleted,
                exists: false,
                reason: '容量清理',
              ),
            };
          },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('CLEANED-001'), findsNothing);
    final search = find.byKey(const Key('recording-search'));
    delayNextStatus = true;
    await tester.enterText(search, 'CLEANED');
    await tester.pump(const Duration(milliseconds: 350));
    expect(delayNextStatus, isFalse);
    await tester.enterText(search, 'CLEANED-00');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('视频已清理'), findsOneWidget);
    stale.complete();
    await tester.pumpAndSettle();
    expect(find.text('手机2'), findsOneWidget);
    expect(find.text('视频已清理'), findsOneWidget);
    await tester.tap(find.text('CLEANED-001'));
    await tester.pump();
    expect(find.text('录像已清理或文件不存在，无法播放'), findsOneWidget);
  });

  testWidgets('本地播放准备独立文件失败时类型化阻止进入播放器', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 8, 23, 12);
    var prepareCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session(
              'shared-local',
              'LOCAL-SHARED-001',
              startedAt,
              filePath: '/recordings/legacy-shared.mp4',
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          localRecordingFileProbe: (String path) async =>
              (exists: true, bytes: 1024),
          onPrepareLocalPlayback: (String sessionId) async {
            prepareCalls++;
            throw const RecordingFilePreparationException(
              RecordingFilePreparationFailure.storageUnavailable,
            );
          },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('LOCAL-SHARED-001'));
    await tester.pump();

    expect(prepareCalls, 1);
    expect(find.text('暂时无法准备独立录像文件'), findsOneWidget);
    expect(find.text('LOCAL-SHARED-001'), findsOneWidget);
  });

  testWidgets('录像来源标签显示在快递单号右侧', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final RemoteRecording computerRecording = RemoteRecording(
      id: 1,
      trackingNumber: 'PC-001',
      startedAt: startedAt.subtract(const Duration(minutes: 1)),
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: 'computer-1',
      sourceDeviceName: '仓库电脑',
      sourceSessionId: '',
      contentSha256: 'pc-sha',
      playUri: Uri.parse('http://192.168.1.20/api/videos/1/play'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'TRACKING-001', startedAt),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
            deviceId: 'phone-1',
            deviceName: '手机1',
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1
                    ? <RemoteRecording>[computerRecording]
                    : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 1,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await tester.pumpAndSettle();
    final Offset codeCenter = tester.getCenter(find.text('TRACKING-001'));
    final Offset sourceCenter = tester.getCenter(
      find.byKey(const Key('recording-source-chip')).first,
    );
    expect((codeCenter.dy - sourceCenter.dy).abs(), lessThan(2));
    expect(sourceCenter.dx, greaterThan(codeCenter.dx));
    expect(
      tester.getSize(find.byKey(const Key('recording-thumbnail')).first),
      const Size.square(56),
    );
  });

  testWidgets('长条码在历史行中间省略且保留结尾', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final String longCode = 'JT${List<String>.filled(10, '1234567890').join()}';
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', longCode, startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    final Finder ellipsized = find.byWidgetPredicate(
      (Widget widget) =>
          widget is Text &&
          widget.data != null &&
          widget.data!.contains('…') &&
          widget.data!.endsWith('7890') &&
          !widget.data!.endsWith('…') &&
          widget.data!.length > 20,
    );
    expect(ellipsized, findsOneWidget);
    expect(find.text(longCode), findsNothing);
  });

  testWidgets('管理模式电脑录像的来源标签下移到第二行', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final RemoteRecording remote = RemoteRecording(
      id: 11,
      trackingNumber: 'REMOTE-1',
      startedAt: startedAt.subtract(const Duration(minutes: 1)),
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: 'computer-1',
      sourceDeviceName: '电脑',
      sourceSessionId: '',
      contentSha256: 'sha',
      playUri: Uri.parse('http://192.168.1.20/video/11'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
            deviceId: 'phone-1',
            deviceName: '手机1',
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1
                    ? <RemoteRecording>[remote]
                    : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 1,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();

    final Offset localCodeCenter = tester.getCenter(find.text('A-1111'));
    final Offset localChipCenter = tester.getCenter(
      find.byKey(const Key('recording-source-chip')).first,
    );
    final Offset remoteCodeCenter = tester.getCenter(find.text('REMOTE-1'));
    final Offset remoteChipCenter = tester.getCenter(
      find.byKey(const Key('recording-source-chip')).last,
    );
    final Offset remoteDateCenter = tester.getCenter(
      find.byKey(const Key('recording-date-duration')).last,
    );
    expect((localChipCenter.dy - localCodeCenter.dy).abs(), lessThan(2));
    expect(remoteChipCenter.dy, greaterThan(remoteCodeCenter.dy + 10));
    expect((remoteChipCenter.dy - remoteDateCenter.dy).abs(), lessThan(2));
  });

  testWidgets('录像来源标签区分电脑和其他手机', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<RemoteRecording> recordings = <RemoteRecording>[
      RemoteRecording(
        id: 11,
        trackingNumber: 'PC-001',
        startedAt: startedAt,
        duration: const Duration(seconds: 5),
        sourceType: 'pc',
        sourceDeviceId: 'computer-1',
        sourceDeviceName: '仓库电脑',
        sourceSessionId: '',
        contentSha256: 'pc-sha',
        playUri: Uri.parse('http://192.168.1.20/api/videos/11/play'),
      ),
      RemoteRecording(
        id: 12,
        trackingNumber: 'PHONE-002',
        startedAt: startedAt.subtract(const Duration(minutes: 1)),
        duration: const Duration(seconds: 5),
        sourceType: 'external',
        sourceDeviceId: 'phone-2',
        sourceDeviceName: '手机2',
        sourceSessionId: 'session-2',
        contentSha256: 'phone-sha',
        playUri: Uri.parse('http://192.168.1.20/api/videos/12/play'),
      ),
      RemoteRecording(
        id: 13,
        trackingNumber: 'PHONE-003',
        startedAt: startedAt.subtract(const Duration(minutes: 2)),
        duration: const Duration(seconds: 5),
        sourceType: 'external',
        sourceDeviceId: 'phone-3',
        sourceDeviceName: '手机3',
        sourceSessionId: 'session-3',
        contentSha256: 'phone-sha-3',
        playUri: Uri.parse('http://192.168.1.20/api/videos/13/play'),
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
            deviceId: 'phone-1',
            deviceName: '手机1',
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1 ? recordings : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: recordings.length,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('仓库电脑'), findsOneWidget);
    expect(find.text('手机2'), findsOneWidget);
    expect(find.text('手机3'), findsOneWidget);
    final DecoratedBox phone2Chip = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey<String>('recording-source-chip-color-phone-2')),
    );
    final DecoratedBox phone3Chip = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey<String>('recording-source-chip-color-phone-3')),
    );
    expect(
      (phone2Chip.decoration as BoxDecoration).color,
      isNot((phone3Chip.decoration as BoxDecoration).color),
    );
  });

  testWidgets('本机原片已清理的任务不再显示等待续传', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final String cleanedPath =
        '${Directory.systemTemp.path}/cleaned-recording.mp4';
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('cleaned', 'CLEANED', startedAt, filePath: cleanedPath),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(
            autoEnabled: true,
            summary: LanBackupSummary(totalCount: 1, pausedCount: 1),
          ),
          onLoadBackupJobsForPaths: (Iterable<String> requestedPaths) async =>
              _backupJobsForPaths(
                requestedPaths: requestedPaths,
                jobs: <LanBackupJob>[
                  LanBackupJob(
                    id: 'cleaned',
                    filePath: cleanedPath,
                    state: LanBackupJobState.paused,
                    uploadedBytes: 0,
                    totalBytes: 1024,
                    localDeletedAt: DateTime(2026, 7, 19, 9),
                  ),
                ],
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('CLEANED'), findsNothing);
    await tester.enterText(find.byKey(const Key('recording-search')), 'CLEANED');
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('视频已清理'), findsOneWidget);
    expect(find.text('等待续传'), findsNothing);
  });

  testWidgets('电脑备份状态说明本机原片已清理无法上传', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const [],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            autoEnabled: true,
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            summary: LanBackupSummary(
              totalCount: 1,
              pausedCount: 1,
              problemJob: LanBackupJob(
                id: 'job-1',
                filePath: 'cleaned-recording.mp4',
                state: LanBackupJobState.paused,
                uploadedBytes: 0,
                totalBytes: 1024,
                errorMessage: '网络中断，等待自动续传',
                localDeletedAt: DateTime(2026, 7, 19, 9),
              ),
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    expect(find.text('本机原片已清理，无法上传'), findsOneWidget);
    expect(find.text('等待自动续传'), findsNothing);
  });

  testWidgets('已备份、等待续传和未备份标签使用不同颜色', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<String> paths = <String>[
      File('pubspec.yaml').absolute.path,
      File('README.md').absolute.path,
      File('AGENTS.md').absolute.path,
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('completed', 'COMPLETED', startedAt, filePath: paths[0]),
            _session(
              'paused',
              'PAUSED',
              startedAt.subtract(const Duration(minutes: 1)),
              filePath: paths[1],
            ),
            _session(
              'pending',
              'PENDING',
              startedAt.subtract(const Duration(minutes: 2)),
              filePath: paths[2],
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(
            summary: LanBackupSummary(
              totalCount: 3,
              pendingCount: 1,
              pausedCount: 1,
              completedCount: 1,
            ),
          ),
          onLoadBackupJobsForPaths: (Iterable<String> requestedPaths) async =>
              _backupJobsForPaths(
                requestedPaths: requestedPaths,
                jobs: <LanBackupJob>[
                  LanBackupJob(
                    id: 'completed',
                    filePath: paths[0],
                    state: LanBackupJobState.completed,
                    uploadedBytes: 1,
                    totalBytes: 1,
                    remoteRecordId: 1,
                  ),
                  LanBackupJob(
                    id: 'paused',
                    filePath: paths[1],
                    state: LanBackupJobState.paused,
                    uploadedBytes: 1,
                    totalBytes: 2,
                  ),
                  LanBackupJob(
                    id: 'pending',
                    filePath: paths[2],
                    state: LanBackupJobState.pending,
                    uploadedBytes: 0,
                    totalBytes: 2,
                  ),
                ],
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );

    await tester.drag(find.byType(ListView), const Offset(0, -460));
    await tester.pump();

    Color chipColor(String label) {
      final DecoratedBox chip = tester.widget<DecoratedBox>(
        find
            .ancestor(of: find.text(label), matching: find.byType(DecoratedBox))
            .first,
      );
      return (chip.decoration as BoxDecoration).color!;
    }

    expect(find.text('已备份'), findsOneWidget);
    expect(find.text('等待续传'), findsOneWidget);
    expect(find.text('未备份'), findsOneWidget);
    expect(<Color>{
      chipColor('已备份'),
      chipColor('等待续传'),
      chipColor('未备份'),
    }, hasLength(3));
  });

  testWidgets('页面隐藏后不应用旧的按路径备份任务响应', (WidgetTester tester) async {
    final String path = File('pubspec.yaml').absolute.path;
    final Completer<LanBackupJobsByPaths> response =
        Completer<LanBackupJobsByPaths>();

    Widget buildScreen({required bool active}) => MaterialApp(
      home: RecordingsScreen(
        active: active,
        sessions: <RecordingSession>[
          _session(
            'session',
            'TRACKING',
            DateTime(2026, 8, 23),
            filePath: path,
          ),
        ],
        workMode: WorkMode.continuousScan,
        speechEnabled: true,
        maxVolumeEnabled: true,
        backupSnapshot: const LanBackupSnapshot(
          summary: LanBackupSummary(revision: 1, totalCount: 1),
        ),
        onLoadBackupJobsForPaths: (_) => response.future,
        onWorkModeChanged: (_) async {},
        onSpeechEnabledChanged: (_) async {},
        onMaxVolumeEnabledChanged: (_) async {},
        onSpeechPreview: () async {},
        onSessionUpdated: (_) async {},
        onDeleteSessions: (_) async {},
      ),
    );

    await tester.pumpWidget(buildScreen(active: true));
    await tester.pump();
    await tester.pumpWidget(buildScreen(active: false));
    response.complete(
      _backupJobsForPaths(
        revision: 1,
        requestedPaths: <String>[path],
        jobs: <LanBackupJob>[
          LanBackupJob(
            id: 'completed',
            filePath: path,
            state: LanBackupJobState.completed,
            uploadedBytes: 1,
            totalBytes: 1,
            remoteRecordId: 1,
          ),
        ],
      ),
    );
    await tester.pump();

    expect(find.text('已备份'), findsNothing);
  });

  testWidgets('仅本机已清理的主机副本显示清理标签，不误判跨页录像和其他手机', (tester) async {
    tester.view.physicalSize = const Size(360, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final checked = <String>{};
    await tester.pumpWidget(MaterialApp(
      home: RecordingsScreen(
        sessions: const [],
        workMode: WorkMode.continuousScan,
        speechEnabled: true,
        maxVolumeEnabled: true,
        backupSnapshot: LanBackupSnapshot(
          deviceId: 'this-phone',
          endpoint: LanBackupEndpoint(
            baseUri: Uri.parse('http://192.168.1.20:5280'),
            accessKey: '',
            computerId: 'computer-1',
            computerName: '电脑',
          ),
          connectionStatus: LanConnectionStatus.connected,
        ),
        onLoadLocalRecordings: ({
          required page, required pageSize, keyword = '', operationMode, start, end,
        }) async => LocalRecordingPage(
          data: const [], page: page, pageSize: pageSize, total: 0,
        ),
        onLoadAvailableLocalIds: (ids) async {
          checked.addAll(ids);
          return {'session-2'};
        },
        onLoadRemoteRecordings: ({
          required page, required pageSize, keyword = '', operationMode,
        }) async => RemoteRecordingPage(
          data: [
            for (int i = 1; i <= 3; i++)
              RemoteRecording(
                id: i, trackingNumber: 'CODE-$i',
                startedAt: DateTime(2026, 7, 20, i),
                duration: const Duration(seconds: 8),
                sourceType: 'external',
                sourceDeviceId: i == 3 ? 'another' : 'this-phone',
                sourceDeviceName: '手机',
                sourceSessionId: 'session-$i',
                contentSha256: 'sha-$i',
                playUri: Uri.parse('http://192.168.1.20/api/videos/$i/play'),
              ),
          ],
          page: page, pageSize: pageSize, total: 3, deviceTotal: 2,
        ),
        onWorkModeChanged: (_) async {},
        onSpeechEnabledChanged: (_) async {},
        onMaxVolumeEnabledChanged: (_) async {},
        onSpeechPreview: () async {},
        onSessionUpdated: (_) async {},
        onDeleteSessions: (_) async {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(checked, {'session-1', 'session-2'});
    expect(find.text('已备份，本地已清理'), findsOneWidget);
    expect(find.text('已备份'), findsOneWidget);
    expect(find.text('CODE-3'), findsOneWidget);
  });

  testWidgets('已备份标签只匹配当前手机设备', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final String videoPath = File('pubspec.yaml').absolute.path;
    RemoteRecording remote({
      required int id,
      required String deviceId,
      required String code,
    }) => RemoteRecording(
      id: id,
      trackingNumber: code,
      startedAt: startedAt,
      duration: const Duration(seconds: 8),
      sourceType: 'external',
      sourceDeviceId: deviceId,
      sourceDeviceName: '手机',
      sourceSessionId: 'session-1',
      contentSha256: 'sha-$id',
      playUri: Uri.parse('http://192.168.1.20/api/videos/$id/play'),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            RecordingSession(
              id: 'session-1',
              filePath: videoPath,
              startedAt: startedAt,
              endedAt: startedAt.add(const Duration(seconds: 8)),
              markers: <BarcodeMarker>[
                BarcodeMarker(
                  code: 'THIS-PHONE',
                  occurredAt: startedAt,
                  offset: Duration.zero,
                ),
              ],
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            deviceId: 'this-phone',
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1
                    ? <RemoteRecording>[
                        remote(
                          id: 1,
                          deviceId: 'another-phone',
                          code: 'OTHER-PHONE',
                        ),
                        remote(
                          id: 2,
                          deviceId: 'this-phone',
                          code: 'THIS-PHONE',
                        ),
                      ]
                    : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 2,
                deviceTotal: 1,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -460));
    await tester.pump();

    expect(find.text('THIS-PHONE'), findsOneWidget);
    expect(find.text('OTHER-PHONE'), findsOneWidget);
    expect(find.text('已备份'), findsOneWidget);
  });

  testWidgets('手动刷新按钮会去抖并避免重复请求', (WidgetTester tester) async {
    final Completer<void> refresh = Completer<void>();
    int refreshCount = 0;
    final pause = Completer<void>();
    bool? autoEnabled;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
          onAutoBackupChanged: (value) async {
            autoEnabled = value;
            await pause.future;
          },
          onRefreshHistory: () {
            refreshCount++;
            return refresh.future;
          },
        ),
      ),
    );

    final Finder button = find.byKey(const Key('refresh-recordings-button'));
    await tester.tap(button);
    await tester.tap(button);
    await tester.pump();
    expect(refreshCount, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.tap(find.byKey(const Key('auto-backup-button')));
    await tester.pump();
    expect(autoEnabled, isFalse);
    expect(find.text('正在暂停'), findsOneWidget);
    pause.complete();
    await tester.pump(const Duration(seconds: 11));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('刷新超时，请稍后重试'), findsOneWidget);
    refresh.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('备份任务完成后自动刷新电脑录像缓存', (WidgetTester tester) async {
    final ValueNotifier<LanBackupSnapshot> snapshots =
        ValueNotifier<LanBackupSnapshot>(
          LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
            summary: const LanBackupSummary(
              revision: 1,
              totalCount: 1,
              uploadingCount: 1,
              unfinishedUploadedBytes: 1,
              unfinishedTotalBytes: 2,
              activeJob: LanBackupJob(
                id: 'job-1',
                filePath: '/recordings/one.mp4',
                state: LanBackupJobState.uploading,
                uploadedBytes: 1,
                totalBytes: 2,
                destinationComputerId: 'computer-1',
              ),
            ),
          ),
        );
    addTearDown(snapshots.dispose);
    int remoteLoadCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: snapshots.value,
          backupListenable: snapshots,
          backupSnapshotProvider: () => snapshots.value,
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async {
                remoteLoadCount++;
                return RemoteRecordingPage(
                  data: const <RemoteRecording>[],
                  page: page,
                  pageSize: pageSize,
                  total: 0,
                  deviceTotal: 0,
                );
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(remoteLoadCount, 1);
    final double progressWidth = tester
        .getRect(find.byKey(const Key('backup-progress-slot')))
        .width;
    final double cardWidth = tester
        .getRect(find.byKey(const Key('computer-backup-settings')))
        .width;
    expect(progressWidth, closeTo(cardWidth - 28, 0.1));

    snapshots.value = LanBackupSnapshot(
      endpoint: snapshots.value.endpoint,
      connectionStatus: LanConnectionStatus.connected,
      summary: const LanBackupSummary(
        revision: 2,
        completedRevision: 1,
        totalCount: 1,
        completedCount: 1,
      ),
    );
    await tester.pumpAndSettle();
    expect(remoteLoadCount, 2);
  });

  testWidgets('电脑重新上线后自动刷新远程历史', (WidgetTester tester) async {
    final LanBackupEndpoint endpoint = LanBackupEndpoint(
      baseUri: Uri.parse('http://192.168.1.20:5280'),
      accessKey: '',
      computerId: 'computer-1',
      computerName: '电脑',
    );
    final ValueNotifier<LanBackupSnapshot> snapshots =
        ValueNotifier<LanBackupSnapshot>(
          LanBackupSnapshot(
            endpoint: endpoint,
            connectionStatus: LanConnectionStatus.connected,
          ),
        );
    addTearDown(snapshots.dispose);
    int remoteLoadCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: snapshots.value,
          backupListenable: snapshots,
          backupSnapshotProvider: () => snapshots.value,
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async {
                remoteLoadCount++;
                return RemoteRecordingPage(
                  data: <RemoteRecording>[
                    RemoteRecording(
                      id: 99,
                      trackingNumber: 'REMOTE-99',
                      startedAt: DateTime(2026, 7, 26, 12),
                      duration: const Duration(seconds: 5),
                      sourceType: 'external',
                      sourceDeviceId: 'phone-2',
                      sourceDeviceName: '手机2',
                      sourceSessionId: 'session-99',
                      contentSha256: 'sha-99',
                      playUri: Uri.parse(
                        'http://192.168.1.20:5280/api/videos/99/play',
                      ),
                    ),
                  ],
                  page: page,
                  pageSize: pageSize,
                  total: 1,
                  deviceTotal: 0,
                );
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(remoteLoadCount, 1);

    snapshots.value = LanBackupSnapshot(
      endpoint: endpoint,
      connectionStatus: LanConnectionStatus.offline,
    );
    await tester.pump();
    snapshots.value = LanBackupSnapshot(
      endpoint: endpoint,
      connectionStatus: LanConnectionStatus.connected,
    );
    await tester.pumpAndSettle();

    expect(remoteLoadCount, 2);
    expect(find.text('手机2'), findsOneWidget);
  });

  testWidgets('管理模式可多选并确认删除录像', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    const MethodChannel thumbnailChannel = MethodChannel(
      'app.packingproof.mobile/recording_thumbnail',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(thumbnailChannel, (_) async => null);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(thumbnailChannel, null),
    );
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final File localVideo = File('pubspec.yaml').absolute;
    Set<String>? deletedIds;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            RecordingSession(
              id: 'clip-1',
              filePath: localVideo.path,
              startedAt: startedAt,
              endedAt: startedAt.add(const Duration(seconds: 8)),
              markers: <BarcodeMarker>[
                BarcodeMarker(
                  code: 'JT1234567890',
                  occurredAt: startedAt,
                  offset: Duration.zero,
                ),
              ],
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (Set<String> ids) async {
            deletedIds = ids;
          },
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    await tester.drag(find.byType(ListView), const Offset(0, -520));
    await tester.pump();
    await tester.tap(find.text('JT1234567890'));
    await tester.pump();

    expect(find.text('已选 1 项'), findsOneWidget);
    await tester.tap(find.byKey(const Key('delete-selected-recordings')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('应用会按保留策略自动清理录像，一般无需手动删除。删除后无法恢复'), findsOneWidget);
    expect(find.textContaining('共享同一录像文件'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, '仍要删除'));
    await tester.pump(const Duration(milliseconds: 400));

    expect(deletedIds, <String>{'clip-1'});
    expect(find.text('JT1234567890'), findsNothing);
  });

  testWidgets('日期筛选面板提供快捷项和自定义范围', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            RecordingSession(
              id: 'clip-1',
              filePath: 'pubspec.yaml',
              startedAt: startedAt,
              endedAt: startedAt.add(const Duration(seconds: 8)),
              markers: <BarcodeMarker>[
                BarcodeMarker(
                  code: 'JT1234567890',
                  occurredAt: startedAt,
                  offset: Duration.zero,
                ),
              ],
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.byKey(const Key('recording-date-filter')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('recording-date-filter')));
    await tester.pumpAndSettle();
    for (final String label in <String>[
      '全部日期',
      '今天',
      '最近7天',
      '最近30天',
      '自定义范围',
    ]) {
      expect(find.text(label), findsAtLeastNWidgets(1));
    }
  });

  testWidgets('选择最近7天只显示该日期范围内的录像（含电脑录像）', (WidgetTester tester) async {
    final DateTime now = DateTime.now();
    final DateTime today = DateTime(now.year, now.month, now.day, 10);
    final DateTime old = today.subtract(const Duration(days: 30));
    final RemoteRecording remoteToday = RemoteRecording(
      id: 11,
      trackingNumber: 'REMOTE-TODAY',
      startedAt: today.add(const Duration(hours: 1)),
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: '',
      sourceDeviceName: '',
      sourceSessionId: '',
      contentSha256: '',
      playUri: Uri.parse('http://192.168.1.20/video/11'),
    );
    final RemoteRecording remoteOld = RemoteRecording(
      id: 12,
      trackingNumber: 'REMOTE-OLD',
      startedAt: old,
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: '',
      sourceDeviceName: '',
      sourceSessionId: '',
      contentSha256: '',
      playUri: Uri.parse('http://192.168.1.20/video/12'),
    );
    RecordingSession session(String id, String code, DateTime startedAt) =>
        RecordingSession(
          id: id,
          filePath: 'pubspec.yaml',
          startedAt: startedAt,
          endedAt: startedAt.add(const Duration(seconds: 8)),
          markers: <BarcodeMarker>[
            BarcodeMarker(
              code: code,
              occurredAt: startedAt,
              offset: Duration.zero,
            ),
          ],
        );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            session('today', 'LOCAL-TODAY', today),
            session('old', 'LOCAL-OLD', old),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1
                    ? <RemoteRecording>[remoteToday, remoteOld]
                    : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 2,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('LOCAL-TODAY'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('LOCAL-TODAY'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('LOCAL-OLD'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('LOCAL-OLD'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('REMOTE-OLD'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('REMOTE-OLD'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, 2000));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('recording-date-filter')),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('recording-date-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('最近7天'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('LOCAL-TODAY'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('LOCAL-TODAY'), findsOneWidget);
    expect(find.text('REMOTE-TODAY'), findsOneWidget);
    expect(find.text('LOCAL-OLD'), findsNothing);
    expect(find.text('REMOTE-OLD'), findsNothing);
  });

  testWidgets('自定义日期范围过滤只显示范围内的录像（含电脑录像）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final DateTime now = DateTime.now();
    final DateTime today = DateTime(now.year, now.month, now.day, 10);
    final DateTime yesterday = today.subtract(const Duration(days: 1));
    final RemoteRecording remoteToday = RemoteRecording(
      id: 21,
      trackingNumber: 'REMOTE-CUSTOM-TODAY',
      startedAt: today.add(const Duration(hours: 1)),
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: '',
      sourceDeviceName: '',
      sourceSessionId: '',
      contentSha256: '',
      playUri: Uri.parse('http://192.168.1.20/video/21'),
    );
    final RemoteRecording remoteYesterday = RemoteRecording(
      id: 22,
      trackingNumber: 'REMOTE-CUSTOM-OLD',
      startedAt: yesterday,
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: '',
      sourceDeviceName: '',
      sourceSessionId: '',
      contentSha256: '',
      playUri: Uri.parse('http://192.168.1.20/video/22'),
    );
    RecordingSession session(String id, String code, DateTime startedAt) =>
        RecordingSession(
          id: id,
          filePath: 'pubspec.yaml',
          startedAt: startedAt,
          endedAt: startedAt.add(const Duration(seconds: 8)),
          markers: <BarcodeMarker>[
            BarcodeMarker(
              code: code,
              occurredAt: startedAt,
              offset: Duration.zero,
            ),
          ],
        );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            session('today', 'LOCAL-CUSTOM-TODAY', today),
            session('yesterday', 'LOCAL-CUSTOM-OLD', yesterday),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1
                    ? <RemoteRecording>[remoteToday, remoteYesterday]
                    : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 2,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('recording-date-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义范围'));
    await tester.pumpAndSettle();

    // 日历初始显示当前月；同一天点两次作为起止日期，保存后即为“今天”范围。
    await tester.tap(find.text('${today.day}').first);
    await tester.pump();
    await tester.tap(find.text('${today.day}').first);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('LOCAL-CUSTOM-TODAY'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('LOCAL-CUSTOM-TODAY'), findsOneWidget);
    expect(find.text('REMOTE-CUSTOM-TODAY'), findsOneWidget);
    expect(find.text('LOCAL-CUSTOM-OLD'), findsNothing);
    expect(find.text('REMOTE-CUSTOM-OLD'), findsNothing);
  });

  testWidgets('混选按勾选顺序复制时间戳和单号，仅单号去重', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    RecordingSession session(String id, String code) => RecordingSession(
      id: id,
      filePath: 'pubspec.yaml',
      startedAt: startedAt,
      endedAt: startedAt.add(const Duration(seconds: 8)),
      markers: code.isEmpty
          ? const <BarcodeMarker>[]
          : <BarcodeMarker>[
              BarcodeMarker(
                code: code,
                occurredAt: startedAt,
                offset: Duration.zero,
              ),
            ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            session('clip-1', 'A-1111'),
            session('clip-2', 'A-1111'),
            session('clip-3', 'B-2222'),
            session('clip-4', ''),
            session('clip-5', ''),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    await tester.tap(find.text('A-1111').first);
    await tester.pump();
    expect(find.text('已选 1 项'), findsOneWidget);
    await tester.tap(find.text('A-1111').last);
    await tester.pump();
    expect(find.text('已选 2 项'), findsOneWidget);
    await tester.tap(find.text('20260718_120000').first);
    await tester.pump();
    expect(find.text('已选 3 项'), findsOneWidget);
    await tester.tap(find.text('B-2222'));
    await tester.pump();

    await tester.tap(find.text('20260718_120000').last);
    await tester.pump();
    expect(find.text('已选 5 项'), findsOneWidget);
    expect(find.text('复制所选'), findsOneWidget);
    await tester.tap(find.byKey(const Key('copy-selected-tracking-numbers')));
    await tester.pump(const Duration(milliseconds: 300));

    expect(copied, 'A-1111\n20260718_120000\nB-2222\n20260718_120000');
    expect(find.text('已复制 2 个单号、2 个时间戳（重复单号 1 行）'), findsOneWidget);
  });

  testWidgets('无单号时复制列表显示的开录时间戳', (WidgetTester tester) async {
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            RecordingSession(
              id: 'clip-1',
              filePath: 'pubspec.yaml',
              startedAt: startedAt,
              endedAt: startedAt.add(const Duration(seconds: 8)),
              markers: const <BarcodeMarker>[],
            ),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    await tester.drag(find.byType(ListView), const Offset(0, -520));
    await tester.pump();
    await tester.tap(find.text('20260718_120000'));
    await tester.pump();

    expect(find.text('已选 1 项'), findsOneWidget);
    await tester.tap(find.byKey(const Key('copy-selected-tracking-numbers')));
    await tester.pump(const Duration(milliseconds: 300));

    expect(copied, '20260718_120000');
    expect(find.text('已复制 1 个时间戳'), findsOneWidget);
  });

  testWidgets('未连接电脑时后台通知不会重置历史页', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<RecordingSession> all = List<RecordingSession>.generate(
      12,
      (int index) => _session(
        'clip-$index',
        'NO-${index + 1}',
        startedAt.subtract(Duration(minutes: index)),
        filePath: 'pubspec.yaml',
      ),
    );
    final ChangeNotifier notifier = ChangeNotifier();
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: all,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupListenable: notifier,
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                DateTime? start,
                DateTime? end,
              }) async {
                final int start = (page - 1) * pageSize;
                return LocalRecordingPage(
                  data: start >= all.length
                      ? const <RecordingSession>[]
                      : all.skip(start).take(pageSize).toList(growable: false),
                  page: page,
                  pageSize: pageSize,
                  total: all.length,
                );
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3 页'), findsOneWidget);
    expect(find.text('NO-6'), findsOneWidget);

    for (int i = 0; i < 3; i++) {
      notifier.notifyListeners();
      await tester.pump();
    }
    expect(find.text('2 / 3 页'), findsOneWidget);
    expect(find.text('NO-6'), findsOneWidget);
  });

  testWidgets('自动备份完成通知不会把历史翻页重置到首页', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 8, 23, 12);
    final List<RecordingSession> all = List<RecordingSession>.generate(
      12,
      (int index) => _session(
        'backup-page-$index',
        'BACKUP-${index + 1}',
        startedAt.subtract(Duration(minutes: index)),
        filePath: 'pubspec.yaml',
      ),
    );
    final LanBackupEndpoint endpoint = LanBackupEndpoint(
      baseUri: Uri.parse('http://192.168.1.20:5280'),
      accessKey: '',
      computerId: 'computer-1',
      computerName: '电脑',
    );
    final ValueNotifier<LanBackupSnapshot> snapshots =
        ValueNotifier<LanBackupSnapshot>(
          LanBackupSnapshot(
            endpoint: endpoint,
            connectionStatus: LanConnectionStatus.connected,
            summary: const LanBackupSummary(revision: 1),
          ),
        );
    addTearDown(snapshots.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: all,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: snapshots.value,
          backupListenable: snapshots,
          backupSnapshotProvider: () => snapshots.value,
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                DateTime? start,
                DateTime? end,
              }) async {
                final int offset = (page - 1) * pageSize;
                return LocalRecordingPage(
                  data: all.skip(offset).take(pageSize).toList(growable: false),
                  page: page,
                  pageSize: pageSize,
                  total: all.length,
                );
              },
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 0,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3 页'), findsOneWidget);

    snapshots.value = LanBackupSnapshot(
      endpoint: endpoint,
      connectionStatus: LanConnectionStatus.connected,
      summary: const LanBackupSummary(
        revision: 2,
        completedRevision: 1,
        completedCount: 1,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('2 / 3 页'), findsOneWidget);
    expect(find.text('BACKUP-6'), findsOneWidget);
  });

  testWidgets('隐藏页收到非备份通知时不触发重建', (WidgetTester tester) async {
    final ChangeNotifier notifier = ChangeNotifier();
    addTearDown(notifier.dispose);
    const LanBackupSnapshot snapshot = LanBackupSnapshot();
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          mode: RecordingsScreenMode.settings,
          active: false,
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: snapshot,
          backupListenable: notifier,
          backupSnapshotProvider: () => snapshot,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);

    notifier.notifyListeners();

    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  for (final connected in [false, true]) {
    testWidgets('历史切回只更新变动的本地页，保留缓存并忽略迟到结果 connected=$connected', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final old = _session('old', 'OLD-001', DateTime(2026, 8, 23));
      final recent = _session('recent', 'RECENT-002', DateTime(2026, 8, 24));
      final latest = _session('latest', 'LATEST-003', DateTime(2026, 8, 25));
      var calls = 0;
      var jobCalls = 0;
      final pending = Completer<LocalRecordingPage>();
      LocalRecordingPage result(RecordingSession row) => LocalRecordingPage(
        data: [row],
        page: 1,
        pageSize: 5,
        total: 1,
        availableFileBytesById: {row.id: 123},
      );
      Widget screen(bool active, RecordingSession row) => MaterialApp(
        home: RecordingsScreen(
          active: active,
          sessions: [row],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: connected
                ? LanBackupEndpoint(
                    baseUri: Uri.parse('http://localhost'),
                    accessKey: '',
                    computerId: 'host',
                    computerName: '电脑',
                  )
                : null,
            connectionStatus: connected
                ? LanConnectionStatus.connected
                : LanConnectionStatus.disconnected,
          ),
          onLoadRemoteRecordings: ({
            required page, required pageSize, keyword = '', operationMode,
          }) async => RemoteRecordingPage(
            data: [
              RemoteRecording(
                id: 1,
                trackingNumber: 'HOST-001',
                startedAt: DateTime(2026, 8, 20),
                duration: const Duration(seconds: 8),
                sourceType: 'computer',
                sourceDeviceId: 'host',
                sourceDeviceName: '电脑',
                sourceSessionId: 'host-1',
                contentSha256: 'sha',
                playUri: Uri.parse('http://localhost/play'),
              ),
            ],
            page: page,
            pageSize: pageSize,
            total: 1,
            deviceTotal: 1,
          ),
          onLoadBackupJobsForPaths: (paths) async {
            jobCalls++;
            return _backupJobsForPaths(requestedPaths: paths, jobs: const []);
          },
          onLoadLocalRecordings: ({
            required page, required pageSize, keyword = '', operationMode,
            DateTime? start, DateTime? end,
          }) async {
            calls++;
            return row == recent ? pending.future : result(row);
          },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      );

      await tester.pumpWidget(screen(true, old));
      await tester.pumpAndSettle();
      expect(find.text('OLD-001'), findsOneWidget);
      if (connected) expect(find.text('HOST-001'), findsOneWidget);
      await tester.pumpWidget(screen(false, old));
      await tester.pumpWidget(screen(true, old));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(jobCalls, 1);
      await tester.pumpWidget(screen(false, recent));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(jobCalls, 1);
      await tester.pumpWidget(screen(true, recent));
      await tester.pump();
      expect(calls, 2);
      expect(find.text('OLD-001'), findsOneWidget);
      await tester.pumpWidget(screen(true, latest));
      await tester.pumpAndSettle();
      expect(find.text('LATEST-003'), findsOneWidget);
      pending.complete(result(recent));
      await tester.pumpAndSettle();
      expect(calls, 3);
      expect(find.text('LATEST-003'), findsOneWidget);
      expect(find.text('RECENT-002'), findsNothing);
    });
  }

  testWidgets('稳定的数万级控制器快照不重复查询本地历史', (WidgetTester tester) async {
    final DateTime startedAt = DateTime(2026, 8, 23, 12);
    final RecordingSession session = _session(
      'stable-session',
      'STABLE-001',
      startedAt,
      filePath: 'pubspec.yaml',
    );
    final List<RecordingSession> stableSessions =
        List<RecordingSession>.unmodifiable(<RecordingSession>[session]);
    final Set<int> stableHiddenIds = Set<int>.unmodifiable(<int>{
      for (var id = 0; id < 50000; id++) id,
    });
    var localQueryCount = 0;

    Widget buildScreen() => MaterialApp(
      home: RecordingsScreen(
        sessions: stableSessions,
        hiddenRemoteRecordingIds: stableHiddenIds,
        workMode: WorkMode.continuousScan,
        speechEnabled: true,
        maxVolumeEnabled: true,
        onLoadLocalRecordings:
            ({
              required page,
              required pageSize,
              keyword = '',
              operationMode,
              DateTime? start,
              DateTime? end,
            }) async {
              localQueryCount++;
              return LocalRecordingPage(
                data: <RecordingSession>[session],
                page: page,
                pageSize: pageSize,
                total: 1,
              );
            },
        onWorkModeChanged: (_) async {},
        onSpeechEnabledChanged: (_) async {},
        onMaxVolumeEnabledChanged: (_) async {},
        onSpeechPreview: () async {},
        onSessionUpdated: (_) async {},
        onDeleteSessions: (_) async {},
      ),
    );

    await tester.pumpWidget(buildScreen());
    await tester.pumpAndSettle();
    expect(localQueryCount, 1);

    await tester.pumpWidget(buildScreen());
    await tester.pumpAndSettle();

    expect(localQueryCount, 1);
  });

  testWidgets('电脑断开时才重置历史页', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<RecordingSession> all = List<RecordingSession>.generate(
      12,
      (int index) => _session(
        'clip-$index',
        'NO-${index + 1}',
        startedAt.subtract(Duration(minutes: index)),
        filePath: 'pubspec.yaml',
      ),
    );
    final ChangeNotifier notifier = ChangeNotifier();
    LanBackupSnapshot snapshot = LanBackupSnapshot(
      endpoint: LanBackupEndpoint(
        baseUri: Uri.parse('http://192.168.1.20:5280'),
        accessKey: '',
        computerId: 'computer-1',
        computerName: '电脑',
      ),
      connectionStatus: LanConnectionStatus.connected,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: all,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: snapshot,
          backupSnapshotProvider: () => snapshot,
          backupListenable: notifier,
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                DateTime? start,
                DateTime? end,
              }) async {
                final int start = (page - 1) * pageSize;
                return LocalRecordingPage(
                  data: start >= all.length
                      ? const <RecordingSession>[]
                      : all.skip(start).take(pageSize).toList(growable: false),
                  page: page,
                  pageSize: pageSize,
                  total: all.length,
                );
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3 页'), findsOneWidget);

    notifier.notifyListeners();
    await tester.pump();
    expect(find.text('2 / 3 页'), findsOneWidget);

    snapshot = const LanBackupSnapshot(
      connectionStatus: LanConnectionStatus.disconnected,
    );
    notifier.notifyListeners();
    await tester.pump();
    expect(find.text('1 / 3 页'), findsOneWidget);
    expect(find.text('NO-1'), findsOneWidget);
  });

  testWidgets('电脑重连不会把历史页拉回第一页', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<RecordingSession> all = List<RecordingSession>.generate(
      12,
      (int index) => _session(
        'clip-$index',
        'NO-${index + 1}',
        startedAt.subtract(Duration(minutes: index)),
        filePath: 'pubspec.yaml',
      ),
    );
    final ChangeNotifier notifier = ChangeNotifier();
    LanBackupSnapshot snapshot = LanBackupSnapshot(
      endpoint: LanBackupEndpoint(
        baseUri: Uri.parse('http://192.168.1.20:5280'),
        accessKey: '',
        computerId: 'computer-1',
        computerName: '电脑',
      ),
      connectionStatus: LanConnectionStatus.connected,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: all,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: snapshot,
          backupSnapshotProvider: () => snapshot,
          backupListenable: notifier,
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                DateTime? start,
                DateTime? end,
              }) async {
                final int start = (page - 1) * pageSize;
                return LocalRecordingPage(
                  data: start >= all.length
                      ? const <RecordingSession>[]
                      : all.skip(start).take(pageSize).toList(growable: false),
                  page: page,
                  pageSize: pageSize,
                  total: all.length,
                );
              },
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => const RemoteRecordingPage.empty(),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3 页'), findsOneWidget);

    // 手动上传会顺带探测主机：连接状态会走 连接中 → 已连接，不能因此回到第一页。
    snapshot = snapshot.copyWith(
      connectionStatus: LanConnectionStatus.connecting,
    );
    notifier.notifyListeners();
    await tester.pump();
    snapshot = snapshot.copyWith(
      connectionStatus: LanConnectionStatus.connected,
    );
    notifier.notifyListeners();
    await tester.pumpAndSettle();

    expect(find.text('2 / 3 页'), findsOneWidget);
    expect(find.text('NO-6'), findsOneWidget);
  });

  testWidgets('长按录像行进入管理模式并选中该行', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
            _session('clip-2', 'B-2222', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.longPress(find.text('B-2222'));
    await tester.pump();

    expect(find.text('已选 1 项'), findsOneWidget);
    expect(
      find.byKey(const Key('exit-managing-appbar-button')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('share-selected-recordings')), findsOneWidget);
    expect(find.byType(Checkbox), findsNWidgets(2));
    await tester.tap(find.text('A-1111'));
    await tester.pump();
    expect(find.text('已选 2 项'), findsOneWidget);
  });

  testWidgets('长按本地行后目标行仍保留在当前页', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<RecordingSession> all = List<RecordingSession>.generate(
      12,
      (int index) => _session(
        'clip-$index',
        'NO-${index + 1}',
        startedAt.subtract(Duration(minutes: index)),
        filePath: 'pubspec.yaml',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: all,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                DateTime? start,
                DateTime? end,
              }) async {
                final int start = (page - 1) * pageSize;
                return LocalRecordingPage(
                  data: start >= all.length
                      ? const <RecordingSession>[]
                      : all.skip(start).take(pageSize).toList(growable: false),
                  page: page,
                  pageSize: pageSize,
                  total: all.length,
                );
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('NO-6'), findsOneWidget);
    await tester.longPress(find.text('NO-6'));
    await tester.pump();

    expect(find.text('已选 1 项'), findsOneWidget);
    expect(find.text('NO-6'), findsOneWidget);
    expect(find.text('全部来源'), findsOneWidget);
  });

  testWidgets('长按电脑录像可进入管理并复制单号', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final RemoteRecording remote = RemoteRecording(
      id: 11,
      trackingNumber: 'REMOTE-1',
      startedAt: startedAt,
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: 'computer-1',
      sourceDeviceName: '电脑',
      sourceSessionId: '',
      contentSha256: 'sha',
      playUri: Uri.parse('http://192.168.1.20/video/11'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1
                    ? <RemoteRecording>[remote]
                    : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 1,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('REMOTE-1'));
    await tester.pump();

    expect(find.text('已选 1 项'), findsOneWidget);
    expect(find.byType(Checkbox), findsOneWidget);
    expect(find.text('REMOTE-1'), findsOneWidget);
    await tester.tap(find.byKey(const Key('copy-selected-tracking-numbers')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(copied, 'REMOTE-1');
    expect(find.text('已复制 1 个单号'), findsOneWidget);
  });

  testWidgets('只选电脑录像时删除给出提示', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final RemoteRecording remote = RemoteRecording(
      id: 11,
      trackingNumber: 'REMOTE-1',
      startedAt: startedAt,
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: 'computer-1',
      sourceDeviceName: '电脑',
      sourceSessionId: '',
      contentSha256: 'sha',
      playUri: Uri.parse('http://192.168.1.20/video/11'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1
                    ? <RemoteRecording>[remote]
                    : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 1,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('REMOTE-1'));
    await tester.pump();
    expect(find.text('已选 1 项'), findsOneWidget);

    await tester.tap(find.byKey(const Key('delete-selected-recordings')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('电脑录像可复制单号或时间戳，无法删除'), findsOneWidget);
  });

  testWidgets('混合选择删除时只删除本机录像并说明', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final RemoteRecording remote = RemoteRecording(
      id: 11,
      trackingNumber: 'REMOTE-1',
      startedAt: startedAt.subtract(const Duration(minutes: 1)),
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: 'computer-1',
      sourceDeviceName: '电脑',
      sourceSessionId: '',
      contentSha256: 'sha',
      playUri: Uri.parse('http://192.168.1.20/video/11'),
    );
    Set<String>? deletedIds;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1
                    ? <RemoteRecording>[remote]
                    : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 1,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (Set<String> ids) async {
            deletedIds = ids;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('REMOTE-1'));
    await tester.pump();
    await tester.tap(find.text('A-1111'));
    await tester.pump();
    expect(find.text('已选 2 项'), findsOneWidget);

    await tester.tap(find.byKey(const Key('delete-selected-recordings')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('仅删除本机录像，电脑录像不会删除'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '仍要删除'));
    await tester.pump(const Duration(milliseconds: 400));

    expect(deletedIds, <String>{'clip-1'});
  });

  testWidgets('每页条数下拉使用显式配色', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: List<RecordingSession>.generate(
            12,
            (int index) => _session(
              'clip-$index',
              'NO-${index + 1}',
              startedAt.subtract(Duration(minutes: index)),
            ),
          ),
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.byKey(const Key('recording-page-size-selector')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    final Finder selector = find.byKey(
      const Key('recording-page-size-selector'),
    );
    final DropdownButton<int> dropdown = tester.widget<DropdownButton<int>>(
      selector,
    );
    final ColorScheme colors = Theme.of(tester.element(selector)).colorScheme;
    expect(dropdown.style?.color, colors.onSurface);
    expect(dropdown.dropdownColor, colors.surfaceContainerHigh);
  });

  testWidgets('管理模式不切换来源筛选', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    expect(find.text('全部来源'), findsOneWidget);
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    expect(find.text('全部来源'), findsOneWidget);
    await tester.tap(find.byKey(const Key('exit-managing-appbar-button')));
    await tester.pump();
    expect(find.text('全部来源'), findsOneWidget);
    expect(find.text('管理'), findsOneWidget);
  });

  testWidgets('管理模式底部操作栏单行承载复制、分享与删除', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
            _session('clip-2', 'B-2222', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();

    expect(
      tester.widget(find.byKey(const Key('exit-managing-appbar-button'))),
      isA<IconButton>(),
    );
    final ColorScheme colors = Theme.of(
      tester.element(find.byKey(const Key('manage-bottom-bar'))),
    ).colorScheme;
    final Container bottomBar = tester.widget<Container>(
      find.byKey(const Key('manage-bottom-bar')),
    );
    expect(
      (bottomBar.decoration! as BoxDecoration).color,
      colors.surfaceContainerLow,
    );
    expect(
      tester.widget(find.byKey(const Key('select-all-recordings-button'))),
      isA<TextButton>(),
    );
    final Finder copy = find.byKey(const Key('copy-selected-tracking-numbers'));
    final Finder share = find.byKey(const Key('share-selected-recordings'));
    final Finder delete = find.byKey(const Key('delete-selected-recordings'));
    expect(copy, findsOneWidget);
    expect(share, findsOneWidget);
    expect(delete, findsOneWidget);
    expect(tester.widget(copy), isA<FilledButton>());
    expect(tester.widget(share), isA<FilledButton>());
    expect(tester.widget(delete), isA<FilledButton>());
    final double rowCenter = tester.getCenter(copy).dy;
    expect(tester.getCenter(share).dy, closeTo(rowCenter, 0.01));
    expect(tester.getCenter(delete).dy, closeTo(rowCenter, 0.01));
    expect(tester.getCenter(copy).dx, lessThan(tester.getCenter(share).dx));
    expect(tester.getCenter(share).dx, lessThan(tester.getCenter(delete).dx));

    await tester.tap(find.text('全选本页'));
    await tester.pump();
    expect(find.text('取消全选'), findsOneWidget);
    expect(find.text('已选 2 项'), findsOneWidget);

    await tester.tap(find.byKey(const Key('exit-managing-appbar-button')));
    await tester.pump();
    expect(find.text('管理'), findsOneWidget);
  });

  testWidgets('管理模式下分享入口弹出分享选项且空选择时禁用', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();

    final Finder share = find.byKey(const Key('share-selected-recordings'));
    expect(tester.widget<FilledButton>(share).onPressed, isNull);

    await tester.tap(find.text('全选本页'));
    await tester.pump();
    expect(tester.widget<FilledButton>(share).onPressed, isNotNull);

    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('share-option-apps')), findsOneWidget);
    expect(find.text('分享给其他应用'), findsOneWidget);
    // 测试宿主不是 Android/iOS，相册入口按能力隐藏
    expect(find.byKey(const Key('share-option-gallery')), findsNothing);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('share-option-apps')), findsNothing);
  });

  testWidgets('全选本页按页叠加选择', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final List<RecordingSession> all = List<RecordingSession>.generate(
      12,
      (int index) => _session(
        'clip-$index',
        'NO-${index + 1}',
        startedAt.subtract(Duration(minutes: index)),
        filePath: 'pubspec.yaml',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: all,
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onLoadLocalRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
                DateTime? start,
                DateTime? end,
              }) async {
                final int start = (page - 1) * pageSize;
                return LocalRecordingPage(
                  data: start >= all.length
                      ? const <RecordingSession>[]
                      : all.skip(start).take(pageSize).toList(growable: false),
                  page: page,
                  pageSize: pageSize,
                  total: all.length,
                );
              },
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    expect(find.text('1 / 3 页'), findsOneWidget);

    await tester.tap(find.text('全选本页'));
    await tester.pump();
    expect(find.text('已选 5 项'), findsOneWidget);
    expect(find.text('取消全选'), findsOneWidget);

    await tester.tap(find.byKey(const Key('recording-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3 页'), findsOneWidget);
    expect(find.text('已选 5 项'), findsOneWidget);

    await tester.tap(find.text('全选本页'));
    await tester.pump();
    expect(find.text('已选 10 项'), findsOneWidget);
    expect(find.text('取消全选'), findsOneWidget);
  });

  testWidgets('只有电脑录像时也显示管理入口', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final RemoteRecording remote = RemoteRecording(
      id: 11,
      trackingNumber: 'REMOTE-1',
      startedAt: startedAt,
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: 'computer-1',
      sourceDeviceName: '电脑',
      sourceSessionId: '',
      contentSha256: 'sha',
      playUri: Uri.parse('http://192.168.1.20/video/11'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: const <RecordingSession>[],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1
                    ? <RemoteRecording>[remote]
                    : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 1,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manage-recordings-button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    expect(
      find.byKey(const Key('exit-managing-appbar-button')),
      findsOneWidget,
    );
  });

  testWidgets('管理模式隐藏统计与电脑备份卡片', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
            _session('clip-2', 'B-2222', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    expect(find.text('本机今日'), findsOneWidget);
    expect(find.text('电脑备份'), findsOneWidget);

    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    expect(find.text('本机今日'), findsNothing);
    expect(find.text('电脑备份'), findsNothing);
    expect(find.text('A-1111'), findsOneWidget);
  });

  testWidgets('应用主题下进入管理模式不触发无界宽度布局异常', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        theme: PackingProofTheme.light(),
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    expect(find.byKey(const Key('share-selected-recordings')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('嵌入父页面时管理模式顶部可退出且底部操作栏可见', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: IndexedStack(
            index: 0,
            children: <Widget>[
              RecordingsScreen(
                sessions: <RecordingSession>[
                  _session(
                    'clip-1',
                    'A-1111',
                    startedAt,
                    filePath: 'pubspec.yaml',
                  ),
                ],
                workMode: WorkMode.continuousScan,
                speechEnabled: true,
                maxVolumeEnabled: true,
                onWorkModeChanged: (_) async {},
                onSpeechEnabledChanged: (_) async {},
                onMaxVolumeEnabledChanged: (_) async {},
                onSpeechPreview: () async {},
                onSessionUpdated: (_) async {},
                onDeleteSessions: (_) async {},
              ),
              const SizedBox.shrink(),
            ],
          ),
          bottomNavigationBar: const SizedBox(height: 56),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();

    final Finder appbarExit = find.byKey(
      const Key('exit-managing-appbar-button'),
    );
    final Finder bottomShare = find.byKey(
      const Key('share-selected-recordings'),
    );
    expect(appbarExit, findsOneWidget);
    expect(bottomShare, findsOneWidget);
    expect(tester.getCenter(bottomShare).dy, greaterThan(1000));

    await tester.tap(appbarExit);
    await tester.pump();
    expect(find.byKey(const Key('manage-recordings-button')), findsOneWidget);
  });

  testWidgets('管理入口与搜索框收纳在录像记录区块', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('管理')),
      findsNothing,
    );
    final Rect titleRect = tester.getRect(find.text('录像记录'));
    final Rect manageRect = tester.getRect(
      find.byKey(const Key('manage-recordings-button')),
    );
    final double searchTop = tester
        .getTopLeft(find.byKey(const Key('recording-search')))
        .dy;
    final double filterTop = tester
        .getTopLeft(find.byKey(const Key('recording-source-filter')))
        .dy;
    expect(manageRect.left, greaterThanOrEqualTo(titleRect.right));
    expect(searchTop, greaterThan(manageRect.bottom));
    expect(filterTop, greaterThan(searchTop));
  });

  testWidgets('管理模式复选框使用紧凑尺寸', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
            _session('clip-2', 'B-2222', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    final Checkbox checkbox = tester.widget<Checkbox>(
      find.byType(Checkbox).first,
    );
    expect(checkbox.materialTapTargetSize, MaterialTapTargetSize.shrinkWrap);
    expect(checkbox.visualDensity, VisualDensity.compact);
  });

  testWidgets('没有其他设备录像时不显示来源标签', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: const LanBackupSnapshot(
            deviceId: 'phone-1',
            deviceName: '手机1',
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('recording-source-chip')), findsNothing);
    await tester.tap(find.byKey(const Key('recording-source-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本地').last);
    await tester.pump();
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recording-source-chip')), findsNothing);
  });

  testWidgets('本地筛选只有本机录像时不显示来源标签', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
            deviceId: 'phone-1',
            deviceName: '手机1',
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('recording-source-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本地').last);
    await tester.pump();
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recording-source-chip')), findsNothing);
  });

  testWidgets('有电脑录像时显示来源标签', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    final RemoteRecording computerRecording = RemoteRecording(
      id: 1,
      trackingNumber: 'PC-001',
      startedAt: startedAt.subtract(const Duration(minutes: 1)),
      duration: const Duration(seconds: 5),
      sourceType: 'pc',
      sourceDeviceId: 'computer-1',
      sourceDeviceName: '仓库电脑',
      sourceSessionId: '',
      contentSha256: 'pc-sha',
      playUri: Uri.parse('http://192.168.1.20/api/videos/1/play'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '仓库电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
            deviceId: 'phone-1',
            deviceName: '手机1',
          ),
          onLoadRemoteRecordings:
              ({
                required page,
                required pageSize,
                keyword = '',
                operationMode,
              }) async => RemoteRecordingPage(
                data: page == 1
                    ? <RemoteRecording>[computerRecording]
                    : const <RemoteRecording>[],
                page: page,
                pageSize: pageSize,
                total: 1,
                deviceTotal: 0,
              ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recording-source-chip')), findsNWidgets(2));
  });

  testWidgets('未连接或电脑离线时不显示刷新按钮和来源标签', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    Widget build(LanBackupSnapshot snapshot, Key key) => MaterialApp(
      home: RecordingsScreen(
        key: key,
        sessions: <RecordingSession>[
          _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
        ],
        workMode: WorkMode.continuousScan,
        speechEnabled: true,
        maxVolumeEnabled: true,
        backupSnapshot: snapshot,
        onWorkModeChanged: (_) async {},
        onSpeechEnabledChanged: (_) async {},
        onMaxVolumeEnabledChanged: (_) async {},
        onSpeechPreview: () async {},
        onSessionUpdated: (_) async {},
        onDeleteSessions: (_) async {},
      ),
    );
    final LanBackupEndpoint endpoint = LanBackupEndpoint(
      baseUri: Uri.parse('http://192.168.1.20:5280'),
      accessKey: '',
      computerId: 'computer-1',
      computerName: '电脑',
    );

    await tester.pumpWidget(
      build(const LanBackupSnapshot(), const ValueKey<String>('none')),
    );
    await tester.pump();
    expect(find.byKey(const Key('refresh-recordings-button')), findsNothing);
    expect(find.byKey(const Key('recording-source-chip')), findsNothing);

    await tester.pumpWidget(
      build(
        LanBackupSnapshot(
          endpoint: endpoint,
          connectionStatus: LanConnectionStatus.offline,
        ),
        const ValueKey<String>('offline'),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('refresh-recordings-button')), findsNothing);
    expect(find.byKey(const Key('recording-source-chip')), findsNothing);

    await tester.pumpWidget(
      build(
        LanBackupSnapshot(
          endpoint: endpoint,
          connectionStatus: LanConnectionStatus.connected,
        ),
        const ValueKey<String>('connected'),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('refresh-recordings-button')), findsOneWidget);
    expect(find.byKey(const Key('recording-source-chip')), findsNothing);
  });

  testWidgets('刷新按钮位于录像记录标题右侧', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    final Rect refreshRect = tester.getRect(
      find.byKey(const Key('refresh-recordings-button')),
    );
    final Rect titleRect = tester.getRect(find.text('录像记录'));
    final Rect manageRect = tester.getRect(
      find.byKey(const Key('manage-recordings-button')),
    );
    expect(titleRect.left, lessThan(30));
    expect((refreshRect.left - titleRect.right).abs(), lessThanOrEqualTo(2));
    expect(refreshRect.right, lessThanOrEqualTo(manageRect.left));
    expect(manageRect.right, greaterThan(700));
  });

  testWidgets('管理模式点击返回键退出管理', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
            _session('clip-2', 'B-2222', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    expect(find.text('已选 0 项'), findsOneWidget);
    expect(
      find.byKey(const Key('exit-managing-appbar-button')),
      findsOneWidget,
    );
    expect(find.byType(Checkbox), findsNWidgets(2));

    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(find.text('管理'), findsOneWidget);
    expect(find.text('已选 0 项'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets('管理模式已连接电脑也隐藏本机来源标签', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          backupSnapshot: LanBackupSnapshot(
            endpoint: LanBackupEndpoint(
              baseUri: Uri.parse('http://192.168.1.20:5280'),
              accessKey: '',
              computerId: 'computer-1',
              computerName: '电脑',
            ),
            connectionStatus: LanConnectionStatus.connected,
            deviceId: 'phone-1',
            deviceName: '手机1',
          ),
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('recording-source-chip')), findsNothing);
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    expect(find.byKey(const Key('recording-source-chip')), findsNothing);
  });

  testWidgets('删除按钮使用红色错误色', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    final Finder deleteButton = find.byKey(
      const Key('delete-selected-recordings'),
    );
    final FilledButton button = tester.widget<FilledButton>(deleteButton);
    final Color? resolved = button.style!.backgroundColor!.resolve(
      const <WidgetState>{},
    );
    final Color error = Theme.of(
      tester.element(deleteButton),
    ).colorScheme.error;
    expect(resolved, error);
  });

  testWidgets('管理模式复选框位于卡片外侧左侧', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final DateTime startedAt = DateTime(2026, 7, 18, 12);
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          sessions: <RecordingSession>[
            _session('clip-1', 'A-1111', startedAt, filePath: 'pubspec.yaml'),
            _session('clip-2', 'B-2222', startedAt, filePath: 'pubspec.yaml'),
          ],
          workMode: WorkMode.continuousScan,
          speechEnabled: true,
          maxVolumeEnabled: true,
          onWorkModeChanged: (_) async {},
          onSpeechEnabledChanged: (_) async {},
          onMaxVolumeEnabledChanged: (_) async {},
          onSpeechPreview: () async {},
          onSessionUpdated: (_) async {},
          onDeleteSessions: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manage-recordings-button')));
    await tester.pump();
    final Rect checkboxRect = tester.getRect(find.byType(Checkbox).first);
    final Rect thumbnailRect = tester.getRect(
      find.byKey(const Key('recording-thumbnail')).first,
    );
    expect(checkboxRect.right, lessThan(thumbnailRect.left));
    expect(
      (checkboxRect.center.dy - thumbnailRect.center.dy).abs(),
      lessThan(2),
    );
  });
}

LanBackupJobsByPaths _backupJobsForPaths({
  int revision = 0,
  required Iterable<String> requestedPaths,
  required Iterable<LanBackupJob> jobs,
}) {
  final Set<String> requested = requestedPaths
      .map(lanBackupFileIdentity)
      .toSet();
  final List<LanBackupJob> matchingJobs = jobs
      .where(
        (LanBackupJob job) =>
            requested.contains(lanBackupFileIdentity(job.filePath)),
      )
      .toList(growable: false);
  final Set<String> foundPaths = matchingJobs
      .map((LanBackupJob job) => lanBackupFileIdentity(job.filePath))
      .toSet();
  return LanBackupJobsByPaths(
    revision: revision,
    jobs: matchingJobs,
    missingPaths: requested.difference(foundPaths),
  );
}

/// 打开设置页里的二级页入口（录像设置 / 录像清理策略）。
Future<void> _openSettingsEntry(WidgetTester tester, String key) async {
  await tester.scrollUntilVisible(
    find.byKey(Key(key)),
    240,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}

class _FakeBackupHostDiscovery extends ChangeNotifier
    implements LanBackupHostDiscovery {
  _FakeBackupHostDiscovery({
    this.hosts = const <LanBackupDiscoveredHost>[
      LanBackupDiscoveredHost(
        nodeId: 'host-1',
        name: '保存主机',
        address: '192.168.1.10:5280',
      ),
    ],
    bool searching = false,
  }) : _currentHosts = List<LanBackupDiscoveredHost>.of(hosts) {
    if (searching) {
      _snapshot = LanBackupDiscoverySnapshot(
        searching: true,
        total: 1,
        hosts: List<LanBackupDiscoveredHost>.unmodifiable(_currentHosts),
        message: '正在搜索 0 / 1',
      );
    }
  }

  final List<LanBackupDiscoveredHost> hosts;
  final List<LanBackupDiscoveredHost> _currentHosts;
  int searchCount = 0;
  int forgetCount = 0;
  String? forgottenNodeId;
  String? forgottenAddress;
  LanBackupDiscoverySnapshot _snapshot = const LanBackupDiscoverySnapshot();

  @override
  LanBackupDiscoverySnapshot get snapshot => _snapshot;

  @override
  Future<void> search() async {
    searchCount++;
    _snapshot = const LanBackupDiscoverySnapshot(
      searching: true,
      total: 1,
      message: '正在搜索 0 / 1',
    );
    notifyListeners();
    await Future<void>.delayed(Duration.zero);
    _snapshot = LanBackupDiscoverySnapshot(
      completed: 1,
      total: 1,
      hosts: List<LanBackupDiscoveredHost>.unmodifiable(_currentHosts),
      message: '找到 ${_currentHosts.length} 台录像文件备份主机',
    );
    notifyListeners();
  }

  @override
  void cancel() {}

  @override
  Future<void> forgetHost({
    required String nodeId,
    required String address,
  }) async {
    forgetCount++;
    forgottenNodeId = nodeId;
    forgottenAddress = address;
    _currentHosts.removeWhere((LanBackupDiscoveredHost host) {
      final bool sameNodeId =
          nodeId.trim().isNotEmpty && host.nodeId.trim() == nodeId.trim();
      final bool sameAddress = host.address == address;
      return sameNodeId || sameAddress;
    });
    if (_snapshot.hosts.isNotEmpty) {
      _snapshot = LanBackupDiscoverySnapshot(
        completed: _snapshot.completed,
        total: _snapshot.total,
        hosts: List<LanBackupDiscoveredHost>.unmodifiable(_currentHosts),
        message: _snapshot.message,
      );
      notifyListeners();
    }
  }
}

RecordingSession _session(
  String id,
  String code,
  DateTime startedAt, {
  String filePath = 'legacy.mp4',
}) {
  return RecordingSession(
    id: id,
    filePath: filePath,
    startedAt: startedAt,
    endedAt: startedAt.add(const Duration(seconds: 8)),
    markers: <BarcodeMarker>[
      BarcodeMarker(code: code, occurredAt: startedAt, offset: Duration.zero),
    ],
  );
}
