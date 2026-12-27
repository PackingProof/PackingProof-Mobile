import 'dart:async';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'video_trim_timeline.dart';

typedef VideoClipRange = ({Duration start, Duration end});

class VideoTrimEditor extends StatefulWidget {
  const VideoTrimEditor({
    required this.createPlayer,
    required this.initialRange,
    required this.frames,
    required this.onExport,
    this.onRangeEnd,
    this.onCancel,
    this.progress,
    this.status = '',
    super.key,
  });
  final VideoPlayerController Function() createPlayer;
  final VideoClipRange initialRange;
  final Widget Function(Duration duration) frames;
  final ValueChanged<VideoClipRange> onExport;
  final ValueChanged<VideoClipRange>? onRangeEnd;
  final VoidCallback? onCancel;
  final double? progress;
  final String status;
  @override
  State<VideoTrimEditor> createState() => _VideoTrimEditorState();
}

class _VideoTrimEditorState extends State<VideoTrimEditor> {
  late final VideoPlayerController video;
  late final Widget frames;
  late RangeValues range;
  double total = 0;
  bool playing = false, ready = false, failed = false;
  bool get busy => widget.onCancel != null;
  Timer? throttle;
  Duration? pending;
  Future<void>? seeking;
  Duration ms(double v) => Duration(milliseconds: v.round());
  VideoClipRange get selection => (start: ms(range.start), end: ms(range.end));

  @override
  void initState() {
    super.initState();
    video = widget.createPlayer();
    unawaited(initialize());
  }

  Future<void> initialize() async {
    try {
      await video.initialize();
      if (!mounted) return;
      final duration = video.value.duration;
      total = duration.inMilliseconds.toDouble();
      if (total <= 0) throw StateError('录像时长不可用');
      final start = widget.initialRange.start.inMilliseconds.toDouble();
      final end = widget.initialRange.end.inMilliseconds.toDouble().clamp(
        0.0,
        total,
      );
      range = start >= 0 && end > start
          ? RangeValues(start, end)
          : RangeValues(0, total);
      frames = widget.frames(duration);
      if (range.start > 0) await video.seekTo(selection.start);
      if (!mounted) return;
      video.addListener(checkEnd);
      setState(() => ready = true);
    } on Object catch (error) {
      debugPrint('剪辑预览初始化失败 ${error.runtimeType}');
      if (mounted) setState(() => failed = true);
    }
  }

  void checkEnd() {
    if (playing && video.value.position >= selection.end) pause();
  }

  void pause() {
    if (!playing) return;
    setState(() => playing = false);
    unawaited(video.pause());
  }

  Future<void> toggle() async {
    if (busy) return;
    if (playing) return pause();
    flush();
    await seeking;
    if (!mounted || busy || pending != null || seeking != null) return;
    final pos = video.value.position;
    if (pos < selection.start ||
        pos >= selection.end - const Duration(milliseconds: 50)) {
      await video.seekTo(selection.start);
    }
    if (!mounted || busy) return;
    setState(() => playing = true);
    await video.play();
  }

  // 拖动只保留最新位置，原生播放器一次只执行一次定位。
  void change(RangeValues value) {
    if (value.end - value.start < total.clamp(0, 500)) return;
    pause();
    final left = value.start != range.start;
    setState(() => range = value);
    pending = ms(left ? value.start : (value.end - 1).clamp(0.0, total));
    throttle ??= Timer(const Duration(milliseconds: 100), flush);
  }

  void flush() {
    throttle?.cancel();
    throttle = null;
    if (seeking != null || pending == null || !mounted) return;
    final target = pending!;
    pending = null;
    seeking = seek(target).whenComplete(() {
      seeking = null;
      if (mounted && throttle == null && pending != null) flush();
    });
  }

  Future<void> seek(Duration target) async {
    try {
      await video.seekTo(target);
    } on Exception {
      // broad-catch: 拖动时定位可能因网络或播放器切换失败，保留选区并继续处理最新位置。
    }
  }

  @override
  void dispose() {
    throttle?.cancel();
    video.removeListener(checkEnd);
    unawaited(video.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('剪辑片段')),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.fromLTRB(18, 8, 18, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy) ...[
            LinearProgressIndicator(value: widget.progress),
            const SizedBox(height: 8),
            Text(widget.status, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 10),
          ],
          Row(
            children: [
              if (busy) ...[
                OutlinedButton(
                  onPressed: widget.onCancel,
                  child: const Text('取消'),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: FilledButton.icon(
                  onPressed: !ready || busy
                      ? null
                      : () {
                          pause();
                          widget.onExport(selection);
                        },
                  icon: const Icon(Icons.ios_share_rounded),
                  label: const Text('导出剪辑'),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
    body: failed
        ? const Center(child: Text('录像无法剪辑，请检查文件或连接'))
        : !ready
        ? const Center(child: CircularProgressIndicator())
        : editor(context),
  );
  Widget editor(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
    children: [
      Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.46,
          ),
          child: AspectRatio(
            aspectRatio: video.value.aspectRatio,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: GestureDetector(
                onTap: busy ? null : toggle,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(child: VideoPlayer(video)),
                    Center(
                      child: IconButton.filled(
                        tooltip: playing ? '暂停预览' : '播放选区',
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black54,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: busy ? null : toggle,
                        icon: Icon(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 32,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 18),
      Row(
        children: [
          const Text(
            '保留范围',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          ),
          const Spacer(),
          Text(
            '已选 ${time(range.end - range.start)}',
            style: TextStyle(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
      const SizedBox(height: 10),
      VideoTrimTimeline(
        frames: frames,
        range: range,
        total: total,
        onChanged: busy ? null : change,
        onEnd: (_) {
          flush();
          widget.onRangeEnd?.call(selection);
        },
      ),
      const SizedBox(height: 8),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        children: [
          Text('起点 ${time(range.start)}'),
          Text('终点 ${time(range.end)}'),
        ],
      ),
    ],
  );
  String time(double milliseconds) {
    final tenths = (milliseconds / 100).round();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(tenths ~/ 600)}:${two(tenths ~/ 10 % 60)}.${tenths % 10}';
  }
}
