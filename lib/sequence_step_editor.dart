import 'package:flutter/material.dart';

import 'action_sequence.dart';
import 'action_sequences_controller.dart';
import 'app_dialogs.dart';
import 'app_strings.dart';
import 'design_tokens.dart';
import 'design_widgets.dart';
import 'gesture_action.dart' show formatGestureDuration;
import 'gesture_shortcuts_settings_screen.dart'
    show EntryPickerScreen, TimerLengthDialog;
import 'launcher_entries_controller.dart';
import 'locale_controller.dart';

/// One line saying what a step does, under its name in the editor. Entries
/// and sequences are named by what they are called now, so renaming an app
/// renames it here too.
String describeStep(SequenceStep step, AppStrings s) {
  String entryName(String key) =>
      LauncherEntriesController.instance.byKey(key)?.name ??
      ActionSequencesController.instance
          .byId(ActionSequencesController.idFromKey(key) ?? '')
          ?.name ??
      s.gestureActionEntryMissing;

  return switch (step.kind) {
    StepKind.openEntry =>
      step.target.isEmpty ? s.sequenceStepIncomplete : entryName(step.target),
    StepKind.closeApp =>
      step.target.isEmpty ? s.stepCloseForeground : entryName(step.target),
    StepKind.flashlight => s.stepTorchMode(step.option),
    StepKind.camera => s.stepCameraMode(step.option),
    StepKind.timer => formatGestureDuration(step.amount, s),
    StepKind.media => s.stepMediaCommand(step.option),
    StepKind.message => step.target,
    StepKind.http =>
      '${step.option.isEmpty ? 'GET' : step.option} '
          '${step.target}',
    StepKind.openUrl => step.target,
    StepKind.wait => formatWait(step.amount, s),
    StepKind.ifJson || StepKind.whileJson =>
      '${step.option} ${step.comparison} ${step.body} → ${ActionSequencesController.instance.byId(step.target)?.name ?? s.sequenceMissing}'
          '${step.kind == StepKind.whileJson ? ' (max. ${step.amount}×)' : ''}',
    StepKind.runSequence =>
      ActionSequencesController.instance.byId(step.target)?.name ??
          s.sequenceMissing,
    _ => s.stepKindHint(step.kind),
  };
}

/// "500 ms", "2 s", "1,5 s", "2 Min".
String formatWait(int ms, AppStrings s) {
  if (ms < 1000) return '$ms ms';
  if (ms % 60000 == 0) return '${ms ~/ 60000} ${s.minutesShort}';
  final seconds = ms / 1000;
  final text = seconds == seconds.roundToDouble()
      ? seconds.round().toString()
      : seconds.toStringAsFixed(1).replaceAll('.', s.decimalSeparator);
  return '$text s';
}

/// The list of everything a step can be, grouped, with a search on top -
/// twenty-odd kinds are too many to read through every time.
Future<StepKind?> pickStepKind(BuildContext context) {
  return showAppBottomSheet<StepKind>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => const _StepKindSheet(),
  );
}

class _StepKindSheet extends StatefulWidget {
  const _StepKindSheet();

  @override
  State<_StepKindSheet> createState() => _StepKindSheetState();
}

class _StepKindSheetState extends State<_StepKindSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final s = AppStrings(LocaleController.instance.value);
    final design = context.design;
    final query = _query.trim().toLowerCase();
    bool matches(StepKind kind) =>
        query.isEmpty ||
        s.stepKindLabel(kind).toLowerCase().contains(query) ||
        s.stepKindHint(kind).toLowerCase().contains(query);

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, scroll) => Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              design.spaceMd,
              0,
              design.spaceMd,
              design.spaceSm,
            ),
            child: TextField(
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                isDense: true,
                hintText: s.sequenceSearchSteps,
                prefixIcon: const Icon(Icons.search),
              ),
            ),
          ),
          Expanded(
            child: ListView(
              controller: scroll,
              children: [
                for (final category in StepCategory.values)
                  if (StepKind.values.any(
                    (kind) => kind.category == category && matches(kind),
                  )) ...[
                    SettingsHeading(s.stepCategoryLabel(category)),
                    for (final kind in StepKind.values)
                      if (kind.category == category && matches(kind))
                        ListTile(
                          leading: CircleAvatar(
                            backgroundColor: design.accentWash,
                            foregroundColor: design.accent,
                            child: Icon(kind.icon, size: 20),
                          ),
                          title: Text(s.stepKindLabel(kind)),
                          subtitle: Text(s.stepKindHint(kind)),
                          onTap: () => Navigator.of(context).pop(kind),
                        ),
                  ],
                SizedBox(height: design.spaceLg),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks whatever [step]'s kind needs and hands back the filled-in step, or
/// null when the user backed out. A kind with nothing to ask comes straight
/// back unchanged.
Future<SequenceStep?> editStep(
  BuildContext context,
  SequenceStep step, {
  required String sequenceId,
}) async {
  final s = AppStrings(LocaleController.instance.value);
  switch (step.kind) {
    case StepKind.openEntry:
      final key = await Navigator.of(context).push<String>(
        MaterialPageRoute(
          builder: (context) => EntryPickerScreen(
            // A sequence opening itself would only ever be a loop.
            excludeKey: ActionSequencesController.pinKeyFor(sequenceId),
          ),
        ),
      );
      return key == null ? null : step.copyWith(target: key);

    case StepKind.closeApp:
      final choice = await showAppBottomSheet<String>(
        context: context,
        builder: (context) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.open_in_browser),
                title: Text(s.stepCloseForeground),
                subtitle: Text(s.stepCloseForegroundHint),
                onTap: () => Navigator.of(context).pop('front'),
              ),
              ListTile(
                leading: const Icon(Icons.apps_outlined),
                title: Text(s.stepClosePick),
                subtitle: Text(s.stepClosePickHint),
                onTap: () => Navigator.of(context).pop('pick'),
              ),
            ],
          ),
        ),
      );
      if (choice == null || !context.mounted) return null;
      if (choice == 'front') return step.copyWith(target: '');
      final key = await Navigator.of(context).push<String>(
        MaterialPageRoute(
          builder: (context) => const EntryPickerScreen(appsOnly: true),
        ),
      );
      return key == null ? null : step.copyWith(target: key);

    case StepKind.timer:
      final seconds = await showAppDialog<int>(
        context: context,
        builder: (context) => TimerLengthDialog(
          initialSeconds: step.amount > 0 ? step.amount : 300,
        ),
      );
      return seconds == null || seconds <= 0
          ? null
          : step.copyWith(amount: seconds);

    case StepKind.ifJson:
    case StepKind.whileJson:
    case StepKind.runSequence:
      final others = [
        for (final sequence in ActionSequencesController.instance.value)
          if (sequence.id != sequenceId) sequence,
      ];
      final id = await showAppBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: others.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(s.stepNoOtherSequences),
                )
              : ListView(
                  shrinkWrap: true,
                  children: [
                    SettingsHeading(s.stepPickSequence),
                    for (final sequence in others)
                      ListTile(
                        leading: Icon(sequence.iconData),
                        title: Text(sequence.name),
                        subtitle: Text(
                          s.sequenceStepsCount(sequence.steps.length),
                        ),
                        onTap: () => Navigator.of(context).pop(sequence.id),
                      ),
                  ],
                ),
        ),
      );
      if (id == null || !context.mounted) return null;
      final selected = step.copyWith(target: id);
      if (step.kind == StepKind.runSequence) return selected;
      return showAppBottomSheet<SequenceStep>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => _StepFieldsSheet(step: selected),
      );

    case StepKind.flashlight:
    case StepKind.camera:
    case StepKind.media:
    case StepKind.message:
    case StepKind.http:
    case StepKind.openUrl:
    case StepKind.wait:
      return showAppBottomSheet<SequenceStep>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (context) => _StepFieldsSheet(step: step),
      );

    case StepKind.vibrate:
    case StepKind.back:
    case StepKind.home:
    case StepKind.recents:
    case StepKind.notifications:
    case StepKind.quickSettings:
    case StepKind.lockScreen:
    case StepKind.screenshot:
    case StepKind.powerDialog:
    case StepKind.batterySaver:
    case StepKind.openPanel:
      return step;
  }
}

/// The fields of the kinds that are filled in rather than picked: a few
/// chips, an address, a text. One sheet for all of them, each showing only
/// what its kind uses.
class _StepFieldsSheet extends StatefulWidget {
  const _StepFieldsSheet({required this.step});

  final SequenceStep step;

  @override
  State<_StepFieldsSheet> createState() => _StepFieldsSheetState();
}

class _StepFieldsSheetState extends State<_StepFieldsSheet> {
  late String _comparison = widget.step.comparison;
  bool _invalid = false;
  late final _path = TextEditingController(text: widget.step.option);
  late final _limit = TextEditingController(
    text: widget.step.amount.toString(),
  );
  late String _option = widget.step.option;
  late final TextEditingController _target = TextEditingController(
    text: widget.step.target,
  );
  late final TextEditingController _body = TextEditingController(
    text: widget.step.body,
  );
  late final TextEditingController _headers = TextEditingController(
    text: [
      for (final entry in widget.step.headers.entries)
        '${entry.key}: ${entry.value}',
    ].join('\n'),
  );
  late final TextEditingController _seconds = TextEditingController(
    text: _secondsText(widget.step.amount),
  );

  static const _waitPresets = [500, 1000, 2000, 3000, 5000, 10000, 30000];

  static String _secondsText(int ms) {
    final seconds = ms / 1000;
    return seconds == seconds.roundToDouble()
        ? seconds.round().toString()
        : seconds.toString();
  }

  @override
  void dispose() {
    _path.dispose();
    _limit.dispose();
    _target.dispose();
    _body.dispose();
    _headers.dispose();
    _seconds.dispose();
    super.dispose();
  }

  Map<String, String> _parseHeaders() {
    final out = <String, String>{};
    for (final line in _headers.text.split('\n')) {
      final colon = line.indexOf(':');
      if (colon <= 0) continue;
      final key = line.substring(0, colon).trim();
      if (key.isEmpty) continue;
      out[key] = line.substring(colon + 1).trim();
    }
    return out;
  }

  SequenceStep? _result() {
    final step = widget.step;
    switch (step.kind) {
      case StepKind.flashlight:
      case StepKind.camera:
      case StepKind.media:
        return step.copyWith(option: _option);
      case StepKind.message:
      case StepKind.openUrl:
        final text = _target.text.trim();
        return text.isEmpty ? null : step.copyWith(target: text);
      case StepKind.ifJson:
      case StepKind.whileJson:
        final result = step.copyWith(
          comparison: _comparison,
          option: _path.text.trim(),
          body: _body.text.trim(),
          amount: int.tryParse(_limit.text) ?? 0,
        );
        if (!result.isComplete) {
          setState(() => _invalid = true);
          return null;
        }
        return result;
      case StepKind.http:
        final url = _target.text.trim();
        if (url.isEmpty) return null;
        return step.copyWith(
          option: _option.isEmpty ? 'GET' : _option,
          target: url,
          body: _option == 'GET' ? '' : _body.text,
          headers: _parseHeaders(),
        );
      case StepKind.wait:
        final seconds = double.tryParse(
          _seconds.text.trim().replaceAll(',', '.'),
        );
        if (seconds == null || seconds <= 0) return null;
        return step.copyWith(amount: (seconds * 1000).round());
      default:
        return step;
    }
  }

  Widget _chips(List<String> options, String Function(String) label) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final option in options)
          ChoiceChip(
            label: Text(label(option)),
            selected: _option == option,
            onSelected: (_) => setState(() => _option = option),
          ),
      ],
    );
  }

  List<Widget> _fields(AppStrings s) {
    final design = context.design;
    final hint = TextStyle(
      fontSize: design.typeCaption,
      color: design.textSecondary,
    );
    switch (widget.step.kind) {
      case StepKind.flashlight:
        return [_chips(StepOptions.torch, s.stepTorchMode)];
      case StepKind.camera:
        return [
          _chips(StepOptions.camera, s.stepCameraMode),
          SizedBox(height: design.spaceSm),
          Text(s.stepCameraHint, style: hint),
        ];
      case StepKind.media:
        return [_chips(StepOptions.media, s.stepMediaCommand)];
      case StepKind.message:
        return [
          TextField(
            controller: _target,
            autofocus: true,
            maxLines: 3,
            minLines: 1,
            decoration: InputDecoration(labelText: s.stepMessageLabel),
          ),
          SizedBox(height: design.spaceSm),
          Text(s.stepPlaceholdersHint, style: hint),
        ];
      case StepKind.openUrl:
        return [
          TextField(
            controller: _target,
            autofocus: true,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(labelText: s.urlLabel),
          ),
          SizedBox(height: design.spaceSm),
          Text(s.stepOpenUrlHint, style: hint),
        ];
      case StepKind.ifJson:
      case StepKind.whileJson:
        return [
          FieldLabel(
            ActionSequencesController.instance.byId(widget.step.target)?.name ??
                s.sequenceMissing,
          ),
          Text(s.stepKindHint(widget.step.kind), style: hint),
          TextField(
            controller: _path,
            autofocus: true,
            decoration: InputDecoration(
              labelText: s.conditionPath,
              hintText: 'pc_online',
            ),
          ),
          Wrap(
            spacing: 6,
            children: [
              for (final op in SequenceStep.comparisons)
                ChoiceChip(
                  label: Text(op),
                  selected: op == _comparison,
                  onSelected: (_) => setState(() => _comparison = op),
                ),
            ],
          ),
          TextField(
            controller: _body,
            decoration: InputDecoration(labelText: s.conditionValue),
          ),
          if (widget.step.kind == StepKind.whileJson)
            TextField(
              controller: _limit,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: s.conditionLimit),
            ),
          if (_invalid)
            Text(
              s.conditionInvalid,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ];
      case StepKind.http:
        return [
          FieldLabel(s.stepMethod),
          _chips(StepOptions.methods, (method) => method),
          SizedBox(height: design.spaceMd),
          TextField(
            controller: _target,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(labelText: s.urlLabel),
          ),
          SizedBox(height: design.spaceMd),
          TextField(
            controller: _headers,
            maxLines: 4,
            minLines: 1,
            decoration: InputDecoration(
              labelText: s.stepHeaders,
              hintText: 'Authorization: Bearer …',
            ),
          ),
          if (_option != 'GET') ...[
            SizedBox(height: design.spaceMd),
            TextField(
              controller: _body,
              maxLines: 6,
              minLines: 2,
              decoration: InputDecoration(labelText: s.stepBody),
            ),
          ],
          SizedBox(height: design.spaceSm),
          Text(s.stepPlaceholdersHint, style: hint),
        ];
      case StepKind.wait:
        return [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final ms in _waitPresets)
                ActionChip(
                  label: Text(formatWait(ms, s)),
                  onPressed: () => Navigator.of(
                    context,
                  ).pop(widget.step.copyWith(amount: ms)),
                ),
            ],
          ),
          SizedBox(height: design.spaceMd),
          TextField(
            controller: _seconds,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: s.stepWaitSeconds),
          ),
        ];
      default:
        return const [];
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = AppStrings(LocaleController.instance.value);
    final design = context.design;
    final kind = widget.step.kind;
    return Padding(
      // Up with the keyboard, so the field being typed in stays visible.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            design.spaceMd,
            0,
            design.spaceMd,
            design.spaceMd,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(kind.icon, color: design.accent),
                  SizedBox(width: design.spaceSm),
                  Expanded(
                    child: Text(
                      s.stepKindLabel(kind),
                      style: design.textStyle(TypeRole.heading),
                    ),
                  ),
                ],
              ),
              SizedBox(height: design.spaceMd),
              ..._fields(s),
              SizedBox(height: design.spaceLg),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(s.cancel),
                  ),
                  SizedBox(width: design.spaceSm),
                  FilledButton(
                    onPressed: () {
                      final result = _result();
                      if (result == null) return;
                      Navigator.of(context).pop(result);
                    },
                    child: Text(s.sequenceApply),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
