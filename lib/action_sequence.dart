import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show IconData, Icons;

/// One thing a step of a sequence does.
///
/// The names are stored, and the compiled form of most of them is carried
/// out natively by SequenceRunner.kt, so they must not be renamed. Adding one
/// means: a case in every switch below (the compiler insists), a case in
/// `SequenceRunner.compile`, and - if it runs natively - a case in
/// SequenceRunner.kt.
enum StepKind {
  // Apps
  openEntry,
  closeApp,

  // Phone
  flashlight,
  camera,
  timer,
  media,
  vibrate,
  message,

  // System
  back,
  home,
  recents,
  notifications,
  quickSettings,
  lockScreen,
  screenshot,
  powerDialog,
  batterySaver,

  // Web
  http,
  openUrl,

  // Flow
  wait,
  ifJson,
  whileJson,
  runSequence,

  // Launcher
  openPanel,
}

/// How the step picker groups the kinds - and nothing else. A category has
/// no meaning when a sequence runs.
enum StepCategory { apps, phone, system, web, flow, launcher }

extension StepKindInfo on StepKind {
  StepCategory get category => switch (this) {
    StepKind.openEntry || StepKind.closeApp => StepCategory.apps,
    StepKind.flashlight ||
    StepKind.camera ||
    StepKind.timer ||
    StepKind.media ||
    StepKind.vibrate ||
    StepKind.message => StepCategory.phone,
    StepKind.back ||
    StepKind.home ||
    StepKind.recents ||
    StepKind.notifications ||
    StepKind.quickSettings ||
    StepKind.lockScreen ||
    StepKind.screenshot ||
    StepKind.powerDialog ||
    StepKind.batterySaver => StepCategory.system,
    StepKind.http || StepKind.openUrl => StepCategory.web,
    StepKind.ifJson ||
    StepKind.whileJson ||
    StepKind.wait ||
    StepKind.runSequence => StepCategory.flow,
    StepKind.openPanel => StepCategory.launcher,
  };

  IconData get icon => switch (this) {
    StepKind.openEntry => Icons.apps_outlined,
    StepKind.closeApp => Icons.close,
    StepKind.flashlight => Icons.flashlight_on_outlined,
    StepKind.camera => Icons.photo_camera_outlined,
    StepKind.timer => Icons.timer_outlined,
    StepKind.media => Icons.play_circle_outline,
    StepKind.vibrate => Icons.vibration,
    StepKind.message => Icons.chat_bubble_outline,
    StepKind.back => Icons.arrow_back,
    StepKind.home => Icons.home_outlined,
    StepKind.recents => Icons.filter_none,
    StepKind.notifications => Icons.notifications_outlined,
    StepKind.quickSettings => Icons.tune,
    StepKind.lockScreen => Icons.lock_outline,
    StepKind.screenshot => Icons.screenshot_outlined,
    StepKind.powerDialog => Icons.power_settings_new,
    StepKind.batterySaver => Icons.battery_saver_outlined,
    StepKind.http => Icons.bolt_outlined,
    StepKind.openUrl => Icons.link,
    StepKind.ifJson => Icons.call_split,
    StepKind.whileJson => Icons.loop,
    StepKind.wait => Icons.hourglass_empty,
    StepKind.runSequence => Icons.account_tree_outlined,
    StepKind.openPanel => Icons.expand_more,
  };

  /// Whether the step can only be done through the accessibility service
  /// the quick panel already uses - Android lets nothing else press back or
  /// home for the user, or end the app in front.
  bool get needsAccessibility => switch (this) {
    StepKind.closeApp ||
    StepKind.back ||
    StepKind.home ||
    StepKind.recents ||
    StepKind.notifications ||
    StepKind.quickSettings ||
    StepKind.lockScreen ||
    StepKind.screenshot ||
    StepKind.powerDialog => true,
    _ => false,
  };

  /// Whether picking the kind is the whole step, or something has to be
  /// filled in first.
  bool get needsSetup => switch (this) {
    StepKind.openEntry ||
    StepKind.flashlight ||
    StepKind.camera ||
    StepKind.timer ||
    StepKind.media ||
    StepKind.message ||
    StepKind.http ||
    StepKind.openUrl ||
    StepKind.ifJson ||
    StepKind.whileJson ||
    StepKind.wait ||
    StepKind.runSequence => true,
    _ => false,
  };
}

/// The options behind [SequenceStep.option], per kind. Plain strings in the
/// stored form, so the native side reads them without a second enum.
abstract final class StepOptions {
  static const torchToggle = 'toggle';
  static const torchOn = 'on';
  static const torchOff = 'off';
  static const torch = [torchToggle, torchOn, torchOff];

  static const cameraPhoto = 'photo';
  static const cameraVideo = 'video';
  static const camera = [cameraPhoto, cameraVideo];

  static const mediaPlayPause = 'playPause';
  static const mediaNext = 'next';
  static const mediaPrevious = 'previous';
  static const media = [mediaPlayPause, mediaNext, mediaPrevious];

  static const methods = ['GET', 'POST', 'PUT', 'DELETE'];
}

/// One step: a kind and whatever that kind needs.
///
/// Kept as a kind plus a handful of plain fields rather than a class per
/// kind, the same way `GestureAction` is: storing, restoring and describing
/// stay one switch each.
@immutable
class SequenceStep {
  const SequenceStep({
    required this.kind,
    this.target = '',
    this.option = '',
    this.amount = 0,
    this.body = '',
    this.headers = const {},
    this.comparison = '=',
    this.enabled = true,
  });

  final StepKind kind;

  /// [StepKind.openEntry]: a launcher key. [StepKind.closeApp]: a package,
  /// or empty for "whatever is in front". [StepKind.http] and
  /// [StepKind.openUrl]: the address. [StepKind.message]: the text.
  /// [StepKind.runSequence]: the other sequence's id.
  final String target;

  /// Conditions use target for the sequence ID, option for the JSON path,
  /// body for the expected scalar and amount for the iteration limit.
  /// The torch, camera and media modes, or the HTTP method.
  final String option;

  /// [StepKind.wait]: milliseconds. [StepKind.timer]: seconds.
  final int amount;

  final String body;
  final Map<String, String> headers;

  /// Off keeps the step in its place but skips it - for trying a sequence
  /// without one step, without losing how it was set up.
  static const comparisons = ['=', '≠', '<', '≤', '>', '≥'];
  final String comparison;
  final bool enabled;

  /// Whether it is filled in enough to do anything.
  bool get isComplete => switch (kind) {
    StepKind.ifJson || StepKind.whileJson =>
      target.isNotEmpty &&
          option.trim().isNotEmpty &&
          body.trim().isNotEmpty &&
          (kind == StepKind.ifJson || (amount > 0 && amount <= 1000)),
    StepKind.openEntry ||
    StepKind.message ||
    StepKind.runSequence => target.trim().isNotEmpty,
    StepKind.http || StepKind.openUrl => target.trim().isNotEmpty,
    StepKind.wait || StepKind.timer => amount > 0,
    _ => true,
  };

  /// The starting point a freshly picked kind gets, so a step is usable the
  /// moment it is added wherever a sensible default exists.
  factory SequenceStep.initial(StepKind kind) => switch (kind) {
    StepKind.flashlight => SequenceStep(
      kind: kind,
      option: StepOptions.torchToggle,
    ),
    StepKind.camera => SequenceStep(
      kind: kind,
      option: StepOptions.cameraPhoto,
    ),
    StepKind.media => SequenceStep(
      kind: kind,
      option: StepOptions.mediaPlayPause,
    ),
    StepKind.whileJson => SequenceStep(kind: kind, amount: 60),
    StepKind.timer => SequenceStep(kind: kind, amount: 300),
    StepKind.wait => SequenceStep(kind: kind, amount: 1000),
    StepKind.http => SequenceStep(
      kind: kind,
      option: 'GET',
      target: 'https://',
    ),
    StepKind.openUrl => SequenceStep(kind: kind, target: 'https://'),
    _ => SequenceStep(kind: kind),
  };

  SequenceStep copyWith({
    String? target,
    String? option,
    int? amount,
    String? body,
    Map<String, String>? headers,
    String? comparison,
    bool? enabled,
  }) => SequenceStep(
    kind: kind,
    target: target ?? this.target,
    option: option ?? this.option,
    amount: amount ?? this.amount,
    body: body ?? this.body,
    headers: headers ?? this.headers,
    comparison: comparison ?? this.comparison,
    enabled: enabled ?? this.enabled,
  );

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    if (target.isNotEmpty) 'target': target,
    if (option.isNotEmpty) 'option': option,
    if (amount != 0) 'amount': amount,
    if (body.isNotEmpty) 'body': body,
    if (headers.isNotEmpty) 'headers': headers,
    if (comparison != '=') 'comparison': comparison,
    if (!enabled) 'enabled': false,
  };

  static SequenceStep? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = json['kind'];
    for (final kind in StepKind.values) {
      if (kind.name != name) continue;
      final rawHeaders = json['headers'];
      return SequenceStep(
        kind: kind,
        target: json['target'] as String? ?? '',
        option: json['option'] as String? ?? '',
        amount: (json['amount'] as num?)?.round() ?? 0,
        body: json['body'] as String? ?? '',
        headers: {
          if (rawHeaders is Map)
            for (final entry in rawHeaders.entries)
              if (entry.key is String && entry.value is String)
                entry.key as String: entry.value as String,
        },
        comparison: json['comparison'] as String? ?? '=',
        enabled: json['enabled'] as bool? ?? true,
      );
    }
    // A kind from a newer version: dropped rather than guessed at.
    return null;
  }
}

/// The glyphs a sequence can be drawn with when no picture was picked.
/// Named, so what is stored is a word and not a code point that means
/// something else in the next Material font.
const Map<String, IconData> sequenceIcons = {
  'bolt': Icons.bolt,
  'play': Icons.play_arrow_rounded,
  'auto': Icons.auto_awesome,
  'home': Icons.home_outlined,
  'bed': Icons.bedtime_outlined,
  'sun': Icons.wb_sunny_outlined,
  'car': Icons.directions_car_outlined,
  'work': Icons.work_outline,
  'music': Icons.music_note_outlined,
  'light': Icons.lightbulb_outline,
  'camera': Icons.photo_camera_outlined,
  'phone': Icons.phone_outlined,
  'sport': Icons.directions_run,
  'game': Icons.sports_esports_outlined,
  'heart': Icons.favorite_border,
  'star': Icons.star_border,
};

/// A user-built list of steps that run one after the other.
@immutable
class ActionSequence {
  const ActionSequence({
    required this.id,
    required this.name,
    this.icon = 'bolt',
    this.steps = const [],
    this.stopOnError = true,
  });

  /// `DateTime.microsecondsSinceEpoch` as a string, like every other thing
  /// the user makes here - which is also what sorts it under "newest first".
  final String id;
  final String name;

  /// A key of [sequenceIcons].
  final String icon;
  final List<SequenceStep> steps;

  /// What a failed step does to the rest: stop there, or carry on. Stopping
  /// is the default because a later step usually builds on an earlier one -
  /// "open the app, wait, press back" pressing back in the wrong app is
  /// worse than doing nothing.
  final bool stopOnError;

  IconData get iconData => sequenceIcons[icon] ?? Icons.bolt;

  ActionSequence copyWith({
    String? name,
    String? icon,
    List<SequenceStep>? steps,
    bool? stopOnError,
  }) => ActionSequence(
    id: id,
    name: name ?? this.name,
    icon: icon ?? this.icon,
    steps: steps ?? this.steps,
    stopOnError: stopOnError ?? this.stopOnError,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'icon': icon,
    'stopOnError': stopOnError,
    'steps': [for (final step in steps) step.toJson()],
  };

  static ActionSequence? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    if (id is! String || id.isEmpty || name is! String) return null;
    final rawSteps = json['steps'];
    return ActionSequence(
      id: id,
      name: name,
      icon: json['icon'] as String? ?? 'bolt',
      stopOnError: json['stopOnError'] as bool? ?? true,
      steps: [
        if (rawSteps is List)
          for (final step in rawSteps) ?SequenceStep.fromJson(step),
      ],
    );
  }
}
