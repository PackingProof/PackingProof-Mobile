import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../models/recording_session.dart';
import '../widgets/video_trim_editor.dart';
import '../widgets/video_trim_timeline.dart';

export '../widgets/video_trim_editor.dart' show VideoClipRange;

class VideoTrimScreen extends StatelessWidget {
  const VideoTrimScreen({required this.session, super.key});

  final RecordingSession session;

  @override
  Widget build(BuildContext context) => VideoTrimEditor(
    createPlayer: () => VideoPlayerController.file(File(session.filePath)),
    initialRange: (start: session.mediaStart, end: session.playbackEnd),
    frames: (duration) => TimelineFrames.local(session.filePath, duration),
    onExport: (range) => Navigator.pop(context, range),
  );
}
