import 'package:flutter/material.dart';

import 'app_customize_screen.dart';
import 'app_dialogs.dart';
import 'app_list_settings_screen.dart';
import 'action_sequences_settings_screen.dart';
import 'app_pairs_settings_screen.dart';
import 'app_strings.dart';
import 'charging_animation_controller.dart';
import 'charging_animation_settings_screen.dart';
import 'clock_settings_screen.dart';
import 'cover_image.dart';
import 'code_widgets_settings_screen.dart';
import 'data_sources_settings_screen.dart';
import 'default_launcher_controller.dart';
import 'default_launcher_screen.dart';
import 'design_settings_screen.dart';
import 'entry_match.dart';
import 'design_tokens.dart';
import 'device_data_screen.dart';
import 'feedback_screen.dart';
import 'folders_settings_screen.dart';
import 'gesture_shortcuts_settings_screen.dart';
import 'icon_theme_controller.dart';
import 'icon_theme_settings_screen.dart';
import 'intro_tutorial_controller.dart';
import 'locale_controller.dart';
import 'offline_mode_settings_screen.dart';
import 'pinned_apps_settings_screen.dart';
import 'quick_panel_settings_screen.dart';
import 'settings_backup_screen.dart';
import 'update_controller.dart';
import 'update_screen.dart';
import 'users_controller.dart';
import 'users_settings_screen.dart';
import 'wallpaper_controller.dart';
import 'wallpaper_settings_screen.dart';
import 'web_apps_settings_screen.dart';

/// The headings the settings list is grouped under, in display order.
enum SettingsSection { appearance, apps, panelData, app }

extension SettingsSectionLabel on SettingsSection {
  String label(AppStrings s) => switch (this) {
    SettingsSection.appearance => s.sectionAppearance,
    SettingsSection.apps => s.sectionApps,
    SettingsSection.panelData => s.sectionPanelData,
    SettingsSection.app => s.sectionApp,
  };

  IconData get icon => switch (this) {
    SettingsSection.appearance => Icons.brush_outlined,
    SettingsSection.apps => Icons.apps,
    SettingsSection.panelData => Icons.dashboard_outlined,
    SettingsSection.app => Icons.settings_outlined,
  };
}

/// What a section holds, as the row's subtitle - read off the entries
/// themselves rather than written out separately, so it can't drift out of
/// date when something is added or moved.
String settingsSectionSummary(
  SettingsSection section,
  List<SettingsEntry> entries,
) {
  return [
    for (final entry in entries)
      if (entry.section == section) entry.title,
  ].join(', ');
}

/// One row in the settings list.
class SettingsEntry {
  const SettingsEntry({
    required this.icon,
    required this.title,
    required this.section,
    required this.onTap,
    this.subtitle = '',
    this.keywords = const [],
    this.trailing,
  });

  final IconData icon;
  final String title;
  final SettingsSection section;
  final void Function(BuildContext context) onTap;
  final String subtitle;

  /// What this entry should also be findable by: the settings that live
  /// inside the screen it opens, plus the words people actually type for
  /// them. Kept in both languages regardless of the app's current one - the
  /// cost is a few strings, and searching in the "wrong" language finding
  /// nothing is exactly the kind of dead end this is meant to remove.
  /// Must be lowercase; [matches] does not fold them.
  final List<String> keywords;

  final Widget? trailing;

  /// [query] is expected already trimmed and lowercased.
  bool matches(String query) => query.isEmpty || score(query) != null;

  /// How well [query] finds this entry, or null when it doesn't. Higher is
  /// better. The same ranking the app search uses (see entry_match.dart),
  /// so "des" puts "Design" first rather than wherever the catalog happens
  /// to list it, and `al` finds "App-Liste" by its initials.
  ///
  /// The title counts most, since it is what the row says. A keyword is a
  /// step below it: it names something inside the screen, one tap further
  /// away, so a keyword typed out in full still beats a title that merely
  /// contains the letters somewhere. The subtitle counts least - it often
  /// carries live counts and summaries rather than what the entry is.
  int? score(String query) {
    int? best = rankName(title, query);
    for (final keyword in keywords) {
      final hit = rankName(keyword, query);
      if (hit != null) best = _higher(best, hit - _keywordPenalty);
    }
    final inSubtitle = rankName(subtitle, query);
    if (inSubtitle != null) {
      best = _higher(best, inSubtitle - _subtitlePenalty);
    }
    return best;
  }

  static const int _keywordPenalty = 300;
  static const int _subtitlePenalty = 450;

  static int _higher(int? a, int b) => a == null || b > a ? b : a;
}

/// The entries of [entries] that [query] finds, best match first. Equally
/// good matches keep the catalog's own order, which groups them by section.
///
/// [query] is expected already trimmed and lowercased.
List<SettingsEntry> rankSettings(List<SettingsEntry> entries, String query) {
  if (query.isEmpty) return [...entries];
  final scored = <({SettingsEntry entry, int score, int index})>[];
  for (var i = 0; i < entries.length; i++) {
    final score = entries[i].score(query);
    if (score != null) {
      scored.add((entry: entries[i], score: score, index: i));
    }
  }
  // List.sort is not stable, hence the index as the last word.
  scored.sort((a, b) {
    if (a.score != b.score) return b.score - a.score;
    return a.index - b.index;
  });
  return [for (final hit in scored) hit.entry];
}

/// Every setting there is, in one list. Built fresh on each rebuild so the
/// subtitles can carry live counts, and so entries that only make sense
/// sometimes (removing a wallpaper that isn't set, the device-data package
/// before it's added) simply aren't there.
List<SettingsEntry> buildSettingsCatalog({
  required AppStrings s,
  required Wallpaper? wallpaper,
  required IconThemeSettings iconTheme,
  required int folderCount,
  required int webAppCount,
  required int pinnedCount,
  required int pinnedMax,
  required int gestureShortcutCount,
  required int dataSourceCount,
  required int codeWidgetCount,
  required bool deviceDataEnabled,
  required AppLanguage language,
  required UpdateState update,
  required DefaultLauncherState defaultLauncher,
  UsersState users = const UsersState(),
  int quickPanelActionCount = 0,
}) {
  return [
    SettingsEntry(
      icon: Icons.image_outlined,
      title: s.wallpaper,
      section: SettingsSection.appearance,
      subtitle: switch (wallpaper?.kind) {
        null => s.noImageSelected,
        WallpaperKind.image => s.imageSelected,
        WallpaperKind.video => s.videoSelected,
      },
      keywords: const [
        'wallpaper', 'hintergrund', 'hintergrundbild', 'bild', 'foto',
        'background', 'image', 'picture', 'video', 'gif', 'mp4', 'film',
        'bewegt', 'animiert', 'animated', 'live',
        'sperrbildschirm', 'lockscreen', 'lock screen', 'sperren', 'lock',
        'bibliothek', 'library', 'mitgeliefert', 'vorinstalliert',
        'vordefiniert', 'built-in', 'builtin', 'preset', 'auswahl',
        'galerie', 'gallery',
      ],
      // Wrapped in a Builder because the catalog is assembled outside any
      // widget's build - the thumbnail still has to reach the design for its
      // corner radius and its placeholder, and this is where a context first
      // exists.
      trailing: wallpaper == null
          ? null
          : Builder(
              builder: (context) => SizedBox(
                width: 40,
                height: 40,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(
                    context.design.radiusSmall,
                  ),
                  // No thumbnail for a video - pulling a frame out of it
                  // costs a decoder run per settings rebuild, for a 40 pixel
                  // square.
                  child: wallpaper.isVideo
                      ? ColoredBox(
                          color: context.design.fillSubtle,
                          child: const Icon(Icons.movie_outlined, size: 22),
                        )
                      : CoverImage(wallpaper.file),
                ),
              ),
            ),
      onTap: (context) => _push(context, const WallpaperSettingsScreen()),
    ),
    if (wallpaper != null)
      SettingsEntry(
        icon: Icons.delete_outline,
        title: s.removeWallpaper,
        section: SettingsSection.appearance,
        keywords: const [
          'wallpaper', 'hintergrund', 'hintergrundbild', 'entfernen',
          'löschen', 'loeschen', 'remove', 'delete', 'background',
        ],
        onTap: (context) => WallpaperController.instance.clear(),
      ),
    SettingsEntry(
      icon: Icons.format_paint_outlined,
      title: s.design,
      section: SettingsSection.appearance,
      subtitle: s.designSubtitle,
      keywords: const [
        'design', 'thema', 'theme', 'farbthema', 'color theme', 'farben',
        'colors', 'colours', 'farbe', 'color', 'akzent', 'accent',
        'hell', 'light', 'dunkel', 'dark', 'dark mode', 'nachtmodus',
        'grau', 'grey', 'gray', 'rosa', 'pink', 'rose', 'grün', 'gruen',
        'green', 'blau', 'blue',
        'rundung', 'runde ecken', 'ecken', 'rounding', 'corners', 'radius',
        'schatten', 'shadow', 'shadows', 'tiefe', 'depth', 'elevation',
        'abstand', 'abstände', 'abstaende', 'spacing', 'padding', 'luft',
        'kartenhöhe', 'kartenhoehe', 'karten', 'card height', 'cards',
        'schriftgröße', 'schriftgroesse', 'textgröße', 'textgroesse',
        'font size', 'text size', 'größer', 'groesser', 'bigger',
        'animation', 'app öffnen', 'app oeffnen', 'öffnen', 'oeffnen',
        'opening apps', 'app animation', 'popup', 'von unten', 'slide',
        'deckkraft', 'transparenz', 'durchsichtig', 'opacity',
        'transparency', 'panel', 'aussehen', 'appearance', 'look',
        'zurücksetzen', 'zuruecksetzen', 'reset', 'standard', 'default',
      ],
      trailing: Builder(
        builder: (context) => CircleAvatar(
          radius: 12,
          backgroundColor: context.design.accent,
        ),
      ),
      onTap: (context) => _push(context, const DesignSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.access_time_outlined,
      title: s.clock,
      section: SettingsSection.appearance,
      subtitle: s.clockSubtitle,
      keywords: const [
        'uhr', 'uhrzeit', 'zeit', 'clock', 'time', 'stil', 'style',
        'digital', 'römisch', 'roemisch', 'roman', 'balken', 'bars',
        'punktraster', 'dot matrix', 'klapptafel', 'split-flap', 'splitflap',
        'orbit', 'vertikal', 'vertical', 'wortuhr', 'word', 'position',
        'ausrichtung', 'alignment', 'abstand', 'farbe', 'color',
      ],
      onTap: (context) => _push(context, const ClockSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.bedtime_outlined,
      title: s.offlineMode,
      section: SettingsSection.appearance,
      subtitle: s.offlineModeSubtitle,
      keywords: const [
        'offline', 'offline-modus', 'offlinemodus', 'offline mode',
        'nachtmodus', 'night', 'nacht', 'laden', 'charging', 'dock',
        'nachttisch', 'bedside', 'quer', 'querformat', 'landscape',
        'schwarz', 'black', 'uhr', 'clock', 'musik', 'music', 'spotify',
        'titel', 'song', 'track',
      ],
      onTap: (context) => _push(context, const OfflineModeSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.list_alt_outlined,
      title: s.appList,
      section: SettingsSection.appearance,
      subtitle: s.appListSubtitle,
      keywords: const [
        'app-liste', 'appliste', 'liste', 'app list', 'schrift', 'schriftart',
        'schriftgröße', 'schriftgroesse', 'textgröße', 'textgroesse', 'font',
        'size', 'größe', 'groesse', 'zeilenabstand', 'abstand', 'spacing',
        'textfarbe', 'farbe', 'color', 'sortierung', 'sortieren', 'sort',
        'alphabetisch', 'alphabetical', 'neueste', 'newest', 'anordnung',
        'layout', 'spalte', 'spalten', 'column', 'columns', 'einspaltig',
        'untereinander', 'scrollen', 'scroll', 'scrollbar', 'linkshänder',
        'linkshaender', 'linkshand', 'rechtshänder', 'rechtshaender', 'hand',
        'bedienhand', 'left-handed', 'left handed', 'right-handed', 'links',
        'rechts', 'left', 'right', 'seite', 'side', 'spiegeln', 'gespiegelt',
        'umgekehrt', 'alphabet', 'buchstaben', 'letters', 'ausblenden',
        'verstecken', 'hide', 'unsichtbar', 'invisible', 'einblenden',
        'wischen', 'swipe', 'unschärfe', 'unschaerfe', 'blur', 'weichzeichnen',
        'suche', 'suchen', 'search', 'hintergrund', 'background',
        'wallpaper', 'hintergrundbild', 'abheben', 'lesbar', 'readable',
        'offen', 'offen lassen', 'keep open', 'loslassen', 'release',
        'tippen', 'tap', 'stehen lassen', 'höhe', 'hoehe', 'height',
        'daumen', 'thumb', 'einhändig', 'einhaendig', 'one-handed',
        'erreichbar', 'reach', 'unten', 'bottom', 'markierung', 'markiert',
        'highlight', 'auswahl', 'verlauf', 'gradient', 'fade', 'rechteck',
        'box', 'transparent', 'durchsichtig',
      ],
      onTap: (context) => _push(context, const AppListSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.palette_outlined,
      title: s.iconTheme,
      section: SettingsSection.appearance,
      subtitle: s.iconThemeSubtitle,
      keywords: const [
        'icon', 'icons', 'symbol', 'design', 'theme', 'farbe', 'color',
        'einfärben', 'einfaerben', 'tint', 'einheitlich', 'paket', 'pakete',
        'pack', 'packs', 'iconpack', 'icon pack', 'icon-paket', 'iconpaket',
        'nova', 'adw', 'apex', 'lawnchair', 'standard', 'original',
        'eigenes', 'bild', 'bilder', 'galerie', 'gallery', 'picture',
      ],
      trailing: iconTheme.style == IconStyle.color
          ? CircleAvatar(radius: 12, backgroundColor: iconTheme.color)
          : null,
      onTap: (context) => _push(context, const IconThemeSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.bolt_outlined,
      title: s.chargingAnimation,
      section: SettingsSection.appearance,
      subtitle: ChargingAnimationController.instance.value.enabled
          ? s.chargingAnimationEnabled
          : s.chargingAnimationOff,
      keywords: const [
        'laden', 'lade', 'ladeanimation', 'charging', 'charge', 'kabel',
        'cable', 'strom', 'power', 'akku', 'battery', 'animation', 'blitz',
        'regenbogen', 'rainbow', 'rand', 'edge',
      ],
      onTap: (context) =>
          _push(context, const ChargingAnimationSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.push_pin_outlined,
      title: s.pinnedApps,
      section: SettingsSection.apps,
      subtitle: s.pinnedAppsSubtitle(pinnedCount, pinnedMax),
      keywords: const [
        'angepinnt', 'anpinnen', 'pin', 'pinned', 'homescreen', 'startseite',
        'favoriten', 'favourites', 'abstand', 'rand', 'margin',
        'benachrichtigung', 'benachrichtigungen', 'notification',
        'notifications', 'badge', 'punkt', 'zahl', 'anzahl', 'ungelesen',
        'unread', 'zähler', 'zaehler', 'whatsapp', 'farbe', 'color',
      ],
      onTap: (context) => _push(context, const PinnedAppsSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.gesture,
      title: s.gestureShortcuts,
      section: SettingsSection.apps,
      subtitle: s.gestureShortcutsSubtitle(gestureShortcutCount),
      keywords: const [
        'shortcut', 'shortcuts', 'geste', 'gesten', 'gesture', 'gestures',
        'zeichnen', 'zeichnung', 'draw', 'drawing', 'form', 'formen',
        'shape', 'shapes', 'symbol', 'zeichen', 'herz', 'heart', 'kreis',
        'circle', 'haus', 'house', 'wischen', 'swipe', 'homescreen',
        'startbildschirm', 'schnellzugriff', 'quick', 'countdown', 'timer',
        'kurzbefehl', 'abkürzung', 'abkuerzung',
      ],
      onTap: (context) =>
          _push(context, const GestureShortcutsSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.touch_app_outlined,
      title: s.quickPanel,
      section: SettingsSection.apps,
      subtitle: s.quickPanelSubtitle(quickPanelActionCount),
      keywords: const [
        'schnellpanel', 'panel', 'quick', 'aktion', 'aktionen', 'action',
        'actions', 'lautstärke', 'lautstaerke', 'volume', 'taste', 'tasten',
        'tastenkombination', 'kombination', 'bedienungshilfe',
        'bedienungshilfen', 'accessibility', 'overlay', 'fenster', 'button',
        'buttons', 'taschenlampe', 'licht', 'flashlight', 'energiesparen',
        'smart home', 'app schließen', 'gemini', 'assistent',
      ],
      onTap: (context) => _push(context, const QuickPanelSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.folder_outlined,
      title: s.folders,
      section: SettingsSection.apps,
      subtitle: s.foldersSubtitle(folderCount),
      keywords: const [
        'ordner', 'folder', 'folders', 'gruppe', 'gruppen', 'group',
        'sammlung', 'farbe', 'color',
      ],
      onTap: (context) => _push(context, const FoldersSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.public,
      title: s.webApps,
      section: SettingsSection.apps,
      subtitle: s.webAppsSubtitle(webAppCount),
      keywords: const [
        'web', 'webapp', 'web-app', 'pwa', 'webseite', 'website', 'seite',
        'link', 'links', 'lesezeichen', 'bookmark', 'url', 'adresse',
        'browser', 'chrome', 'firefox',
      ],
      onTap: (context) => _push(context, const WebAppsSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.vertical_split_outlined,
      title: s.appPairs,
      section: SettingsSection.apps,
      subtitle: s.appPairsSubtitle,
      keywords: const [
        'paar', 'paare', 'pair', 'pairs', 'split', 'splitscreen',
        'geteilt', 'geteilter', 'bildschirm', 'screen', 'nebeneinander',
        'zwei', 'two', 'multitasking', 'mehrfenster',
      ],
      onTap: (context) => _push(context, const AppPairsSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.account_tree_outlined,
      title: s.sequences,
      section: SettingsSection.apps,
      subtitle: s.sequencesSubtitle,
      keywords: const [
        'ablauf', 'abläufe', 'ablaeufe', 'sequence', 'sequences', 'aktion',
        'aktionen', 'action', 'actions', 'automation', 'automatisierung',
        'makro', 'macro', 'routine', 'workflow', 'schritte', 'steps',
        'taschenlampe', 'kamera', 'api', 'webhook', 'shortcut',
      ],
      onTap: (context) =>
          _push(context, const ActionSequencesSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.apps_outlined,
      title: s.customizeApps,
      section: SettingsSection.apps,
      subtitle: s.customizeAppsSubtitle,
      // The secret folder lives at the top of that screen, so searching for
      // it has to land here. Only the way there is findable, never what is in
      // it - see [AppStrings.secretFolder].
      keywords: const [
        'anpassen', 'customize', 'umbenennen', 'rename', 'name', 'namen',
        'icon', 'symbol', 'ändern', 'aendern', 'change', 'deinstallieren',
        'uninstall', 'entfernen', 'geheim', 'verstecken', 'versteckt',
        'secret', 'hide', 'hidden', 'passwort', 'password', 'ordner',
      ],
      onTap: (context) => _push(context, const AppCustomizeScreen()),
    ),
    SettingsEntry(
      icon: Icons.cloud_outlined,
      title: s.dataSources,
      section: SettingsSection.panelData,
      subtitle: s.dataSourcesSubtitle(dataSourceCount),
      keywords: const [
        'datenquelle', 'datenquellen', 'quelle', 'quellen', 'data source',
        'source', 'api', 'json', 'url', 'wetter', 'weather', 'open-meteo',
        'platzhalter', 'placeholder', 'header', 'aktualisieren', 'refresh',
        'intervall', 'widget', 'widgets',
      ],
      onTap: (context) => _push(context, const DataSourcesSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.code,
      title: s.codeWidgets,
      section: SettingsSection.panelData,
      subtitle: s.codeWidgetsSubtitle(codeWidgetCount),
      keywords: const [
        'code', 'html', 'css', 'javascript', 'js', 'skript', 'script',
        'programmieren', 'programming', 'eigenes widget', 'own widget',
        'custom', 'spiel', 'game', 'canvas', 'seite', 'page', 'editor',
        'api', 'launcher.get', 'widget', 'widgets',
      ],
      onTap: (context) => _push(context, const CodeWidgetsSettingsScreen()),
    ),
    // Only once the package has actually been added - before that it lives
    // behind the "+" on the data sources screen, and a row leading to an
    // empty screen would be a dead end.
    if (deviceDataEnabled)
      SettingsEntry(
        icon: Icons.smartphone_outlined,
        title: s.devicePackages,
        section: SettingsSection.panelData,
        subtitle: s.devicePackagesHint,
        keywords: const [
          'gerätedaten', 'geraetedaten', 'gerät', 'geraet', 'device data',
          'akku', 'battery', 'speicher', 'storage', 'verbindung',
          'connection', 'wlan', 'wifi', 'sonnenaufgang', 'sonnenuntergang',
          'sunrise', 'sunset', 'mondphase', 'moon', 'schritte', 'steps',
          'meistgenutzt', 'most used',
        ],
        onTap: (context) => _push(context, const DeviceDataScreen()),
      ),
    SettingsEntry(
      icon: Icons.home_outlined,
      title: s.defaultLauncher,
      section: SettingsSection.app,
      subtitle: defaultLauncher.isDefault
          ? s.defaultLauncherIsDefault
          : (defaultLauncher.otherName == null
                ? s.defaultLauncherNone
                : s.defaultLauncherCurrently(defaultLauncher.otherName!)),
      keywords: const [
        'standard', 'default', 'launcher', 'start-app', 'startapp', 'home',
        'home-taste', 'homescreen', 'startbildschirm', 'home screen',
        'festlegen', 'set', 'einrichten', 'setup', 'deinstallieren',
        'uninstall', 'entfernen', 'remove', 'wechseln', 'switch', 'anderer',
        'other',
      ],
      onTap: (context) => _push(context, const DefaultLauncherScreen()),
    ),
    SettingsEntry(
      icon: Icons.language,
      title: s.languageLabel,
      section: SettingsSection.app,
      subtitle: LocaleController.instance.followsSystem
          ? s.languageSystemSubtitle(
              language == AppLanguage.de ? s.german : s.english,
            )
          : (language == AppLanguage.de ? s.german : s.english),
      keywords: const [
        'sprache', 'language', 'deutsch', 'german', 'englisch', 'english',
        'übersetzung', 'uebersetzung', 'system', 'systemsprache',
      ],
      onTap: (context) => _pickLanguage(context, s),
    ),
    SettingsEntry(
      icon: Icons.people_outline,
      title: s.users,
      section: SettingsSection.app,
      subtitle: s.usersSubtitle(
        userDisplayName(users.active, s),
        users.users.length,
      ),
      keywords: const [
        'benutzer', 'nutzer', 'user', 'users', 'profil', 'profile',
        'profiles', 'konto', 'account', 'person', 'homescreens',
        'home screens', 'startbildschirme', 'wechseln', 'umschalten',
        'switch', 'mehrere', 'multiple', 'zweiter', 'second', 'arbeit',
        'work', 'privat', 'private', 'main', 'einrichtung', 'setup',
      ],
      onTap: (context) => _push(context, const UsersSettingsScreen()),
    ),
    SettingsEntry(
      icon: Icons.save_outlined,
      title: s.backup,
      section: SettingsSection.app,
      subtitle: s.backupSubtitle,
      keywords: const [
        'backup', 'sicherung', 'sichern', 'export', 'exportieren', 'import',
        'importieren', 'wiederherstellen', 'restore', 'datei', 'file',
        'kopie', 'json',
      ],
      onTap: (context) => _push(context, const SettingsBackupScreen()),
    ),
    SettingsEntry(
      icon: Icons.school_outlined,
      title: s.introTitle,
      section: SettingsSection.app,
      subtitle: s.introSubtitle,
      keywords: const [
        'einführung', 'einfuehrung', 'anleitung', 'tutorial', 'einweisung',
        'grundlagen', 'erklärung', 'erklaerung', 'intro', 'hilfe', 'help',
        'anfang', 'start', 'lernen', 'how to',
      ],
      // Back to the home screen first: the walk-through points at things that
      // are only there, and it runs on the home screen itself.
      onTap: (context) {
        Navigator.of(context).popUntil((route) => route.isFirst);
        IntroTutorialController.instance.start();
      },
    ),
    SettingsEntry(
      icon: Icons.feedback_outlined,
      title: s.feedback,
      section: SettingsSection.app,
      subtitle: s.feedbackSubtitle,
      keywords: const [
        'feedback', 'rückmeldung', 'rueckmeldung', 'fehler', 'bug', 'bugs',
        'melden', 'report', 'problem', 'absturz', 'abstürzt', 'abstuerzt',
        'crash', 'kaputt', 'broken', 'funktioniert nicht', 'idee', 'ideen',
        'idea', 'ideas', 'vorschlag', 'vorschläge', 'vorschlaege',
        'suggestion', 'wunsch', 'wünsche', 'wuensche', 'feature', 'request',
        'verbesserung', 'improvement', 'kontakt', 'contact', 'entwickler',
        'developer', 'hilfe', 'help', 'support', 'mail', 'email', 'e-mail',
        'schreiben', 'write',
      ],
      onTap: (context) => _push(context, const FeedbackScreen()),
    ),
    SettingsEntry(
      icon: Icons.system_update_outlined,
      title: s.update,
      section: SettingsSection.app,
      subtitle: update.available
          ? s.updateSubtitleAvailable(update.latest!.version)
          : (update.installedVersion.isEmpty
                ? s.updateSubtitleUnknown
                : s.updateSubtitleInstalled(update.installedVersion)),
      keywords: const [
        'update', 'aktualisierung', 'aktualisieren', 'version', 'neue version',
        'new version', 'github', 'apk', 'release', 'download',
        'herunterladen', 'installieren', 'install', 'upgrade',
      ],
      trailing: update.available ? const UpdateDot() : null,
      onTap: (context) => _push(context, const UpdateScreen()),
    ),
  ];
}

void _push(BuildContext context, Widget screen) {
  Navigator.of(context).push(MaterialPageRoute(builder: (context) => screen));
}

/// Three options aren't worth a screen of their own, so the language is
/// picked straight from the list row. `null` in the map is "follow the
/// phone", which is what a fresh install does.
Future<void> _pickLanguage(BuildContext context, AppStrings s) async {
  final controller = LocaleController.instance;
  final current = controller.followsSystem ? null : controller.value;
  final options = <AppLanguage?, String>{
    null: s.languageSystem,
    AppLanguage.de: s.german,
    AppLanguage.en: s.english,
  };
  // Wrapped so "cancelled" can be told apart from "picked the system
  // entry", which pops a null of its own.
  final choice = await showAppDialog<List<AppLanguage?>>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(s.languageLabel),
      children: [
        for (final entry in options.entries)
          ListTile(
            leading: Icon(
              entry.key == current
                  ? Icons.radio_button_checked
                  : Icons.radio_button_off,
            ),
            title: Text(entry.value),
            onTap: () => Navigator.of(context).pop([entry.key]),
          ),
      ],
    ),
  );
  if (choice == null) return;
  final picked = choice.single;
  if (picked == null) {
    await controller.useSystem();
  } else {
    await controller.update(picked);
  }
}
