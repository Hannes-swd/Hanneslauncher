import 'package:flutter/material.dart';

import 'app_launcher.dart';
import 'app_list_settings_controller.dart';
import 'app_list_view.dart';
import 'auto_backup_service.dart';
import 'builtin_entries.dart';
import 'calendar_controller.dart';
import 'charging_animation_controller.dart';
import 'charging_animation_overlay.dart';
import 'data_packages_controller.dart';
import 'data_sources_controller.dart';
import 'default_launcher_controller.dart';
import 'default_launcher_screen.dart';
import 'design_controller.dart';
import 'design_tokens.dart';
import 'device_stats_controller.dart';
import 'fluid_motion.dart';
import 'folder_sheet.dart';
import 'haptics.dart';
import 'home_reset.dart';
import 'icon_pack_controller.dart';
import 'icon_theme_controller.dart';
import 'intro_tutorial_controller.dart';
import 'intro_tutorial_overlay.dart';
import 'launcher_entries_controller.dart';
import 'locale_controller.dart';
import 'lock_wallpaper_controller.dart';
import 'notifications_controller.dart';
import 'offline_mode_controller.dart';
import 'panel_scroll.dart';
import 'panel_view.dart';
import 'panel_visibility.dart';
import 'sequence_runner.dart';
import 'system_gesture_exclusion.dart';
import 'update_controller.dart';
import 'users_controller.dart';
import 'wallpaper_controller.dart';
import 'wallpaper_view.dart';
import 'widget_input_store.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    // The one place the design is turned into a theme. Everything the app
    // draws itself - the panel, every settings screen, every dialog - hangs
    // below this, so moving a slider in the design settings redraws the
    // screen it is being dragged on, with no reload and nothing else to keep
    // in step. See design_tokens.dart.
    return ValueListenableBuilder<DesignSettings>(
      valueListenable: DesignController.instance,
      builder: (context, design, child) {
        final tokens = DesignTokens(design);
        return MaterialApp(
          theme: buildAppTheme(design),
          // Changing theme is a crossfade rather than a cut: every colour
          // travels through the ones in between, which is what makes picking
          // a theme feel like the app changing its mind rather than like it
          // reloading. DesignTokens.lerp is what carries it.
          themeAnimationDuration: tokens.motionNormal,
          themeAnimationCurve: tokens.motionCurve,
          navigatorObservers: [_GestureExclusionObserver()],
          // Above the navigator, so the charging animation plays over
          // whichever page is up - and its preview over its own settings.
          builder: (context, child) => Stack(
            children: [
              child!,
              const ChargingAnimationOverlay(),
              const IntroTutorialOverlay(),
            ],
          ),
          home: child,
        );
      },
      child: const LauncherRoot(),
    );
  }
}

/// Keeps the alphabet bar's gesture exclusion (see system_gesture_exclusion)
/// off whenever a settings page or dialog is on top of the home screen -
/// otherwise the OS back-swipe on that edge would stay blocked everywhere in
/// the app, not just on the home screen it's meant for.
class _GestureExclusionObserver extends NavigatorObserver {
  void _sync(Route<dynamic>? topRoute) {
    SystemGestureExclusion.setHomeTopmost(topRoute?.isFirst ?? true);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(previousRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(previousRoute);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _sync(newRoute);
}

class LauncherRoot extends StatefulWidget {
  const LauncherRoot({super.key});

  @override
  State<LauncherRoot> createState() => _LauncherRootState();
}

class _LauncherRootState extends State<LauncherRoot>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // 0 = panel fully hidden (above the screen), 1 = panel fully open. No
  // duration: everything that moves it on its own does so on a spring, see
  // fluid_motion.dart.
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 0,
  );

  // The home screen gives way while the panel comes down over it: it fades
  // and sinks back a little, so the panel reads as arriving in front of it
  // rather than as a picture being slid over another one. Both straight off
  // the panel's own position, so they follow the finger exactly.
  late final Animation<double> _homeOpacity = _controller.drive(
    Tween<double>(begin: 1, end: 0),
  );
  late final Animation<double> _homeScale = _controller.drive(
    Tween<double>(begin: 1, end: 0.94),
  );

  // Whether the home screen is the thing on screen right now: the launcher
  // is in front and the panel isn't covering it. A moving wallpaper (GIF or
  // video) only runs while this holds - kept as its own notifier so the
  // wallpaper is the only thing that rebuilds when it flips.
  final ValueNotifier<bool> _homeVisible = ValueNotifier(true);

  // Whether the panel is showing at all, even part way. Its own notifier so
  // that the back button's handler is the only thing rebuilt when it flips,
  // rather than the whole tree once per animation frame.
  final ValueNotifier<bool> _panelOpen = ValueNotifier(false);

  bool _inForeground = true;

  // The panel's block list. Lives up here because the panel is never torn
  // down - it is only moved off-screen - so its scroll offset survives every
  // close and has to be reset from outside. It also moves the panel itself
  // once it is pushed up past its end - see panel_scroll.dart.
  late final PanelScrollController _panelScroll = PanelScrollController(
    onPanelDrag: (delta) {
      _dismissKeyboard();
      _controller.value += delta / _screenHeight;
    },
    onPanelRelease: (velocity) => _release(velocity: velocity),
    isPanelPulled: () => _controller.value < 1,
  );

  // The height the panel travels, from the last layout. Kept for the drags
  // that do not come with one of their own - the block list's.
  double _screenHeight = 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller.addListener(_updateHomeVisible);
    _controller.addListener(_tidyClosedPanel);
    AppListSettingsController.instance.addListener(_onAppListSettingsChanged);
    // First, so the settings screen knows who is active - and so a switch
    // that was cut off last time is finished before anyone looks.
    UsersController.instance.load();
    WallpaperController.instance.load();
    // Only so the settings can show the picture that is on the lock screen -
    // Android draws it from here on, whether this app is running or not.
    LockWallpaperController.instance.load();
    LocaleController.instance.load();
    DesignController.instance.load();
    IconThemeController.instance.load();
    // Follows the style and the app list from here on, so a chosen icon pack
    // is rendered once the apps are known and again whenever one is
    // installed. Does nothing at all while another style is picked.
    IconPacksController.instance.start();
    OfflineModeController.instance.load();
    ChargingAnimationController.instance.load();
    // Reads the installed version and the last check's result from disk, so
    // the settings button already carries the update mark on the first
    // frame. The check itself waits for the panel to be opened.
    UpdateController.instance.load();
    // Pressing home while already on the home screen. Android delivers it as
    // a new intent to the running activity, so this is the only place it can
    // be heard at all - see home_reset.dart.
    AppLauncher.onHomePressed = _onHomePressed;
    // The steps of a sequence that need the launcher's own screen: a folder,
    // a built-in, the panel. Everything else runs natively.
    SequenceRunner.instance.start(
      SequenceHost(openPanel: _openPanel, openEntry: _openForSequence),
    );
    IntroTutorialController.instance.step.addListener(_onTutorialStep);
    _startUp();
    // The panel's web pages and Android widgets are built a moment after
    // start rather than in the first frames of the first pull-down, where
    // creating them made that one opening stutter. Two seconds is past the
    // start-up work and still before most first pull-downs; one that comes
    // sooner warms the panel itself. See panel_visibility.dart.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(
        const Duration(seconds: 2),
        PanelVisibility.instance.warmUp,
      );
    });
  }

  /// The walk-through comes first on a first start, on the home screen, and the
  /// question about the home app waits until it is closed - two dialogs over
  /// each other would be one too many.
  Future<void> _startUp() async {
    if (await IntroTutorialController.instance.takeFirstRun()) {
      await IntroTutorialController.instance.start();
    }
    _maybeAskAboutDefaultLauncher();
  }

  /// Everything back to where the home screen starts.
  ///
  /// The panel is snapped shut rather than animated when it is barely open,
  /// and animated when it is properly open, which is the difference between
  /// dismissing something and watching it leave. The app list resets itself
  /// off the same signal.
  void _onHomePressed() {
    // Every page and dialog over the home screen goes first - the settings
    // above all - the way the home gesture leaves any other app.
    final leftPages = popToHome(Navigator.of(context));
    if (_controller.value > 0) {
      Haptics.fire(HapticEvent.snap);
      // Under a settings page the panel was not to be seen anyway; animating
      // it shut as the page slides off would be two things leaving at once.
      if (leftPages) {
        _controller.value = 0;
      } else {
        _closePanel();
      }
    }
    signalHomeReset();
  }

  /// A launcher that was installed but never made the home app never opens
  /// on its own, so nothing in it can point that out - except once, here.
  Future<void> _maybeAskAboutDefaultLauncher() async {
    if (!await DefaultLauncherController.instance.takeFirstRunPrompt()) return;
    if (!mounted) return;
    await showDefaultLauncherPrompt(context);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppListSettingsController.instance.removeListener(
      _onAppListSettingsChanged,
    );
    IntroTutorialController.instance.step.removeListener(_onTutorialStep);
    _controller.dispose();
    _panelScroll.dispose();
    _homeVisible.dispose();
    _panelOpen.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Anything short of `resumed` means the home screen isn't being looked
    // at: another app opened on top, the screen turned off, the notification
    // shade pulled down.
    _inForeground = state == AppLifecycleState.resumed;
    ChargingAnimationController.instance.inForeground = _inForeground;
    // Tapping an app in the panel leaves it open behind that app, so coming
    // back from it would land in the panel instead of on the home screen.
    // Snapped shut rather than animated: nobody is looking at this moment,
    // and on return the home screen is simply there. Only `paused` (fully
    // covered) counts - `inactive` is also what a pulled-down notification
    // shade or a passing system dialog looks like.
    if (state == AppLifecycleState.paused) {
      _controller.value = 0;
      // Once a day, the moment an app has been opened over the launcher or
      // the screen has gone off: still awake, with nobody looking, so the
      // seconds of reading pictures and writing the file get in nobody's
      // way. Not on a timer - see auto_backup_service.dart.
      AutoBackupService.instance.ensureDaily();
    }
    _updateHomeVisible();
  }

  // Whether the panel has been open since the last time it was tidied up.
  // The tidying below has to run once when it shuts, not on every frame of
  // the animation that gets it there.
  bool _wasOpen = false;

  /// Puts the panel back to how it should look next time it is opened, the
  /// moment it is fully shut.
  void _tidyClosedPanel() {
    if (_controller.value > 0) {
      _wasOpen = true;
      return;
    }
    if (!_wasOpen) return;
    _wasOpen = false;

    // Whatever was scrolled to last time is not where the next open should
    // start; the top of the list is.
    if (_panelScroll.hasClients && _panelScroll.offset != 0) {
      _panelScroll.jumpTo(0);
    }
    // Anything typed into a field on a card goes with it. What was typed
    // belonged to the moment it was typed in - a search box still holding
    // the last query on the next pull-down just has to be emptied by hand
    // before anything new can go in.
    WidgetInputStore.instance.clearAll();
    // The notifications go the same way, and for a stronger reason: a list
    // of what was waiting an hour ago is both wrong and more than this app
    // has any business holding on to.
    NotificationsController.instance.clear();
    // And nothing in the panel may keep the keyboard up once the panel is
    // gone. The panel is never torn down - it is only moved off-screen - so
    // a text field on one of its cards holds on to the focus, and the
    // keyboard sits over the home screen with nothing left on it to tap.
    _dismissKeyboard();
  }

  /// True when something was focused and has now been let go.
  bool _dismissKeyboard() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || !focus.hasFocus) return false;
    focus.unfocus();
    return true;
  }

  void _updateHomeVisible() {
    // The panel is a full screen sheet, so once it's all the way down there
    // is nothing left of the wallpaper worth animating.
    _homeVisible.value = _inForeground && _controller.value < 0.99;
    _panelOpen.value = _controller.value > 0;
    // Mirrored out of this state so the blocks can read it too: a code
    // widget holds off starting its page until the panel has been down once.
    PanelVisibility.instance.value = _panelOpen.value;
  }

  // How far the drag in progress has travelled, and the screen height it is
  // measured against. Both are needed when it ends: see _onDragEnd for why
  // the distance alone decides some of those cases.
  double _dragTotal = 0;
  double _dragHeight = 1;

  // Every new drag starts the running total over. Doing it here rather than
  // when the last one ended also covers a drag that was cancelled instead of
  // finished - that one never reaches _onDragEnd, and its leftover distance
  // would then decide the next drag.
  void _onDragStart(DragStartDetails details) {
    _dragTotal = 0;
    // Moving the panel is not the moment to still be typing into it, and a
    // keyboard appearing and disappearing mid-drag resizes everything under
    // the finger.
    _dismissKeyboard();
  }

  // The panel follows the finger one to one: dragging down pulls it in,
  // dragging up pushes it back out. So it is dismissed by the reverse of the
  // gesture that opened it, never by swiping down again.
  void _onDragUpdate(DragUpdateDetails details, double height) {
    _dragTotal += details.delta.dy;
    _dragHeight = height;
    _controller.value += details.delta.dy / height;
  }

  void _closePanel() {
    if (_controller.value == 0) return;
    settle(_controller, 0);
  }

  /// Opens the panel without a drag - what a shape drawn on the home screen
  /// and wired to the settings does.
  void _openPanel() {
    if (_controller.value == 1) return;
    _refreshPanelData(landing: settle(_controller, 1));
  }

  /// A folder or built-in a sequence step asked for, with the launcher just
  /// brought to the front for it.
  Future<void> _openForSequence(String key) async {
    if (!mounted) return;
    await LauncherEntriesController.instance.ensureLoaded();
    final entry = LauncherEntriesController.instance.byKey(key);
    if (entry == null || !mounted) return;
    if (entry.isFolder) {
      showFolderSheet(context, entry.folder!);
    } else if (entry.isBuiltIn) {
      await openBuiltIn(context, entry.builtIn!);
    }
  }

  /// Puts the screen where the walk-through's next step is. The first steps
  /// are on the home screen itself, so anything on top of it - a menu, a
  /// settings page, the panel - is closed. The last two are about the panel,
  /// so it is opened for them. Nothing else is opened for the person: holding
  /// the screen to get the menu is what they are there to learn.
  void _onTutorialStep() {
    final step = IntroTutorialController.instance.step.value;
    if (step == null) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    if (step >= 4) {
      _openPanel();
    } else {
      _closePanel();
    }
  }

  /// Opening the panel is the moment its widgets become visible, so that's
  /// when anything past its refresh interval is fetched - a panel nobody
  /// pulls down costs no data at all.
  ///
  /// [landing] is the panel's way down, when it is still moving. What is on
  /// the cards right away - the calendar, the notifications - is asked for
  /// at once. The rest goes out to the network or to Android's usage stats
  /// and comes back whenever it likes; started only once the panel has
  /// landed, its answers no longer arrive in the middle of the quarter second
  /// the panel is moving, where every rebuild they cause is a frame that can
  /// drop.
  void _refreshPanelData({TickerFuture? landing}) {
    CalendarController.instance.refresh();
    // Only while the panel is open. There is no listener and no poll behind
    // this - see notifications_controller.dart for why that matters.
    NotificationsController.instance.refresh();
    if (landing == null) {
      _refreshPanelBackground();
    } else {
      landing.whenCompleteOrCancel(() {
        // Pushed back up before it landed: nothing to fetch for. A drag that
        // caught it on the way is let go again later, and asks then.
        if (mounted && _controller.value >= 0.5) _refreshPanelBackground();
      });
    }
  }

  void _refreshPanelBackground() {
    DataSourcesController.instance.refreshStale();
    // The settings button that carries the mark is right there in the
    // panel's header.
    UpdateController.instance.refreshStale();
    DeviceStatsController.instance.ensureFresh(
      wantsSteps: DeviceDataController.instance.value,
      wantsMostUsedApp: DeviceDataController.instance.value,
    );
    // No daily backup here any more. It used to ride along, on the theory
    // that a file write at this moment costs nothing anyone can see - but
    // the document carries the wallpaper, and building it made the first
    // pull-down of every day hang for most of a second, right while the
    // panel was coming down. It is written when the launcher goes to the
    // background instead; see didChangeAppLifecycleState.
  }

  void _onDragEnd(DragEndDetails details) {
    // Downwards is positive, so a flick means "keep going" either way round.
    final velocity = details.primaryVelocity ?? 0;
    final total = _dragTotal;
    final height = _dragHeight;
    _dragTotal = 0;

    final bool open;
    if (velocity.abs() > 300) {
      // Fast flick: go with the direction of the flick.
      open = velocity > 0;
    } else if (total.abs() >= 6 && total.abs() < height * 0.15) {
      // Both handles sit against an edge of the screen - the panel's at the
      // top, the home screen's strip just under it - and the panel travels
      // with the finger. A drag away from that edge therefore runs out of
      // screen after a few dozen pixels and can never reach the half-way
      // mark the rule below wants, so slowly dragging the panel shut did
      // nothing at all. A short drag goes by its direction instead.
      open = total > 0;
    } else {
      // Dragged a real distance and released: snap to whichever side is
      // closer.
      open = _controller.value > 0.5;
    }
    _settleTo(open, velocity: velocity);
  }

  /// The block list let go of the panel it had been pushing up - see
  /// panel_scroll.dart. The finger had the whole screen to travel there, so
  /// the plain rules apply: a flick goes its way, anything else to the
  /// nearer side.
  void _release({required double velocity}) {
    final open = velocity.abs() > 300 ? velocity > 0 : _controller.value > 0.5;
    _settleTo(open, velocity: velocity);
  }

  /// Lets the panel go to open or shut, carrying on at [velocity] - pixels
  /// per second, downwards positive, straight from the finger.
  void _settleTo(bool open, {double velocity = 0}) {
    // The panel leaves the finger here and finishes on its own, which is
    // exactly the moment the decision was made - waiting for the animation
    // to land would put the sensation a quarter of a second after the cause.
    // Only when it actually changes sides: releasing a panel back where it
    // started decided nothing.
    if (open != (_controller.value >= 0.5)) Haptics.fire(HapticEvent.snap);
    // The spring is handed the speed the finger let go with, so a flick
    // keeps going at the speed it was flicked with rather than starting over
    // from standstill. Divided by the height because the controller counts
    // one whole screen as 1.
    //
    // Already there - every swipe up on a shut panel ends like this - there
    // is nothing to settle, and a spring started anyway would spend its
    // quarter second pressing against the end it is already resting on.
    final target = open ? 1.0 : 0.0;
    TickerFuture? landing;
    if (_controller.value == target) {
      _controller.stop();
    } else {
      landing = settle(_controller, target, velocity: velocity / _screenHeight);
    }
    if (open) _refreshPanelData(landing: landing);
  }

  /// The home screen under the panel, giving way as the panel comes down -
  /// see [_homeOpacity]. With motion switched off it stays as it is: the
  /// panel still has to move, but nothing else needs to.
  ///
  /// The boundary keeps the clock and the icons from being painted again for
  /// every frame of the drag; the fade and the scale are applied to the
  /// finished picture instead. Fully covered, the fade at zero also stops it
  /// being painted at all.
  ///
  /// The same wrappers either way, held still by a constant animation rather
  /// than left out: taking them out would hand the home screen a new parent
  /// and with it a new state, so moving the motion slider to zero would
  /// throw away an open search.
  ///
  /// Its own Builder, so only this wrapper listens to the theme: a theme
  /// change crossfades over a few hundred milliseconds, and read up in the
  /// root's build it would rebuild the whole home screen on every frame of
  /// it. The home screen handed in is the same widget each time and is
  /// skipped.
  Widget _recedingHome(Widget home) {
    return Builder(
      builder: (context) {
        final still = context.design.motionless;
        return FadeTransition(
          opacity: still ? kAlwaysCompleteAnimation : _homeOpacity,
          child: ScaleTransition(
            scale: still ? kAlwaysCompleteAnimation : _homeScale,
            child: RepaintBoundary(child: home),
          ),
        );
      },
    );
  }

  /// The panel's two bottom corners, from the design's largest radius - it is
  /// the biggest surface in the app, so it is what the rounding slider is
  /// read against.
  BorderRadius _panelRadius(DesignTokens design) => BorderRadius.only(
    bottomLeft: Radius.circular(design.radiusLarge),
    bottomRight: Radius.circular(design.radiusLarge),
  );

  // Height of the invisible strip at the top of the home screen that opens
  // the settings panel on swipe-down. Kept separate from the app list below
  // so dragging in the list (scrolling) and on the alphabet bar don't fight
  // with this gesture.
  static const _dragStripHeight = 36.0;

  // Must match the alphabet bar's width in app_list_view.dart.
  static const _alphabetBarWidth = 28.0;

  double? _exclusionHeightSent;
  bool? _exclusionLeftEdgeSent;

  void _updateGestureExclusion(double totalHeight) {
    // Which edge the bar is on moves with the left-handed setting, so the
    // strip Android must keep its hands off moves with it too.
    final leftEdge = AppListSettingsController.instance.value.leftHanded;
    if (_exclusionHeightSent == totalHeight &&
        _exclusionLeftEdgeSent == leftEdge) {
      return;
    }
    _exclusionHeightSent = totalHeight;
    _exclusionLeftEdgeSent = leftEdge;
    SystemGestureExclusion.excludeBarEdge(
      barWidth: _alphabetBarWidth,
      top: _dragStripHeight,
      bottom: totalHeight,
      leftEdge: leftEdge,
    );
  }

  // Switching hands doesn't resize anything, so nothing else would ever ask
  // for the exclusion strip to be moved.
  void _onAppListSettingsChanged() {
    final height = _exclusionHeightSent;
    if (height != null) _updateGestureExclusion(height);
  }

  @override
  Widget build(BuildContext context) {
    // Read here because this is the highest place that sees the phone's
    // clock setting; the widget cards format {{zeit}} from it.
    DataSourcesController.use24HourFormat = MediaQuery.of(
      context,
    ).alwaysUse24HourFormat;

    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        _screenHeight = height;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _updateGestureExclusion(height),
        );
        return ValueListenableBuilder<bool>(
          valueListenable: _panelOpen,
          builder: (context, panelOpen, child) => PopScope(
            // Back closes the panel rather than doing nothing, which is what
            // it does on a home screen otherwise - and it is the way out
            // that needs no aiming at all. With the panel shut it goes back
            // to doing nothing, same as any launcher.
            canPop: !panelOpen,
            onPopInvokedWithResult: (didPop, result) {
              if (didPop) return;
              // The keyboard first, the panel second - the order every other
              // app on the phone uses. Otherwise the one press that was
              // meant to put the keyboard away takes the whole panel with
              // it, and whatever was being typed goes with it.
              if (_dismissKeyboard()) return;
              _closePanel();
            },
            child: child!,
          ),
          child: Stack(
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: _homeVisible,
                builder: (context, visible, child) =>
                    WallpaperView(animate: visible),
              ),
              _recedingHome(
                Scaffold(
                  backgroundColor: Colors.transparent,
                  body: Column(
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onVerticalDragStart: _onDragStart,
                        onVerticalDragUpdate: (details) =>
                            _onDragUpdate(details, height),
                        onVerticalDragEnd: _onDragEnd,
                        child: const SizedBox(
                          height: _dragStripHeight,
                          width: double.infinity,
                        ),
                      ),
                      Expanded(
                        child: AppListView(
                          onPanelDragStart: _onDragStart,
                          onPanelDragUpdate: (details) =>
                              _onDragUpdate(details, height),
                          onPanelDragEnd: _onDragEnd,
                          onOpenPanel: _openPanel,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              AnimatedBuilder(
                animation: _controller,
                builder: (context, child) {
                  final dy = (_controller.value - 1) * height;
                  return Transform.translate(
                    offset: Offset(0, dy),
                    child: child,
                  );
                },
                // No drag handler around the whole panel any more: the block
                // list inside scrolls, and the two gestures would fight over
                // every touch. The panel is dragged by its header instead.
                child: Builder(
                  builder: (context) {
                    // The panel is the app's one hero surface: the roundest
                    // corners, the deepest shadow, and the only thing between
                    // the wallpaper and everything the launcher draws.
                    final design = context.design;
                    final radius = _panelRadius(design);
                    final panel = Scaffold(
                      backgroundColor: Colors.transparent,
                      body: AnimatedContainer(
                        duration: design.motionFast,
                        curve: design.motionCurve,
                        decoration: BoxDecoration(
                          borderRadius: radius,
                          boxShadow: design.shadow(SurfaceLevel.hero),
                        ),
                        child: ClipRRect(
                          borderRadius: radius,
                          child: Container(
                            color: design.panelSurface,
                            child: SafeArea(
                              child: PanelView(
                                onHandleDragStart: _onDragStart,
                                onHandleDragUpdate: (details) =>
                                    _onDragUpdate(details, height),
                                onHandleDragEnd: _onDragEnd,
                                onCloseRequested: _closePanel,
                                scrollController: _panelScroll,
                                reveal: _controller,
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                    // Its own messenger, so the panel is not a second
                    // Scaffold of the app's one. That one shows every
                    // snackbar in each Scaffold it knows that has none
                    // above it - here the home screen's and the panel's,
                    // two in the same route - and a snackbar is a Hero
                    // tagged by its text. Two Heroes with one tag in a route
                    // is an error the moment the route animates, so going
                    // back to the home screen while a message from any
                    // settings page was still up threw. A message from the
                    // panel's own cards now shows in the panel, which is
                    // where it was read anyway.
                    //
                    // Its own layer as well: the panel is moved every frame
                    // of a drag, and without a boundary every card on it -
                    // the clock text, the calendar, the notes - was painted
                    // again for each of those frames just to land a few
                    // pixels further down.
                    return RepaintBoundary(
                      child: ScaffoldMessenger(child: panel),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
