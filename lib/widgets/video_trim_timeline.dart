import 'dart:async';
import 'package:flutter/material.dart';
import '../platform/platform_container.dart';
import '../platform/platform_capabilities.dart';
import '../services/remote_video_clip_service.dart';

class VideoTrimTimeline extends StatelessWidget {
  const VideoTrimTimeline({
    required this.frames,
    required this.range,
    required this.total,
    required this.onChanged,
    required this.onEnd,
    super.key,
  });
  final Widget frames;
  final RangeValues range;
  final double total;
  final ValueChanged<RangeValues>? onChanged;
  final ValueChanged<RangeValues> onEnd;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
        height: 68,
        child: LayoutBuilder(
          builder: (context, box) {
            const inset = 20.0;
            final width = box.maxWidth - inset * 2;
            final start = inset + width * range.start / total;
            final end = inset + width * range.end / total;
            Widget handle(double x) => Positioned(
              left: x - 8,
              width: 16,
              top: 0,
              bottom: 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Center(
                  child: Container(
                    width: 3,
                    height: 22,
                    color: Theme.of(context).colorScheme.onPrimary,
                  ),
                ),
              ),
            );
            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  left: inset,
                  right: inset,
                  top: 3,
                  bottom: 3,
                  child: RepaintBoundary(child: frames),
                ),
                for (final (x, w) in [
                  (inset, start - inset),
                  (end, (box.maxWidth - inset - end).clamp(0.0, width)),
                ])
                  Positioned(
                    left: x,
                    width: w,
                    top: 3,
                    bottom: 3,
                    child: const ColoredBox(color: Colors.black54),
                  ),
                Positioned(
                  left: start,
                  width: end - start,
                  top: 0,
                  bottom: 0,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.symmetric(
                        horizontal: BorderSide(color: color, width: 3),
                      ),
                    ),
                  ),
                ),
                handle(start),
                handle(end),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: Colors.transparent,
                    inactiveTrackColor: Colors.transparent,
                    disabledActiveTrackColor: Colors.transparent,
                    disabledInactiveTrackColor: Colors.transparent,
                    thumbColor: Colors.transparent,
                    disabledThumbColor: Colors.transparent,
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: inset,
                    ),
                    rangeThumbShape: const RoundRangeSliderThumbShape(
                      enabledThumbRadius: 0,
                      disabledThumbRadius: 0,
                      elevation: 0,
                      pressedElevation: 0,
                    ),
                    minThumbSeparation: 0,
                    trackHeight: 0,
                  ),
                  child: RangeSlider(
                    key: const Key('trim-range'),
                    values: range,
                    max: total,
                    onChanged: onChanged,
                    onChangeEnd: onEnd,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class TimelineFrames extends StatefulWidget {
  const TimelineFrames.local(
    String this.path,
    Duration this.duration, {
    super.key,
  }) : service = null,
       videoId = null;
  const TimelineFrames.remote(
    RemoteVideoClipSink this.service,
    int this.videoId, {
    super.key,
  }) : path = null,
       duration = null;
  final String? path;
  final Duration? duration;
  final int? videoId;
  final RemoteVideoClipSink? service;
  @override
  State<TimelineFrames> createState() => _TimelineFramesState();
}

class _TimelineFramesState extends State<TimelineFrames> {
  static const count = 8;
  final images = List<ImageProvider?>.filled(count, null);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(load());
    });
  }

  Future<void> load() async {
    final service = widget.service;
    if (service != null) {
      try {
        final items = await service.loadTimeline(
          widget.videoId!,
          frameCount: count,
        );
        if (!mounted || items.isEmpty) return;
        setState(() {
          for (var i = 0; i < count; i++) {
            final frame = items[(i * (items.length - 1) / (count - 1)).round()];
            images[i] = ResizeImage.resizeIfNeeded(
              144,
              null,
              NetworkImage(frame.uri.toString(), headers: service.headers),
            );
          }
        });
      } on Exception catch (error) {
        debugPrint('电脑剪辑时间轴不可用，保留视频预览 ${error.runtimeType}');
      }
      return;
    }
    final container = AppContainer.forCurrentPlatform();
    if (!container.capabilities.supports(
      PlatformCapability.recordingThumbnail,
    )) {
      return;
    }
    final duration = widget.duration!.inMilliseconds;
    for (var i = 0; i < count && mounted; i++) {
      final position = duration * (2 * i + 1) ~/ (2 * count);
      try {
        final bytes = await container.thumbnail.timelineFrame(
          widget.path!,
          position,
        );
        if (!mounted) return;
        if (bytes != null && bytes.isNotEmpty) {
          setState(() => images[i] = MemoryImage(bytes));
        }
      } on Exception {
        // broad-catch: 解码失败的单帧保留占位，继续提取其他缩略图，避免逐帧重复报错。
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, image) in images.indexed)
            Expanded(
              child: ColoredBox(
                color: index.isEven
                    ? colors.surfaceContainerHigh
                    : colors.surfaceContainerHighest,
                child: image == null
                    ? null
                    : Image(
                        image: image,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
              ),
            ),
        ],
      ),
    );
  }
}
