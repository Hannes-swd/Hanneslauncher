import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'action_sequence.dart';
import 'action_sequences_controller.dart';
import 'app_strings.dart';
import 'data_sources_controller.dart';
import 'launcher_entries_controller.dart';
import 'locale_controller.dart';

/// What the launcher itself has to do for a step that is not "start
/// something" but "show something of mine": a folder, one of the built-in
/// screens, the panel. Set once by the launcher's root, which is the only
/// place that can reach all three.
class SequenceHost {
  const SequenceHost({required this.openPanel, required this.openEntry});

  final VoidCallback openPanel;

  /// A folder or a built-in, by its launcher key.
  final Future<void> Function(String key) openEntry;
}

/// Where one step of a run stands.
enum StepRunState { waiting, running, done, failed, skipped }

/// One run of a sequence, for whoever wants to watch it - the editor's
/// "try it" button draws its ticks from this.
class SequenceRun extends ChangeNotifier {
  SequenceRun._(this.runId, this.sequence)
    : states = [
        for (final step in sequence.steps)
          step.enabled ? StepRunState.waiting : StepRunState.skipped,
      ];

  final String runId;
  final ActionSequence sequence;

  /// One per step of [sequence], in its order.
  final List<StepRunState> states;

  /// Why a step failed, by its index.
  final Map<int, String> messages = {};

  /// Null while it runs.
  bool? ok;

  bool get finished => ok != null;

  void _set(int index, StepRunState state, [String? message]) {
    if (index < 0 || index >= states.length) return;
    // A step that ran another sequence covers several native steps; once
    // one of them failed, the later ones don't make it look fine again.
    if (states[index] == StepRunState.failed) return;
    states[index] = state;
    if (message != null && message.isNotEmpty) messages[index] = message;
    notifyListeners();
  }

  void _finish(bool success) {
    if (finished) return;
    ok = success;
    for (var i = 0; i < states.length; i++) {
      if (states[i] == StepRunState.running) states[i] = StepRunState.done;
    }
    notifyListeners();
  }
}

/// Turns sequences into the plain steps SequenceRunner.kt carries out, and
/// starts them.
///
/// The steps themselves run natively, not here. A sequence usually opens an
/// app early on, and everything after that happens with the launcher in the
/// background - where Android is free to pause it. The quick panel, which
/// starts sequences too, runs where Flutter may not be running at all. So
/// Dart decides *what* happens (which package a key is today, what a
/// placeholder says right now) and Kotlin does it.
class SequenceRunner {
  SequenceRunner._();

  static final SequenceRunner instance = SequenceRunner._();

  static const _channel = MethodChannel('hanneslauncher/sequences');

  /// How deep sequences may run each other. Deep enough for any real use,
  /// and the end of the line for one that runs itself in a loop.
  static const maxDepth = 8;

  final Map<String, SequenceRun> _runs = {};
  SequenceHost? _host;
  bool _started = false;
  Timer? _syncTimer;

  /// Connects to the native side and starts keeping its copy current.
  /// Called once by the launcher's root with what it can open.
  Future<void> start(SequenceHost host) async {
    _host = host;
    if (_started) return;
    _started = true;
    _channel.setMethodCallHandler(_onNativeCall);
    ActionSequencesController.instance.addListener(_scheduleSync);
    // The compiled form names packages and addresses, so a web app whose
    // address changed has to reach the quick panel too.
    LauncherEntriesController.instance.addListener(_scheduleSync);
    await ActionSequencesController.instance.load();
    _scheduleSync();
    // A step that needed the launcher while it was not running is waiting
    // on the native side.
    try {
      final pending = await _channel.invokeMethod<String>(
        'takePendingLauncherStep',
      );
      if (pending != null) await _openLauncherStep(pending);
    } on MissingPluginException {
      // Tests and anything that isn't Android.
    } on PlatformException {
      // Nothing waiting that can be reached.
    }
  }

  Future<dynamic> _onNativeCall(MethodCall call) async {
    final args = call.arguments;
    switch (call.method) {
      case 'progress':
        if (args is! Map) return null;
        final run = _runs[args['runId']];
        final index = (args['index'] as num?)?.toInt() ?? -1;
        final state = switch (args['state']) {
          'running' => StepRunState.running,
          'failed' => StepRunState.failed,
          _ => StepRunState.done,
        };
        run?._set(index, state, args['message'] as String?);
        return null;
      case 'finished':
        if (args is! Map) return null;
        final run = _runs.remove(args['runId']);
        run?._finish(args['ok'] == true);
        return null;
      case 'launcherStep':
        if (args is String) await _openLauncherStep(args);
        return null;
      case 'runRequested':
        // The quick panel asking while the launcher is alive: compiled fresh
        // here, so placeholders say what they say right now.
        if (args is! String) return false;
        return await startById(args) != null;
    }
    return null;
  }

  Future<void> _openLauncherStep(String key) async {
    final host = _host;
    if (host == null) return;
    if (key == launcherPanelKey) {
      host.openPanel();
    } else {
      await host.openEntry(key);
    }
  }

  /// Starts the sequence with [id]. Null when there is no such sequence.
  Future<SequenceRun?> startById(String id) async {
    await ActionSequencesController.instance.load();
    final sequence = ActionSequencesController.instance.byId(id);
    if (sequence == null) return null;
    return run(sequence);
  }

  /// Starts [sequence] and hands back the run, which reports each step as
  /// the native side gets to it.
  Future<SequenceRun> run(ActionSequence sequence) async {
    final runId = DateTime.now().microsecondsSinceEpoch.toString();
    final run = SequenceRun._(runId, sequence);
    _runs[runId] = run;
    final steps = compile(sequence);
    try {
      await _channel.invokeMethod('run', {
        'runId': runId,
        'name': sequence.name,
        'stopOnError': sequence.stopOnError,
        'steps': jsonEncode(steps),
      });
    } on MissingPluginException {
      _runs.remove(runId);
      run._finish(false);
    } on PlatformException {
      _runs.remove(runId);
      run._finish(false);
    }
    return run;
  }

  /// Stops a run between two steps.
  Future<void> cancel(SequenceRun run) async {
    try {
      await _channel.invokeMethod('cancel', {'runId': run.runId});
    } catch (_) {}
  }

  void _scheduleSync() {
    _syncTimer?.cancel();
    _syncTimer = Timer(const Duration(milliseconds: 400), _sync);
  }

  /// Hands every sequence, compiled, to the native side - for the quick
  /// panel, which may have to run one while the launcher is not running.
  Future<void> _sync() async {
    final all = {
      for (final sequence in ActionSequencesController.instance.value)
        sequence.id: {
          'name': sequence.name,
          'stopOnError': sequence.stopOnError,
          'steps': compile(sequence),
        },
    };
    try {
      await _channel.invokeMethod('sync', {'json': jsonEncode(all)});
    } on MissingPluginException {
      // Tests and anything that isn't Android.
    } on PlatformException {
      // The native side keeps what it had.
    }
  }

  /// [sequence] as the flat list of native steps it amounts to right now.
  ///
  /// Every native step carries `index`, the position of the step in
  /// [sequence] it came from, so progress can be drawn against the list the
  /// user built - a step that runs another sequence turns into several
  /// native steps under the one index.
  @visibleForTesting
  List<Map<String, dynamic>> compile(ActionSequence sequence) {
    final out = <Map<String, dynamic>>[];
    for (var i = 0; i < sequence.steps.length; i++) {
      final step = sequence.steps[i];
      if (!step.enabled) continue;
      for (final native in _compileStep(step, {sequence.id}, 0)) {
        out.add({...native, 'index': i});
      }
    }
    return out;
  }

  List<Map<String, dynamic>> _compileStep(
    SequenceStep step,
    Set<String> visiting,
    int depth,
  ) {
    final s = AppStrings(LocaleController.instance.value);
    final resolve = DataSourcesController.instance.resolve;
    Map<String, dynamic> fail(String message) => {
      'op': 'fail',
      'message': message,
    };
    if (!step.isComplete) return [fail(s.sequenceStepIncomplete)];

    switch (step.kind) {
      case StepKind.openEntry:
        return _compileEntry(step.target, visiting, depth, s);
      case StepKind.ifJson:
      case StepKind.whileJson:
        return [
          {
            'op': step.kind.name,
            'path': step.option,
            'comparison': step.comparison,
            'expected': step.body,
            'limit': step.amount,
            'steps': _compileSequence(step.target, visiting, depth, s),
          },
        ];
      case StepKind.runSequence:
        return _compileSequence(step.target, visiting, depth, s);
      case StepKind.closeApp:
        return [
          {'op': 'closeApp', 'pkg': step.target},
        ];
      case StepKind.flashlight:
        return [
          {'op': 'torch', 'mode': step.option},
        ];
      case StepKind.camera:
        return [
          {'op': 'camera', 'mode': step.option},
        ];
      case StepKind.timer:
        return [
          {'op': 'timer', 'seconds': step.amount},
        ];
      case StepKind.media:
        return [
          {'op': 'media', 'command': step.option},
        ];
      case StepKind.vibrate:
        return [
          {'op': 'vibrate'},
        ];
      case StepKind.message:
        return [
          {'op': 'toast', 'text': resolve(step.target)},
        ];
      case StepKind.back:
      case StepKind.home:
      case StepKind.recents:
      case StepKind.notifications:
      case StepKind.quickSettings:
      case StepKind.lockScreen:
      case StepKind.screenshot:
      case StepKind.powerDialog:
        return [
          {'op': 'global', 'action': step.kind.name},
        ];
      case StepKind.batterySaver:
        return [
          {'op': 'batterySaver'},
        ];
      case StepKind.http:
        final method = step.option.isEmpty ? 'GET' : step.option;
        return [
          {
            'op': 'http',
            'method': method,
            'url': resolve(step.target).trim(),
            'headers': {
              for (final entry in step.headers.entries)
                entry.key: resolve(entry.value),
            },
            if (method != 'GET' && step.body.isNotEmpty)
              'body': resolve(step.body),
          },
        ];
      case StepKind.openUrl:
        return [
          {'op': 'url', 'url': resolve(step.target).trim()},
        ];
      case StepKind.wait:
        return [
          {'op': 'wait', 'ms': step.amount},
        ];
      case StepKind.openPanel:
        return [
          {'op': 'launcher', 'key': launcherPanelKey},
        ];
    }
  }

  List<Map<String, dynamic>> _compileEntry(
    String key,
    Set<String> visiting,
    int depth,
    AppStrings s,
  ) {
    final sequenceId = ActionSequencesController.idFromKey(key);
    if (sequenceId != null) {
      return _compileSequence(sequenceId, visiting, depth, s);
    }
    final entry = LauncherEntriesController.instance.byKey(key);
    if (entry == null) {
      return [
        {'op': 'fail', 'message': s.gestureActionGone},
      ];
    }
    if (entry.app != null) {
      return [
        {'op': 'app', 'pkg': entry.app!.packageName},
      ];
    }
    if (entry.webApp != null) {
      return [
        {
          'op': 'url',
          'url': entry.webApp!.url,
          if (entry.webApp!.browserPackage != null)
            'browser': entry.webApp!.browserPackage,
        },
      ];
    }
    if (entry.shortcut != null) {
      return [
        {
          'op': 'shortcut',
          'pkg': entry.shortcut!.package,
          'id': entry.shortcut!.shortcutId,
        },
      ];
    }
    if (entry.pair != null) {
      return [
        {
          'op': 'pair',
          'first': entry.pair!.first,
          'second': entry.pair!.second,
        },
      ];
    }
    // A folder or a built-in: something only the launcher can show.
    return [
      {'op': 'launcher', 'key': key},
    ];
  }

  List<Map<String, dynamic>> _compileSequence(
    String id,
    Set<String> visiting,
    int depth,
    AppStrings s,
  ) {
    final sequence = ActionSequencesController.instance.byId(id);
    if (sequence == null) {
      return [
        {'op': 'fail', 'message': s.sequenceMissing},
      ];
    }
    if (visiting.contains(id) || depth >= maxDepth) {
      return [
        {'op': 'fail', 'message': s.sequenceLoop},
      ];
    }
    final inner = {...visiting, id};
    return [
      for (final step in sequence.steps)
        if (step.enabled) ..._compileStep(step, inner, depth + 1),
    ];
  }
}

/// The key a step uses for "pull the panel down", next to the folder and
/// built-in keys a launcher step otherwise carries.
const String launcherPanelKey = 'launcher:panel';
