import 'dart:async';

import 'package:flutter/material.dart';

import 'calendar_controller.dart';
import 'data_sources_controller.dart';
import 'design_tokens.dart';
import 'device_stats_controller.dart';
import 'haptics.dart';
import 'launcher_entries_controller.dart';
import 'location_controller.dart';
import 'notifications_controller.dart';
import 'update_controller.dart';

/// Pulling the panel's block list down from its top loads everything on the
/// panel again and looks for an update - the gesture every feed on the phone
/// answers with exactly that.
///
/// Nothing else on an open panel listened for that movement: the panel is
/// shut by pushing it back up, never by pulling down, so the pull is free.
/// What it must not catch:
///
/// - A fling that scrolls back up and runs into the top on its own. Only a
///   drag that *starts* at the top counts ([RefreshIndicatorTriggerMode.
///   onEdge]), the way Android's own lists behave.
/// - A drag that is moving the panel. Those never reach the list as
///   scrolling at all - see panel_scroll.dart - so there is no overscroll
///   for this to see, and a drag that pushed the panel up and then brought
///   it back down is kept on the panel there too.
/// - Anything scrolling inside a card. Only the list itself counts
///   (depth 0), not a note or an app row that scrolls on its own.
class PanelPullToRefresh extends StatefulWidget {
  const PanelPullToRefresh({
    super.key,
    required this.onRefresh,
    required this.child,
  });

  /// Handed the refresh's [PanelRefreshCancel], which a swipe up while it
  /// runs trips - see [PanelPullToRefreshState].
  final Future<void> Function(PanelRefreshCancel cancel) onRefresh;

  /// The block list. Has to be always scrollable for a short panel to be
  /// pulled at all - the list already is, for the same reason in reverse.
  final Widget child;

  @override
  State<PanelPullToRefresh> createState() => PanelPullToRefreshState();
}

/// Swiping back up while the spinner turns calls the refresh off: the
/// spinner goes at once, and nothing that has not started yet is started.
/// What is already on its way - one source's request, the update check -
/// still lands, the same as it would after a pull nobody cancelled.
///
/// Read off the raw finger rather than off the list's scrolling: on a short
/// panel a swipe up never scrolls the list at all, it goes straight to the
/// panel (see panel_scroll.dart), and that is exactly the swipe meant here.
class PanelPullToRefreshState extends State<PanelPullToRefresh> {
  /// How far up the finger has to travel to count as a swipe rather than a
  /// wobble of the thumb resting on the screen.
  static const cancelDistance = 32.0;

  PanelRefreshCancel? _running;
  final Map<int, double> _downAt = {};

  /// Whether a refresh is running right now.
  bool get refreshing => _running != null;

  @override
  void dispose() {
    _running?.cancel();
    super.dispose();
  }

  Future<void> _refresh() {
    // Felt the moment the pull was far enough and let go - the spinner is
    // easy to miss with a thumb over it.
    Haptics.fire(HapticEvent.confirm);
    final cancel = _running = PanelRefreshCancel();
    // Only fingers that touch down from here on count: the one that pulled
    // is lifted already, and an old entry must not cancel on its own.
    _downAt.clear();
    return Future.any([widget.onRefresh(cancel), cancel.whenCancelled])
        .whenComplete(() {
      if (identical(_running, cancel)) _running = null;
    });
  }

  void _onMove(PointerMoveEvent event) {
    final running = _running;
    final start = _downAt[event.pointer];
    if (running == null || start == null) return;
    if (start - event.position.dy < cancelDistance) return;
    _downAt.remove(event.pointer);
    running.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    return Listener(
      // Only watching: the drag itself still belongs to whatever it moves.
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) => _downAt[event.pointer] = event.position.dy,
      onPointerMove: _onMove,
      onPointerUp: (event) => _downAt.remove(event.pointer),
      onPointerCancel: (event) => _downAt.remove(event.pointer),
      child: RefreshIndicator(
        triggerMode: RefreshIndicatorTriggerMode.onEdge,
        notificationPredicate: (notification) => notification.depth == 0,
        color: design.accent,
        backgroundColor: design.surface,
        onRefresh: _refresh,
        child: widget.child,
      ),
    );
  }
}

/// Lets a running refresh be called off. Steps look at [isCancelled]
/// before starting anything new.
class PanelRefreshCancel {
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;

  /// Completes the moment [cancel] is called.
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }
}

/// Everything a pull on the panel asks for, all of it now rather than only
/// what is past its interval, as opening the panel does:
///
/// - every data source, after a fresh position if a card or source needs
///   one, and what is playing if a card shows it,
/// - the installed apps, so the app rows and the list pick up an install
///   the watcher missed,
/// - the calendar, the waiting notifications and the phone's own numbers
///   (battery, storage, steps, most used app),
/// - and the check for a new version, which lights the mark on the
///   settings button if there is one.
///
/// The spinner waits at most [spinnerLimit]. A slow source or a fix taking
/// its time indoors still finishes and lands on the cards when it arrives;
/// it just doesn't hold the spinner on screen for it. A step that fails
/// leaves the others alone - each one already keeps its last good value.
Future<void> refreshPanelNow({
  required PanelRefreshCancel cancel,
  required bool usesLocation,
  required bool usesMedia,
  required bool wantsDeviceData,
  Duration spinnerLimit = const Duration(seconds: 12),
}) {
  final sources = DataSourcesController.instance;
  return runPanelRefresh(
    steps: [
      () async {
        if (usesLocation) {
          await LocationController.instance.ensureFresh(
            maxAge: const Duration(minutes: 1),
          );
        }
        if (cancel.isCancelled) return;
        await sources.refreshAll(stopIf: () => cancel.isCancelled);
        if (usesMedia && !cancel.isCancelled) await sources.refreshMedia();
      },
      LauncherEntriesController.instance.load,
      CalendarController.instance.refresh,
      NotificationsController.instance.refresh,
      () => DeviceStatsController.instance.refresh(
        wantsSteps: wantsDeviceData,
        wantsMostUsedApp: wantsDeviceData,
      ),
      UpdateController.instance.check,
    ],
    spinnerLimit: spinnerLimit,
    cancel: cancel,
  );
}

/// Runs [steps] side by side and completes once all of them are done,
/// after [spinnerLimit], or when [cancel] is tripped, whichever comes
/// first. Never throws. Separate from
/// [refreshPanelNow] so the timing can be tested without the controllers.
Future<void> runPanelRefresh({
  required List<Future<void> Function()> steps,
  Duration spinnerLimit = const Duration(seconds: 12),
  PanelRefreshCancel? cancel,
}) async {
  if (cancel?.isCancelled ?? false) return;
  Future<void> quietly(Future<void> Function() step) async {
    try {
      await step();
    } catch (error) {
      debugPrint('hanneslauncher: panel refresh step failed ($error)');
    }
  }

  final all = Future.wait([
    for (final step in steps) quietly(step),
  ]).timeout(spinnerLimit, onTimeout: () => const []);
  await Future.any([all, ?cancel?.whenCancelled]);
}
