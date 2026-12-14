import 'package:flutter/material.dart';

import 'app_strings.dart';
import 'data_packages_controller.dart';
import 'data_sources_controller.dart';
import 'default_launcher_controller.dart';
import 'default_launcher_screen.dart';
import 'design_tokens.dart';
import 'folders_controller.dart';
import 'intro_tutorial_controller.dart';
import 'gesture_shortcuts_controller.dart';
import 'quick_panel_controller.dart';
import 'icon_theme_controller.dart';
import 'locale_controller.dart';
import 'panel_blocks_controller.dart';
import 'pinned_apps_controller.dart';
import 'settings_catalog.dart';
import 'update_controller.dart';
import 'update_screen.dart';
import 'users_controller.dart';
import 'wallpaper_controller.dart';
import 'web_apps_controller.dart';

/// The same catalog, for a search element on a widget card - so searching
/// "Hintergrund" from the home screen finds the very same rows the settings
/// screen lists, without a second list to keep in step with this one.
List<SettingsEntry> currentSettingsCatalog(AppStrings s) => _catalog(s);

/// Builds the full catalog from whatever the controllers currently hold.
/// Shared by the overview and the section pages so both always show the same
/// entries, counts and conditional rows.
List<SettingsEntry> _catalog(AppStrings s) {
  return buildSettingsCatalog(
    s: s,
    wallpaper: WallpaperController.instance.value,
    iconTheme: IconThemeController.instance.value,
    folderCount: FoldersController.instance.value.length,
    webAppCount: WebAppsController.instance.value.length,
    pinnedCount: PinnedAppsController.instance.value.length,
    pinnedMax: PinnedAppsController.maxPinned,
    gestureShortcutCount: GestureShortcutsController.instance.value.length,
    quickPanelActionCount: QuickPanelController.instance.value.actions.length,
    dataSourceCount: DataSourcesController.instance.value.length,
    codeWidgetCount: [
      for (final block in PanelBlocksController.instance.value)
        if (block.type == PanelBlockType.code) block,
    ].length,
    deviceDataEnabled: DeviceDataController.instance.value,
    language: LocaleController.instance.value,
    update: UpdateController.instance.value,
    defaultLauncher: DefaultLauncherController.instance.value,
    users: UsersController.instance.value,
  );
}

/// Everything a settings page has to follow: each of these shows up in a
/// subtitle, a trailing thumbnail, or decides whether a row exists at all.
Listenable _settingsSources() => Listenable.merge([
  LocaleController.instance,
  WallpaperController.instance,
  IconThemeController.instance,
  FoldersController.instance,
  WebAppsController.instance,
  PinnedAppsController.instance,
  GestureShortcutsController.instance,
  QuickPanelController.instance,
  DataSourcesController.instance,
  DeviceDataController.instance,
  // The code widget count is read off the blocks, so the row has to follow
  // them - a widget added from the panel would otherwise leave the settings
  // still saying "none yet".
  PanelBlocksController.instance,
  UpdateController.instance,
  DefaultLauncherController.instance,
  UsersController.instance,
]);

/// The settings overview: the four groups as sub-pages, with a search field
/// above them that reaches past them. Searching deliberately ignores the
/// grouping and lists the matching settings directly - having to already
/// know which group something was filed under before you can look for it is
/// what makes settings feel missing.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  final TextEditingController _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    DefaultLauncherController.instance.refresh();
    // After the frame: the walk-through redraws its card when this is heard,
    // and that must not happen while this page is still being built.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => IntroTutorialController.instance.noteSettingsOpened(),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search.dispose();
    super.dispose();
  }

  /// Which app the home button opens is changed outside this app, so the
  /// card's answer can only go stale while the app is away - coming back is
  /// when to ask again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      DefaultLauncherController.instance.refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _settingsSources(),
      builder: (context, child) {
        final s = AppStrings(LocaleController.instance.value);
        final entries = _catalog(s);
        final query = _search.text.trim().toLowerCase();

        return Scaffold(
          appBar: AppBar(title: Text(s.settings)),
          body: Column(
            children: [
              _searchField(s),
              Expanded(
                child: query.isEmpty
                    ? _sectionList(s, entries)
                    : _searchResults(s, entries, query),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _searchField(AppStrings s) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: TextField(
        controller: _search,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          isDense: true,
          hintText: s.searchSettings,
          prefixIcon: const Icon(Icons.search),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () => setState(_search.clear),
                ),
          // No border of its own: how a field is framed is a setting now, and
          // the most prominent field in the app is the last place to opt out
          // of it.
        ),
      ),
    );
  }

  Widget _sectionList(AppStrings s, List<SettingsEntry> entries) {
    // A group page hides whatever is behind it, so the mark has to travel up
    // to the group as well - otherwise an available update sits in "App"
    // where nobody has a reason to look.
    final markedSection = UpdateController.instance.value.available
        ? SettingsSection.app
        : null;

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        // Above the groups rather than inside "App": a launcher that isn't
        // the home app is the one thing worth saying before anything can be
        // configured about it. Hides itself once it no longer applies.
        DefaultLauncherCard(s: s),
        for (final section in SettingsSection.values)
          ListTile(
            leading: Icon(section.icon),
            title: Text(section.label(s)),
            subtitle: Text(
              settingsSectionSummary(section, entries),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (section == markedSection) ...[
                  const UpdateDot(),
                  const SizedBox(width: 8),
                ],
                const Icon(Icons.chevron_right),
              ],
            ),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (context) => SettingsSectionScreen(section: section),
              ),
            ),
          ),
      ],
    );
  }

  Widget _searchResults(
    AppStrings s,
    List<SettingsEntry> entries,
    String query,
  ) {
    final matches = rankSettings(entries, query);
    if (matches.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            s.noSettingsFound,
            style: TextStyle(color: context.design.textSecondary),
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        for (final entry in matches)
          settingsTile(context, entry, groupLabel: entry.section.label(s)),
      ],
    );
  }
}

/// One group's settings. Reached from the overview, and the only place a
/// setting is listed under its own group.
class SettingsSectionScreen extends StatelessWidget {
  const SettingsSectionScreen({super.key, required this.section});

  final SettingsSection section;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _settingsSources(),
      builder: (context, child) {
        final s = AppStrings(LocaleController.instance.value);
        final entries = [
          for (final entry in _catalog(s))
            if (entry.section == section) entry,
        ];
        return Scaffold(
          appBar: AppBar(title: Text(section.label(s))),
          body: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              for (final entry in entries) settingsTile(context, entry),
            ],
          ),
        );
      },
    );
  }
}

/// A single settings row. [groupLabel] is set only in search results: a hit
/// on a keyword can look arbitrary on its own ("Schriftgröße" finding
/// "App-Liste"), so the result says which group it came from.
Widget settingsTile(
  BuildContext context,
  SettingsEntry entry, {
  String? groupLabel,
}) {
  final subtitle = groupLabel == null
      ? entry.subtitle
      : (entry.subtitle.isEmpty
            ? groupLabel
            : '$groupLabel · ${entry.subtitle}');
  return ListTile(
    leading: Icon(entry.icon),
    title: Text(entry.title),
    subtitle: subtitle.isEmpty
        ? null
        : Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
    trailing: entry.trailing,
    onTap: () => entry.onTap(context),
  );
}
