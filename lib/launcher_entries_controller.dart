import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:installed_apps/app_info.dart';
import 'package:installed_apps/installed_apps.dart';

import 'action_sequences_controller.dart';
import 'app_list_cache.dart';
import 'app_overrides_controller.dart';
import 'app_pairs_controller.dart';
import 'builtin_entries.dart';
import 'folders_controller.dart';
import 'launcher_entry.dart';
import 'locale_controller.dart';
import 'saved_shortcuts_controller.dart';
import 'secret_apps_controller.dart';
import 'web_apps_controller.dart';

/// The single list of everything the launcher can show: installed apps,
/// saved web apps, saved app shortcuts, folders and the launcher's own
/// built-in screens, sorted by displayed name.
///
/// Kept in one place because folders reference their contents by key, so
/// resolving a folder needs the same lookup the app list and the pinned apps
/// use. Notifies whenever apps are (re)loaded or a rename, web app or folder
/// changes what should be on screen.
///
/// Apps in the secret folder are not in [entries] and not in [byKey] - they
/// are left out here rather than filtered where they would be drawn, so
/// anything reading this list is covered without knowing the secret folder
/// exists. The one way to see them is [secretEntries], which needs the token
/// only a correct password produces.
class LauncherEntriesController extends ChangeNotifier {
  LauncherEntriesController._() {
    AppOverridesController.instance.addListener(_rebuild);
    WebAppsController.instance.addListener(_rebuild);
    AppPairsController.instance.addListener(_rebuild);
    ActionSequencesController.instance.addListener(_rebuild);
    SavedShortcutsController.instance.addListener(_rebuild);
    FoldersController.instance.addListener(_rebuild);
    // Hiding an app has to take effect everywhere at once, the same way a
    // rename does.
    SecretAppsController.instance.addListener(_rebuild);
    // The built-in entries are named in the app's own language, so a
    // language change moves them to a different spot in the sorted list.
    LocaleController.instance.addListener(_rebuild);
  }

  static final LauncherEntriesController instance =
      LauncherEntriesController._();

  List<AppInfo> _apps = [];

  /// Everything, secret entries included - private, and the only list built
  /// from the raw apps. [_entries] and [_byKey] are derived from it.
  List<LauncherEntry> _all = [];
  List<LauncherEntry> _entries = [];
  Map<String, LauncherEntry> _byKey = {};
  bool _loaded = false;

  /// False until the installed apps have been read for the first time.
  bool get isLoaded => _loaded;

  /// The list kept from last time, so a cold start is not a blank screen -
  /// see app_list_cache.dart.
  @visibleForTesting
  static AppListCache cache = AppListCache();
  bool _cacheTried = false;
  bool _fromCache = false;

  /// Whether there is a list to show at all: the real one, or until it
  /// arrives, the one kept from last time. The home screen goes by this.
  /// Everything that acts on what is installed - a restore dropping apps
  /// that are not there - waits for [isLoaded].
  bool get hasEntries => _loaded || _fromCache;

  List<LauncherEntry> get entries => _entries;

  LauncherEntry? byKey(String key) => _byKey[key];

  /// The apps hidden behind the secret folder's password. Empty unless
  /// [token] is the current unlock, so this cannot be used to peek.
  ///
  /// Not quite the complement of [entries]: a shortcut saved out of a hidden
  /// app is left out of both. It was never hidden by name - it goes when its
  /// app goes - so the row here would carry a "remove from secret folder"
  /// button with no key to remove. Un-hiding the app brings it back.
  List<LauncherEntry> secretEntries(SecretUnlock token) {
    if (!SecretAppsController.instance.isUnlockedWith(token)) return const [];
    final secret = SecretAppsController.instance.value;
    return [
      for (final entry in _all)
        if (secret.contains(entry.key)) entry,
    ];
  }

  /// Turns stored keys (folder contents, pinned entries) into entries,
  /// skipping anything that no longer exists - an uninstalled app, a deleted
  /// web app or folder - and anything in the secret folder, which is what
  /// takes a hidden app out of folders and off the home screen.
  List<LauncherEntry> resolve(Iterable<String> keys) => [
    for (final key in keys)
      if (_byKey[key] != null) _byKey[key]!,
  ];

  /// Swapped in by tests, which have no platform channel to answer
  /// [InstalledApps.getInstalledApps] with - see
  /// [DataSourcesController.debugClientOverride] for the same idea applied
  /// to network calls.
  @visibleForTesting
  void debugSetInstalledApps(List<AppInfo> apps) {
    _apps = apps;
    _loaded = true;
    _rebuild();
    // Saved shortcuts follow the apps that published them: a contact renamed
    // in the messenger renames the shortcut here too. Not awaited - it is a
    // handful of platform calls, and the list above is already right without
    // them; the rebuild it triggers when something did change is enough.
    unawaited(SavedShortcutsController.instance.refresh());
  }

  /// The read that is running right now, if any - see [load].
  Future<void>? _loading;

  /// Set when [load] is called while a read is already running. That read
  /// may have asked Android for the list before whatever prompted the new
  /// call (an install, say), so exactly one more read follows it.
  bool _readAgain = false;

  /// Reads the installed apps. Safe to call again to pick up newly
  /// installed ones; the stored settings are loaded alongside on first use.
  ///
  /// Calls that arrive while a read is running don't start a second one
  /// next to it: they share it, plus at most one more read after it, so a
  /// burst of calls costs two reads at most instead of one each.
  Future<void> load() {
    final running = _loading;
    if (running != null) {
      _readAgain = true;
      return running;
    }
    return _loading = _loadUntilSettled();
  }

  /// For screens that only need *a* list to pick from - the settings pages,
  /// a sequence opening a folder. Reads only if nothing has been read yet;
  /// installs and removals keep the list current from then on (see
  /// installed_packages_watch.dart), so these screens no longer each read
  /// every app with its icon again just by being opened.
  Future<void> ensureLoaded() {
    if (_loaded && _loading == null) return Future.value();
    return load();
  }

  Future<void> _loadUntilSettled() async {
    try {
      do {
        _readAgain = false;
        await _read();
      } while (_readAgain);
    } finally {
      _loading = null;
    }
  }

  Future<void> _read() async {
    final controllers = Future.wait([
      AppOverridesController.instance.load(),
      WebAppsController.instance.load(),
      AppPairsController.instance.load(),
      ActionSequencesController.instance.load(),
      SavedShortcutsController.instance.load(),
      FoldersController.instance.load(),
      // Before the apps are turned into entries, otherwise the first build
      // after a cold start would show the hidden ones.
      SecretAppsController.instance.load(),
    ]);
    if (!_cacheTried && !_loaded) {
      _cacheTried = true;
      // Read alongside the settings above, and shown only once they are in:
      // the secret apps above all, which must never be on screen for even
      // one frame just because the list came off disk sooner than the rule
      // that hides them.
      final cached = await cache.read();
      await controllers;
      if (cached != null && !_loaded) {
        _apps = cached;
        _fromCache = true;
        _rebuild();
      }
    } else {
      await controllers;
    }
    final fresh = reuseUnchangedIcons(
      _apps,
      await _readInstalledApps(),
    );
    final changed = !sameAppList(_apps, fresh);
    final wasLoaded = _loaded;
    _apps = fresh;
    _loaded = true;
    _fromCache = false;
    // Nothing new since the cached list went up, or since the last read:
    // the screen is already right, so nothing is rebuilt. Only the first
    // real read always notifies, for whoever waits on [isLoaded].
    if (changed || !wasLoaded) _rebuild();
    if (changed) unawaited(cache.write(fresh));
  }

  static const _appListChannel = MethodChannel('hanneslauncher/app_list');

  /// The installed apps with a launcher entry, icons included - read by
  /// the launcher's own code (AppList.kt) rather than the installed_apps
  /// plugin, which opened every APK as a zip file and sent each icon as a
  /// full-size PNG on every call. Same map keys, so [AppInfo.parseList]
  /// reads it unchanged.
  ///
  /// The plugin stays as the way back: should the launcher's own read ever
  /// fail, the list still arrives, only slower.
  static Future<List<AppInfo>> _readInstalledApps() async {
    try {
      final raw = await _appListChannel.invokeListMethod<dynamic>('list');
      if (raw != null && raw.isNotEmpty) return AppInfo.parseList(raw);
    } catch (e) {
      debugPrint('hanneslauncher: own app list failed ($e), using plugin');
    }
    return InstalledApps.getInstalledApps(
      excludeSystemApps: false,
      excludeNonLaunchableApps: true,
      withIcon: true,
    );
  }

  void _rebuild() {
    _all = [
      for (final app in _apps) LauncherEntry.app(app),
      for (final webApp in WebAppsController.instance.value)
        LauncherEntry.web(webApp),
      for (final pair in AppPairsController.instance.value)
        LauncherEntry.pair(pair),
      for (final sequence in ActionSequencesController.instance.value)
        LauncherEntry.sequence(sequence),
      for (final shortcut in SavedShortcutsController.instance.value)
        LauncherEntry.shortcut(shortcut),
      for (final folder in FoldersController.instance.value)
        LauncherEntry.folder(folder),
      for (final builtIn in BuiltInEntry.values) LauncherEntry.builtIn(builtIn),
    ];
    _all.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final secret = SecretAppsController.instance.value;
    _entries = [
      for (final entry in _all)
        if (!entry.hidingKeys.any(secret.contains)) entry,
    ];
    _byKey = {for (final entry in _entries) entry.key: entry};
    notifyListeners();
  }
}
