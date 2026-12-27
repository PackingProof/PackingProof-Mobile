import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../services/remote_video_clip_service.dart';
import '../widgets/video_trim_editor.dart';
import '../widgets/video_trim_timeline.dart';

class RemoteVideoTrimScreen extends StatefulWidget {
  const RemoteVideoTrimScreen({
    required this.videoId,
    required this.playUri,
    required this.duration,
    required this.service,
    super.key,
  });

  final int videoId;
  final Uri playUri;
  final Duration duration;
  final RemoteVideoClipSink service;

  @override
  State<RemoteVideoTrimScreen> createState() => _RemoteVideoTrimScreenState();
}

class _RemoteVideoTrimScreenState extends State<RemoteVideoTrimScreen> {
  static final _drafts = <(String, int), VideoClipRange>{};
  (String, int) get _key => (widget.playUri.origin, widget.videoId);
  String? _taskId;
  int _revision = 0;
  bool _busy = false;
  ClipDownloadCancellation? _download;
  double? _progress;
  String _status = '';

  void _remember(VideoClipRange range) {
    _drafts.remove(_key);
    _drafts[_key] = range;
    if (_drafts.length > 32) _drafts.remove(_drafts.keys.first);
  }

  Future<void> _generate(VideoClipRange range) async {
    if (_busy) return;
    _remember(range);
    final revision = ++_revision;
    bool active() => mounted && revision == _revision;
    final service = widget.service;
    setState(() {
      _busy = true;
      _progress = null;
      _status = '电脑正在生成剪辑';
    });
    try {
      final id = await service.start(
        widget.videoId,
        range.start.inMilliseconds / 1000,
        range.end.inMilliseconds / 1000,
      );
      if (!active()) {
        await service.cancel(id);
        return;
      }
      _taskId = id;
      while (active()) {
        final task = await service.task(id);
        if (!active()) return;
        final status = '${task['status'] ?? ''}';
        if (status == 'completed') {
          final uri = widget.playUri.resolve('${task['downloadUrl'] ?? ''}');
          setState(() => _status = '正在下载剪辑');
          final cancellation = _download = ClipDownloadCancellation();
          final file = await service.download(
            uri,
            cancellation: cancellation,
            onProgress: (value) {
              if (active()) setState(() => _progress = value);
            },
          );
          if (!mounted || revision != _revision) {
            if (await file.exists()) await file.delete();
            return;
          }
          _download = null;
          _taskId = null;
          Navigator.of(context).pop(file);
          return;
        }
        if (status == 'failed' ||
            status == 'canceled' ||
            status == 'not_found') {
          throw StateError('${task['message'] ?? '剪辑生成失败'}');
        }
        setState(() => _status = '${task['message'] ?? '电脑正在生成剪辑'}');
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    } on Object catch (error) {
      if (!mounted || revision != _revision) return;
      _download = null;
      _taskId = null;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.toString().replaceFirst('Bad state: ', '')),
        ),
      );
    }
  }

  void _stopWaiting() {
    _revision++;
    _download?.cancel();
    _download = null;
  }

  Future<void> _cancel() async {
    _stopWaiting();
    final id = _taskId;
    _taskId = null;
    if (mounted) setState(() => _busy = false);
    if (id != null) {
      try {
        await widget.service.cancel(id);
      } on Exception catch (error) {
        debugPrint('电脑剪辑任务取消失败 ${error.runtimeType}');
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('已停止等待，电脑可能仍在生成剪辑')));
        }
      }
    }
  }

  @override
  void dispose() {
    final id = _taskId;
    _stopWaiting();
    if (id != null) {
      unawaited(
        widget.service.cancel(id).catchError((Object error) {
          debugPrint('退出剪辑页后取消任务失败 ${error.runtimeType}');
        }),
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => VideoTrimEditor(
    createPlayer: () => VideoPlayerController.networkUrl(
      widget.playUri,
      httpHeaders: widget.service.headers,
    ),
    initialRange: _drafts[_key] ?? (start: Duration.zero, end: widget.duration),
    frames: (_) => TimelineFrames.remote(widget.service, widget.videoId),
    onRangeEnd: _remember,
    onExport: _generate,
    onCancel: _busy ? _cancel : null,
    progress: _progress,
    status: _status,
  );
}
