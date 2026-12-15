import 'package:flutter/material.dart';

import 'action_sequence.dart';
import 'action_sequences_controller.dart';
import 'action_sequences_settings_screen.dart';
import 'app_dialogs.dart';
import 'app_strings.dart';
import 'design_tokens.dart';
import 'locale_controller.dart';
import 'text_prompt_dialog.dart';

/// The way from any "what should happen?" menu to the sequences: pick one,
/// build a new one right there, or go and edit them. Hands back the id of
/// the sequence picked (or just built), or null.
///
/// Every place that used to offer one fixed action gets this as a button at
/// the top - [SequenceChoiceTile] - so building a sequence never needs a
/// detour through the settings first.
Future<String?> pickSequence(
  BuildContext context, {
  String? excludeId,
  String? title,
  String? selectedId,
}) async {
  await ActionSequencesController.instance.load();
  if (!context.mounted) return null;
  return showAppBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => _SequencePickerSheet(
      excludeId: excludeId,
      title: title,
      selectedId: selectedId,
    ),
  );
}

class _SequencePickerSheet extends StatelessWidget {
  const _SequencePickerSheet({this.excludeId, this.title, this.selectedId});

  final String? excludeId;
  final String? title;
  final String? selectedId;

  Future<void> _create(BuildContext context, AppStrings s) async {
    final name = await showAppDialog<String>(
      context: context,
      builder: (context) => TextPromptDialog(
        title: s.sequenceNew,
        label: s.nameLabel,
        initialValue: '',
        s: s,
      ),
    );
    if (name == null || name.trim().isEmpty || !context.mounted) return;
    final sequence = await ActionSequencesController.instance.create(name);
    if (!context.mounted) return;
    // Built in the editor, then handed back as the pick - the menu that
    // asked gets the sequence it was about to wait for.
    await openSequenceEditor(context, sequence.id);
    if (!context.mounted) return;
    final stillThere = ActionSequencesController.instance.byId(sequence.id);
    Navigator.of(context).pop(stillThere?.id);
  }

  @override
  Widget build(BuildContext context) {
    final s = AppStrings(LocaleController.instance.value);
    final design = context.design;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: ValueListenableBuilder<List<ActionSequence>>(
          valueListenable: ActionSequencesController.instance,
          builder: (context, sequences, child) {
            final shown = [
              for (final sequence in sequences)
                if (sequence.id != excludeId) sequence,
            ];
            return ListView(
              shrinkWrap: true,
              padding: EdgeInsets.only(bottom: design.spaceMd),
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    design.spaceMd,
                    0,
                    design.spaceMd,
                    design.spaceSm,
                  ),
                  child: Text(
                    title ?? s.stepPickSequence,
                    style: design.textStyle(TypeRole.heading),
                  ),
                ),
                // First, because with no sequence yet it is the only way on.
                ListTile(
                  leading: CircleAvatar(
                    backgroundColor: design.accent,
                    foregroundColor: design.onAccent,
                    child: const Icon(Icons.add),
                  ),
                  title: Text(s.sequenceNew),
                  subtitle: Text(s.sequencePickerNewHint),
                  onTap: () => _create(context, s),
                ),
                if (shown.isNotEmpty) const Divider(),
                for (final sequence in shown)
                  ListTile(
                    leading: CircleAvatar(
                      backgroundColor: design.accentWash,
                      foregroundColor: design.accent,
                      child: Icon(sequence.iconData, size: 20),
                    ),
                    title: Text(sequence.name),
                    subtitle: Text(s.sequenceStepsCount(sequence.steps.length)),
                    trailing: sequence.id == selectedId
                        ? Icon(Icons.check_circle, color: design.accent)
                        : null,
                    onTap: () => Navigator.of(context).pop(sequence.id),
                  ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.tune),
                  title: Text(s.sequencesManage),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (context) =>
                          const ActionSequencesSettingsScreen(),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The button at the top of an action menu that leads to the sequences.
/// Drawn as a card rather than one more row, because it is the one choice
/// that is not "one thing" but any number of them.
class SequenceChoiceTile extends StatelessWidget {
  const SequenceChoiceTile({
    super.key,
    required this.onPicked,
    this.excludeId,
    this.selectedId,
  });

  /// Called with the id of the sequence picked or built.
  final ValueChanged<String> onPicked;

  /// A sequence that must not be offered - the one being edited, so it
  /// cannot run itself.
  final String? excludeId;

  /// Shown as the current choice, when there is one.
  final String? selectedId;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings(LocaleController.instance.value);
    final design = context.design;
    final selected = selectedId == null
        ? null
        : ActionSequencesController.instance.byId(selectedId!);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        design.spaceMd,
        design.spaceSm,
        design.spaceMd,
        design.spaceSm,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(design.radiusMedium),
          onTap: () async {
            final id = await pickSequence(context, excludeId: excludeId);
            if (id != null) onPicked(id);
          },
          child: Container(
            padding: EdgeInsets.all(design.spaceMd),
            decoration: design.cardDecoration(
              SurfaceLevel.normal,
              active: selected != null,
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: design.accent,
                  foregroundColor: design.onAccent,
                  child: Icon(
                    selected?.iconData ?? Icons.account_tree_outlined,
                  ),
                ),
                SizedBox(width: design.spaceMd),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        selected?.name ?? s.sequenceChoiceTitle,
                        style: design.textStyle(TypeRole.body),
                      ),
                      Text(
                        s.sequenceChoiceHint,
                        style: design.textStyle(
                          TypeRole.caption,
                          color: design.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
