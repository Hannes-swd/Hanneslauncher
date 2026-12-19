import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show Color, IconData, Icons;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_strings.dart';
import 'design_controller.dart';
import 'design_tokens.dart';

/// What one button in the quick panel does.
///
/// Every kind here is carried out natively, in QuickPanelService.kt - the
/// panel shows on top of other apps, where Flutter isn't running - so the
/// names are the contract with that file and must not be renamed.
enum QuickActionKind {
  app,
  closeApp,
  back,
  home,
  recents,
  notifications,
  quickSettings,
  flashlight,
  batterySaver,
  playPause,
  lockScreen,
  screenshot,
  powerDialog,
  openUrl,
  httpRequest,

  /// One of the user's sequences, by id. Run natively too - see
  /// SequenceRunner.kt.
  sequence,
}

extension QuickActionKindInfo on QuickActionKind {
  /// Whether the kind needs a target: a package or an address.
  bool get needsTarget => switch (this) {
    QuickActionKind.app ||
    QuickActionKind.openUrl ||
    QuickActionKind.httpRequest ||
    QuickActionKind.sequence => true,
    _ => false,
  };

  IconData get icon => switch (this) {
    QuickActionKind.app => Icons.apps_outlined,
    QuickActionKind.closeApp => Icons.close,
    QuickActionKind.back => Icons.arrow_back,
    QuickActionKind.home => Icons.home_outlined,
    QuickActionKind.recents => Icons.filter_none,
    QuickActionKind.notifications => Icons.notifications_outlined,
    QuickActionKind.quickSettings => Icons.tune,
    QuickActionKind.flashlight => Icons.flashlight_on_outlined,
    QuickActionKind.batterySaver => Icons.battery_saver_outlined,
    QuickActionKind.playPause => Icons.play_circle_outline,
    QuickActionKind.lockScreen => Icons.lock_outline,
    QuickActionKind.screenshot => Icons.screenshot_outlined,
    QuickActionKind.powerDialog => Icons.power_settings_new,
    QuickActionKind.openUrl => Icons.link,
    QuickActionKind.httpRequest => Icons.bolt_outlined,
    QuickActionKind.sequence => Icons.account_tree_outlined,
  };

  String label(AppStrings s) => s.quickActionKindLabel(this);
}

class QuickAction {
  const QuickAction({
    required this.label,
    required this.kind,
    this.target = '',
  });

  /// What the button is called under its icon.
  final String label;
  final QuickActionKind kind;

  /// Package name for [QuickActionKind.app], address for the two URL kinds.
  final String target;

  bool get isComplete => !kind.needsTarget || target.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
    'label': label,
    'kind': kind.name,
    if (target.isNotEmpty) 'target': target,
  };

  static QuickAction? fromJson(Object? json) {
    if (json is! Map) return null;
    final label = json['label'];
    final name = json['kind'];
    if (label is! String) return null;
    for (final kind in QuickActionKind.values) {
      if (kind.name == name) {
        return QuickAction(
          label: label,
          kind: kind,
          target: json['target'] as String? ?? '',
        );
      }
    }
    return null;
  }
}

class QuickPanelConfig {
  const QuickPanelConfig({this.title = '', this.actions = const []});

  /// The small heading above the buttons. Empty shows "Schnellaktionen".
  final String title;
  final List<QuickAction> actions;

  QuickPanelConfig copyWith({String? title, List<QuickAction>? actions}) =>
      QuickPanelConfig(
        title: title ?? this.title,
        actions: actions ?? this.actions,
      );

  Map<String, dynamic> toJson() => {
    'title': title,
    'actions': [for (final action in actions) action.toJson()],
  };

  static QuickPanelConfig fromJson(Object? json) {
    if (json is! Map) return const QuickPanelConfig();
    final raw = json['actions'];
    return QuickPanelConfig(
      title: json['title'] as String? ?? '',
      actions: [
        if (raw is List)
          for (final entry in raw)
            ?QuickAction.fromJson(entry),
      ].take(QuickPanelController.maxActions).toList(),
    );
  }
}

/// The quick panel's buttons: stored here for the backup, and handed to the
/// native side on every change, which keeps its own copy because it has to
/// work while the launcher isn't running.
class QuickPanelController extends ValueNotifier<QuickPanelConfig> {
  QuickPanelController._() : super(const QuickPanelConfig());

  static final QuickPanelController instance = QuickPanelController._();

  static const _key = 'quick_panel';
  static const _channel = MethodChannel('hanneslauncher/quick_panel');

  /// More than this and the buttons stop fitting next to each other on a
  /// phone in portrait.
  static const int maxActions = 5;

  bool _loaded = false;

  Future<void> load() {
    // A caller that comes in while the first read is still running waits
    // for that read instead of going on with the values not loaded yet.
    if (_loaded) return _loadDone ?? Future.value();
    _loaded = true;
    return _loadDone = _readStored();
  }

  Future<void>? _loadDone;

  Future<void> _readStored() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw != null) {
      try {
        value = QuickPanelConfig.fromJson(jsonDecode(raw));
      } catch (_) {
        // A damaged entry leaves the panel empty, not the launcher broken.
      }
    }
    // A new design colour has to reach the panel too.
    DesignController.instance.addListener(_push);
    // Every start, not only on change: a restored backup or a reinstall
    // has to reach the service too.
    await _push();
  }

  Future<void> update(QuickPanelConfig config) async {
    value = config;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(config.toJson()));
    await _push();
  }

  Future<void> _push() async {
    // The panel is drawn natively, so it gets the launcher's look handed
    // over with the buttons: the design's colours, and each button's
    // Material icon as a code point into the MaterialIcons font Flutter
    // already ships in the APK - the same glyph the settings list shows.
    final design = DesignTokens(DesignController.instance.value);
    final surface = design.surface.withValues(alpha: 1);
    final json = value.toJson();
    json['actions'] = [
      for (final action in value.actions)
        {...action.toJson(), 'icon': action.kind.icon.codePoint},
    ];
    json['theme'] = {
      'card': surface.toARGB32(),
      'text': design.textPrimary.toARGB32(),
      'accent': design.accent.toARGB32(),
      'bubble': Color.alphaBlend(
        design.accent.withValues(alpha: 0.16),
        surface,
      ).toARGB32(),
    };
    try {
      await _channel.invokeMethod('setConfig', {'json': jsonEncode(json)});
    } on MissingPluginException {
      // Tests and anything that isn't Android.
    } on PlatformException {
      // Nothing to do - the panel keeps its previous buttons.
    }
  }

  static Future<bool> isServiceEnabled() async {
    try {
      return await _channel.invokeMethod<bool>('isEnabled') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> canWriteSecureSettings() async {
    try {
      return await _channel.invokeMethod<bool>('canWriteSecureSettings') ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> openAccessibilitySettings() async {
    try {
      await _channel.invokeMethod('openAccessibilitySettings');
    } catch (_) {}
  }

  /// Opens the panel right now, to try it out. False while the service is
  /// switched off.
  static Future<bool> showNow() async {
    try {
      return await _channel.invokeMethod<bool>('showNow') ?? false;
    } catch (_) {
      return false;
    }
  }
}
