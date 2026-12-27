import 'dart:typed_data';

import '../contracts/thumbnail_platform.dart';
import '../platform_capabilities.dart';
import '../platform_exceptions.dart';

class UnsupportedThumbnailPlatform implements VideoThumbnailPlatform {
  const UnsupportedThumbnailPlatform();

  @override
  Future<String?> generate(String filePath) {
    throw const CapabilityUnavailableException(
      PlatformCapability.recordingThumbnail,
      reason: '当前平台暂不支持生成录像预览图',
    );
  }

  @override
  Future<Uint8List?> timelineFrame(String path, int positionMs) {
    throw const CapabilityUnavailableException(
      PlatformCapability.recordingThumbnail,
      reason: '当前平台暂不支持剪辑预览图',
    );
  }
}
