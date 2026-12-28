import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/controllers/packing_session_controller.dart';
import 'package:packing_proof_mobile/models/recording_session.dart';
import 'package:packing_proof_mobile/models/speech_prompt.dart';
import 'package:packing_proof_mobile/platform/platform_capabilities.dart';
import 'package:packing_proof_mobile/services/diagnostics_log_service.dart';
import 'package:packing_proof_mobile/services/session_repository.dart';
import 'package:packing_proof_mobile/services/speech_prompt_service.dart';

import 'test_repository.dart';

// Windows 有时在句柄关闭后仍短暂拒绝删除，只重试共享冲突。
Future<void> _retrySharingViolation(
  Future<void> Function() remove, {
  required bool windows,
}) async {
  for (var attempt = 0; ; attempt++) {
    try {
      await remove();
      return;
    } on FileSystemException catch (error) {
      if (!windows || error.osError?.errorCode != 32 || attempt >= 5) {
        rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: 25 << attempt));
    }
  }
}

Future<Directory> _temporaryRoot(String prefix) async {
  final root = await Directory.systemTemp.createTemp(prefix);
  // tearDown 逆序执行，先注册目录清理，让控制器和仓库先释放资源。
  addTearDown(
    () => _retrySharingViolation(() async {
      if (await root.exists()) await root.delete(recursive: true);
    }, windows: Platform.isWindows),
  );
  return root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Windows 临时目录共享冲突解除后可完成清理', () async {
    var attempts = 0;
    await _retrySharingViolation(() async {
      if (++attempts == 1) {
        throw const PathAccessException('temp', OSError('in use', 32));
      }
    }, windows: true);
    expect(attempts, 2);
  });

  test('临时目录持续占用、其他错误及非 Windows 错误均不会被吞掉', () async {
    for (final (windows, code, expected) in [
      (true, 32, 6),
      (true, 5, 1),
      (false, 32, 1),
    ]) {
      var attempts = 0;
      final error = PathAccessException('temp', OSError('locked', code));
      await expectLater(
        _retrySharingViolation(() async {
          attempts++;
          throw error;
        }, windows: windows),
        throwsA(same(error)),
      );
      expect(attempts, expected);
    }
  });

  test('最近录像快照在无数据变化的五万次界面读取中保持同一实例', () async {
    final Directory root = await _temporaryRoot(
      'packing-proof-session-snapshot-',
    );
    final SessionRepository repository = testRepository(root);
    final DateTime startedAt = DateTime.utc(2026, 8, 23, 10);
    final RecordingSession original = RecordingSession(
      id: 'stable-session',
      filePath: '${root.path}/stable-session.mp4',
      startedAt: startedAt,
      endedAt: startedAt.add(const Duration(seconds: 1)),
      markers: const <Never>[],
    );
    await repository.addSession(original);
    final PackingSessionController controller = _controller(root, repository);
    addTearDown(() async {
      await controller.shutdown();
      controller.dispose();
    });

    await controller.updateSession(original);
    final List<RecordingSession> stable = controller.sessions;
    for (var iteration = 0; iteration < 50000; iteration++) {
      expect(identical(controller.sessions, stable), isTrue);
    }
    expect(() => stable.add(original), throwsA(isA<UnsupportedError>()));

    final String updatedPath = '${root.path}/stable-session-updated.mp4';
    await controller.updateSession(original.copyWith(filePath: updatedPath));

    expect(identical(controller.sessions, stable), isFalse);
    expect(controller.sessions.single.filePath, updatedPath);
  });

  test('隐藏录像 ID 在一万和五万规模下仅于真实变更时生成新快照', () async {
    final Directory root = await _temporaryRoot(
      'packing-proof-hidden-recording-snapshot-',
    );
    final SessionRepository repository = testRepository(root);
    final PackingSessionController controller = _controller(root, repository);
    addTearDown(() async {
      await controller.shutdown();
      controller.dispose();
    });

    await controller.hideRemoteRecordings(<int>{
      for (var id = 0; id < 10000; id++) id,
    });
    final Set<int> tenThousand = controller.hiddenRemoteRecordingIds;
    for (var iteration = 0; iteration < 10000; iteration++) {
      expect(
        identical(controller.hiddenRemoteRecordingIds, tenThousand),
        isTrue,
      );
    }

    await controller.hideRemoteRecordings(<int>{
      for (var id = 10000; id < 50000; id++) id,
    });
    final Set<int> fiftyThousand = controller.hiddenRemoteRecordingIds;
    expect(identical(fiftyThousand, tenThousand), isFalse);
    expect(fiftyThousand, hasLength(50000));
    for (var iteration = 0; iteration < 50000; iteration++) {
      expect(
        identical(controller.hiddenRemoteRecordingIds, fiftyThousand),
        isTrue,
      );
    }
    expect(() => fiftyThousand.add(50000), throwsA(isA<UnsupportedError>()));
  });
}

PackingSessionController _controller(
  Directory root,
  SessionRepository repository,
) => PackingSessionController(
  repository: repository,
  speechService: _NoopSpeechSink(),
  capabilities: const PlatformCapabilities(<PlatformCapability>{}),
  runtimeLog: DiagnosticsLogService(rootProvider: () async => root),
);

class _NoopSpeechSink implements SpeechPromptSink {
  @override
  bool get enabled => true;

  @override
  Future<void> setEnabled(bool value) async {}

  @override
  void enqueue(SpeechPrompt prompt, {String? incidentKey}) {}

  @override
  Future<void> preview() async {}

  @override
  void playShortBeep() {}

  @override
  void resetIncidents() {}

  @override
  void resolveIncident(String incidentKey) {}

  @override
  Future<void> clear() async {}

  @override
  Future<void> dispose() async {}
}
