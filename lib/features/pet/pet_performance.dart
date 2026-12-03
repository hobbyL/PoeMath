import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum PetRuntimeQuality { normal, saving, still }

final petPerformanceProvider =
    ChangeNotifierProvider.autoDispose<PetPerformanceMonitor>(
      (ref) => PetPerformanceMonitor(),
    );

/// A bounded session-only safety valve. This does not change the user's
/// preference or reduce Flutter's refresh rate. No device-version heuristics.
class PetPerformanceMonitor extends ChangeNotifier with WidgetsBindingObserver {
  PetPerformanceMonitor() {
    WidgetsBinding.instance.addObserver(this);
    SchedulerBinding.instance.addTimingsCallback(_timings);
  }
  PetRuntimeQuality quality = PetRuntimeQuality.normal;
  var _lastWindow = DateTime.now();
  var _lastPressure = DateTime.fromMillisecondsSinceEpoch(0);
  var _slow = 0, _frames = 0;

  void _timings(List<FrameTiming> values) {
    for (final frame in values) {
      _frames++;
      if (frame.totalSpan.inMilliseconds > 40) _slow++;
    }
    final now = DateTime.now();
    if (now.difference(_lastWindow).inSeconds < 5 || _frames < 30) return;
    final ratio = _slow / _frames;
    _frames = 0;
    _slow = 0;
    _lastWindow = now;
    if (ratio > .3) {
      _lastPressure = now;
      _set(PetRuntimeQuality.still);
    } else if (ratio > .1) {
      _lastPressure = now;
      if (quality == PetRuntimeQuality.normal) _set(PetRuntimeQuality.saving);
    } else if (now.difference(_lastPressure).inSeconds >= 60) {
      _set(PetRuntimeQuality.normal);
    }
  }

  @override
  void didHaveMemoryPressure() {
    _lastPressure = DateTime.now();
    _set(PetRuntimeQuality.still);
  }

  void _set(PetRuntimeQuality next) {
    if (next == quality) return;
    quality = next;
    notifyListeners();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SchedulerBinding.instance.removeTimingsCallback(_timings);
    super.dispose();
  }
}
