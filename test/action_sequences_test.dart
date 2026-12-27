import 'package:flutter_test/flutter_test.dart';
import 'package:hanneslauncher/action_sequence.dart';
import 'package:hanneslauncher/action_sequences_controller.dart';
import 'package:hanneslauncher/launcher_entries_controller.dart';
import 'package:hanneslauncher/sequence_runner.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ActionSequencesController.instance.replaceAll(const []);
  });

  test(
    'JSON conditions preserve their operator, limit and nested steps',
    () async {
      await ActionSequencesController.instance.replaceAll(const [
        ActionSequence(
          id: 'poll',
          name: 'Poll',
          steps: [
            SequenceStep(kind: StepKind.wait, amount: 5000),
            SequenceStep(kind: StepKind.http, target: 'http://server/status'),
          ],
        ),
      ]);
      const flow = ActionSequence(
        id: 'main',
        name: 'Main',
        steps: [
          SequenceStep(
            kind: StepKind.whileJson,
            target: 'poll',
            option: 'current.temperature',
            comparison: '<',
            body: '5',
            amount: 60,
          ),
        ],
      );
      final restored = ActionSequence.fromJson(flow.toJson())!;
      final step = SequenceRunner.instance.compile(restored).single;
      expect(step['op'], 'whileJson');
      expect(step['comparison'], '<');
      expect(step['path'], 'current.temperature');
      expect(step['limit'], 60);
      expect((step['steps'] as List).map((s) => s['op']), ['wait', 'http']);
    },
  );

  test('a sequence survives a round trip through JSON', () {
    const sequence = ActionSequence(
      id: '1',
      name: 'Morgens',
      icon: 'sun',
      stopOnError: false,
      steps: [
        SequenceStep(kind: StepKind.flashlight, option: 'on'),
        SequenceStep(kind: StepKind.wait, amount: 1500),
        SequenceStep(
          kind: StepKind.http,
          option: 'POST',
          target: 'http://licht.local/on',
          body: '{"on":true}',
          headers: {'X-Key': 'abc'},
        ),
        SequenceStep(kind: StepKind.back, enabled: false),
      ],
    );
    final back = ActionSequence.fromJson(sequence.toJson())!;
    expect(back.name, 'Morgens');
    expect(back.icon, 'sun');
    expect(back.stopOnError, isFalse);
    expect(back.steps, hasLength(4));
    expect(back.steps[0].option, 'on');
    expect(back.steps[1].amount, 1500);
    expect(back.steps[2].headers, {'X-Key': 'abc'});
    expect(back.steps[2].body, '{"on":true}');
    expect(back.steps[3].enabled, isFalse);
  });

  test('a step of an unknown kind is dropped, not guessed at', () {
    final sequence = ActionSequence.fromJson({
      'id': '1',
      'name': 'x',
      'steps': [
        {'kind': 'teleport'},
        {'kind': 'vibrate'},
      ],
    })!;
    expect(sequence.steps.single.kind, StepKind.vibrate);
  });

  test('every kind has a sensible first form', () {
    for (final kind in StepKind.values) {
      final step = SequenceStep.initial(kind);
      expect(step.kind, kind);
      // Kinds with nothing to ask are complete from the start.
      if (!kind.needsSetup) expect(step.isComplete, isTrue, reason: kind.name);
    }
  });

  test('sequences are entries under their own key', () async {
    final sequence = await ActionSequencesController.instance.create('Kino');
    final key = ActionSequencesController.pinKeyFor(sequence.id);
    expect(ActionSequencesController.idFromKey(key), sequence.id);
    expect(ActionSequencesController.idFromKey('com.example.app'), isNull);
    LauncherEntriesController.instance.debugSetInstalledApps(const []);
    final entry = LauncherEntriesController.instance.byKey(key);
    expect(entry?.isSequence, isTrue);
    expect(entry?.name, 'Kino');
  });

  group('compile', () {
    final runner = SequenceRunner.instance;

    test('switched-off steps are left out, the rest keep their index', () {
      const sequence = ActionSequence(
        id: 'a',
        name: 'a',
        steps: [
          SequenceStep(kind: StepKind.vibrate, enabled: false),
          SequenceStep(kind: StepKind.home),
          SequenceStep(kind: StepKind.wait, amount: 200),
        ],
      );
      final steps = runner.compile(sequence);
      expect(steps, hasLength(2));
      expect(steps[0], {'op': 'global', 'action': 'home', 'index': 1});
      expect(steps[1], {'op': 'wait', 'ms': 200, 'index': 2});
    });

    test('a sequence run by another unfolds under the one step', () async {
      await ActionSequencesController.instance.replaceAll(const [
        ActionSequence(
          id: 'inner',
          name: 'inner',
          steps: [
            SequenceStep(kind: StepKind.flashlight, option: 'on'),
            SequenceStep(kind: StepKind.vibrate),
          ],
        ),
      ]);
      const outer = ActionSequence(
        id: 'outer',
        name: 'outer',
        steps: [
          SequenceStep(kind: StepKind.runSequence, target: 'inner'),
          SequenceStep(kind: StepKind.home),
        ],
      );
      final steps = runner.compile(outer);
      expect(
        [for (final step in steps) step['op']],
        ['torch', 'vibrate', 'global'],
      );
      expect([for (final step in steps) step['index']], [0, 0, 1]);
    });

    test('a loop ends in a failed step instead of forever', () async {
      await ActionSequencesController.instance.replaceAll(const [
        ActionSequence(
          id: 'a',
          name: 'a',
          steps: [SequenceStep(kind: StepKind.runSequence, target: 'b')],
        ),
        ActionSequence(
          id: 'b',
          name: 'b',
          steps: [SequenceStep(kind: StepKind.runSequence, target: 'a')],
        ),
      ]);
      final steps = runner.compile(
        ActionSequencesController.instance.byId('a')!,
      );
      expect(steps.single['op'], 'fail');
    });

    test('an entry that is gone fails at its step', () {
      LauncherEntriesController.instance.debugSetInstalledApps(const []);
      const sequence = ActionSequence(
        id: 'a',
        name: 'a',
        steps: [SequenceStep(kind: StepKind.openEntry, target: 'com.gone')],
      );
      expect(runner.compile(sequence).single['op'], 'fail');
    });

    test('a request carries method, headers and body', () {
      const sequence = ActionSequence(
        id: 'a',
        name: 'a',
        steps: [
          SequenceStep(
            kind: StepKind.http,
            option: 'PUT',
            target: ' http://x.local/a ',
            headers: {'A': 'b'},
            body: 'on',
          ),
          SequenceStep(
            kind: StepKind.http,
            option: 'GET',
            target: 'http://y',
            body: 'ignored',
          ),
        ],
      );
      final steps = runner.compile(sequence);
      expect(steps[0]['method'], 'PUT');
      expect(steps[0]['url'], 'http://x.local/a');
      expect(steps[0]['headers'], {'A': 'b'});
      expect(steps[0]['body'], 'on');
      expect(steps[1].containsKey('body'), isFalse);
    });
  });
}
