import 'dart:async';

import 'package:flutter/widgets.dart';

/// One shared second hand for every clock on screen.
///
/// Each clock used to run its own `Timer.periodic`, which kept firing with
/// the screen off and the launcher behind another app, and could lag a
/// minute change by up to a second because the timers were started at an
/// arbitrary moment rather than on the second.
///
/// This ticks once, on the second, for everyone listening, and only while
/// the launcher can actually be seen. Three rules keep a clock from ever
/// freezing:
///
/// * Every tick reads [DateTime.now] afresh and arms the next one from it -
///   nothing is counted forward, so a phone waking from deep sleep, a time
///   zone change or a manual clock change shows the right time on the very
///   next tick.
/// * It pauses only when Android says the launcher is fully gone
///   ([AppLifecycleState.paused], [AppLifecycleState.hidden],
///   [AppLifecycleState.detached]). `inactive` - the notification shade
///   pulled down, a system dialog, the moment before the lock screen - keeps
///   it running, because the clock is still visible behind those.
/// * Coming back ticks *immediately*, before the first frame needs it, and
///   then re-arms; a pause that was never matched by a resume can't leave
///   it stopped either, since any new listener starts it again.
///
/// The timer exists only while someone listens, so tests that take a clock
/// off screen are left with nothing pending.
class ClockTicker extends ChangeNotifier with WidgetsBindingObserver {
  ClockTicker._();

  static final ClockTicker instance = ClockTicker._();

  DateTime _now = DateTime.now();

  /// The time as of the last tick - at most a second old while running,
  /// and refreshed the instant the launcher is visible again.
  DateTime get now => _now;

  Timer? _timer;
  int _listeners = 0;
  bool _observing = false;
  bool _visible = true;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _listeners++;
    if (!_observing) {
      _observing = true;
      WidgetsBinding.instance.addObserver(this);
      final state = WidgetsBinding.instance.lifecycleState;
      _visible = state == null || _countsAsVisible(state);
    }
    // A clock that has just appeared must not wait up to a second - or,
    // after a missed resume, forever - for its first tick.
    if (_visible) _tick(notify: false);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (_listeners > 0) _listeners--;
    if (_listeners == 0) _stop();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = _countsAsVisible(state);
    final wasVisible = _visible;
    _visible = visible;
    if (!visible) {
      _timer?.cancel();
      _timer = null;
    } else if (_listeners > 0 &&
        (!wasVisible || state == AppLifecycleState.resumed)) {
      // Every resume ticks and re-arms, even one that follows `inactive`
      // rather than a pause: cheap, and it means no sequence of states
      // Android might send can leave the clock standing.
      _tick();
    }
  }

  static bool _countsAsVisible(AppLifecycleState state) =>
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  void _tick({bool notify = true}) {
    _timer?.cancel();
    _timer = null;
    final now = DateTime.now();
    _now = now;
    if (_listeners == 0 || !_visible) return;
    // Lands a few milliseconds after the next full second, so the second
    // that is shown is always the one that has just begun.
    _timer = Timer(
      Duration(milliseconds: 1000 - now.millisecond + 5),
      _tick,
    );
    if (notify) notifyListeners();
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    if (_observing) {
      _observing = false;
      WidgetsBinding.instance.removeObserver(this);
    }
  }

  @visibleForTesting
  bool get debugIsRunning => _timer != null;
}
