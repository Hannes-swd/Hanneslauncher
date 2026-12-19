import 'builtin_entries.dart';
import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'app_icon.dart';
import 'app_launcher.dart';
import 'app_list_settings_controller.dart';
import 'app_strings.dart';
import 'clock_settings_controller.dart';
import 'clock_widget.dart';
import 'custom_colors_controller.dart';
import 'design_controller.dart';
import 'design_tokens.dart';
import 'entry_match.dart';
import 'fluid_motion.dart';
import 'folder_sheet.dart';
import 'gesture_home_layer.dart';
import 'gesture_shortcuts_controller.dart';
import 'quick_panel_controller.dart';
import 'haptics.dart';
import 'home_edit_sheet.dart';
import 'home_reset.dart';
import 'installed_packages_watch.dart';
import 'intro_tutorial_controller.dart';
import 'launcher_entries_controller.dart';
import 'launcher_entry.dart';
import 'locale_controller.dart';
import 'notification_badges_controller.dart';
import 'panel_visibility.dart';
import 'pinned_apps_controller.dart';
import 'pinned_quick_actions.dart';
import 'secret_apps_controller.dart';
import 'widget_search_service.dart';

/// What the search lists: every visible entry whose name contains [query],
/// plus the [secret] ones - which are empty until the folder's password has
/// been typed into the search field.
///
/// A top-level function so the one part of the search with rules of its own is
/// testable without driving the drag gesture that opens it.
List<LauncherEntry> searchResults({
  required String query,
  required List<LauncherEntry> visible,
  required List<LauncherEntry> secret,
  required AppListSortMode sortMode,
}) {
  final needle = query.trim().toLowerCase();
  // Straight after the password (the field is cleared then) the hidden apps
  // are the answer on their own: mixing them into all several hundred
  // installed ones would mean hunting for them.
  if (secret.isNotEmpty && needle.isEmpty) {
    // Alphabetical, like the list they were taken out of: the two halves are
    // each sorted on their own, and one of them shown alone is still a list
    // somebody has to find something in.
    return [...secret]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  final all = [...visible, ...secret];
  if (needle.isEmpty) {
    final results = [...all];
    if (sortMode == AppListSortMode.newestFirst) {
      results.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    } else if (secret.isNotEmpty) {
      // Each list is alphabetical on its own, but stuck together they
      // aren't.
      results.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
    }
    return results;
  }

  // Scored rather than filtered - see entry_match.dart for what the score
  // means. Sorting by name once something has been typed puts "Adobe
  // Acrobat" above "Acrobat" for the query "acro", which is the wrong way
  // round every time.
  final scored = <({LauncherEntry entry, int score})>[];
  for (final entry in all) {
    final score = rankName(entry.name, needle);
    if (score != null) scored.add((entry: entry, score: score));
  }

  if (sortMode == AppListSortMode.newestFirst) {
    // The chosen order still wins - it is a setting, not a suggestion - but
    // only among things that matched at all.
    scored.sort((a, b) => b.entry.addedAt.compareTo(a.entry.addedAt));
  } else {
    scored.sort((a, b) {
      if (a.score != b.score) return b.score - a.score;
      return a.entry.name.toLowerCase().compareTo(b.entry.name.toLowerCase());
    });
  }
  return [for (final hit in scored) hit.entry];
}

/// Full app list for the home screen with an A-Z index bar on the right.
/// All present letters are shown at all times; hovering/dragging over one
/// filters the list below to only that letter's apps and shows a floating
/// bubble with the current letter.
class AppListView extends StatefulWidget {
  const AppListView({
    super.key,
    this.onPanelDragStart,
    this.onPanelDragUpdate,
    this.onPanelDragEnd,
    this.onOpenPanel,
  });

  /// Dragging anywhere on the home screen (except the alphabet bar, which
  /// has its own vertical drag) opens/closes the settings panel, instead of
  /// just a thin strip at the very top of the screen.
  ///
  /// The same drag going up rather than down opens the search - see
  /// [_AppListViewState._onHomeDragEnd]. The panel still gets every drag
  /// either way; an upward one simply has nothing to move there.
  final GestureDragStartCallback? onPanelDragStart;
  final GestureDragUpdateCallback? onPanelDragUpdate;
  final GestureDragEndCallback? onPanelDragEnd;

  /// Opens the panel outright, without a drag. A shape drawn on the home
  /// screen can be wired to the settings, and that is the one action of the
  /// four that the launcher's root state has to carry out rather than
  /// anything reachable from here.
  final VoidCallback? onOpenPanel;

  @override
  State<AppListView> createState() => _AppListViewState();
}

class _AppListViewState extends State<AppListView>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  static const double _headerHeight = 36;

  // How far left of the alphabet bar the finger needs to be dragged before
  // it counts as aiming at an app row instead of just picking a letter.
  static const double _listTargetThreshold = 60;

  // Matches the alphabet bar's own width below, so the background
  // drag-to-open-panel detector never overlaps its scrub gesture.
  static const double _alphabetBarWidth = 28;

  // Single-column layout only: how deep the scroll zones at the top and the
  // bottom edge of the list reach, and how fast the list scrolls per frame
  // once the finger is all the way into one of them.
  static const double _autoScrollZone = 110;
  static const double _autoScrollMaxStep = 14;

  // Swiping up on the bare home screen opens the search, the way a swipe up
  // opens the app drawer on nearly every other launcher. How far the finger
  // has to travel for a slow swipe, and how fast a flick has to be to count
  // after travelling only a little of that.
  static const double _swipeUpDistance = 72;
  static const double _swipeUpFlickVelocity = 600;
  static const double _swipeUpFlickTravel = 20;

  // Pulled down this far past the top of the search results, the search
  // closes - the same gesture, reversed, that a swipe up opened it with.
  static const double _searchPullToClose = 80;

  final SplayTreeMap<String, List<LauncherEntry>> _grouped = SplayTreeMap();
  List<String> _letters = [];

  bool get _loaded => LauncherEntriesController.instance.hasEntries;
  bool _isDragging = false;
  String? _activeLetter;

  /// Whether [_activeLetter]'s apps were left on screen after the finger
  /// let go of the bar - see [AppListSettings.keepListOpen]. While this
  /// holds the rows are tapped like any list rather than released onto.
  bool _held = false;

  /// How far a swipe up on the home screen has got, 1 being far enough to
  /// open the search. The clock and the pinned apps rise and fade with it,
  /// so the swipe is seen to be doing something before it has done it; let
  /// go short, and they spring back. Unbounded so that spring may settle
  /// with a little give rather than stopping dead.
  late final AnimationController _swipeUp = AnimationController.unbounded(
    vsync: this,
  );

  // The drag in progress on the home screen: how far it has gone (upwards
  // negative, like every vertical drag here), whether it started with the
  // panel shut - only then can it be a swipe up at all - and whether it is
  // past the point where letting go opens the search.
  double _homeDragTotal = 0;
  bool _homeDragFromShut = false;
  bool _swipeUpArmed = false;
  // Index of the app row currently under the finger while dragged past the
  // alphabet bar, or null when only a letter (not a specific app) is picked.
  //
  // A notifier of its own because it changes with every row the finger
  // passes: only the rows listen to it, so moving from one row to the next
  // repaints two highlights instead of rebuilding the clock, the pinned apps,
  // the bar and every row of the list. A change of letter still goes through
  // setState - that one really does change what is on screen.
  final ValueNotifier<int?> _target = ValueNotifier(null);
  int? get _targetAppIndex => _target.value;
  set _targetAppIndex(int? index) => _target.value = index;
  // Bubble position updates on every pixel of drag, so it's kept in its own
  // notifier and only rebuilds the small bubble widget below instead of the
  // whole list + alphabet bar on every frame. dx is how far left of the
  // alphabet bar the finger is (0 = resting at the bar).
  final ValueNotifier<Offset> _bubblePosition = ValueNotifier(Offset.zero);

  // Whether the finger is currently over the search icon at the bottom of
  // the alphabet bar (shows a search bubble instead of a letter one), and
  // whether search has actually been opened (released while over it).
  bool _searchHovering = false;
  bool _searchMode = false;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  /// Set once the secret folder's password has been typed into the search,
  /// which lists the hidden apps for as long as that search stays open. Null
  /// the rest of the time, and dropped again by [_closeSearch] and by the
  /// launcher going to the background.
  SecretUnlock? _searchUnlock;

  /// Waits out the typing before what has been typed is tried as the
  /// password.
  ///
  /// It used to be tried on the keystroke itself, which a single hash pass
  /// could keep up with. Checking a password now costs a hundred thousand
  /// of them - see [SecretAppsController] for why it has to - and one of
  /// those per letter would be an isolate per letter, nearly all of them
  /// for text that was never a password. One attempt per pause instead.
  Timer? _unlockAttempt;
  static const _unlockAttemptDelay = Duration(milliseconds: 350);

  // Scrolls the current letter's apps in single-column mode. Driven only by
  // the drag on the alphabet bar (the list itself is never touched directly,
  // it's only on screen while that drag lasts).
  // keepScrollOffset: false so a list that's built fresh (every drag starts
  // with no letter selected, so it is) always begins at the top instead of
  // restoring where the last drag left off.
  final ScrollController _listScrollController = ScrollController(
    keepScrollOffset: false,
  );
  // Ticks on the display's own frames - see [_onAutoScrollTick]. Made the
  // first time the edge is reached, so a home screen that never scrolls a
  // letter never holds one.
  Ticker? _autoScrollTicker;
  Duration _autoScrollLastTick = Duration.zero;
  double _autoScrollStep = 0;
  // Last reported drag position, so the highlighted row can be recomputed
  // while the list scrolls under a finger that isn't moving.
  double _lastDragDy = 0;
  double _lastDraggedOut = 0;

  /// The shape currently being drawn on the home screen, shared between the
  /// layer that takes the touch and the one that paints the line. Its own
  /// notifier so a stroke repaints only that line instead of the app list
  /// and the clock along with it.
  final ValueNotifier<List<Offset>> _strokeTrail = ValueNotifier(const []);

  /// Whether a finger on the home screen might be drawing a shape rather
  /// than pulling the panel. False while the app list is in use (the
  /// alphabet is up, the search is open) and while there is nothing to
  /// recognise - in both cases the panel gets every drag, exactly as it did
  /// before any of this existed.
  bool get _drawingActive =>
      GestureDrawingController.instance.value.enabled &&
      _activeLetter == null &&
      !_searchMode &&
      GestureShortcutsController.instance.templates.isNotEmpty;

  AppListSettings _settings = AppListSettingsController.instance.value;
  double get _rowHeight => _settings.rowHeight;
  bool get _singleColumn =>
      _settings.layoutMode == AppListLayoutMode.singleColumn;
  // Mirrors the whole thing: alphabet bar on the left, apps to the right.
  bool get _leftHanded => _settings.leftHanded;
  double get _scrollOffset =>
      _listScrollController.hasClients ? _listScrollController.offset : 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    LauncherEntriesController.instance.load();
    LauncherEntriesController.instance.addListener(_onEntriesChanged);
    AppListSettingsController.instance.load();
    AppListSettingsController.instance.addListener(_onSettingsChanged);
    CustomColorsController.instance.load();
    ClockSettingsController.instance.load();
    PinnedAppsController.instance.load();
    PinnedAppsLayoutController.instance.load();
    PinnedBadgeController.instance.load();
    // The home screen is also the only place a drawn shape is ever watched
    // for, so this is where the saved ones are read.
    GestureShortcutsController.instance.load();
    GestureDrawingController.instance.load();
    // Hands the quick panel's buttons to the native service on every start.
    QuickPanelController.instance.load();
    homeResetSignal.addListener(_onHomeReset);
    PanelVisibility.instance.addListener(_onPanelVisibility);
    _watchInstalledPackages();
    // The home screen is the only place a badge is drawn, so this is where
    // the counting starts - and stops again the moment it isn't visible.
    NotificationCounts.instance.setVisible(true);
  }

  // Rapid drag input (or another widget's build/notifyListeners) can call
  // this while the widget tree is still locked for the current frame. A
  // microtask runs right after, once the frame is no longer locked, so
  // setState is never invoked synchronously from such a callback.
  void _safeSetState(VoidCallback fn) {
    Future.microtask(() {
      if (!mounted) return;
      setState(fn);
    });
  }

  void _onSettingsChanged() {
    _safeSetState(() => _settings = AppListSettingsController.instance.value);
  }

  // A rename can move an app to a different letter, and web apps or folders
  // can appear or vanish at any time, so the whole grouping is rebuilt
  // rather than just repainting the rows.
  void _onEntriesChanged() => _safeSetState(_group);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NotificationCounts.instance.setVisible(false);
    AppListSettingsController.instance.removeListener(_onSettingsChanged);
    LauncherEntriesController.instance.removeListener(_onEntriesChanged);
    _autoScrollTicker?.dispose();
    _swipeUp.dispose();
    _unlockAttempt?.cancel();
    _listScrollController.dispose();
    _bubblePosition.dispose();
    _target.dispose();
    _strokeTrail.dispose();
    homeResetSignal.removeListener(_onHomeReset);
    PanelVisibility.instance.removeListener(_onPanelVisibility);
    _packagesSubscription?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Deliberately *not* a reload of the app list any more. This runs
      // after every app the user opens and closes, and the reload it used to
      // do read every installed app with its icon - megabytes of bitmaps
      // over the platform channel, several times an hour, almost always to
      // find that nothing had changed. Android reports installs and removals
      // instead; see installed_packages_watch.dart.
      //
      // The one case that left behind: a phone that refuses the receiver
      // registration. [_packagesWatchWorking] stays false there, and the old
      // behaviour comes back for it alone.
      if (!_packagesWatchWorking) LauncherEntriesController.instance.load();
      // Notifications arrive while another app is in front, so coming back
      // is exactly the moment the badges are most likely to be stale.
      NotificationCounts.instance.setVisible(true);
    }
    // Starting a secret app from the search is itself a trip to the
    // background, so this is what keeps the hidden apps from still being
    // listed when the launcher comes back.
    if (state == AppLifecycleState.paused) {
      _lockSecretApps();
      NotificationCounts.instance.setVisible(false);
      // Coming back from an app lands on the home screen, not on the letter
      // that happened to be open when it was started.
      _releaseHeld();
    }
  }

  /// A panel pulled down over a held list takes the list with it: when the
  /// panel goes back up, the home screen is what should be under it.
  void _onPanelVisibility() {
    if (PanelVisibility.instance.value) _releaseHeld();
  }

  /// Puts a held letter's apps away again.
  void _releaseHeld() {
    if (!_held || !mounted) return;
    _stopAutoScroll();
    setState(() {
      _held = false;
      _activeLetter = null;
      _targetAppIndex = null;
    });
  }

  /// Buckets the entries (apps, web apps and folders) by the displayed -
  /// possibly renamed - name.
  void _group() {
    _grouped.clear();
    for (final entry in LauncherEntriesController.instance.entries) {
      final name = entry.name;
      final letter = name.isEmpty ? '#' : name[0].toUpperCase();
      _grouped.putIfAbsent(letter, () => []).add(entry);
    }
    _letters = _grouped.keys.toList();
  }

  // Size of the list area (everything left of the alphabet bar), captured
  // during layout so the hit-testing below can use the same geometry the
  // list is actually drawn with.
  Size? _listSize;

  /// Column layout for a group of [itemCount] apps: apps fill a column
  /// top-to-bottom and spill into further columns once a column is full,
  /// so nothing is cut off on shorter screens.
  ({int rowsPerColumn, int columnCount, double columnWidth})? _gridFor(
    int itemCount,
  ) {
    final size = _listSize;
    if (size == null || itemCount == 0 || size.width <= 0) return null;
    final availableHeight = size.height - _headerHeight;
    if (availableHeight <= 0) return null;
    final rowsPerColumn = math.max(1, (availableHeight / _rowHeight).floor());
    final columnCount = (itemCount / rowsPerColumn).ceil();
    return (
      rowsPerColumn: rowsPerColumn,
      columnCount: columnCount,
      columnWidth: size.width / columnCount,
    );
  }

  // Which app (if any) sits under the finger, given how far it has been
  // dragged off the alphabet bar towards the list and its vertical position.
  // Null if outside the grid.
  int? _targetIndexFor(String letter, double localDy, double draggedOut) {
    final group = _grouped[letter];
    if (group == null || group.isEmpty) return null;

    // One full-width row per app: only the vertical position matters, plus
    // how far the group has been scrolled so far.
    if (_singleColumn) {
      if (_listSize == null || localDy < _headerHeight) return null;
      final index = ((localDy - _headerHeight + _scrollOffset) / _rowHeight)
          .floor();
      if (index < 0 || index >= group.length) return null;
      return index;
    }

    final grid = _gridFor(group.length);
    if (grid == null) return null;

    // draggedOut counts away from the bar, so which list edge it starts from
    // depends on the side the bar is on.
    final x = _leftHanded ? draggedOut : _listSize!.width - draggedOut;
    final column = (x / grid.columnWidth).floor();
    if (column < 0 || column >= grid.columnCount) return null;

    final row = ((localDy - _headerHeight) / _rowHeight).floor();
    if (row < 0 || row >= grid.rowsPerColumn) return null;

    final itemIndex = column * grid.rowsPerColumn + row;
    if (itemIndex < 0 || itemIndex >= group.length) return null;
    return itemIndex;
  }

  /// Handles one drag position reported by the alphabet bar: picks the
  /// letter, the targeted app row within it, and - in single-column mode -
  /// keeps the edge auto-scroll in sync.
  void _handleScrub(String barLetter, double localDy, double draggedOut) {
    // A letter on the bar is the alphabet list again, so an open search gives
    // way to it - the bar stays on screen under the search for this.
    if (_searchMode) _closeSearch();
    // Below the threshold: scrubbing up/down on the bar picks the letter.
    // Past it, the letter locks to whatever it was when the finger crossed
    // over, and dy instead picks an app row within that group (using the
    // list's own layout, not the bar's).
    final targeting = draggedOut >= _listTargetThreshold;
    final letter = targeting ? (_activeLetter ?? barLetter) : barLetter;
    // A new letter always starts at the top of its group rather than
    // wherever the previous, possibly much longer one was scrolled to.
    if (letter != _activeLetter) _resetScroll();
    _lastDragDy = localDy;
    _lastDraggedOut = draggedOut;
    final target = targeting
        ? _targetIndexFor(letter, localDy, draggedOut)
        : null;
    _updateAutoScroll(targeting ? localDy : null);
    // The bar is a scrubber, and a scrubber that moves in steps without
    // saying so is the one interaction here that the eye has to keep
    // checking. One tick per step is what turns it into something the
    // finger can work on its own.
    //
    // Crossing out of the bar into row-targeting is a change of mode rather
    // than another step, so it gets its own, heavier sensation - otherwise
    // the moment the drag starts meaning something different is the only
    // moment that feels like nothing.
    if (targeting != _wasTargeting) {
      _wasTargeting = targeting;
      Haptics.fire(HapticEvent.snap);
    } else if (targeting) {
      Haptics.selectionChanged(_targetAppIndex, target);
    } else {
      Haptics.selectionChanged(_activeLetter, letter);
    }
    // Stays synchronous: the release handler reads _targetAppIndex right
    // away to decide what to launch, so it must always reflect the latest
    // drag position.
    if (letter == _activeLetter && target == _targetAppIndex) return;
    if (letter != _activeLetter) {
      setState(() {
        _activeLetter = letter;
        _targetAppIndex = target;
      });
    } else {
      _targetAppIndex = target;
    }
    IntroTutorialController.instance.noteLetter();
  }

  // Whether the last scrub was already past [_listTargetThreshold]. Only the
  // crossing is interesting, not the state, so it lives here rather than in
  // the build state.
  bool _wasTargeting = false;

  /// Whether Android is telling us about installs, which is what makes the
  /// reload-on-resume above unnecessary. False until proven otherwise, so a
  /// phone where the receiver never registers keeps working the old way
  /// rather than quietly showing a stale list forever.
  bool _packagesWatchWorking = false;
  StreamSubscription<void>? _packagesSubscription;

  Future<void> _watchInstalledPackages() async {
    _packagesSubscription = InstalledPackagesWatch.instance.changes.listen((_) {
      LauncherEntriesController.instance.load();
    });
    final missed = await InstalledPackagesWatch.instance.start();
    if (!mounted) return;
    // Null means the platform never answered - see the doc on start(). The
    // fallback has to stay on for that phone, or its app list would never
    // notice an install again.
    if (missed == null) return;
    _packagesWatchWorking = true;
    // Something was installed while the engine was starting up. The list
    // read in initState was taken before that, so it is already wrong.
    if (missed) LauncherEntriesController.instance.load();
  }

  /// Everything the search found that isn't an entry: a sum, a setting, a
  /// contact, the web row. Recomputed off the typed text rather than built
  /// during the build, because two of the four can take a moment - the
  /// contacts go through a platform channel - and a list that rebuilds at
  /// keystroke speed cannot wait on that.
  List<SearchHit> _extraHits = const [];

  /// Which query [_extraHits] belongs to. Answers arriving out of order is
  /// the ordinary case here, not an edge one: two keystrokes start two
  /// lookups and the slower one can land last while holding older results.
  String _extraHitsQuery = '';

  Future<void> _updateExtraHits(String query) async {
    final settings = _settings;
    if (query.isEmpty ||
        (!settings.searchExtras &&
            !settings.searchContacts &&
            settings.searchWebUrl.trim().isEmpty)) {
      if (_extraHits.isEmpty) return;
      setState(() {
        _extraHits = const [];
        _extraHitsQuery = '';
      });
      return;
    }

    final hits = await runSearch(
      query: query,
      s: AppStrings(LocaleController.instance.value),
      calculation: settings.searchExtras,
      // Never here: the entry rows above already are the apps, in the
      // ranking this screen's own list uses. Asking for them again would
      // print every app twice.
      apps: false,
      settings: settings.searchExtras,
      contacts: settings.searchContacts,
      webSearchUrl: settings.searchWebUrl,
      limit: 5,
    );
    if (!mounted || _searchController.text.trim().toLowerCase() != query) {
      return;
    }
    setState(() {
      _extraHits = hits;
      _extraHitsQuery = query;
    });
  }

  void _resetScroll() {
    _stopAutoScroll();
    if (_listScrollController.hasClients) _listScrollController.jumpTo(0);
  }

  /// Starts, retargets or stops the edge scrolling. [localDy] is the finger's
  /// vertical position over the list, or null when it isn't targeting a row.
  void _updateAutoScroll(double? localDy) {
    final size = _listSize;
    if (!_singleColumn || localDy == null || size == null) {
      _stopAutoScroll();
      return;
    }
    final topEdge = _headerHeight + _autoScrollZone;
    final bottomEdge = size.height - _autoScrollZone;
    double step = 0;
    if (localDy > bottomEdge) {
      step =
          ((localDy - bottomEdge) / _autoScrollZone).clamp(0.0, 1.0) *
          _autoScrollMaxStep;
    } else if (localDy < topEdge) {
      step =
          -((topEdge - localDy) / _autoScrollZone).clamp(0.0, 1.0) *
          _autoScrollMaxStep;
    }
    _autoScrollStep = step;
    if (step == 0) {
      _stopAutoScroll();
      return;
    }
    // Kept ticking on its own rather than scrolling per drag update, so
    // holding the finger still at the edge keeps the list moving.
    final ticker = _autoScrollTicker ??= createTicker(_onAutoScrollTick);
    if (!ticker.isActive) {
      _autoScrollLastTick = Duration.zero;
      ticker.start();
    }
  }

  void _stopAutoScroll() {
    final ticker = _autoScrollTicker;
    if (ticker != null && ticker.isActive) ticker.stop();
    _autoScrollStep = 0;
  }

  /// One frame of edge scrolling.
  ///
  /// It used to be a 16 ms timer, which runs on its own clock rather than
  /// the screen's: every so often two steps landed in one frame and none in
  /// the next, and the list juddered exactly while it was being read. On the
  /// frame clock every frame moves - and by the time that actually passed,
  /// so a 120 Hz screen scrolls just as fast, in finer steps.
  void _onAutoScrollTick(Duration elapsed) {
    final frames =
        (elapsed - _autoScrollLastTick).inMicroseconds /
        Duration.microsecondsPerSecond *
        60;
    _autoScrollLastTick = elapsed;
    _tickAutoScroll(_autoScrollStep * frames);
  }

  void _tickAutoScroll(double step) {
    if (!mounted || !_listScrollController.hasClients) return;
    final position = _listScrollController.position;
    final target = (position.pixels + step).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return;
    _listScrollController.jumpTo(target);
    // The rows just moved under the finger, so which app it points at has
    // to be recomputed even though the finger itself didn't move.
    final letter = _activeLetter;
    if (letter == null) return;
    final index = _targetIndexFor(letter, _lastDragDy, _lastDraggedOut);
    if (index != _targetAppIndex) _targetAppIndex = index;
  }

  /// True when the release landed on a row and that row was started.
  bool _launchTargetedApp() {
    final letter = _activeLetter;
    final index = _targetAppIndex;
    if (letter == null || index == null) return false;
    final group = _grouped[letter];
    if (group == null || index >= group.length) return false;
    _open(group[index]);
    return true;
  }

  /// Opens the search and puts the keyboard up - from the magnifier at the
  /// bottom of the bar, or from a swipe up on the home screen.
  void _openSearch() {
    setState(() {
      _searchMode = true;
      // A held letter is put away: the search spans all of them.
      _held = false;
      _activeLetter = null;
      _targetAppIndex = null;
    });
    // The field needs to exist first before it can take focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  // The home screen's own drag, on its way to the panel. Everything is handed
  // on untouched - the panel follows a downward drag exactly as before - and
  // only an upward one, which the panel has no use for while it is shut, is
  // read here as well.

  void _onHomeDragStart(DragStartDetails details) {
    _homeDragTotal = 0;
    // With the panel part way down, an upward drag is the panel being
    // pushed back up, not a swipe at the home screen.
    _homeDragFromShut = !PanelVisibility.instance.value;
    _swipeUpArmed = false;
    _swipeUp.stop();
    widget.onPanelDragStart?.call(details);
  }

  void _onHomeDragUpdate(DragUpdateDetails details) {
    widget.onPanelDragUpdate?.call(details);
    if (!_homeDragFromShut) return;
    _homeDragTotal += details.delta.dy;
    final progress = math.max(0.0, -_homeDragTotal) / _swipeUpDistance;
    _swipeUp.value = progress;
    // Felt at the point where letting go starts to mean something, and
    // again if the finger goes back below it - so the swipe can be judged
    // without looking.
    final armed = progress >= 1;
    if (armed != _swipeUpArmed) {
      _swipeUpArmed = armed;
      Haptics.fire(armed ? HapticEvent.snap : HapticEvent.selection);
    }
  }

  void _onHomeDragEnd(DragEndDetails details) {
    widget.onPanelDragEnd?.call(details);
    if (!_homeDragFromShut) return;
    _homeDragFromShut = false;
    // Downwards positive, so a flick up is negative.
    final velocity = details.primaryVelocity ?? 0;
    final travelled = -_homeDragTotal;
    // Far enough, or flicked: a quick flick is how this is done on every
    // other home screen, and it rarely covers the whole distance.
    // Unless it was flicked back down at the end: that is changing one's
    // mind, however far up it had been.
    final open =
        (travelled >= _swipeUpDistance && velocity < _swipeUpFlickVelocity) ||
        (velocity < -_swipeUpFlickVelocity && travelled > _swipeUpFlickTravel);
    if (open) {
      if (!_swipeUpArmed) Haptics.fire(HapticEvent.snap);
      // The clock carries on up and out while the search comes in, rather
      // than dropping back to where it was on its way out. It is put back
      // once the search closes, out of sight - see [_closeSearch].
      settle(_swipeUp, 1.6, velocity: -velocity / _swipeUpDistance);
      _openSearch();
      return;
    }
    // Not far enough: back down, with the speed it was let go at and a
    // little give, so it lands rather than stops.
    settle(
      _swipeUp,
      0,
      velocity: -velocity / _swipeUpDistance,
      damping: 0.7,
    );
  }

  // No cancel handler: a drag that has started ends through onEnd even when
  // Android takes the touch away, and one that never started moved nothing.

  /// A shape has been drawn on the home screen and the finger lifted. What
  /// it was - and whether it was a shape at all - is decided in
  /// gesture_home_layer.dart, which also carries the action out.
  void _onStrokeFinished(List<Offset> points) {
    handleHomeStroke(
      context,
      points,
      onOpenSettings: widget.onOpenPanel ?? () {},
    );
  }

  /// Launches an entry, or - for a folder or one of the launcher's own
  /// screens - opens that on top instead.
  ///
  /// [from] is where on screen the tap landed, so the app can be grown out
  /// of the icon that started it. Null for a release off the alphabet bar:
  /// there the finger is over the list, not over an icon, and an app growing
  /// out of a row it was never on is worse than no animation at all.
  void _open(LauncherEntry entry, {Rect? from}) {
    if (entry.isFolder) {
      // Grown out of the icon too, the same as an app.
      showFolderSheet(context, entry.folder!, from: from);
    } else if (entry.isBuiltIn) {
      openBuiltIn(context, entry.builtIn!);
    } else {
      _launch(entry, from: from);
    }
  }

  /// A saved shortcut is the one entry that can fail to start: the app it
  /// came from is free to drop it, and Android stops handing them out the
  /// moment another launcher becomes the home app. Both leave a tap looking
  /// ignored unless it is said out loud.
  Future<void> _launch(LauncherEntry entry, {Rect? from}) async {
    final messenger = ScaffoldMessenger.of(context);
    if (await entry.launch(from: from)) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(AppStrings(LocaleController.instance.value)
            .appShortcutFailed),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Center(child: CircularProgressIndicator());
    }

    // Back puts away whatever the app list has open - the search, a held
    // letter - before it does anything else, the way back closes the top
    // thing on any other screen. With the panel down over it, the panel is
    // the top thing, and the launcher root closes that one instead.
    return PopScope(
      canPop: !_searchMode && !_held,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop || PanelVisibility.instance.value) return;
        if (_searchMode) {
          _closeSearch();
        } else {
          _releaseHeld();
        }
      },
      child: _buildHome(context),
    );
  }

  Widget _buildHome(BuildContext context) {
    final homeHidden = _activeLetter != null || _searchMode;
    return Stack(
      children: [
        // Lets dragging down open/close the settings panel from anywhere on
        // the home screen, not just on the clock - translucent so it never
        // blocks taps on the icons/list items painted on top of it, and
        // inset from the alphabet bar so its own vertical scrub gesture is
        // never contested.
        //
        // The same layer is where a shape drawn on the home screen is taken:
        // a finger can only belong to one of the two, so they have to be
        // decided together. See gesture_home_layer.dart.
        Positioned(
          left: _leftHanded ? _alphabetBarWidth : 0,
          right: _leftHanded ? 0 : _alphabetBarWidth,
          top: 0,
          bottom: 0,
          child: ListenableBuilder(
            listenable: Listenable.merge([
              GestureShortcutsController.instance,
              GestureDrawingController.instance,
            ]),
            builder: (context, child) => HomeGestureLayer(
              drawingActive: _drawingActive,
              showTrail: GestureDrawingController.instance.value.showTrail,
              trail: _strokeTrail,
              onStrokeFinished: _onStrokeFinished,
              onLongPress: _activeLetter == null && !_searchMode
                  ? () => showHomeEditSheet(context)
                  : null,
              onPanelDragStart: _onHomeDragStart,
              onPanelDragUpdate: _onHomeDragUpdate,
              onPanelDragEnd: _onHomeDragEnd,
            ),
          ),
        ),
        // Kept as a permanent child (hidden via Offstage rather than being
        // added/removed) so the Stack's children never shift position. If
        // they did, Flutter would rebuild the alphabet bar below and cancel
        // whatever drag is currently in progress on it.
        //
        // Positioned at the Stack level (full screen width) rather than
        // inside the narrower list column, so it's centered on the whole
        // screen instead of being skewed left by the alphabet bar's width.
        // deferToChild: only the clock's own painted area reacts, so touches
        // on the empty space below it still fall through to whatever is
        // underneath. The alphabet bar sits later in the Stack, so it wins
        // the hit test in the strip they overlap.
        // Clock on top with the pinned apps centred in the space left below
        // it. Both hidden while browsing the alphabet, and kept as one
        // permanent Stack child so the children never shift position.
        //
        // Faded rather than cut: out quickly as a letter comes up, so the
        // two are never both legible at once, and back in a little slower,
        // so the home screen settles back rather than blinking on. Ignored
        // by touch the whole time it is going, so a tap meant for the list
        // never lands on an icon that is on its way out.
        _homeLayer(
          hidden: homeHidden,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // The clock is centered on its own, independently of the
              // pinned apps below it - previously both sat in one column
              // sized to the clock's width (via IntrinsicWidth), so the
              // pinned icons landed flush with whatever the clock's left
              // edge happened to be instead of a spot the user picks.
              return Column(
                children: [
                  ValueListenableBuilder<ClockSettings>(
                    valueListenable: ClockSettingsController.instance,
                    builder: (context, settings, child) {
                      // Always anchored to the top - only how far down and
                      // how far to the side is adjustable.
                      final alignment = switch (settings.alignment) {
                        ClockAlignment.left => Alignment.topLeft,
                        ClockAlignment.center => Alignment.topCenter,
                        ClockAlignment.right => Alignment.topRight,
                      };
                      return Padding(
                        padding: EdgeInsets.only(top: settings.topPadding),
                        child: Align(
                          alignment: alignment,
                          child: Padding(
                            padding: EdgeInsets.only(
                              left: settings.alignment == ClockAlignment.left
                                  ? settings.sidePadding
                                  : 0,
                              right: settings.alignment == ClockAlignment.right
                                  ? settings.sidePadding
                                  : 0,
                            ),
                            child: child,
                          ),
                        ),
                      );
                    },
                    // No drag handler here any more - the background
                    // detector at the bottom of the Stack now covers this
                    // whole area already, and stacking a second competing
                    // vertical-drag recognizer on top of it would just
                    // leave which one wins ambiguous.
                    child: ConstrainedBox(
                      // Caps how much of the screen the clock may claim, so
                      // the pinned apps always keep room below it.
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight * 0.7,
                      ),
                      child: const ClockDisplay(),
                    ),
                  ),
                  Expanded(
                    child: Align(
                      // Always on the far side from the alphabet bar, so the
                      // bar (which wins the hit test where they overlap)
                      // can't swallow taps on the pinned icons.
                      alignment: _leftHanded
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: _buildPinnedApps(),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        // Softens the wallpaper for as long as the app list is actually in
        // use - a scrub on the alphabet bar, or the search - so the letters
        // and the app names stand out from whatever picture is behind them.
        // Sits below the Row, so only the background is ever blurred and
        // never the list itself, and is a permanent child for the same
        // reason as the clock above.
        Positioned.fill(
          child: IgnorePointer(
            child: TweenAnimationBuilder<double>(
              // Fades in and out over the same 180ms the letters use, so a
              // strong blur never snaps on mid-scrub.
              tween: Tween<double>(
                end: _isDragging || _searchMode || _held
                    ? _settings.backgroundBlur
                    : 0,
              ),
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              builder: (context, sigma, child) {
                // Even a sigma of 0 costs a full offscreen pass, so once the
                // blur has faded out (or is switched off) it is left out of
                // the tree entirely.
                if (sigma < 0.1) return const SizedBox.shrink();
                return BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                  // The filter needs something to paint; a box the size of
                  // the screen states the intended area outright.
                  child: const SizedBox.expand(),
                );
              },
            ),
          ),
        ),
        // The left-handed layout is the same Row read the other way round:
        // bar first, apps after it.
        Row(
          children: [
            if (_leftHanded) _buildAlphabetBar(),
            Expanded(child: _buildList()),
            if (!_leftHanded) _buildAlphabetBar(),
          ],
        ),
        // Also a permanent child for the same reason as the clock above.
        ValueListenableBuilder<Offset>(
          valueListenable: _bubblePosition,
          builder: (context, position, child) {
            if (!_isDragging || (_activeLetter == null && !_searchHovering)) {
              return const SizedBox.shrink();
            }
            return Positioned(
              // Grows past 60 as the finger drags further away from the bar,
              // so the bubble follows it instead of staying pinned at the
              // edge - to the left of a right-hand bar, mirrored otherwise.
              left: _leftHanded ? 60 + position.dx : null,
              right: _leftHanded ? null : 60 + position.dx,
              top: (position.dy - 40).clamp(0.0, double.infinity),
              child: _searchHovering
                  ? _SearchBubble(color: _settings.color)
                  : _LetterBubble(
                      letter: _activeLetter!,
                      color: _settings.color,
                    ),
            );
          },
        ),
        // The line a shape is drawn with, last so it is painted over the
        // clock and the pinned icons rather than under them. Exactly the
        // same box as the layer that takes the touch, so the points arrive
        // in the coordinates it paints in.
        Positioned(
          left: _leftHanded ? _alphabetBarWidth : 0,
          right: _leftHanded ? 0 : _alphabetBarWidth,
          top: 0,
          bottom: 0,
          child: HomeGestureTrail(trail: _strokeTrail),
        ),
      ],
    );
  }

  /// The clock and the pinned apps: faded out while the app list is in use,
  /// and lifted and dimmed along with a swipe up - see [_swipeUp].
  ///
  /// The duration is read off the design's motion scalar directly rather
  /// than through the theme: looked up here, the theme would make this whole
  /// screen rebuild on every frame of a theme crossfade.
  Widget _homeLayer({required bool hidden, required Widget child}) {
    final motion = DesignController.instance.value.motion;
    return IgnorePointer(
      ignoring: hidden,
      child: AnimatedOpacity(
        opacity: hidden ? 0 : 1,
        duration: Duration(
          milliseconds: ((hidden ? 90 : 220) * motion).round(),
        ),
        curve: Curves.easeOut,
        child: AnimatedBuilder(
          animation: _swipeUp,
          child: child,
          builder: (context, child) {
            final t = _swipeUp.value;
            return Opacity(
              // Never all the way out: it is still the home screen until
              // the search actually opens.
              opacity: 1 - 0.6 * t.clamp(0.0, 1.0),
              child: Transform.translate(
                offset: Offset(0, -56 * t),
                child: child,
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildAlphabetBar() {
    return SizedBox(
      width: _alphabetBarWidth,
      child: _AlphabetBar(
        letters: _letters,
        color: _settings.color,
        leftHanded: _leftHanded,
        hideUntilTouched: _settings.hideAlphabet,
        heightFraction: _settings.alphabetHeight,
        onScrub: _handleScrub,
        onBubblePositionChanged: (offset) {
          // Cheap update: only the bubble listens to this, so it doesn't
          // trigger a rebuild of the list/alphabet bar.
          _bubblePosition.value = offset;
        },
        onSearchHoverChanged: (hovering) {
          if (hovering == _searchHovering) return;
          if (hovering) _stopAutoScroll();
          setState(() {
            _searchHovering = hovering;
            if (hovering) {
              // Reaching the search icon drops whatever letter/app was
              // targeted a moment ago in the same drag, so releasing there
              // can never also launch a stale target.
              _activeLetter = null;
              _targetAppIndex = null;
            }
          });
        },
        onSearchActivate: _openSearch,
        onDragStateChanged: (dragging) {
          var hold = false;
          if (dragging) {
            _resetScroll();
          } else {
            _stopAutoScroll();
            // Let go on a row: that app, as always. Let go on the bar - or
            // just tapped a letter - and its apps stay up to be tapped,
            // unless the settings say otherwise.
            hold =
                !_launchTargetedApp() &&
                _activeLetter != null &&
                _settings.keepListOpen;
          }
          setState(() {
            _isDragging = dragging;
            // A new touch on the bar takes over from a held list.
            _held = hold;
            if (!dragging) {
              _targetAppIndex = null;
              if (!hold) _activeLetter = null;
            }
          });
        },
      ),
    );
  }

  Widget _buildList() {
    if (_searchMode) return _buildSearchView();

    return LayoutBuilder(
      builder: (context, constraints) {
        // Recorded for _targetIndexFor above, so hit-testing and drawing
        // always agree on the column layout.
        _listSize = Size(constraints.maxWidth, constraints.maxHeight);

        if (_activeLetter == null || !_grouped.containsKey(_activeLetter)) {
          // Nothing selected on the alphabet bar -> the clock (rendered
          // above, at the Stack level) is the only thing shown.
          return const SizedBox.shrink();
        }
        final letter = _activeLetter!;
        final appsInGroup = _grouped[letter]!;
        final Widget body;
        if (_singleColumn) {
          // One app per full-width row. Longer groups than fit on screen
          // aren't squeezed into extra columns any more - they're scrolled
          // instead, by dragging towards the top or bottom edge. While the
          // finger is on the bar the list never sees the drag itself, hence
          // the fixed physics and the programmatic controller; once it is
          // held open it scrolls like any list, from wherever the edge
          // scrolling left it.
          body = ListView.builder(
            controller: _listScrollController,
            physics: _held ? null : const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            itemExtent: _rowHeight,
            itemCount: appsInGroup.length,
            itemBuilder: (context, index) =>
                _groupRow(appsInGroup[index], index),
          );
        } else {
          final grid = _gridFor(appsInGroup.length);
          if (grid == null) return const SizedBox.shrink();
          body = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var col = 0; col < grid.columnCount; col++)
                SizedBox(
                  width: grid.columnWidth,
                  child: Column(
                    children: [
                      for (
                        var row = 0;
                        row < grid.rowsPerColumn &&
                            col * grid.rowsPerColumn + row < appsInGroup.length;
                        row++
                      )
                        _groupRow(
                          appsInGroup[col * grid.rowsPerColumn + row],
                          col * grid.rowsPerColumn + row,
                        ),
                    ],
                  ),
                ),
            ],
          );
        }

        final group = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: _headerHeight,
              child: Padding(
                // Mirrored along with everything else: away from the bar, so
                // the finger on it never covers the heading.
                padding: EdgeInsets.only(
                  left: _leftHanded ? 0 : 16,
                  right: _leftHanded ? 16 : 0,
                ),
                child: Align(
                  alignment: _leftHanded
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  child: Text(
                    letter,
                    // The rows' own color rather than a fixed black, which
                    // vanished on a dark wallpaper the moment the list was
                    // set to white for it.
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: _settings.color,
                    ),
                  ),
                ),
              ),
            ),
            Expanded(child: body),
          ],
        );

        return Stack(
          children: [
            // A tap beside a held list puts it away. Translucent, and only
            // a tap: a drag from here still reaches the home screen beneath,
            // so the panel can be pulled down - and the search swiped up -
            // straight out of a held list. Always in the tree, so the list
            // after it keeps its place in the Stack either way.
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !_held,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _releaseHeld,
                ),
              ),
            ),
            // Each new letter's apps arrive from the bar's side, the way the
            // finger came, instead of replacing the last letter's in a cut.
            EntranceMotion(
              trigger: letter,
              from: Offset(_leftHanded ? -18 : 18, 0),
              child: group,
            ),
          ],
        );
      },
    );
  }

  /// A row in a letter's group. Released onto while the finger is on the
  /// bar; tapped like any list once the group is held open.
  ///
  /// The detector is there either way, only without callbacks during a
  /// scrub, so letting go does not hand every row a new parent - which would
  /// rebuild every icon in the group on the very frame the list is held.
  Widget _groupRow(LauncherEntry entry, int index) {
    final held = _held;
    return Builder(
      builder: (context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        // The same highlight a finger sliding out onto the row gets.
        onTapDown: held
            ? (_) => _targetAppIndex = index
            : null,
        onTapCancel: held
            ? () => _targetAppIndex = null
            : null,
        onTap: held
            ? () {
                // Read before the list goes: after that the row has no
                // rectangle left to grow the app out of.
                final from = AppLauncher.boundsOf(context);
                _releaseHeld();
                _open(entry, from: from);
              }
            : null,
        // Same as a long press anywhere else an app is listed: its own
        // shortcuts, and its icon.
        onLongPress: held
            ? () {
                _targetAppIndex = null;
                showPinnedQuickActions(context, entry);
              }
            : null,
        child: _buildAppRow(entry, index),
      ),
    );
  }

  List<LauncherEntry> _searchResultsFor(String query) {
    final unlock = _searchUnlock;
    return searchResults(
      query: query,
      visible: LauncherEntriesController.instance.entries,
      // Empty unless the password was typed - and empty again if the folder
      // was locked meanwhile, since the token then no longer counts.
      secret: unlock == null
          ? const []
          : LauncherEntriesController.instance.secretEntries(unlock),
      sortMode: _settings.sortMode,
    );
  }

  /// Only while they belong to what is currently typed. Without that check,
  /// backspacing would leave the previous query's answer standing under the
  /// new results until the next lookup lands.
  List<SearchHit> _extraHitsFor(String query) =>
      _extraHitsQuery == query ? _extraHits : const <SearchHit>[];

  /// Enter on the keyboard opens the top row - the one the ranking already
  /// put first, so it is the same thing a tap on it would do.
  ///
  /// The web row is never what Enter reaches here. The secret folder's
  /// password is typed into this very field, and Enter straight after it is
  /// the most natural keystroke there is: with the web row in reach, the
  /// password would go off to a search engine before the unlock had even
  /// finished deriving. A sum is skipped too - its row opens nothing.
  void _submitSearch() {
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) {
      _searchFocusNode.requestFocus();
      return;
    }
    final results = _searchResultsFor(query);
    if (results.isNotEmpty) {
      final entry = results.first;
      _closeSearch();
      _open(entry);
      return;
    }
    for (final hit in _extraHitsFor(query)) {
      if (hit.kind == SearchHitKind.calculation ||
          hit.kind == SearchHitKind.web) {
        continue;
      }
      _closeSearch();
      hit.onTap(context);
      return;
    }
    // Nothing to open: the keyboard stays up, so the query can be fixed
    // rather than having to tap back into the field first.
    _searchFocusNode.requestFocus();
  }

  /// The search icon's release swaps the list for this: a text field plus
  /// every entry whose name contains what's typed, spanning every letter
  /// instead of just the one group a scrub would reach.
  Widget _buildSearchView() {
    final s = AppStrings(LocaleController.instance.value);
    final query = _searchController.text.trim().toLowerCase();
    final results = _searchResultsFor(query);
    final extras = _extraHitsFor(query);

    // Rises into place, the way it was swiped up - and the way it closes
    // again, pulled back down.
    return EntranceMotion(
      from: const Offset(0, 28),
      child: _searchColumn(s, results, extras),
    );
  }

  Widget _searchColumn(
    AppStrings s,
    List<LauncherEntry> results,
    List<SearchHit> extras,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: _headerHeight,
          // Mirrored too: the buttons stay on the side the hand comes from.
          child: Row(
            textDirection: _leftHanded ? TextDirection.rtl : TextDirection.ltr,
            children: [
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                    left: _leftHanded ? 0 : 12,
                    right: _leftHanded ? 12 : 0,
                  ),
                  child: TextField(
                    textAlign: _leftHanded ? TextAlign.right : TextAlign.left,
                    controller: _searchController,
                    focusNode: _searchFocusNode,
                    // The folder's password gets typed in here, and a keyboard
                    // that learns what it is would offer it as a suggestion in
                    // every other app. App names aren't dictionary words
                    // anyway, so nothing is lost for the search itself.
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.go,
                    decoration: InputDecoration(
                      isDense: true,
                      // No fill: this field sits on the wallpaper, not on
                      // anything the design painted, so the theme's card
                      // color would put a solid slab over the picture.
                      filled: false,
                      border: InputBorder.none,
                      hintText: s.searchApps,
                    ),
                    onChanged: _onSearchChanged,
                    onSubmitted: (_) => _submitSearch(),
                  ),
                ),
              ),
              PopupMenuButton<AppListSortMode>(
                icon: const Icon(Icons.sort),
                tooltip: s.sortBy,
                initialValue: _settings.sortMode,
                onSelected: (mode) => AppListSettingsController.instance.update(
                  _settings.copyWith(sortMode: mode),
                ),
                itemBuilder: (context) => [
                  CheckedPopupMenuItem(
                    value: AppListSortMode.alphabetical,
                    checked: _settings.sortMode == AppListSortMode.alphabetical,
                    child: Text(s.sortAlphabetical),
                  ),
                  CheckedPopupMenuItem(
                    value: AppListSortMode.newestFirst,
                    checked: _settings.sortMode == AppListSortMode.newestFirst,
                    child: Text(s.sortNewestFirst),
                  ),
                ],
              ),
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: _closeSearch,
              ),
            ],
          ),
        ),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: _onSearchScroll,
            child: results.isEmpty && extras.isEmpty
                // A list of one rather than a bare line of text, so pulling
                // down closes an empty search the same as a full one - and
                // the drag is not handed to the panel underneath instead.
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 48),
                        child: Text(
                          s.noSearchResults,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.black54),
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    // Even a list too short to scroll answers a drag, so a
                    // pull down always closes the search, never pulls the
                    // panel down over it.
                    physics: const AlwaysScrollableScrollPhysics(),
                    // Scrolling through the results is reading them, not
                    // typing: the keyboard makes room.
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    // The apps first, then whatever else was found. The order
                    // is by how sure a hit is, which is the same rule the
                    // search element on the panel goes by: an app matched by
                    // name is unambiguous, a sum has one right answer but was
                    // probably not what a launcher search was opened for, and
                    // the web row is the fallback that always applies.
                    itemCount: results.length + extras.length,
                    itemBuilder: (context, index) {
                      if (index >= results.length) {
                        final hit = extras[index - results.length];
                        return _ExtraHitRow(
                          hit: hit,
                          color: _settings.color,
                          fontSize: _settings.fontSize,
                          height: _settings.rowHeight,
                          onTap: () {
                            // The calculation row opens nothing - its answer
                            // is the whole point - so the search stays put
                            // for it and closes for everything else.
                            if (hit.kind == SearchHitKind.calculation) return;
                            final target = context;
                            _closeSearch();
                            hit.onTap(target);
                          },
                        );
                      }
                      final entry = results[index];
                      return GestureDetector(
                        onTap: () {
                          // Read before the search closes: once it is gone the
                          // row is out of the tree and has no rectangle left.
                          final from = AppLauncher.boundsOf(context);
                          _closeSearch();
                          _open(entry, from: from);
                        },
                        // The way to reach an app's own shortcuts without
                        // pinning it first: the search is one gesture from the
                        // home screen, and the rows in the alphabet list only
                        // take a long press once the list is held open.
                        onLongPress: () =>
                            showPinnedQuickActions(context, entry),
                        child: _buildAppRow(entry, -1),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  // How far the search results have been pulled down past their top, and
  // pushed up past their bottom, in the drag going on right now.
  double _searchPull = 0;
  double _searchPush = 0;

  /// Pulling the results down past their top closes the search: the swipe
  /// that opened it, the other way round. Pushing them up past their bottom
  /// closes it too, so a search that was reached by sliding down the bar can
  /// be left the same way the home screen is left by a swipe up.
  bool _onSearchScroll(ScrollNotification notification) {
    if (notification is ScrollStartNotification) {
      _searchPull = 0;
      _searchPush = 0;
    } else if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      final metrics = notification.metrics;
      if (notification.overscroll < 0 &&
          metrics.pixels <= metrics.minScrollExtent) {
        _searchPull -= notification.overscroll;
        if (_searchPull >= _searchPullToClose && _searchMode) {
          _searchPull = 0;
          Haptics.fire(HapticEvent.snap);
          _closeSearch();
        }
      } else if (notification.overscroll > 0 &&
          metrics.pixels >= metrics.maxScrollExtent) {
        _searchPush += notification.overscroll;
        if (_searchPush >= _searchPullToClose && _searchMode) {
          _searchPush = 0;
          Haptics.fire(HapticEvent.snap);
          _closeSearch();
        }
      }
    } else if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta ?? 0;
      // Turned round and scrolling into the results again.
      if (delta > 0) _searchPull = 0;
      if (delta < 0) _searchPush = 0;
    }
    return false;
  }

  /// What's typed is tried as the secret folder's password on every keystroke.
  /// Getting it right lists the hidden apps; anything else is simply a search,
  /// which is what keeps this invisible to someone who doesn't know the
  /// password - there is no button and no hint that it exists.
  void _onSearchChanged(String value) {
    _scheduleUnlockAttempt(value.trim());
    setState(() {});
    // The entry rows above come out of a plain function and are on screen in
    // this frame; these can take a channel round trip, so they follow.
    _updateExtraHits(_searchController.text.trim().toLowerCase());
  }

  /// Queues one attempt at the password for [typed], replacing any attempt
  /// still waiting. Nothing is queued once the folder is already open, or
  /// for an empty field.
  void _scheduleUnlockAttempt(String typed) {
    _unlockAttempt?.cancel();
    if (_searchUnlock != null || typed.isEmpty) return;
    _unlockAttempt = Timer(_unlockAttemptDelay, () => _tryUnlock(typed));
  }

  Future<void> _tryUnlock(String typed) async {
    final unlock = await SecretAppsController.instance.unlock(typed);
    if (unlock == null || !mounted) return;
    // The derivation takes about a second, and in that second the field can
    // have moved on - the password typed and then typed past is not an
    // unlock, and clearing the field then would wipe out whatever is being
    // searched for now.
    if (_searchController.text.trim() != typed) return;
    setState(() {
      _searchUnlock = unlock;
      // This field is not obscured, so the password must not stay standing
      // in it.
      _searchController.clear();
    });
  }

  void _closeSearch() {
    _searchFocusNode.unfocus();
    _unlockAttempt?.cancel();
    // Closing the search closes the folder with it - the next search starts
    // locked again.
    _lockSecretApps();
    // The clock went up and out with the swipe that opened the search. It is
    // still out of sight at this moment, so it is put back now, and fades in
    // where it belongs.
    _swipeUp.value = 0;
    setState(() {
      _searchMode = false;
      _searchController.clear();
      _extraHits = const [];
      _extraHitsQuery = '';
    });
  }

  /// The home button, pressed while this screen was already the one showing.
  ///
  /// Puts the list back to how it looks when the home screen is arrived at
  /// rather than returned to: no search open, nothing scrolled, no letter
  /// held. Silent when there was nothing to undo - a home press on an
  /// already-clean home screen should feel like nothing happened, because
  /// nothing did.
  void _onHomeReset() {
    final hadSomething = _searchMode || _held || _scrollOffset > 0;
    if (_searchMode) _closeSearch();
    _resetScroll();
    if (!mounted || !hadSomething) return;
    setState(() {
      _held = false;
      _activeLetter = null;
      _targetAppIndex = null;
    });
  }

  void _lockSecretApps() {
    _unlockAttempt?.cancel();
    if (_searchUnlock == null) return;
    _searchUnlock = null;
    SecretAppsController.instance.lock();
  }

  Widget _buildPinnedApps() {
    return ValueListenableBuilder<List<String>>(
      valueListenable: PinnedAppsController.instance,
      builder: (context, pinnedKeys, child) {
        if (pinnedKeys.isEmpty) return const SizedBox.shrink();

        // Resolve the pinned keys against the already loaded entries so the
        // icons come for free; anything uninstalled (or a web app / folder
        // deleted meanwhile) is skipped.
        final pinnedApps = LauncherEntriesController.instance.resolve(
          pinnedKeys,
        );
        if (pinnedApps.isEmpty) return const SizedBox.shrink();

        // Positioning is handled by the caller; this just lays the icons
        // out, with the user's own margin instead of one tied to the clock's
        // width - measured from whichever edge they're aligned to.
        return ValueListenableBuilder<double>(
          valueListenable: PinnedAppsLayoutController.instance,
          builder: (context, margin, child) => Padding(
            padding: EdgeInsets.only(
              left: _leftHanded ? 0 : margin,
              right: _leftHanded ? margin : 0,
            ),
            child: child,
          ),
          child: ValueListenableBuilder<PinnedBadgeSettings>(
            valueListenable: PinnedBadgeController.instance,
            builder: (context, badge, child) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final entry in pinnedApps)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    // Its own Builder so the context below belongs to this
                    // one icon rather than to the whole column - the
                    // rectangle handed to Android has to be the icon that
                    // was actually tapped.
                    child: Builder(
                      builder: (context) => GestureDetector(
                        onTap: () =>
                            _open(entry, from: AppLauncher.boundsOf(context)),
                        // Long press edits the pin itself (icon, or a
                        // folder's color) instead of opening it.
                        onLongPress: () =>
                            showPinnedQuickActions(context, entry),
                        child: PressScale(
                          child: _PinnedIcon(entry: entry, badge: badge),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  static const Color _highlightColor = Colors.black12;

  /// The mark behind the row under the finger, in the style picked under
  /// the app list settings. Always a decoration, marked or not, so the
  /// row's AnimatedContainer fades between them instead of cutting.
  BoxDecoration _rowHighlight(bool isTargeted) {
    if (_settings.highlight == AppListHighlight.box) {
      return BoxDecoration(
        color: isTargeted ? _highlightColor : Colors.transparent,
      );
    }
    if (!isTargeted) return const BoxDecoration();
    // Full behind the icon, which sits on the outer edge, thinning out
    // towards the bar - so mirrored once the bar is on the left. The first
    // stretch stays solid so the icon is not already half faded out.
    return BoxDecoration(
      gradient: LinearGradient(
        begin: _leftHanded ? Alignment.centerRight : Alignment.centerLeft,
        end: _leftHanded ? Alignment.centerLeft : Alignment.centerRight,
        colors: [_highlightColor, _highlightColor.withAlpha(0)],
        stops: const [0.15, 1],
      ),
    );
  }

  Widget _buildAppRow(LauncherEntry entry, int index) {
    // Built once out here, so a highlight moving past this row hands the
    // very same icons back and they are skipped rather than built again.
    final icon = AppIcon(entry: entry, size: 32);
    return ValueListenableBuilder<int?>(
      valueListenable: _target,
      builder: (context, target, child) {
        final isTargeted = index == target;
        // The row under the finger leans a few pixels towards it, so picking
        // one is seen in the corner of the eye as well as by the highlight.
        final lean = isTargeted ? 8.0 : 0.0;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          height: _rowHeight,
          decoration: _rowHighlight(isTargeted),
          padding: EdgeInsets.only(
            left: 12 + (_leftHanded ? 0 : lean),
            right: 12 + (_leftHanded ? lean : 0),
          ),
          child: Row(
            // Mirrored for the left-handed layout: icon on the outer edge,
            // name reading towards the bar the finger is on.
            children: [
              if (!_leftHanded) ...[icon, const SizedBox(width: 10)],
              Expanded(
                child: Text(
                  entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: _leftHanded ? TextAlign.right : TextAlign.left,
                  style: TextStyle(
                    color: _settings.color,
                    fontSize: _settings.fontSize,
                    fontFamily: _settings.fontFamily.isEmpty
                        ? null
                        : _settings.fontFamily,
                    fontWeight: isTargeted
                        ? FontWeight.bold
                        : FontWeight.normal,
                  ),
                ),
              ),
              if (_leftHanded) ...[const SizedBox(width: 10), icon],
            ],
          ),
        );
      },
    );
  }
}

/// Called with the currently hovered letter, the local vertical position
/// (for the letter bubble), and how far off the bar - towards the app list,
/// so leftwards or rightwards depending on the side the bar is on - the
/// finger has dragged (used to detect when it's over the list, targeting a
/// row).
typedef ScrubCallback =
    void Function(String letter, double localDy, double draggedOut);

class _AlphabetBar extends StatefulWidget {
  const _AlphabetBar({
    required this.letters,
    required this.color,
    required this.leftHanded,
    required this.hideUntilTouched,
    required this.heightFraction,
    required this.onScrub,
    required this.onBubblePositionChanged,
    required this.onSearchHoverChanged,
    required this.onSearchActivate,
    required this.onDragStateChanged,
  });

  final List<String> letters;
  final Color color;

  /// Bar on the left of the screen with the app list to its right, so the
  /// wave bulges - and the finger leaves the bar - the other way round.
  final bool leftHanded;

  /// Draws the letters fully transparent while nothing is touching the bar,
  /// fading them in for as long as a scrub lasts. The gesture detector is
  /// unaffected - an invisible bar still catches the same touches.
  final bool hideUntilTouched;

  /// The share of the bar's height, from the bottom, the letters are laid
  /// out in - see [AppListSettings.alphabetHeight]. The touch area stays the
  /// full height: above the letters it simply answers as the first one.
  final double heightFraction;

  final ScrubCallback onScrub;
  final ValueChanged<Offset> onBubblePositionChanged;

  /// Fired as the finger enters/leaves the search icon below the letters.
  final ValueChanged<bool> onSearchHoverChanged;

  /// Fired when the finger is released while over the search icon.
  final VoidCallback onSearchActivate;
  final ValueChanged<bool> onDragStateChanged;

  // Preferred height per letter row. Shrinks automatically when there are
  // more letters than comfortably fit, so the alphabet is never cut off on
  // shorter screens.
  static const double _maxRowHeight = 30;

  // Where the letter block sits vertically: 0.5 = centered, higher = lower
  // on screen. Kept in one place so the drawn position and the hit-test
  // math below always agree.
  static const double _verticalBias = 0.65;

  @override
  State<_AlphabetBar> createState() => _AlphabetBarState();
}

class _AlphabetBarState extends State<_AlphabetBar> {
  // How many rows out the wave bulge reaches at rest, and how much further
  // it reaches the more the finger is dragged out (so pulling further left
  // widens the wave instead of just making the same 2-3 neighbors steeper).
  static const double _waveReach = 3;
  static const double _extraReachAtMaxDrag = 5;
  static const double _maxExtraFontSize = 10;
  static const double _baseShift = 16;
  // How much extra the wave bulges out for every pixel the finger has
  // dragged left of the bar, and the cap on that extra pull.
  static const double _dragShiftFactor = 1.4;
  static const double _maxDragShift = 220;

  int? _hoveredIndex;
  double _dragShift = 0;

  // Row height actually in use, recalculated per layout so every letter
  // fits on screen. Drawing and hit-testing both read this.
  double _rowHeight = _AlphabetBar._maxRowHeight;

  // A search icon sits one row below the last letter, so the bar's own row
  // count is one more than the letter count throughout this class.
  int get _rowCount => widget.letters.length + 1;

  // The part of the bar the letters are laid out in: its lower
  // [_AlphabetBar.heightFraction].
  double _letterArea(double height) => height * widget.heightFraction;

  void _updateRowHeight(double height) {
    final fitted = _letterArea(height) / _rowCount;
    _rowHeight = fitted < _AlphabetBar._maxRowHeight
        ? fitted
        : _AlphabetBar._maxRowHeight;
  }

  // Where the first letter starts. Placed inside the letter area the way the
  // bar always placed it inside its full height, so at 100 % nothing moves.
  // Drawing and hit-testing both go through here.
  double _blockTop(double height) {
    final area = _letterArea(height);
    final blockHeight = _rowCount * _rowHeight;
    return (height - area) + (area - blockHeight) * _AlphabetBar._verticalBias;
  }

  void _handlePosition(Offset localPosition, double width, double height) {
    final letters = widget.letters;
    final blockTop = _blockTop(height);
    final index = ((localPosition.dy - blockTop) / _rowHeight).floor().clamp(
      0,
      _rowCount - 1,
    );
    // localPosition.dx is 0 at the bar's left edge, so it goes negative once
    // the finger has moved left of it (e.g. over the app list) - and past
    // the bar's width once it has moved right of it, which is where the list
    // is in the left-handed layout. Rounded so sub-pixel jitter doesn't
    // cause extra rebuilds.
    final draggedOut = math
        .max(
          0.0,
          widget.leftHanded ? localPosition.dx - width : -localPosition.dx,
        )
        .roundToDouble();
    // The wave visual saturates, but the raw distance is reported onwards
    // so multi-column targeting can reach the outermost column.
    final shiftForWave = draggedOut.clamp(0.0, _maxDragShift);
    if (index != _hoveredIndex || shiftForWave != _dragShift) {
      setState(() {
        _hoveredIndex = index;
        _dragShift = shiftForWave;
      });
    }
    final onSearchRow = index == letters.length;
    widget.onSearchHoverChanged(onSearchRow);
    if (!onSearchRow) {
      widget.onScrub(letters[index], localPosition.dy, draggedOut);
    }
    widget.onBubblePositionChanged(Offset(draggedOut, localPosition.dy));
  }

  void _endHover() {
    final wasOnSearchRow = _hoveredIndex == widget.letters.length;
    setState(() {
      _hoveredIndex = null;
      _dragShift = 0;
    });
    widget.onSearchHoverChanged(false);
    widget.onDragStateChanged(false);
    if (wasOnSearchRow) widget.onSearchActivate();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _updateRowHeight(constraints.maxHeight);
        return GestureDetector(
          // Only a drag recognizer here (no tap recognizer competing for
          // the same pointer) so the very first touch-and-move is
          // recognized immediately, instead of waiting to see whether it
          // resolves as a tap first.
          // Pan (any direction) rather than vertical-only: dragging straight
          // sideways off the bar towards an app must work too, not just
          // scrubbing up/down first.
          behavior: HitTestBehavior.translucent,
          onPanStart: (details) {
            widget.onDragStateChanged(true);
            _handlePosition(
              details.localPosition,
              constraints.maxWidth,
              constraints.maxHeight,
            );
          },
          onPanUpdate: (details) {
            _handlePosition(
              details.localPosition,
              constraints.maxWidth,
              constraints.maxHeight,
            );
          },
          onPanEnd: (_) => _endHover(),
          onPanCancel: _endHover,
          child: Padding(
            padding: EdgeInsets.only(
              top: math.max(0.0, _blockTop(constraints.maxHeight)),
            ),
            child: Align(
              alignment: Alignment.topCenter,
              child: AnimatedOpacity(
                // _hoveredIndex is set on pan start and cleared on release,
                // so it doubles as "a finger is on the bar right now".
                opacity:
                    widget.hideUntilTouched && _hoveredIndex == null ? 0 : 1,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < _rowCount; i++) _buildRow(i),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Row `letters.length` (one past the last letter) is the search icon at
  /// the very bottom of the bar; every row before that is a letter.
  Widget _buildRow(int index) {
    final isSearchRow = index == widget.letters.length;
    final dragRatio = (_dragShift / _maxDragShift).clamp(0.0, 1.0);
    final effectiveReach = _waveReach + _extraReachAtMaxDrag * dragRatio;
    final distance = _hoveredIndex == null
        ? effectiveReach + 1
        : (index - _hoveredIndex!).abs().toDouble();
    // A smooth (cosine) falloff instead of a straight line, so neighbours
    // taper off gently rather than dropping sharply at the reach's edge.
    final linear = (1 - distance / effectiveReach).clamp(0.0, 1.0);
    final strength = math.sin(linear * math.pi / 2);
    final maxShift = _baseShift + _dragShift * _dragShiftFactor;

    // Scale the type down alongside the row when the alphabet had to be
    // squeezed, so tightly packed letters don't overlap each other. The
    // wave's magnification scales too, otherwise the enlarged letters would
    // collide with their neighbours on a tightly packed bar.
    final rawScale = _rowHeight / _AlphabetBar._maxRowHeight;
    final scale = rawScale < 1 ? rawScale : 1.0;
    final baseFontSize = 11 * scale;
    final extraFontSize = _maxExtraFontSize * scale;
    final animatedSize = baseFontSize + extraFontSize * strength;

    return SizedBox(
      height: _rowHeight,
      child: Center(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          curve: Curves.easeOut,
          // Bulges towards the app list, so the other way round once the bar
          // sits on the left.
          transform: Matrix4.translationValues(
            (widget.leftHanded ? maxShift : -maxShift) * strength,
            0,
            0,
          ),
          child: isSearchRow
              ? Icon(Icons.search, size: animatedSize + 8, color: widget.color)
              : AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 90),
                  curve: Curves.easeOut,
                  style: TextStyle(
                    fontSize: animatedSize,
                    fontWeight: FontWeight.w600,
                    color: widget.color,
                  ),
                  child: Text(widget.letters[index]),
                ),
        ),
      ),
    );
  }
}

class _LetterBubble extends StatelessWidget {
  const _LetterBubble({required this.letter, required this.color});

  final String letter;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final textColor = color == Colors.white ? Colors.black : color;
    return Text(
      letter,
      style: TextStyle(
        fontSize: 32,
        fontWeight: FontWeight.bold,
        color: textColor,
      ),
    );
  }
}

/// One row of the search that isn't an app: a sum, a setting, a contact, the
/// web fallback.
///
/// Drawn like the app rows next to it - same colour, same font, same height,
/// set from the app list's own settings - because it is the same list. The
/// difference is one glyph in place of the icon, and a second line saying
/// where the row leads, which is what keeps "Music" the app and "Music" the
/// setting apart at a glance.
class _ExtraHitRow extends StatelessWidget {
  const _ExtraHitRow({
    required this.hit,
    required this.color,
    required this.fontSize,
    required this.height,
    required this.onTap,
  });

  final SearchHit hit;
  final Color color;
  final double fontSize;
  final double height;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        height: height,
        child: Row(
          children: [
            const SizedBox(width: 16),
            SizedBox(
              width: 48,
              // Two thirds of the type size, the same relation the icons in
              // the rows above end up at - a glyph set to the full line
              // height reads as louder than the app icons, which it is not.
              child: Icon(hit.icon, color: color, size: fontSize * 1.4),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hit.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: color, fontSize: fontSize),
                  ),
                  if (hit.subtitle.isNotEmpty)
                    Text(
                      hit.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        // The same colour at two thirds opacity rather than
                        // a grey: this sits on the wallpaper, where a fixed
                        // grey disappears against half the pictures there
                        // are.
                        color: color.withValues(alpha: 0.66),
                        fontSize: fontSize * 0.78,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 16),
          ],
        ),
      ),
    );
  }
}

class _SearchBubble extends StatelessWidget {
  const _SearchBubble({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    final iconColor = color == Colors.white ? Colors.black : color;
    return Icon(Icons.search, size: 32, color: iconColor);
  }
}

/// A pinned app's icon, with the notification badge on top when the user
/// asked for one and there is something to show.
///
/// The count is read here rather than up in [_AppListViewState] so that a
/// notification arriving only repaints the one icon it belongs to, instead
/// of the whole home screen.
class _PinnedIcon extends StatelessWidget {
  const _PinnedIcon({required this.entry, required this.badge});

  final LauncherEntry entry;
  final PinnedBadgeSettings badge;

  static const _size = 48.0;

  @override
  Widget build(BuildContext context) {
    if (badge.style == PinnedBadgeStyle.none) {
      return AppIcon(entry: entry, size: _size);
    }
    return ValueListenableBuilder<Map<String, int>>(
      valueListenable: NotificationCounts.instance,
      // The icon is built once and handed through both branches below, so
      // it isn't rebuilt every time a count changes.
      child: AppIcon(entry: entry, size: _size),
      builder: (context, counts, child) {
        final count = NotificationCounts.instance.countFor(entry);
        if (count <= 0) return child!;
        return Stack(
          // The badge sits half off the icon's corner, the way every other
          // launcher draws one - without this it would be cut off.
          clipBehavior: Clip.none,
          children: [
            child!,
            Positioned(
              top: -4,
              right: -4,
              child: _NotificationBadge(count: count, badge: badge),
            ),
          ],
        );
      },
    );
  }
}

/// The dot or the number itself, in the color picked in the settings - red
/// unless it was changed, because that is the one mark on the home screen
/// meant to be read as "unread" before it is read as anything else. The ring
/// around it is what keeps it apart from a wallpaper of the same color.
class _NotificationBadge extends StatelessWidget {
  const _NotificationBadge({required this.count, required this.badge});

  final int count;
  final PinnedBadgeSettings badge;

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    final color = badge.color;
    final border = Border.all(color: design.background, width: 2);
    if (badge.style == PinnedBadgeStyle.dot) {
      return Container(
        width: 14,
        height: 14,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: border,
        ),
      );
    }
    // Past a hundred the exact number stops being information and starts
    // being a wide badge covering the icon.
    final label = count > 99 ? '99+' : '$count';
    return Container(
      constraints: const BoxConstraints(minWidth: 20),
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(10),
        border: border,
      ),
      child: Text(
        label,
        style: TextStyle(
          // Worked out from the color rather than fixed white: a badge in
          // pale yellow would otherwise have nothing readable on it.
          color: DesignTokens.inkOn(color),
          fontSize: 11,
          fontWeight: FontWeight.bold,
          // Without this the digits sit low in the circle: the default line
          // height leaves room under them for descenders numbers don't have.
          height: 1,
        ),
      ),
    );
  }
}
