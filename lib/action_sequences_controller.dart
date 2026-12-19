import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'action_sequence.dart';
import 'pinned_apps_controller.dart';

/// The user's sequences (see [ActionSequence]): stored here, turned into
/// entries by `LauncherEntriesController`, and handed to the native side by
/// `SequenceRunner` whenever they change.
class ActionSequencesController extends ValueNotifier<List<ActionSequence>> {
  ActionSequencesController._() : super(const []);

  static final ActionSequencesController instance =
      ActionSequencesController._();

  static const _prefsKey = 'action_sequences';

  /// The prefix that keeps a sequence's key from ever colliding with a
  /// package name, the same way web apps, pairs and folders do it.
  static const keyPrefix = 'seq:';

  static String pinKeyFor(String id) => '$keyPrefix$id';

  static String? idFromKey(String key) =>
      key.startsWith(keyPrefix) ? key.substring(keyPrefix.length) : null;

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
    final raw = prefs.getString(_prefsKey);
    if (raw == null) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      value = [for (final entry in decoded) ?ActionSequence.fromJson(entry)];
    } catch (_) {
      // An unreadable list costs the sequences, not the launcher.
    }
  }

  /// Forgets what is in memory and reads again - a user switch replaced
  /// what is stored (see users_controller.dart).
  Future<void> reload() async {
    _loaded = false;
    value = const [];
    await load();
  }

  ActionSequence? byId(String id) {
    for (final sequence in value) {
      if (sequence.id == id) return sequence;
    }
    return null;
  }

  /// Makes a new, empty sequence and hands it back, so the editor can open
  /// on it straight away.
  Future<ActionSequence> create(String name) async {
    final sequence = ActionSequence(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name.trim(),
    );
    await _save([...value, sequence]);
    return sequence;
  }

  Future<void> update(ActionSequence sequence) async {
    await _save([
      for (final existing in value)
        if (existing.id == sequence.id) sequence else existing,
    ]);
  }

  /// Deletes a sequence, unpinning it so it cannot keep occupying a slot on
  /// the home screen invisibly - the same care the web apps and pairs take.
  /// Steps in other sequences that ran it are left in place and report it
  /// as missing, rather than vanishing from a list somebody built by hand.
  Future<void> remove(String id) async {
    await PinnedAppsController.instance.remove(pinKeyFor(id));
    await _save([
      for (final sequence in value)
        if (sequence.id != id) sequence,
    ]);
  }

  Future<void> replaceAll(List<ActionSequence> sequences) async {
    _loaded = true;
    await _save(sequences);
  }

  Future<void> _save(List<ActionSequence> sequences) async {
    value = sequences;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsKey,
      jsonEncode([for (final sequence in sequences) sequence.toJson()]),
    );
  }
}
