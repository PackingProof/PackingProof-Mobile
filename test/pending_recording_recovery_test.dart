import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/models/recording_session.dart';
import 'package:packing_proof_mobile/services/session_repository.dart';

import 'test_repository.dart';

void main() {
  List<int> mp4Box(String type, {int extra = 0}) {
    final int size = 8 + extra;
    return <int>[
      (size >> 24) & 0xff,
      (size >> 16) & 0xff,
      (size >> 8) & 0xff,
      size & 0xff,
      ...type.codeUnits,
      ...List<int>.filled(extra, 0),
    ];
  }

  List<int> playableMp4() => <int>[
    ...mp4Box('ftyp', extra: 16),
    ...mp4Box('moov', extra: 8),
    ...mp4Box('mdat', extra: 4),
  ];

  List<int> truncatedMp4() => <int>[...mp4Box('ftyp', extra: 16)];

  test('MP4 结构校验只接受包含 ftyp 与 moov 的完整文件', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'packing_proof_mp4_structure_test',
    );
    addTearDown(() => root.delete(recursive: true));
    final File valid = File('${root.path}/valid.mp4')
      ..writeAsBytesSync(playableMp4());
    final File truncated = File('${root.path}/truncated.mp4')
      ..writeAsBytesSync(truncatedMp4());
    final File moovOnly = File('${root.path}/moov-only.mp4')
      ..writeAsBytesSync(mp4Box('moov'));
    final File garbage = File('${root.path}/garbage.mp4')
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final File oversized = File('${root.path}/oversized.mp4')
      ..writeAsBytesSync(<int>[0, 0, 0, 200, ...'ftyp'.codeUnits]);

    expect(await SessionRepository.hasPlayableMp4Structure(valid), isTrue);
    expect(await SessionRepository.hasPlayableMp4Structure(truncated), isFalse);
    expect(await SessionRepository.hasPlayableMp4Structure(moovOnly), isFalse);
    expect(await SessionRepository.hasPlayableMp4Structure(garbage), isFalse);
    expect(await SessionRepository.hasPlayableMp4Structure(oversized), isFalse);
  });

  test('完整异常录像恢复并进入历史', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'packing_proof_recovery_ok_test',
    );
    addTearDown(() => root.delete(recursive: true));
    final Directory pending = Directory('${root.path}/recordings/.pending');
    await pending.create(recursive: true);
    final File video = File('${pending.path}/20260722_103000_000.mp4');
    await video.writeAsBytes(playableMp4());

    final SessionRepository repository = testRepository(root);
    final List<RecordingSession> sessions = await repository.loadSessions();

    expect(sessions, hasLength(1));
    expect(sessions.single.filePath, contains('异常恢复'));
    expect(File(sessions.single.filePath).existsSync(), isTrue);
    expect(video.existsSync(), isFalse);
  });

  test('残缺异常录像隔离到损坏目录且不进入历史', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'packing_proof_recovery_broken_test',
    );
    addTearDown(() => root.delete(recursive: true));
    final Directory pending = Directory('${root.path}/recordings/.pending');
    await pending.create(recursive: true);
    final File video = File('${pending.path}/20260722_103000_000.mp4');
    await video.writeAsBytes(truncatedMp4());

    final SessionRepository repository = testRepository(root);
    final List<RecordingSession> sessions = await repository.loadSessions();

    expect(sessions, isEmpty);
    expect(video.existsSync(), isFalse);
    final List<FileSystemEntity> preserved = Directory(
      '${root.path}/recordings/损坏录像',
    ).listSync(recursive: true);
    expect(
      preserved.whereType<File>().where(
        (File file) => file.path.endsWith('.mp4'),
      ),
      hasLength(1),
    );
  });

  test('零字节异常录像同样隔离且不进入历史', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'packing_proof_recovery_empty_test',
    );
    addTearDown(() => root.delete(recursive: true));
    final Directory pending = Directory('${root.path}/recordings/.pending');
    await pending.create(recursive: true);
    final File video = File('${pending.path}/20260722_103000_000.mp4');
    await video.writeAsBytes(<int>[]);

    final SessionRepository repository = testRepository(root);
    final List<RecordingSession> sessions = await repository.loadSessions();

    expect(sessions, isEmpty);
    expect(video.existsSync(), isFalse);
    final List<FileSystemEntity> preserved = Directory(
      '${root.path}/recordings/损坏录像',
    ).listSync(recursive: true);
    expect(
      preserved.whereType<File>().where(
        (File file) => file.path.endsWith('.mp4'),
      ),
      hasLength(1),
    );
  });

  test('归档移动后入库前退出，两次重启只恢复一条原单号录像', () async {
    final root = await Directory.systemTemp.createTemp('archive-gap-');
    addTearDown(() => root.delete(recursive: true));
    final writer = SessionRepository(rootDirectory: root);
    final file = File(await writer.recordingPath('order'));
    await file.writeAsBytes(playableMp4());
    final path = await writer.finalizeVideo(
      sourcePath: file.path,
      sessionId: 'order',
      startedAt: DateTime(2026, 10, 12),
      trackingNumber: 'YT123456789012',
    );
    await writer.dispose();
    for (var n = 0; n < 2; n++) {
      final repo = SessionRepository(rootDirectory: root);
      final item = (await repo.loadSessions()).single;
      expect(item.id, 'order');
      expect(item.displayCode, 'YT123456789012');
      expect(item.filePath, path);
      expect(await File(path).readAsBytes(), playableMp4());
      await repo.dispose();
    }
  });

  test('移动前中断也按原归档登记恢复，不额外生成未识别记录', () async {
    final root = await Directory.systemTemp.createTemp('archive-before-');
    addTearDown(() => root.delete(recursive: true));
    final writer = SessionRepository(rootDirectory: root);
    final source = File(await writer.recordingPath('before'));
    await source.writeAsBytes(playableMp4());
    final target = await writer.finalizeVideo(
      sourcePath: source.path,
      sessionId: 'before',
      startedAt: DateTime(2026, 10, 12),
      trackingNumber: 'YT123456789013',
    );
    await writer.dispose();
    await File(target).rename(source.path);
    final reopened = testRepository(root);
    final item = (await reopened.loadSessions()).single;
    expect(item.id, 'before');
    expect(item.filePath, target);
    expect(await source.exists(), isFalse);
  });

  test('扩展长度媒体块在 moov 前也能恢复，短头或越界长度除外', () async {
    final root = await Directory.systemTemp.createTemp('mp4-large-box-');
    addTearDown(() => root.delete(recursive: true));
    final f = File('${root.path}/large.mp4');
    for (final size in [20, 8, 99]) {
      await f.writeAsBytes([
        ...mp4Box('ftyp', extra: 16),
        0,
        0,
        0,
        1,
        ...'mdat'.codeUnits,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        size,
        1,
        2,
        3,
        4,
        ...mp4Box('moov', extra: 8),
      ]);
      expect(await SessionRepository.hasPlayableMp4Structure(f), size == 20);
    }
  });

  test('截断的 moov 或 moov 后的截断媒体块均不能登记为完整录像', () async {
    final root = await Directory.systemTemp.createTemp('mp4-bounds-');
    addTearDown(() => root.delete(recursive: true));
    final f = File('${root.path}/test.mp4');
    for (final type in ['moov', 'mdat']) {
      await f.writeAsBytes([...playableMp4(), 0, 0, 4, 0, ...type.codeUnits]);
      expect(await SessionRepository.hasPlayableMp4Structure(f), isFalse);
    }
    await f.writeAsBytes([...mp4Box('ftyp', extra: 20), ...mp4Box('moov')]);
    expect(await SessionRepository.hasPlayableMp4Structure(f), isFalse);
  });

  for (final wide in [false, true]) {
    test('异常续段按 mvhd 版本 ${wide ? 1 : 0} 恢复五秒时长', () async {
      final root = await Directory.systemTemp.createTemp('mp4-duration-');
      addTearDown(() => root.delete(recursive: true));
      final repo = testRepository(root);
      final file = File(
        '${root.path}/recordings/.pending/20261012_080000_000_035.mp4',
      );
      await file.create(recursive: true);
      final mvhd = mp4Box('mvhd', extra: wide ? 32 : 20);
      mvhd[8] = wide ? 1 : 0;
      mvhd[wide ? 31 : 23] = 10;
      mvhd.last = 50;
      await file.writeAsBytes([
        ...mp4Box('ftyp', extra: 16),
        ...mp4Box('moov', extra: mvhd.length).take(8),
        ...mvhd,
        ...mp4Box('mdat', extra: 4),
      ]);
      await file.setLastModified(DateTime(2026, 10, 12, 17, 0, 10));
      final item = (await repo.loadSessions()).single;
      expect(item.duration, const Duration(seconds: 5));
      expect(item.startedAt, DateTime(2026, 10, 12, 17, 0, 5));
    });
  }
}
