import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:packing_proof_mobile/models/recording_video_codec.dart';
import 'package:packing_proof_mobile/services/continuous_camera_service.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('初始化途中关闭相机只回复一次，重新打开后恢复预览和扫码', (tester) async {
    if (!Platform.isAndroid) return;
    expect(
      (await PackageInfo.fromPlatform()).packageName,
      'app.packingproof.mobile.integration_test',
    );
    final camera = ContinuousCameraService();
    addTearDown(camera.dispose);
    expect(await camera.ensurePermissions(recordAudio: false), isTrue);

    // 覆盖刚提交初始化、编码器准备中和 Camera2 配置中三个时间窗口。
    // 旧实现即使先返回了 disposed，迟到的第二次回复也会杀掉进程。
    for (final ms in [0, 5, 20, 80, 200]) {
      final pending = camera
          .initialize(videoCodec: RecordingVideoCodec.h264)
          .then(
            (value) => expect(value.textureId, greaterThanOrEqualTo(0)),
            onError: (Object error) {
              expect(error, isA<PlatformException>());
              expect((error as PlatformException).code, 'disposed');
            },
          );
      await Future<void>.delayed(Duration(milliseconds: ms));
      await camera.dispose();
      await pending.timeout(const Duration(seconds: 5));
    }

    await camera
        .initialize(videoCodec: RecordingVideoCodec.h264)
        .timeout(const Duration(seconds: 15));
    await camera.setWorkScanEnabled(true);
    final before = (await camera.getDiagnostics())!;
    final timeout = Stopwatch()..start();
    CameraDiagnosticsSnapshot after;
    do {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      after = (await camera.getDiagnostics())!;
    } while (timeout.elapsed < const Duration(seconds: 10) &&
        (after.previewFrameCount <= before.previewFrameCount ||
            after.camera['analysisCompletedCount'] ==
                before.camera['analysisCompletedCount']));
    expect(after.initialized, isTrue);
    expect(after.previewFrameCount, greaterThan(before.previewFrameCount));
    expect(
      after.camera['analysisCompletedCount'],
      greaterThan(before.camera['analysisCompletedCount']! as int),
    );
  });
}
