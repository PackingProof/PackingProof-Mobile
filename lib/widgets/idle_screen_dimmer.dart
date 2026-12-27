import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform/adapters/screen_dim_platform.dart';
import '../platform/platform_exceptions.dart';

/// 手机放在支架上时，扫码、开录和切单都不重置计时。
class IdleScreenDimmer extends StatefulWidget {
  const IdleScreenDimmer({
    super.key,
    required this.enabled,
    required this.child,
  });

  final bool enabled;
  final Widget child;

  @override
  State<IdleScreenDimmer> createState() => _IdleScreenDimmerState();
}

class _IdleScreenDimmerState extends State<IdleScreenDimmer>
    with WidgetsBindingObserver {
  final _platform = ScreenDimPlatform();
  Timer? _timer;
  bool _current = false;
  bool _active = false;
  bool _dimmed = false;
  bool _foreground =
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current = ModalRoute.isCurrentOf(context) ?? true;
    _sync();
  }

  @override
  void didUpdateWidget(IdleScreenDimmer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    setState(_sync);
  }

  void _sync() {
    final active = widget.enabled && _current && _foreground;
    if (_active == active) return;
    _active = active;
    _timer?.cancel();
    if (_dimmed) unawaited(_apply(false));
    _dimmed = false;
    if (active) _arm();
  }

  Future<void> _apply(bool dimmed) async {
    try {
      await _platform.setDimmed(dimmed);
      return;
    } on PlatformException catch (e) {
      debugPrint('Screen brightness: ${e.code}');
    } on CapabilityUnavailableException catch (e) {
      debugPrint(e.toString());
    }
    if (mounted && _dimmed) setState(() => _dimmed = false);
  }

  void _arm() {
    _timer?.cancel();
    _timer = Timer(const Duration(minutes: 1), () {
      setState(() => _dimmed = true);
      unawaited(_apply(true));
    });
  }

  void _wake() {
    if (!_active) return;
    if (_dimmed) {
      setState(() => _dimmed = false);
      unawaited(_apply(false));
    }
    _arm();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    if (_dimmed) unawaited(_apply(false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _active ? (_) => _wake() : null,
      child: _DimState(
        dimmed: _dimmed,
        child: AbsorbPointer(absorbing: _dimmed, child: widget.child),
      ),
    );
  }
}

class _DimState extends InheritedWidget {
  const _DimState({required this.dimmed, required super.child});

  final bool dimmed;

  @override
  bool updateShouldNotify(_DimState oldWidget) => dimmed != oldWidget.dimmed;
}

/// 跟随预览提示列排版，避免绝对定位覆盖扫码状态。
class IdleScreenHint extends StatelessWidget {
  const IdleScreenHint({super.key});

  @override
  Widget build(BuildContext context) {
    if (context.dependOnInheritedWidgetOfExactType<_DimState>()?.dimmed != true) {
      return const SizedBox.shrink();
    }
    return const Padding(
      padding: EdgeInsets.only(bottom: 8),
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black54,
            borderRadius: BorderRadius.all(Radius.circular(24)),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(
              '省电中 · 轻点恢复亮度',
              style: TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
        ),
      ),
    );
  }
}
