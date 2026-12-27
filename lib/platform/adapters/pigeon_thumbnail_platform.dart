import 'dart:typed_data';

import '../contracts/thumbnail_platform.dart';
import '../generated/platform_api.g.dart';

class PigeonThumbnailPlatform implements VideoThumbnailPlatform {
  PigeonThumbnailPlatform({MediaProcessingHostApi? api})
    : _api = api ?? MediaProcessingHostApi();

  final MediaProcessingHostApi _api;

  @override
  Future<String?> generate(String filePath) async {
    if (filePath.isEmpty) return null;
    return _api.generateThumbnail(ThumbnailRequest(path: filePath));
  }

  @override
  Future<Uint8List?> timelineFrame(String path, int positionMs) =>
      _api.timelineFrame(path, positionMs);
}
