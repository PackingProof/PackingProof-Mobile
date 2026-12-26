import 'package:flutter/services.dart';

import '../platform_capabilities.dart';
import '../platform_exceptions.dart';

class ScreenDimPlatform {
  static const _channel = MethodChannel('app.packingproof.mobile/screen_dim');

  Future<void> setDimmed(bool dimmed) => _send(dimmed ? 'dim' : 'restore');

  Future<void> _send(String method) async {
    try {
      await _channel.invokeMethod<void>(method);
    } on MissingPluginException {
      throw const CapabilityUnavailableException(
        PlatformCapability.screenDimming,
      );
    }
  }
}
