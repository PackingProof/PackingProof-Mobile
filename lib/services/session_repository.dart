import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/barcode_marker.dart';
import '../models/app_settings.dart';
import '../models/backup_retention_policy.dart';
import '../models/backup_storage_policy.dart';
import '../models/camera_capability.dart';
import '../models/recording_session.dart';
import '../models/recording_operation_mode.dart';
import '../models/recording_spec.dart';
import '../models/recording_orientation.dart';
import '../models/recording_video_codec.dart';
import '../models/courier_rules.dart';
import '../models/work_mode.dart';
import '../models/storage_notice.dart';
import 'recording_database.dart';
import 'recording_path_diagnostics.dart';
import 'recording_path_resolver.dart';

/// 用户手动删除的审计原因。
///
/// 产品要求把“用户手动删除”与自动清理（保留策略、容量清理等）严格区分：
/// 手动删除写入 [DeletionReason.userManual]，自动清理使用各自的清理原因。
abstract final class DeletionReason {
  static const String userManual = '手动删除';
}

class BackupRegistrationCursor {
  const BackupRegistrationCursor({required this.updatedAt, required this.id});

  final int updatedAt;
  final String id;

  String encode() => '$updatedAt:$id';

  static BackupRegistrationCursor? tryParse(String? value) {
    if (value == null || value.isEmpty) return null;
    final int separator = value.indexOf(':');
    if (separator <= 0 || separator == value.length - 1) return null;
    final int? updatedAt = int.tryParse(value.substring(0, separator));
    if (updatedAt == null) return null;
    return BackupRegistrationCursor(
      updatedAt: updatedAt,
      id: value.substring(separator + 1),
    );
  }
}

class BackupIncrementPage {
  const BackupIncrementPage({required this.sessions, required this.nextAfter});

  final List<RecordingSession> sessions;
  final BackupRegistrationCursor nextAfter;
}

enum RecordingFilePreparationFailure {
  sessionUnavailable,
  sourceUnavailable,
  storageUnavailable,
}

class RecordingFilePreparationException implements Exception {
  const RecordingFilePreparationException(this.failure);

  final RecordingFilePreparationFailure failure;

  @override
  String toString() => switch (failure) {
    RecordingFilePreparationFailure.sessionUnavailable => '录像记录已不存在',
    RecordingFilePreparationFailure.sourceUnavailable => '录像原文件不存在',
    RecordingFilePreparationFailure.storageUnavailable => '暂时无法准备独立录像文件',
  };
}

class SessionRepository {
  SessionRepository({
    Directory? rootDirectory,
    Future<int?> Function()? availableRecordingStorageBytes,
    bool Function()? sharedFileMigrationAllowed,
  }) : this._(
         rootDirectory,
         availableRecordingStorageBytes,
         sharedFileMigrationAllowed,
       );

  SessionRepository._(
    this._rootDirectory,
    this._availableRecordingStorageBytes,
    this._configuredSharedFileMigrationAllowed,
  );

  Directory? _rootDirectory;
  final Future<int?> Function()? _availableRecordingStorageBytes;
  final bool Function()? _configuredSharedFileMigrationAllowed;
  Future<void> Function(AppSettings settings)? settingsChanged;
  bool _sharedFileMigrationAllowed = false;
  late Directory _recordingsDirectory;
  late Directory _pendingRecordingsDirectory;
  late File _indexFile;
  late File _settingsFile;
  late RecordingDatabase _recordingDatabase;
  late RecordingPathResolver _pathResolver;
  late RecordingPathDiagnostics _pathDiagnostics;
  bool _initialized = false;
  Future<void> _sessionMutationTail = Future<void>.value();
  Future<void> _settingsMutationTail = Future<void>.value();
  int _pendingSessionMutations = 0;
  int _pendingSettingsMutations = 0;
  Future<void>? _initializeFuture;
  Future<void>? _disposeFuture;

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    final Future<void>? active = _initializeFuture;
    if (active != null) {
      return active;
    }
    final Future<void> future = _initializeImpl();
    _initializeFuture = future;
    try {
      await future;
    } finally {
      if (identical(_initializeFuture, future)) {
        _initializeFuture = null;
      }
    }
  }

  Future<void> _initializeImpl() async {
    _rootDirectory ??= await getApplicationDocumentsDirectory();
    _recordingsDirectory = Directory(
      p.join(_rootDirectory!.path, 'recordings'),
    );
    await _recordingsDirectory.create(recursive: true);
    _pendingRecordingsDirectory = Directory(
      p.join(_recordingsDirectory.path, '.pending'),
    );
    await _pendingRecordingsDirectory.create(recursive: true);
    _indexFile = File(p.join(_rootDirectory!.path, 'sessions.json'));
    _settingsFile = File(p.join(_rootDirectory!.path, 'settings.json'));
    _recordingDatabase = RecordingDatabase(
      path: p.join(_rootDirectory!.path, 'recordings.db'),
      availableStorageBytesForMigration: _availableRecordingStorageBytes == null
          ? null
          : (_) => _availableRecordingStorageBytes(),
      sharedFileMigrationAllowed: () =>
          _sharedFileMigrationAllowed &&
          (_configuredSharedFileMigrationAllowed?.call() ?? true),
    );
    await _recordingDatabase.initialize();
    _pathResolver = RecordingPathResolver(_recordingsDirectory.path);
    _pathDiagnostics = RecordingPathDiagnostics(
      rootProvider: () async => _rootDirectory!,
    );
    await _recordingDatabase.migrateLegacyIndex(_indexFile);
    await _recoverArchives();
    await _recoverPendingRecordings();
    _initialized = true;
  }

  Future<void> _recoverArchives() async {
    for (final row in await _recordingDatabase.pendingArchives()) {
      try {
        final data =
            jsonDecode(row['value']! as String) as Map<String, dynamic>;
        final draft = RecordingSession.fromJson(data);
        if (row['key'] != 'archive:${draft.id}') continue;
        // 只认本次归档登记的相对路径，应用容器迁移后也不做模糊匹配。
        final path = p.normalize(
          p.join(_recordingsDirectory.path, draft.filePath),
        );
        if (!p.isWithin(_recordingsDirectory.path, path) ||
            p.dirname(path) !=
                p.join(
                  _recordingsDirectory.path,
                  _dateDirectoryName(draft.startedAt),
                ) ||
            p.extension(path) != '.mp4') {
          continue;
        }
        final target = File(path);
        final size = data['archiveBytes'] as int;
        if (size <= 0) continue;
        final name = data['pendingName'] as String?;
        if (await target.exists()) {
          if (name != null &&
              await File(
                p.join(_pendingRecordingsDirectory.path, name),
              ).exists()) {
            continue;
          }
        } else {
          if (name == null ||
              name != p.basename(name) ||
              !name.endsWith('.mp4')) {
            continue;
          }
          final source = File(p.join(_pendingRecordingsDirectory.path, name));
          if (!await source.exists() ||
              await source.length() != size ||
              !await hasPlayableMp4Structure(source)) {
            continue;
          }
          await target.parent.create(recursive: true);
          await source.rename(path);
        }
        if (await target.length() != size ||
            !await hasPlayableMp4Structure(target)) {
          continue;
        }
        await _recordingDatabase.upsertSessions([
          draft.copyWith(filePath: path),
        ]);
      } on Object catch (error) {
        // 文件和未完成的登记均保留，单条失败不能阻挡其余录像恢复。
        developer.log(
          '恢复归档索引失败',
          name: 'PackingProof.VideoRecovery',
          error: error,
        );
      }
    }
  }

  Future<void> _recoverPendingRecordings() async {
    final List<FileSystemEntity> entries = await _pendingRecordingsDirectory
        .list(followLinks: false)
        .toList();
    for (final FileSystemEntity entry in entries) {
      if (entry is! File ||
          p.extension(entry.path).toLowerCase() != '.mp4' ||
          !await entry.exists()) {
        continue;
      }
      try {
        final FileStat stat = await entry.stat();
        final stem = p.basenameWithoutExtension(entry.path);
        final split = RegExp(r'^\d{8}_\d{6}_\d{3}_\d{3,}$').hasMatch(stem);
        final info = await _inspectMp4(entry, readDuration: split);
        // 续段名称的时间是首段开录时间，按本段时长倒推，未知时仅保留文件时间。
        final startedAt = split
            ? stat.modified.subtract(info?.duration ?? Duration.zero)
            : _startedAtFromPendingName(stem) ?? stat.modified;
        final endedAt = stat.modified.isAfter(startedAt)
            ? stat.modified
            : startedAt.add(const Duration(seconds: 1));
        if (info == null) {
          await _preserveCorruptPendingRecording(entry, startedAt);
          continue;
        }
        final Directory recoveryDirectory = Directory(
          p.join(
            _recordingsDirectory.path,
            '异常恢复',
            _dateDirectoryName(startedAt),
          ),
        );
        await recoveryDirectory.create(recursive: true);
        final String sourceStem = _sanitizeFileName(
          p.basenameWithoutExtension(entry.path),
        );
        String destinationPath = p.join(
          recoveryDirectory.path,
          '未识别面单_${_timestamp(startedAt)}_异常恢复_$sourceStem.mp4',
        );
        var collisionIndex = 1;
        while (await File(destinationPath).exists()) {
          destinationPath = p.join(
            recoveryDirectory.path,
            '未识别面单_${_timestamp(startedAt)}_异常恢复_'
            '${sourceStem}_$collisionIndex.mp4',
          );
          collisionIndex++;
        }
        final File recovered = await entry.rename(destinationPath);
        final String sessionId =
            'recovered-${p.basenameWithoutExtension(entry.path)}-'
            '${stat.modified.microsecondsSinceEpoch}';
        try {
          await _recordingDatabase.upsertSessions(<RecordingSession>[
            RecordingSession(
              id: sessionId,
              filePath: recovered.path,
              startedAt: startedAt,
              endedAt: endedAt,
              markers: const [],
            ),
          ]);
        } on Object {
          try {
            await recovered.rename(entry.path);
          } on Object {
            // The recovered file remains preserved even if indexing failed.
          }
          rethrow;
        }
        developer.log(
          '已保全异常退出录像：${recovered.path}',
          name: 'PackingProof.VideoRecovery',
        );
      } on Object catch (error) {
        developer.log(
          '异常录像保全失败，原文件已保留：${entry.path}',
          name: 'PackingProof.VideoRecovery',
          error: error,
        );
      }
    }
  }

  Future<void> _preserveCorruptPendingRecording(
    File entry,
    DateTime startedAt,
  ) async {
    final Directory corruptDirectory = Directory(
      p.join(_recordingsDirectory.path, '损坏录像', _dateDirectoryName(startedAt)),
    );
    await corruptDirectory.create(recursive: true);
    final String sourceStem = _sanitizeFileName(
      p.basenameWithoutExtension(entry.path),
    );
    String preservedPath = p.join(
      corruptDirectory.path,
      '未识别面单_${_timestamp(startedAt)}_异常退出_损坏_$sourceStem.mp4',
    );
    var collisionIndex = 1;
    while (await File(preservedPath).exists()) {
      preservedPath = p.join(
        corruptDirectory.path,
        '未识别面单_${_timestamp(startedAt)}_异常退出_损坏_'
        '${sourceStem}_$collisionIndex.mp4',
      );
      collisionIndex++;
    }
    final File preserved = await entry.rename(preservedPath);
    developer.log(
      '发现无法播放的异常录像，已隔离保留：${preserved.path}',
      name: 'PackingProof.VideoRecovery',
    );
  }

  @visibleForTesting
  static Future<bool> hasPlayableMp4Structure(File file) async =>
      await _inspectMp4(file) != null;

  static Future<({Duration? duration})?> _inspectMp4(
    File file, {
    bool readDuration = false,
  }) async {
    Duration? duration;
    final int length = await file.length();
    final RandomAccessFile raf = await file.open();
    try {
      var offset = 0;
      var sawMovie = false;
      var sawMedia = false;
      final Uint8List header = Uint8List(16);
      while (offset < length) {
        await raf.setPosition(offset);
        final int read = await raf.readInto(header, 0, 8);
        if (read < 8) return null;
        final ByteData data = header.buffer.asByteData(0);
        final int size32 = data.getUint32(0);
        final String type = String.fromCharCodes(header.sublist(4, 8));
        if (offset == 0 && type != 'ftyp') return null;
        int boxSize = size32;
        if (size32 == 1) {
          final int read64 = await raf.readInto(header, 8, 16);
          if (read64 < 8) return null;
          boxSize = data.getUint64(8);
          if (boxSize < 16) return null;
        } else if (size32 == 0) {
          boxSize = length - offset;
        }
        final headerSize = size32 == 1 ? 16 : 8;
        if (boxSize < headerSize || boxSize > length - offset) return null;
        // 只跳过载荷，校验全部顶层块，避免 moov 在前时忽略截断的 mdat。
        if (type == 'moov' && boxSize >= headerSize + 8) {
          sawMovie = true;
          if (readDuration) {
            duration = await _movieDuration(
              raf,
              offset + headerSize,
              offset + boxSize,
            );
          }
        }
        if (type == 'mdat' && boxSize > headerSize) sawMedia = true;
        offset += boxSize;
      }
      return sawMovie && sawMedia ? (duration: duration) : null;
    } finally {
      await raf.close();
    }
  }

  // mvhd 的时间单位由 timescale 指定。只读固定长度头，不加载视频帧。
  static Future<Duration?> _movieDuration(
    RandomAccessFile file,
    int pos,
    int end,
  ) async {
    final header = Uint8List(40);
    final data = ByteData.sublistView(header);
    for (var n = 0; n < 64 && pos + 8 <= end; n++) {
      await file.setPosition(pos);
      if (await file.readInto(header, 0, 8) != 8) return null;
      final size = data.getUint32(0);
      if (size < 8 || size > end - pos) return null;
      if (String.fromCharCodes(header.sublist(4, 8)) == 'mvhd') {
        final bytes = size.clamp(8, header.length);
        if (bytes < 28 || await file.readInto(header, 8, bytes) != bytes - 8) {
          return null;
        }
        final wide = header[8] == 1;
        if (header[8] > 1 || (wide && bytes < 40)) return null;
        final scale = data.getUint32(wide ? 28 : 20);
        final ticks = wide ? data.getUint64(32) : data.getUint32(24);
        if (scale == 0 || ticks <= 0 || ticks == 0xffffffff) return null;
        final seconds = ticks / scale;
        if (seconds > const Duration(days: 365).inSeconds) return null;
        return Duration(
          microseconds: (seconds * Duration.microsecondsPerSecond).round(),
        );
      }
      pos += size;
    }
    return null;
  }

  static DateTime? _startedAtFromPendingName(String value) {
    final RegExpMatch? match = RegExp(
      r'^(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})_(\d{3})',
    ).firstMatch(value);
    if (match == null) return null;
    try {
      return DateTime(
        int.parse(match.group(1)!),
        int.parse(match.group(2)!),
        int.parse(match.group(3)!),
        int.parse(match.group(4)!),
        int.parse(match.group(5)!),
        int.parse(match.group(6)!),
        int.parse(match.group(7)!),
      );
    } on Object {
      return null;
    }
  }

  Future<LocalRecordingPage> querySessions({
    required int page,
    required int pageSize,
    String keyword = '',
    RecordingOperationMode? operationMode,
    DateTime? start,
    DateTime? end,
  }) async {
    await initialize();
    final LocalRecordingPage result = await _recordingDatabase
        .queryActiveSessions(
          page: page,
          pageSize: pageSize,
          keyword: keyword,
          operationMode: operationMode,
          start: start,
          end: end,
        );
    final available = result.availableFileBytesById;
    final List<RecordingSession> resolved = await _resolveAndRepair(
      result.data,
      available: available,
    );
    return LocalRecordingPage(
      data: resolved,
      page: result.page,
      pageSize: result.pageSize,
      total: result.total,
      firstCursor: result.firstCursor,
      lastCursor: result.lastCursor,
      availableFileBytesById: result.availableFileBytesById,
    );
  }

  Future<LocalRecordingPage> queryAdjacentSessions({
    required int page,
    required int pageSize,
    required LocalRecordingCursor cursor,
    required LocalRecordingPageDirection direction,
    required int knownTotal,
    String keyword = '',
    RecordingOperationMode? operationMode,
    DateTime? start,
    DateTime? end,
  }) async {
    await initialize();
    final LocalRecordingPage result = await _recordingDatabase
        .queryAdjacentActiveSessions(
          page: page,
          pageSize: pageSize,
          cursor: cursor,
          direction: direction,
          knownTotal: knownTotal,
          keyword: keyword,
          operationMode: operationMode,
          start: start,
          end: end,
        );
    final available = result.availableFileBytesById;
    final List<RecordingSession> resolved = await _resolveAndRepair(
      result.data,
      available: available,
    );
    return LocalRecordingPage(
      data: resolved,
      page: result.page,
      pageSize: result.pageSize,
      total: result.total,
      firstCursor: result.firstCursor,
      lastCursor: result.lastCursor,
      availableFileBytesById: result.availableFileBytesById,
    );
  }

  Future<bool> hasRecentTrackingNumber(String trackingNumber) async {
    await initialize();
    return _recordingDatabase.hasRecentTrackingNumber(trackingNumber);
  }

  Future<List<RecordingDeleteLog>> loadDeleteLogs({int limit = 100}) async {
    await initialize();
    return _recordingDatabase.loadDeleteLogs(limit: limit);
  }

  Future<void> recordAutomaticCleanup({
    required String eventId,
    required String filePath,
    required int fileSizeBytes,
    required DateTime deletedAt,
    required String reason,
  }) async {
    await initialize();
    await _recordingDatabase.recordAutomaticCleanup(
      eventId: eventId,
      filePath: filePath,
      fileSizeBytes: fileSizeBytes,
      deletedAt: deletedAt,
      reason: reason,
    );
  }

  Future<void> recordAutomaticCleanupPage({
    required List<AutomaticCleanupRecord> events,
    required int nextAfterRevision,
  }) async {
    await initialize();
    await _recordingDatabase.recordAutomaticCleanupPage(
      events: events,
      nextAfterRevision: nextAfterRevision,
      cursorMetadataKey: backupCleanupCursorKey,
    );
  }

  Future<BackupRegistrationCursor?> loadBackupRegistrationCursor() async {
    await initialize();
    final String? value = await _recordingDatabase.readMetadataValue(
      backupRegistrationCursorKey,
    );
    return BackupRegistrationCursor.tryParse(value);
  }

  Future<void> saveBackupRegistrationCursor(
    BackupRegistrationCursor cursor,
  ) async {
    await initialize();
    await _recordingDatabase.writeMetadataValue(
      backupRegistrationCursorKey,
      cursor.encode(),
    );
  }

  Future<int> loadBackupCleanupCursor() async {
    await initialize();
    final String? value = await _recordingDatabase.readMetadataValue(
      backupCleanupCursorKey,
    );
    final int? parsed = int.tryParse(value ?? '');
    return parsed == null || parsed < 0 ? 0 : parsed;
  }

  Future<void> saveBackupCleanupCursor(int revision) async {
    if (revision < 0) {
      throw ArgumentError.value(revision, 'revision', '不能小于 0');
    }
    await initialize();
    await _recordingDatabase.writeMetadataValue(
      backupCleanupCursorKey,
      revision.toString(),
    );
  }

  Future<BackupRegistrationCursor?>
  loadBackupRegistrationHighWatermark() async {
    await initialize();
    final ({int updatedAt, String id})? value = await _recordingDatabase
        .loadBackupHighWatermark();
    if (value == null) return null;
    return BackupRegistrationCursor(updatedAt: value.updatedAt, id: value.id);
  }

  /// 按冻结高水位分页读取可备份的录像。
  ///
  /// [materializeSessionFiles] 为 false 时只批量解析路径、不要求独占物化：自动重传
  /// 只用路径匹配本机已有的备份任务，不能因为录制期间暂停了旧录像迁移而整轮扫描失败。
  /// [skipUnavailableSessions] 为 true 时，单条录像取不到原片只跳过该条；增量游标
  /// 仍然靠 [BackupIncrementPage.nextAfter] 前进，每次从头重扫的全库入口才能越过
  /// 本地已删除的旧录像继续处理后面的记录。
  /// [skipMissingSources] 供启动增量使用，跳过已消失的记录和原片，
  /// 保留记录供全量重扫，空间不足等临时故障仍须停止推进游标。
  Future<BackupIncrementPage?> loadBackupIncrement({
    required BackupRegistrationCursor? after,
    required BackupRegistrationCursor highWatermark,
    int pageSize = 100,
    bool materializeSessionFiles = true,
    bool skipUnavailableSessions = false,
    bool skipMissingSources = false,
  }) async {
    await initialize();
    final List<RecordingBackupRow> rows = await _recordingDatabase
        .queryBackupRows(
          afterUpdatedAt: after?.updatedAt,
          afterId: after?.id,
          highUpdatedAt: highWatermark.updatedAt,
          highId: highWatermark.id,
          pageSize: pageSize,
        );
    if (rows.isEmpty) return null;
    final List<RecordingSession> sessions = materializeSessionFiles
        ? await _materializeBackupSessions(
            rows,
            skipUnavailableSessions: skipUnavailableSessions,
            skipMissingSources: skipMissingSources,
          )
        : await _resolveBackupSessions(rows);
    final RecordingBackupRow last = rows.last;
    return BackupIncrementPage(
      sessions: sessions,
      nextAfter: BackupRegistrationCursor(
        updatedAt: last.updatedAt,
        id: last.id,
      ),
    );
  }

  /// 逐条独占物化一页录像，供增量注册与逐条入队使用。
  Future<List<RecordingSession>> _materializeBackupSessions(
    List<RecordingBackupRow> rows, {
    required bool skipUnavailableSessions,
    required bool skipMissingSources,
  }) async {
    final List<RecordingSession> sessions = <RecordingSession>[];
    for (final RecordingBackupRow row in rows) {
      try {
        sessions.add(await prepareSessionFileForAccess(row.id));
      } on RecordingFilePreparationException catch (error) {
        final missing = error.failure == RecordingFilePreparationFailure.sourceUnavailable ||
            error.failure == RecordingFilePreparationFailure.sessionUnavailable;
        if (!skipUnavailableSessions && !(skipMissingSources && missing)) {
          rethrow;
        }
        // 本地已删除或暂时无法物化的录像没有可上传的原片；整页不能因此失败，
        // 游标按 [BackupIncrementPage.nextAfter] 继续前进。
      }
    }
    return sessions;
  }

  /// 批量解析一页录像的原片路径，不做独占物化，取不到原片的记录直接跳过。
  ///
  /// 自动重传只需要路径来匹配本机已有的备份任务；批量解析避免逐条建索引与逐条
  /// 查询，数量大时整轮扫描也不会拖慢界面。
  Future<List<RecordingSession>> _resolveBackupSessions(
    List<RecordingBackupRow> rows,
  ) => _serializeSessionMutation(() async {
    await initialize();
    final List<RecordingSession> resolved = await _resolveAndRepair(
      await _recordingDatabase.findActiveByIds(
        rows.map((RecordingBackupRow row) => row.id).toSet(),
      ),
    );
    final Map<String, RecordingSession> byId = <String, RecordingSession>{
      for (final RecordingSession session in resolved) session.id: session,
    };
    final List<RecordingSession> sessions = <RecordingSession>[];
    for (final RecordingBackupRow row in rows) {
      final RecordingSession? session = byId[row.id];
      if (session == null) continue;
      if (!await File(session.filePath).exists()) continue;
      sessions.add(session);
    }
    return sessions;
  });

  Future<LocalRecordingStatistics> loadLocalRecordingStatistics() async {
    await initialize();
    return _recordingDatabase.loadLocalRecordingStatistics();
  }

  static const String backupRegistrationCursorKey =
      'backup_registration_cursor';
  static const String backupCleanupCursorKey = 'backup_cleanup_cursor';

  Future<List<RecordingSession>> _loadRecentSessionsUnlocked({
    int limit = 50,
  }) => _recordingDatabase.loadRecentActiveSessions(limit: limit);

  /// 读取首页所需的最近录像元数据，不进行逐文件路径解析或修复。
  ///
  /// 摄像头启动只需要最近单号状态；播放、备份和历史页展示仍通过
  /// 各自的强校验入口解析实际路径。
  Future<List<RecordingSession>> loadRecentSessionMetadata({
    int limit = 50,
  }) async {
    await initialize();
    return _loadRecentSessionsUnlocked(limit: limit);
  }

  Future<List<RecordingSession>> loadRecentSessions() async {
    return _resolveAndRepair(await loadRecentSessionMetadata());
  }

  Future<Set<String>> availableLocalIds(Set<String> ids) async {
    await initialize();
    return _recordingDatabase.availableLocalIds(ids);
  }

  Future<List<RecordingSession>> findActiveSessionsByIds(
    Set<String> ids,
  ) async {
    await initialize();
    return _resolveAndRepair(await _recordingDatabase.findActiveByIds(ids));
  }

  /// 播放或备份旧录像前取得该记录永久独占的物理文件。
  ///
  /// 无法安全复制时抛出类型化异常；调用方不得继续使用旧共享路径。
  Future<RecordingSession> prepareSessionFileForAccess(String sessionId) =>
      _serializeSessionMutation(() async {
        await initialize();
        final List<RecordingSession> before = await _recordingDatabase
            .findActiveByIds(<String>{sessionId});
        if (before.isEmpty) {
          throw const RecordingFilePreparationException(
            RecordingFilePreparationFailure.sessionUnavailable,
          );
        }
        final List<RecordingSession> resolved = await _resolveAndRepair(before);
        if (!await File(resolved.single.filePath).exists()) {
          throw const RecordingFilePreparationException(
            RecordingFilePreparationFailure.sourceUnavailable,
          );
        }
        try {
          final bool materialized = await _recordingDatabase
              .materializeSharedFileForSession(sessionId);
          if (!materialized) {
            throw const RecordingFilePreparationException(
              RecordingFilePreparationFailure.storageUnavailable,
            );
          }
        } on RecordingFilePreparationException {
          rethrow;
        } on Object {
          throw const RecordingFilePreparationException(
            RecordingFilePreparationFailure.storageUnavailable,
          );
        }
        final List<RecordingSession> after = await _recordingDatabase
            .findActiveByIds(<String>{sessionId});
        if (after.isEmpty) {
          throw const RecordingFilePreparationException(
            RecordingFilePreparationFailure.sessionUnavailable,
          );
        }
        final RecordingSession prepared = after.single;
        if (!await File(prepared.filePath).exists()) {
          throw const RecordingFilePreparationException(
            RecordingFilePreparationFailure.sourceUnavailable,
          );
        }
        return prepared;
      });

  /// 立即阻止后台迁移和显式物化继续复制旧共享录像。
  Future<void> pauseSharedFileMigration() async {
    _sharedFileMigrationAllowed = false;
    if (_initialized) {
      await _recordingDatabase.pauseSharedFileMigration();
    }
  }

  /// 仅在控制器确认空闲时恢复低优先迁移。
  Future<void> resumeSharedFileMigration() async {
    if (_disposeFuture != null) return;
    _sharedFileMigrationAllowed = true;
    if (_initialized) {
      await _recordingDatabase.resumeSharedFileMigration();
    }
  }

  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    final Future<void>? initialization = _initializeFuture;
    if (initialization != null) {
      try {
        await initialization;
      } on Object {
        // Initialization failure has no open database to close.
      }
    }
    await Future.wait<void>(<Future<void>>[
      if (_pendingSessionMutations > 0)
        _sessionMutationTail.catchError((Object _, StackTrace _) {}),
      if (_pendingSettingsMutations > 0)
        _settingsMutationTail.catchError((Object _, StackTrace _) {}),
    ]);
    if (!_initialized) return;
    _initialized = false;
    await _recordingDatabase.close();
  }

  Future<String> finalizeVideo({
    RecordingSession? recoverySession,
    required String sourcePath,
    required String sessionId,
    required DateTime startedAt,
    required String trackingNumber,
    RecordingOperationMode operationMode = RecordingOperationMode.shipping,
  }) => _serializeSessionMutation(
    () => _finalizeVideo(
      recoverySession: recoverySession,
      sourcePath: sourcePath,
      sessionId: sessionId,
      startedAt: startedAt,
      trackingNumber: trackingNumber,
      operationMode: operationMode,
    ),
  );

  Future<String> _finalizeVideo({
    required RecordingSession? recoverySession,
    required String sourcePath,
    required String sessionId,
    required DateTime startedAt,
    required String trackingNumber,
    required RecordingOperationMode operationMode,
  }) async {
    await initialize();
    final Directory dateDirectory = Directory(
      p.join(_recordingsDirectory.path, _dateDirectoryName(startedAt)),
    );
    await dateDirectory.create(recursive: true);
    final String tracking = trackingNumber.trim();
    final String baseName = _sanitizeFileName(
      tracking.isEmpty
          ? '${RecordingSession.automaticName(startedAt)}_'
                '${operationMode.fileNameLabel}'
          : '${tracking}_${_timestamp(startedAt)}_'
                '${operationMode.fileNameLabel}',
    );
    String destinationPath = p.join(dateDirectory.path, '$baseName.mp4');
    final File source = File(sourcePath);
    if (p.normalize(source.path) == p.normalize(destinationPath)) {
      return destinationPath;
    }
    if (await File(destinationPath).exists()) {
      final String suffix = sessionId.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
      final String shortSuffix = suffix.length <= 8
          ? suffix
          : suffix.substring(suffix.length - 8);
      final String collisionSuffix = shortSuffix.isEmpty
          ? '${startedAt.millisecondsSinceEpoch}'
          : shortSuffix;
      var collisionIndex = 1;
      do {
        final String numberedSuffix = collisionIndex == 1
            ? collisionSuffix
            : '${collisionSuffix}_$collisionIndex';
        destinationPath = p.join(
          dateDirectory.path,
          '${baseName}_$numberedSuffix.mp4',
        );
        collisionIndex++;
      } while (await File(destinationPath).exists());
    }
    final pending = p.equals(
      source.parent.path,
      _pendingRecordingsDirectory.path,
    );
    if (pending || recoverySession != null) {
      final stat = await source.stat();
      if (stat.type != FileSystemEntityType.file) {
        throw FileSystemException('录像源文件不存在', sourcePath);
      }
      final draft =
          recoverySession ??
          RecordingSession(
            id: sessionId,
            filePath: sourcePath,
            startedAt: startedAt,
            endedAt: stat.modified.isAfter(startedAt)
                ? stat.modified
                : startedAt.add(const Duration(seconds: 1)),
            operationMode: operationMode,
            markers: [
              if (tracking.isNotEmpty)
                BarcodeMarker(
                  code: tracking,
                  occurredAt: startedAt,
                  offset: Duration.zero,
                ),
            ],
          );
      if (draft.id != sessionId) {
        throw StateError('归档会话不匹配');
      }
      await _recordingDatabase.beginArchive(
        sessionId,
        jsonEncode({
          ...draft.toJson(),
          'filePath': p.relative(
            destinationPath,
            from: _recordingsDirectory.path,
          ),
          'archiveBytes': stat.size,
          if (pending) 'pendingName': p.basename(sourcePath),
        }),
      );
    }
    try {
      await source.rename(destinationPath);
    } on FileSystemException {
      // 同一录像目录内移动失败时保留待恢复源文件，避免留下两份候选。
      if (pending) rethrow;
      await source.copy(destinationPath);
      try {
        await source.delete();
      } on FileSystemException {
        // The copied recording is already safe; temp cleanup can be retried by the OS.
      }
    }
    return destinationPath;
  }

  Future<String> recordingPath(String sessionId) async {
    await initialize();
    return p.join(_pendingRecordingsDirectory.path, '$sessionId.mp4');
  }

  static String _dateDirectoryName(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  static String _timestamp(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}'
      '${value.month.toString().padLeft(2, '0')}'
      '${value.day.toString().padLeft(2, '0')}_'
      '${value.hour.toString().padLeft(2, '0')}'
      '${value.minute.toString().padLeft(2, '0')}'
      '${value.second.toString().padLeft(2, '0')}';

  static String _sanitizeFileName(String value) {
    final String sanitized = value
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'[. ]+$'), '')
        .trim();
    return sanitized.isEmpty ? '未识别面单' : sanitized;
  }

  Future<List<RecordingSession>> addSession(RecordingSession session) async {
    return addSessions(<RecordingSession>[session]);
  }

  Future<List<RecordingSession>> addSessions(
    List<RecordingSession> newSessions,
  ) => _serializeSessionMutation(() async {
    await initialize();
    await _recordingDatabase.upsertSessions(newSessions);
    return _loadRecentSessionsUnlocked();
  });

  Future<List<RecordingSession>> updateSession(
    RecordingSession updatedSession,
  ) => _serializeSessionMutation(() async {
    await initialize();
    final List<RecordingSession> existing = await _recordingDatabase
        .findActiveByIds(<String>{updatedSession.id});
    if (existing.isEmpty) {
      throw StateError('找不到要更新的录像片段');
    }
    await _recordingDatabase.upsertSessions(<RecordingSession>[updatedSession]);
    return _loadRecentSessionsUnlocked();
  });

  Future<List<RecordingSession>> loadPendingWatermarkSessions({
    int limit = 1,
    int? afterStartedAt,
    String? afterId,
  }) async {
    await initialize();
    final List<RecordingSession> sessions = await _recordingDatabase
        .loadPendingWatermarkSessions(
          limit: limit,
          afterStartedAt: afterStartedAt,
          afterId: afterId,
        );
    return _resolveAndRepair(sessions);
  }

  Future<WatermarkAttemptClaim?> claimPendingWatermarkAttempt({
    required String sessionId,
    required int expectedAttempt,
    required int maximumAttempts,
  }) async {
    await initialize();
    return _recordingDatabase.claimPendingWatermarkAttempt(
      sessionId: sessionId,
      expectedAttempt: expectedAttempt,
      maximumAttempts: maximumAttempts,
    );
  }

  Future<RecordingSession?> failProcessingWatermark({
    required String sessionId,
    required String ownerId,
    required String operationId,
  }) async {
    await initialize();
    return _recordingDatabase.failProcessingWatermark(
      sessionId: sessionId,
      ownerId: ownerId,
      operationId: operationId,
    );
  }

  Future<RecordingSession?> finalizeWatermarkClaim({
    required RecordingSession session,
    required String ownerId,
    required String operationId,
  }) async {
    await initialize();
    return _recordingDatabase.finalizeWatermarkClaim(
      session: session,
      ownerId: ownerId,
      operationId: operationId,
    );
  }

  Future<List<RecordingSession>> deleteSessions(
    Set<String> sessionIds,
  ) => _serializeSessionMutation(() async {
    if (sessionIds.isEmpty) {
      await initialize();
      return _loadRecentSessionsUnlocked();
    }
    await initialize();
    final List<RecordingSession> removed = await _recordingDatabase
        .findActiveByIds(sessionIds);
    await _recordingDatabase.markDeleted(
      removed,
      reason: DeletionReason.userManual,
    );
    for (final String filePath
        in removed
            .map((RecordingSession item) => p.normalize(item.filePath))
            .toSet()) {
      if (await _recordingDatabase.activeReferenceCount(filePath) > 0 ||
          !p.isWithin(_recordingsDirectory.path, filePath)) {
        continue;
      }
      final File file = File(filePath);
      if (await file.exists()) {
        try {
          await file.delete();
        } on FileSystemException {
          // The record is already removed; an orphan file is safer than data loss.
        }
      }
    }
    return _loadRecentSessionsUnlocked();
  });

  Future<void> deleteFileIfUnreferenced(String filePath) =>
      _serializeSessionMutation(() async {
        await initialize();
        final String normalizedPath = p.normalize(filePath);
        if (await _recordingDatabase.activeReferenceCount(normalizedPath) > 0 ||
            !p.isWithin(_recordingsDirectory.path, normalizedPath)) {
          return;
        }
        final File file = File(normalizedPath);
        if (!await file.exists()) return;
        try {
          await file.delete();
          developer.log(
            '已清理完成水印替换的旧录像：$normalizedPath',
            name: 'PackingProof.VideoCleanup',
          );
        } on FileSystemException {
          // Keeping an unreferenced source is safer than removing a newer file.
        }
      });

  Future<WorkMode> loadWorkMode() async {
    return (await loadSettings()).workMode;
  }

  Future<AppSettings> loadSettings() =>
      _serializeSettingsMutation(_loadSettingsUnlocked);

  static const _protectedSettings = AppSettings(
    unbackedRetention: UnbackedRetentionPolicy.keepForever,
    backedRetention: BackedRetentionPolicy.keepForever,
    returnUnbackedRetention: UnbackedRetentionPolicy.keepForever,
    returnBackedRetention: BackedRetentionPolicy.keepForever,
    storagePressurePolicy: StoragePressurePolicy.preserveFootage,
  );

  Future<AppSettings> _loadSettingsUnlocked() async {
    await initialize();
    final File backupFile = File('${_settingsFile.path}.bak');
    if (!await _settingsFile.exists() && await backupFile.exists()) {
      await backupFile.rename(_settingsFile.path);
    }
    if (!await _settingsFile.exists()) {
      // 归档损坏文件后若写入被中断，下次仍要与全新安装区分。
      final archived = await _rootDirectory!
          .list(followLinks: false)
          .any(
            (entry) =>
                entry is File &&
                p.basename(entry.path).startsWith('settings-corrupt-'),
          );
      return archived ? _protectedSettings : const AppSettings();
    }
    try {
      return await _readSettingsFile();
    } on Object {
      await _archiveCorruptSettings();
      if (await backupFile.exists()) {
        await backupFile.rename(_settingsFile.path);
        try {
          return await _readSettingsFile();
        } on Object {
          await _archiveCorruptSettings();
        }
      }
      await _writeSettingsUnlocked(_protectedSettings);
      return _protectedSettings;
    }
  }

  Future<AppSettings> _readSettingsFile() async {
    final Object? decoded = jsonDecode(await _settingsFile.readAsString());
    final Map<String, Object?> values = Map<String, Object?>.from(
      decoded! as Map<Object?, Object?>,
    );
    return AppSettings.fromJson(values);
  }

  Future<void> _archiveCorruptSettings() async {
    if (!await _settingsFile.exists()) return;
    final String backupName =
        'settings-corrupt-${DateTime.now().microsecondsSinceEpoch}.json';
    await _settingsFile.rename(p.join(_rootDirectory!.path, backupName));
  }

  Future<void> saveAutoDimScreen(bool enabled) =>
      _updateSettings((value) => value.copyWith(autoDimScreen: enabled));

  Future<void> saveStopBarcode(String code) =>
      _updateSettings((value) => value.copyWith(stopBarcode: code));

  Future<void> savePostRollSeconds(int seconds) =>
      _updateSettings((value) => value.copyWith(postRollSeconds: seconds));

  Future<void> saveWorkMode(WorkMode mode) =>
      _updateSettings((AppSettings value) => value.copyWith(workMode: mode));

  Future<void> saveOperationMode(RecordingOperationMode mode) =>
      _updateSettings(
        (AppSettings value) => value.copyWith(operationMode: mode),
      );

  Future<void> saveSpeechEnabled(bool enabled) => _updateSettings(
    (AppSettings value) => value.copyWith(speechEnabled: enabled),
  );

  Future<void> saveOrderSpeechEnabled(bool enabled) => _updateSettings(
    (AppSettings value) => value.copyWith(orderSpeechEnabled: enabled),
  );

  Future<void> saveMaxVolumeEnabled(bool enabled) => _updateSettings(
    (AppSettings value) => value.copyWith(maxVolumeEnabled: enabled),
  );

  Future<void> saveRecordAudioEnabled(bool enabled) => _updateSettings(
    (AppSettings value) => value.copyWith(recordAudioEnabled: enabled),
  );

  Future<void> saveWatermarkEnabled(bool enabled) => _updateSettings(
    (AppSettings value) => value.copyWith(watermarkEnabled: enabled),
  );

  Future<void> saveManualTrackingValidationEnabled(bool enabled) =>
      _updateSettings(
        (AppSettings value) =>
            value.copyWith(manualTrackingValidationEnabled: enabled),
      );

  Future<void> saveCameraCapabilityState(Map<String, Object?> state) =>
      _updateSettings(
        (AppSettings value) => value.copyWith(
          cameraCapabilityState: Map<String, Object?>.of(state),
        ),
      );

  Future<void> saveCameraCapabilityPreference(
    RecordingOperationMode operationMode,
    CameraCapabilityPreference preference,
  ) => _updateSettings(
    (AppSettings value) => operationMode == RecordingOperationMode.returnGoods
        ? value.copyWith(returnCameraCapabilityPreference: preference)
        : value.copyWith(shippingCameraCapabilityPreference: preference),
  );

  Future<void> saveScanBeepEnabled(bool enabled) => _updateSettings(
    (AppSettings value) => value.copyWith(scanBeepEnabled: enabled),
  );

  Future<void> saveScanQrCodes(bool enabled) => _updateSettings(
    (AppSettings value) => value.copyWith(scanQrCodes: enabled),
  );

  Future<void> savePreferredVideoCodec(RecordingVideoCodec codec) =>
      _updateSettings(
        (AppSettings value) => value.copyWith(preferredVideoCodec: codec),
      );

  Future<void> saveRecordingSpec(RecordingSpecPreset spec) => _updateSettings(
    (AppSettings value) => value.copyWith(recordingSpec: spec),
  );

  Future<void> saveRecordingOrientation(RecordingOrientation orientation) =>
      _updateSettings(
        (AppSettings value) =>
            value.copyWith(recordingOrientation: orientation),
      );

  Future<void> saveCourierRules(CourierRules rules) => _updateSettings(
    (AppSettings settings) => settings.copyWith(courierRules: rules),
  );

  Future<void> saveHistoryPageSize(int pageSize) => _updateSettings(
    (AppSettings settings) => settings.copyWith(
      historyPageSize: AppSettings.normalizeHistoryPageSize(pageSize),
    ),
  );

  /// 解析录像文件的实际路径；找不到时返回 null，并记录诊断信息。
  Future<String?> resolveRecordingPath(String storedPath) async {
    await initialize();
    final RecordingPathResolution resolution = await _pathResolver.resolve(
      storedPath,
    );
    final String? resolved = resolution.resolvedPath;
    if (resolution.repaired) {
      developer.log(
        '录像路径自动修复：$storedPath -> $resolved',
        name: 'PackingProof.PathFix',
      );
    } else if (resolved == null) {
      await _pathDiagnostics.recordMissing(
        storedPath: storedPath,
        recordingsRoot: _recordingsDirectory.path,
        attemptedPaths: resolution.attemptedPaths,
      );
    }
    return resolved;
  }

  Future<List<RecordingSession>> _resolveAndRepair(
    List<RecordingSession> sessions, {
    Map<String, int>? available,
  }) async {
    if (sessions.isEmpty) return sessions;
    final Map<String, String?> resolvedPaths = await _resolvePathMap(
      sessions.map((RecordingSession session) => session.filePath).toSet(),
    );
    final List<RecordingSession> resolved = <RecordingSession>[];
    final Map<String, String> repairs = <String, String>{};
    for (final RecordingSession session in sessions) {
      final String? resolvedPath = resolvedPaths[session.filePath];
      final RecordingSession sessionWithPath =
          resolvedPath == null || resolvedPath == session.filePath
          ? session
          : session.copyWith(filePath: resolvedPath);
      resolved.add(sessionWithPath);
      final restored =
          resolvedPath != null &&
          available != null &&
          !available.containsKey(session.id);
      if (restored || sessionWithPath.filePath != session.filePath) {
        repairs[session.id] = sessionWithPath.filePath;
      }
    }
    if (repairs.isNotEmpty) {
      final sizes = await _recordingDatabase.repairFilePaths(repairs);
      available?.addAll(sizes);
    }
    return resolved;
  }

  Future<Map<String, String?>> _resolvePathMap(
    Iterable<String> storedPaths,
  ) async {
    final Map<String, String?> resolved = <String, String?>{};
    final Map<String, RecordingPathResolution> resolutions = await _pathResolver
        .resolveBatch(storedPaths);
    for (final MapEntry<String, RecordingPathResolution> entry
        in resolutions.entries) {
      final RecordingPathResolution resolution = entry.value;
      resolved[entry.key] = resolution.resolvedPath;
      if (resolution.repaired) {
        developer.log(
          '录像路径自动修复：${entry.key} -> ${resolution.resolvedPath}',
          name: 'PackingProof.PathFix',
        );
      } else if (resolution.resolvedPath == null) {
        await _pathDiagnostics.recordMissing(
          storedPath: entry.key,
          recordingsRoot: _recordingsDirectory.path,
          attemptedPaths: resolution.attemptedPaths,
        );
      }
    }
    return resolved;
  }

  Future<void> saveStartupNoticeVersion(int version) => _updateSettings(
    (AppSettings value) => value.copyWith(startupNoticeVersion: version),
  );

  Future<void> saveLastLoggedAppIdentity({
    required String version,
    required int buildNumber,
    required String buildIdentity,
  }) => _updateSettings(
    (AppSettings value) => value.copyWith(
      lastLoggedAppVersion: version,
      lastLoggedAppBuildNumber: buildNumber,
      lastLoggedBuildIdentity: buildIdentity,
    ),
  );

  Future<bool> tryReserveMobileUpdatePrompt(
    DateTime now, {
    int maximumPerDay = 2,
  }) => _serializeSettingsMutation(() async {
    final AppSettings settings = await _loadSettingsUnlocked();
    final String today =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final int currentCount = settings.mobileUpdatePromptDate == today
        ? settings.mobileUpdatePromptCount
        : 0;
    if (currentCount >= maximumPerDay) {
      return false;
    }

    await _writeSettingsUnlocked(
      settings.copyWith(
        mobileUpdatePromptDate: today,
        mobileUpdatePromptCount: currentCount + 1,
      ),
    );
    return true;
  });

  Future<void> saveLanBackupAutoEnabled(bool enabled) => _updateSettings(
    (AppSettings value) => value.copyWith(lanBackupAutoEnabled: enabled),
  );

  Future<void> saveGalleryAutoBackupEnabled(bool enabled) => _updateSettings(
    (AppSettings value) => value.copyWith(galleryAutoBackupEnabled: enabled),
  );

  Future<void> saveHiddenRemoteRecordingIds(Set<int> ids) => _updateSettings(
    (AppSettings value) => value.copyWith(hiddenRemoteRecordingIds: ids),
  );

  Future<void> saveBackupRetention({
    required UnbackedRetentionPolicy unbacked,
    required BackedRetentionPolicy backed,
    UnbackedRetentionPolicy returnUnbacked = UnbackedRetentionPolicy.days3,
    BackedRetentionPolicy returnBacked = BackedRetentionPolicy.days1,
    StoragePressurePolicy storagePressurePolicy =
        StoragePressurePolicy.defaultValue,
  }) => _updateSettings(
    (AppSettings value) => value.copyWith(
      unbackedRetention: unbacked,
      backedRetention: backed,
      returnUnbackedRetention: returnUnbacked,
      returnBackedRetention: returnBacked,
      storagePressurePolicy: storagePressurePolicy,
    ),
  );

  Future<void> queueStorageNotice(StorageNotice notice) => _updateSettings(
    (AppSettings value) => value.copyWith(
      storageNoticeState: value.storageNoticeState.queue(notice),
    ),
  );

  Future<StorageNotice?> takeStorageNoticeAfterWork(DateTime now) =>
      _serializeSettingsMutation(() async {
        final AppSettings settings = await _loadSettingsUnlocked();
        final result = settings.storageNoticeState.take(now);
        final previous = settings.storageNoticeState;
        if (previous.pending == null &&
            previous.shownDate == result.state.shownDate &&
            previous.shownCount == result.state.shownCount) {
          return null;
        }
        await _writeSettingsUnlocked(
          settings.copyWith(storageNoticeState: result.state),
        );
        return result.notice;
      });

  Future<void> saveSettings(AppSettings settings) =>
      _serializeSettingsMutation(() => _writeSettingsUnlocked(settings));

  Future<void> _updateSettings(
    AppSettings Function(AppSettings value) update,
  ) => _serializeSettingsMutation(() async {
    final AppSettings settings = await _loadSettingsUnlocked();
    await _writeSettingsUnlocked(update(settings));
  });

  Future<void> _writeSettingsUnlocked(AppSettings settings) async {
    await initialize();
    final String contents = const JsonEncoder.withIndent(
      '  ',
    ).convert(settings.toJson());
    final File tempFile = File('${_settingsFile.path}.tmp');
    final File backupFile = File('${_settingsFile.path}.bak');
    await tempFile.writeAsString(contents, flush: true);
    if (await backupFile.exists()) {
      await backupFile.delete();
    }
    final bool hadSettings = await _settingsFile.exists();
    if (hadSettings) {
      await _settingsFile.rename(backupFile.path);
    }
    try {
      await tempFile.rename(_settingsFile.path);
    } on Object {
      if (hadSettings &&
          !await _settingsFile.exists() &&
          await backupFile.exists()) {
        await backupFile.rename(_settingsFile.path);
      }
      rethrow;
    }
    if (await backupFile.exists()) {
      await backupFile.delete();
    }
    try {
      await settingsChanged?.call(settings);
    } on Object {
      // broad-catch: 诊断回调失败不得把已落盘的设置伪装成保存失败。
    }
  }

  Future<T> _serializeSessionMutation<T>(Future<T> Function() action) {
    final Completer<T> result = Completer<T>();
    _pendingSessionMutations++;
    _sessionMutationTail = _sessionMutationTail.catchError((Object _) {}).then((
      _,
    ) async {
      try {
        result.complete(await action());
      } on Object catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      } finally {
        _pendingSessionMutations--;
      }
    });
    return result.future;
  }

  Future<T> _serializeSettingsMutation<T>(Future<T> Function() action) {
    final Completer<T> result = Completer<T>();
    _pendingSettingsMutations++;
    _settingsMutationTail = _settingsMutationTail
        .catchError((Object _) {})
        .then((_) async {
          try {
            result.complete(await action());
          } on Object catch (error, stackTrace) {
            result.completeError(error, stackTrace);
          } finally {
            _pendingSettingsMutations--;
          }
        });
    return result.future;
  }
}
