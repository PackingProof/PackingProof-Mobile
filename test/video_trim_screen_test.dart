import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/models/barcode_marker.dart';
import 'package:packing_proof_mobile/models/recording_session.dart';
import 'package:packing_proof_mobile/screens/video_trim_screen.dart';
import 'package:packing_proof_mobile/screens/remote_video_trim_screen.dart';
import 'package:packing_proof_mobile/services/remote_video_clip_service.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// 只实现剪辑页用到的播放器平台接口，避免打开平台通道。
class _FakeVideoPlayerPlatform extends VideoPlayerPlatform {
  final Map<int, StreamController<VideoEvent>> _events =
      <int, StreamController<VideoEvent>>{};
  int _nextPlayerId = 0;

  /// 初始化事件上报的视频尺寸，决定 `VideoPlayerValue.aspectRatio`。
  Size videoSize = const Size(1080, 1920);

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final int playerId = _nextPlayerId++;
    final StreamController<VideoEvent> controller =
        StreamController<VideoEvent>();
    _events[playerId] = controller;
    controller.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        size: videoSize,
        duration: const Duration(seconds: 30),
      ),
    );
    return playerId;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId]!.stream;

  @override
  Widget buildView(int playerId) => const ColoredBox(color: Colors.black);

  @override
  Future<void> dispose(int playerId) async {
    await _events.remove(playerId)?.close();
  }

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    seeks.add(position);
    await blocked?.future;
  }

  final seeks = <Duration>[];
  Completer<void>? blocked;

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;
}

class _SlowHost implements RemoteVideoClipSink {
  final frames = Completer<List<RemoteClipFrame>>();
  final started = Completer<String>();
  final cancelled = <String>[];
  int calls = 0;

  @override
  Map<String, String> get headers => const {};

  @override
  Future<List<RemoteClipFrame>> loadTimeline(
    int videoId, {
    int frameCount = 10,
  }) {
    calls++;
    return frames.future;
  }

  @override
  Future<String> start(int videoId, double startSeconds, double endSeconds) =>
      started.future;

  @override
  Future<void> cancel(String taskId) async => cancelled.add(taskId);

  @override
  Future<Map<String, Object?>> task(String taskId) =>
      throw StateError('不应继续轮询');

  @override
  Future<File> download(
    Uri uri, {
    void Function(double progress)? onProgress,
    ClipDownloadCancellation? cancellation,
  }) => throw StateError('不应下载');
}

RecordingSession _session() {
  final DateTime startedAt = DateTime(2026, 9, 13, 10);
  return RecordingSession(
    id: 'session-1',
    filePath: 'C:/recordings/session-1.mp4',
    startedAt: startedAt,
    endedAt: startedAt.add(const Duration(seconds: 30)),
    markers: const <BarcodeMarker>[],
  );
}

void main() {
  late _FakeVideoPlayerPlatform videoPlatform;

  setUp(() {
    videoPlatform = _FakeVideoPlayerPlatform();
    VideoPlayerPlatform.instance = videoPlatform;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall call) async => Directory.systemTemp.path,
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
    });
  });

  Future<void> pumpTrim(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(home: VideoTrimScreen(session: _session())),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('竖版预览不拉伸，剪辑控件留在可见区域', (WidgetTester tester) async {
    videoPlatform.videoSize = const Size(1080, 1920);
    await pumpTrim(tester);

    // 预览按视频宽高比等比缩放：9:16，宽高比必须保持在 0.5625。
    final Rect preview = tester.getRect(find.byType(AspectRatio).first);
    expect(preview.width / preview.height, closeTo(9 / 16, 0.01));
    // 高度受限后控件仍在屏幕内。
    final Size screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    expect(preview.height, lessThanOrEqualTo(screen.height * 0.46 + 0.5));
    expect(find.byKey(const Key('trim-range')), findsOneWidget);
    expect(find.text('导出剪辑').hitTestable(), findsOneWidget);
    expect(find.text('保存剪辑'), findsNothing);
  });

  testWidgets('小屏导出按钮固定可见，返回选中片段的起止时间', (tester) async {
    tester.view.physicalSize = const Size(360, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    VideoClipRange? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              selected = await Navigator.push<VideoClipRange>(
                context,
                MaterialPageRoute(
                  builder: (_) => VideoTrimScreen(session: _session()),
                ),
              );
            },
            child: const Text('剪辑'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('剪辑'));
    await tester.pumpAndSettle();
    final slider = tester.widget<RangeSlider>(find.byType(RangeSlider));
    slider.onChanged!(const RangeValues(2000, 8000));
    await tester.pump();
    await tester.tap(find.text('导出剪辑'));
    await tester.pumpAndSettle();
    expect(selected?.start, const Duration(seconds: 2));
    expect(selected?.end, const Duration(seconds: 8));
  });

  testWidgets('两端手柄可拖动，拖动中只发出最新的定位请求', (tester) async {
    await pumpTrim(tester);
    final finder = find.byKey(const Key('trim-range'));
    final rect = tester.getRect(finder);
    await tester.dragFrom(
      rect.centerLeft + const Offset(20, 0),
      const Offset(180, 0),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<RangeSlider>(finder).values.start, greaterThan(0));
    await tester.dragFrom(
      rect.centerRight - const Offset(20, 0),
      const Offset(-180, 0),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<RangeSlider>(finder).values.end, lessThan(30000));
    videoPlatform.seeks.clear();
    videoPlatform.blocked = Completer<void>();
    final slider = tester.widget<RangeSlider>(finder);
    slider.onChanged!(const RangeValues(2000, 20000));
    await tester.pump(const Duration(milliseconds: 110));
    for (var i = 1; i <= 50; i++) {
      slider.onChanged!(RangeValues(2000 + i * 100.0, 20000));
    }
    slider.onChangeEnd!(const RangeValues(7000, 20000));
    await tester.pump();
    expect(videoPlatform.seeks, hasLength(1));
    videoPlatform.blocked!.complete();
    await tester.pumpAndSettle();
    expect(videoPlatform.seeks, hasLength(2));
    expect(videoPlatform.seeks.last, const Duration(seconds: 7));
    expect(find.text('已选 00:13.0'), findsOneWidget);
  });

  testWidgets('主机缩略图未返回仍可编辑，取消后不下载迟到的剪辑', (tester) async {
    final host = _SlowHost();
    await tester.pumpWidget(
      MaterialApp(
        home: RemoteVideoTrimScreen(
          videoId: 7,
          playUri: Uri.parse('http://localhost/video/7'),
          duration: const Duration(seconds: 30),
          service: host,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(host.calls, 1);
    final slider = tester.widget<RangeSlider>(find.byType(RangeSlider));
    slider.onChanged!(const RangeValues(1000, 6000));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('已选 00:05.0'), findsOneWidget);
    await tester.tap(find.text('导出剪辑'));
    await tester.pump();
    await tester.tap(find.text('取消'));
    host.started.complete('cancelled');
    host.frames.completeError(const FormatException('主机不支持'));
    await tester.pumpAndSettle();
    expect(host.cancelled, ['cancelled']);
    expect(host.calls, 1);
    expect(find.text('导出剪辑'), findsOneWidget);
  });

  testWidgets('横版预览同样等比缩放', (WidgetTester tester) async {
    videoPlatform.videoSize = const Size(1920, 1080);
    await pumpTrim(tester);

    final Rect preview = tester.getRect(find.byType(AspectRatio).first);
    expect(preview.width / preview.height, closeTo(16 / 9, 0.01));
  });
}
