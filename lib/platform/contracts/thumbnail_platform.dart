import 'dart:typed_data';

abstract interface class ThumbnailPlatform {
  Future<String?> generate(String filePath);
}

abstract interface class VideoThumbnailPlatform implements ThumbnailPlatform {
  Future<Uint8List?> timelineFrame(String path, int positionMs);
}
