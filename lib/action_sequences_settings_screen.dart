import 'package:flutter/material.dart';

import 'action_sequence.dart';
import 'action_sequences_controller.dart';
import 'app_dialogs.dart';
import 'app_strings.dart';
import 'design_tokens.dart';
import 'launcher_entries_controller.dart';
import 'locale_controller.dart';
import 'pinned_apps_controller.dart';
import 'quick_panel_controller.dart';
import 'sequence_runner.dart';
import 'sequence_step_editor.dart';
import 'text_prompt_dialog.dart';

/// Where sequences are made: a list of them, and a tap into each one.
///
/// A sequence is an entry like an app once it exists - it sits in the app
/// list, goes into folders, onto the home screen, onto a drawn shape, a
/// panel card or a quick panel button - so this screen only ever has to be
/// about building them.
class ActionSequencesSettingsScreen extends StatefulWidget {
  const ActionSequencesSettingsScreen({super.key});

  @override
  State<ActionSequencesSettingsScreen> createState() =>
      _ActionSequencesSettingsScreenState();
}

class _ActionSequencesSettingsScreenState
    extends State<ActionSequencesSettingsScreen> {
  @override
  void initState() {
    super.initState();
    ActionSequencesController.instance.load();
    LauncherEntriesController.instance.ensureLoaded();
  }

  Future<void> _create(AppStrings s) async {
    final name = await showAppDialog<String>(
      context: context,
      builder: (context) => TextPromptDialog(
        title: s.sequenceNew,
        label: s.nameLabel,
        initialValue: '',
        s: s,
      ),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    final sequence = await ActionSequencesController.instance.create(name);
    if (!mounted) return;
    await openSequenceEditor(context, sequence.id);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppLanguage>(
      valueListenable: LocaleController.instance,
      builder: (context, language, child) {
        final s = AppStrings(language);
        final design = context.design;
        return Scaffold(
          appBar: AppBar(title: Text(s.sequences)),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () => _create(s),
            icon: const Icon(Icons.add),
            label: Text(s.sequenceNew),
          ),
          body: ValueListenableBuilder<List<ActionSequence>>(
            valueListenable: ActionSequencesController.instance,
            builder: (context, sequences, child) {
              return ListView(
                padding: EdgeInsets.fromLTRB(
                  design.spaceMd,
                  design.spaceMd,
                  design.spaceMd,
                  // Clear of the button, so the last card can be tapped.
                  96,
                ),
                children: [
                  Text(
                    s.sequencesHint,
                    style: TextStyle(color: design.textSecondary),
                  ),
                  SizedBox(height: design.spaceLg),
                  if (sequences.isEmpty) _EmptyState(s: s),
                  for (final sequence in sequences) ...[
                    _SequenceCard(sequence: sequence, s: s),
                    SizedBox(height: design.spaceSm),
                  ],
                ],
              );
            },
          ),
        );
      },
    );
  }
}

Future<void> openSequenceEditor(BuildContext context, String id) {
  return Navigator.of(context).push(
    MaterialPageRoute(builder: (context) => ActionSequenceEditorScreen(id: id)),
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.s});

  final AppStrings s;

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    return Container(
      padding: EdgeInsets.all(design.spaceLg),
      decoration: design.cardDecoration(SurfaceLevel.normal),
      child: Column(
        children: [
          Icon(Icons.account_tree_outlined, size: 40, color: design.accent),
          SizedBox(height: design.spaceSm),
          Text(
            s.sequencesNone,
            textAlign: TextAlign.center,
            style: design.textStyle(TypeRole.heading),
          ),
          SizedBox(height: design.spaceXs),
          Text(
            s.sequencesIdeas,
            textAlign: TextAlign.center,
            style: TextStyle(color: design.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// One sequence in the list: what it is called, what it does in short, and
/// a button to run it right here.
class _SequenceCard extends StatelessWidget {
  const _SequenceCard({required this.sequence, required this.s});

  final ActionSequence sequence;
  final AppStrings s;

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    final enabled = [
      for (final step in sequence.steps)
        if (step.enabled) step,
    ];
    final preview = enabled.take(3).map((step) => s.stepKindLabel(step.kind));
    final summary = enabled.isEmpty
        ? s.sequenceStepsCount(0)
        : '${preview.join(' → ')}${enabled.length > 3 ? ' → …' : ''}';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(design.radiusMedium),
        onTap: () => openSequenceEditor(context, sequence.id),
        child: Container(
          padding: EdgeInsets.all(design.spaceMd),
          decoration: design.cardDecoration(SurfaceLevel.normal),
          child: Row(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: design.accentWash,
                foregroundColor: design.accent,
                child: Icon(sequence.iconData),
              ),
              SizedBox(width: design.spaceMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      sequence.name,
                      style: design.textStyle(TypeRole.body),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    SizedBox(height: design.spaceXs / 2),
                    Text(
                      summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: design.textStyle(
                        TypeRole.caption,
                        color: design.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton.filledTonal(
                tooltip: s.sequenceRun,
                icon: const Icon(Icons.play_arrow_rounded),
                onPressed: enabled.isEmpty
                    ? null
                    : () => SequenceRunner.instance.run(sequence),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Builds one sequence: a start, the steps in their order, an end - drawn
/// as a line running down the screen, because "first this, then that" is
/// what it is.
///
/// Every change is saved the moment it is made, like everywhere else in the
/// settings; there is no "save" to forget.
class ActionSequenceEditorScreen extends StatefulWidget {
  const ActionSequenceEditorScreen({super.key, required this.id});

  final String id;

  @override
  State<ActionSequenceEditorScreen> createState() =>
      _ActionSequenceEditorScreenState();
}

class _ActionSequenceEditorScreenState extends State<ActionSequenceEditorScreen>
    with WidgetsBindingObserver {
  /// The run started with "try it", while it is being watched.
  SequenceRun? _run;

  /// Whether the accessibility service is on. Null until asked.
  bool? _serviceOn;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkService();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _run?.removeListener(_onRun);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from Android's accessibility settings, where it may just have
    // been switched on.
    if (state == AppLifecycleState.resumed) _checkService();
  }

  Future<void> _checkService() async {
    final on = await QuickPanelController.isServiceEnabled();
    if (mounted) setState(() => _serviceOn = on);
  }

  ActionSequence? get _sequence =>
      ActionSequencesController.instance.byId(widget.id);

  Future<void> _save(ActionSequence sequence) =>
      ActionSequencesController.instance.update(sequence);

  Future<void> _setSteps(List<SequenceStep> steps) async {
    final sequence = _sequence;
    if (sequence == null) return;
    await _save(sequence.copyWith(steps: steps));
  }

  void _onRun() {
    if (mounted) setState(() {});
  }

  Future<void> _try() async {
    final sequence = _sequence;
    if (sequence == null) return;
    _run?.removeListener(_onRun);
    final run = await SequenceRunner.instance.run(sequence);
    if (!mounted) return;
    run.addListener(_onRun);
    setState(() => _run = run);
  }

  Future<void> _addStep() async {
    final kind = await pickStepKind(context);
    if (kind == null || !mounted) return;
    var step = SequenceStep.initial(kind);
    if (kind.needsSetup) {
      final edited = await editStep(context, step, sequenceId: widget.id);
      if (edited == null) return;
      step = edited;
    }
    final sequence = _sequence;
    if (sequence == null) return;
    await _setSteps([...sequence.steps, step]);
  }

  Future<void> _editStep(int index) async {
    final sequence = _sequence;
    if (sequence == null) return;
    final edited = await editStep(
      context,
      sequence.steps[index],
      sequenceId: widget.id,
    );
    if (edited == null) return;
    final steps = [...?_sequence?.steps];
    if (index >= steps.length) return;
    steps[index] = edited;
    await _setSteps(steps);
  }

  Future<void> _removeStep(int index, AppStrings s) async {
    final sequence = _sequence;
    if (sequence == null) return;
    final removed = sequence.steps[index];
    await _setSteps([...sequence.steps]..removeAt(index));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(s.sequenceStepDeleted),
          action: SnackBarAction(
            label: s.undo,
            onPressed: () {
              final steps = [...?_sequence?.steps];
              steps.insert(index.clamp(0, steps.length), removed);
              _setSteps(steps);
            },
          ),
        ),
      );
  }

  Future<void> _stepMenu(int index, String choice, AppStrings s) async {
    final steps = [...?_sequence?.steps];
    if (index >= steps.length) return;
    switch (choice) {
      case 'toggle':
        steps[index] = steps[index].copyWith(enabled: !steps[index].enabled);
        await _setSteps(steps);
      case 'duplicate':
        steps.insert(index + 1, steps[index]);
        await _setSteps(steps);
      case 'delete':
        await _removeStep(index, s);
    }
  }

  Future<void> _rename(AppStrings s) async {
    final sequence = _sequence;
    if (sequence == null) return;
    final name = await showAppDialog<String>(
      context: context,
      builder: (context) => TextPromptDialog(
        title: s.sequenceRename,
        label: s.nameLabel,
        initialValue: sequence.name,
        s: s,
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    await _save(sequence.copyWith(name: name.trim()));
  }

  Future<void> _pickIcon(AppStrings s) async {
    final sequence = _sequence;
    if (sequence == null) return;
    final icon = await showAppBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        final design = context.design;
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              design.spaceMd,
              0,
              design.spaceMd,
              design.spaceLg,
            ),
            child: Wrap(
              spacing: design.spaceSm,
              runSpacing: design.spaceSm,
              children: [
                for (final entry in sequenceIcons.entries)
                  IconButton(
                    iconSize: 28,
                    isSelected: entry.key == sequence.icon,
                    style: IconButton.styleFrom(
                      backgroundColor: entry.key == sequence.icon
                          ? design.accentWash
                          : null,
                    ),
                    icon: Icon(entry.value),
                    onPressed: () => Navigator.of(context).pop(entry.key),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (icon == null) return;
    await _save(sequence.copyWith(icon: icon));
  }

  Future<void> _delete(AppStrings s) async {
    final sequence = _sequence;
    if (sequence == null) return;
    final sure = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.sequenceDelete),
        content: Text(s.sequenceDeleteConfirm(sequence.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(s.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(s.deleteBlock),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    Navigator.of(context).pop();
    await ActionSequencesController.instance.remove(sequence.id);
  }

  Future<void> _togglePin(AppStrings s) async {
    final key = ActionSequencesController.pinKeyFor(widget.id);
    final added = await PinnedAppsController.instance.toggle(key);
    if (!added && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(s.sequencePinnedFull)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = AppStrings(LocaleController.instance.value);
    return ValueListenableBuilder<List<ActionSequence>>(
      valueListenable: ActionSequencesController.instance,
      builder: (context, sequences, child) {
        final sequence = _sequence;
        if (sequence == null) {
          // Deleted underneath - the pop in [_delete] is on its way.
          return const Scaffold();
        }
        return _buildEditor(context, sequence, s);
      },
    );
  }

  Widget _buildEditor(
    BuildContext context,
    ActionSequence sequence,
    AppStrings s,
  ) {
    final design = context.design;
    final needsService =
        _serviceOn == false &&
        sequence.steps.any(
          (step) => step.enabled && step.kind.needsAccessibility,
        );
    final run = _run;

    return Scaffold(
      appBar: AppBar(
        title: Text(sequence.name),
        actions: [
          IconButton(
            tooltip: s.sequenceTry,
            icon: const Icon(Icons.play_arrow_rounded),
            onPressed: sequence.steps.any((step) => step.enabled) ? _try : null,
          ),
          PopupMenuButton<String>(
            onSelected: (choice) => switch (choice) {
              'rename' => _rename(s),
              'icon' => _pickIcon(s),
              'pin' => _togglePin(s),
              _ => _delete(s),
            },
            itemBuilder: (context) => [
              PopupMenuItem(value: 'rename', child: Text(s.sequenceRename)),
              PopupMenuItem(value: 'icon', child: Text(s.sequenceIcon)),
              PopupMenuItem(
                value: 'pin',
                child: Text(
                  PinnedAppsController.instance.isPinned(
                        ActionSequencesController.pinKeyFor(sequence.id),
                      )
                      ? s.sequenceUnpin
                      : s.sequencePin,
                ),
              ),
              PopupMenuItem(value: 'delete', child: Text(s.sequenceDelete)),
            ],
          ),
        ],
      ),
      bottomNavigationBar: run == null ? null : _RunBar(run: run, s: s),
      body: ReorderableListView.builder(
        buildDefaultDragHandles: false,
        padding: EdgeInsets.fromLTRB(
          design.spaceMd,
          design.spaceSm,
          design.spaceMd,
          design.spaceXl,
        ),
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Header(
              sequence: sequence,
              s: s,
              onRename: () => _rename(s),
              onIcon: () => _pickIcon(s),
              onStopOnError: (value) =>
                  _save(sequence.copyWith(stopOnError: value)),
            ),
            if (needsService) ...[
              SizedBox(height: design.spaceMd),
              _ServiceWarning(s: s),
            ],
            SizedBox(height: design.spaceMd),
            _TimelineNode(
              icon: Icons.flag_outlined,
              label: s.sequenceStart,
              isFirst: true,
            ),
          ],
        ),
        footer: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _TimelineRail(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: design.spaceSm),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _addStep,
                    icon: const Icon(Icons.add),
                    label: Text(s.sequenceAddStep),
                  ),
                ),
              ),
            ),
            _TimelineNode(
              icon: Icons.check_circle_outline,
              label: s.sequenceEnd,
              isLast: true,
            ),
          ],
        ),
        itemCount: sequence.steps.length,
        onReorder: (from, to) {
          final steps = [...sequence.steps];
          final step = steps.removeAt(from);
          steps.insert(to > from ? to - 1 : to, step);
          _setSteps(steps);
        },
        itemBuilder: (context, index) {
          final step = sequence.steps[index];
          return Dismissible(
            key: ObjectKey(step),
            direction: DismissDirection.endToStart,
            background: Container(
              alignment: Alignment.centerRight,
              padding: EdgeInsets.only(right: design.spaceLg),
              color: design.danger.withValues(alpha: 0.15),
              child: Icon(Icons.delete_outline, color: design.danger),
            ),
            onDismissed: (_) => _removeStep(index, s),
            child: _StepTile(
              index: index,
              step: step,
              s: s,
              state: run != null && index < run.states.length
                  ? run.states[index]
                  : null,
              error: run?.messages[index],
              onTap: () => _editStep(index),
              onMenu: (choice) => _stepMenu(index, choice, s),
            ),
          );
        },
      ),
    );
  }
}

/// Name, icon and what happens when a step fails - the three things about
/// a sequence that are not its steps.
class _Header extends StatelessWidget {
  const _Header({
    required this.sequence,
    required this.s,
    required this.onRename,
    required this.onIcon,
    required this.onStopOnError,
  });

  final ActionSequence sequence;
  final AppStrings s;
  final VoidCallback onRename;
  final VoidCallback onIcon;
  final ValueChanged<bool> onStopOnError;

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    return Container(
      padding: EdgeInsets.all(design.spaceMd),
      decoration: design.cardDecoration(SurfaceLevel.normal),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              InkWell(
                customBorder: const CircleBorder(),
                onTap: onIcon,
                child: CircleAvatar(
                  radius: 28,
                  backgroundColor: design.accentWash,
                  foregroundColor: design.accent,
                  child: Icon(sequence.iconData, size: 28),
                ),
              ),
              SizedBox(width: design.spaceMd),
              Expanded(
                child: InkWell(
                  onTap: onRename,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        sequence.name,
                        style: design.textStyle(TypeRole.heading),
                      ),
                      Text(
                        s.sequenceStepsCount(sequence.steps.length),
                        style: design.textStyle(
                          TypeRole.caption,
                          color: design.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: s.sequenceRename,
                icon: const Icon(Icons.edit_outlined),
                onPressed: onRename,
              ),
            ],
          ),
          SizedBox(height: design.spaceSm),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(s.sequenceStopOnError),
            subtitle: Text(
              sequence.stopOnError
                  ? s.sequenceStopOnErrorOn
                  : s.sequenceStopOnErrorOff,
            ),
            value: sequence.stopOnError,
            onChanged: onStopOnError,
          ),
        ],
      ),
    );
  }
}

class _ServiceWarning extends StatelessWidget {
  const _ServiceWarning({required this.s});

  final AppStrings s;

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    return Container(
      padding: EdgeInsets.all(design.spaceMd),
      decoration: design.cardDecoration(
        SurfaceLevel.compact,
        color: Color.alphaBlend(design.accentWash, design.surface),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.accessibility_new, color: design.accent),
          SizedBox(width: design.spaceSm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.sequenceNeedsAccessibility),
                SizedBox(height: design.spaceXs),
                TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: QuickPanelController.openAccessibilitySettings,
                  child: Text(s.sequenceTurnOnAccessibility),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The width of the line down the left, and of the dots on it.
const double _railWidth = 40;

/// Something next to the line: the line runs through the left column, the
/// child sits beside it.
class _TimelineRail extends StatelessWidget {
  const _TimelineRail({required this.child, this.dot});

  final Widget child;
  final Widget? dot;

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: _railWidth,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(width: 2, color: design.border),
                ?dot,
              ],
            ),
          ),
          SizedBox(width: design.spaceSm),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// The start and the end of the line.
class _TimelineNode extends StatelessWidget {
  const _TimelineNode({
    required this.icon,
    required this.label,
    this.isFirst = false,
    this.isLast = false,
  });

  final IconData icon;
  final String label;
  final bool isFirst;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: _railWidth,
            child: Column(
              children: [
                Expanded(
                  child: Container(
                    width: 2,
                    color: isFirst ? Colors.transparent : design.border,
                  ),
                ),
                CircleAvatar(
                  radius: 16,
                  backgroundColor: design.accent,
                  foregroundColor: design.onAccent,
                  child: Icon(icon, size: 18),
                ),
                Expanded(
                  child: Container(
                    width: 2,
                    color: isLast ? Colors.transparent : design.border,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: design.spaceSm),
          Padding(
            padding: EdgeInsets.symmetric(vertical: design.spaceSm),
            child: Center(
              child: Text(
                label.toUpperCase(),
                style: design.textStyle(TypeRole.overline),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One step on the line: its number (or how it went, while trying it out),
/// what it is, what it does, a menu and the handle to drag it by.
class _StepTile extends StatelessWidget {
  const _StepTile({
    required this.index,
    required this.step,
    required this.s,
    required this.state,
    required this.error,
    required this.onTap,
    required this.onMenu,
  });

  final int index;
  final SequenceStep step;
  final AppStrings s;
  final StepRunState? state;
  final String? error;
  final VoidCallback onTap;
  final ValueChanged<String> onMenu;

  Widget _dot(DesignTokens design) {
    final (Color background, Color foreground, Widget child) = switch (state) {
      StepRunState.running => (
        design.accent,
        design.onAccent,
        SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: design.onAccent,
          ),
        ),
      ),
      StepRunState.done => (
        Colors.green.shade600,
        Colors.white,
        const Icon(Icons.check, size: 16),
      ),
      StepRunState.failed => (
        design.danger,
        design.onDanger,
        const Icon(Icons.close, size: 16),
      ),
      StepRunState.skipped => (
        design.fillSubtle,
        design.textSecondary,
        const Icon(Icons.remove, size: 16),
      ),
      _ => (
        design.surface,
        design.textPrimary,
        Text('${index + 1}', style: design.textStyle(TypeRole.label)),
      ),
    };
    return Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: background,
        shape: BoxShape.circle,
        border: Border.all(color: design.border),
      ),
      child: IconTheme(
        data: IconThemeData(color: foreground),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: foreground),
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    final subtitle = error ?? describeStep(step, s);
    return _TimelineRail(
      dot: _dot(design),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: design.spaceXs),
        child: Opacity(
          opacity: step.enabled ? 1 : 0.5,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(design.radiusSmall),
              onTap: onTap,
              child: Container(
                padding: EdgeInsets.fromLTRB(
                  design.spaceSm,
                  design.spaceSm,
                  0,
                  design.spaceSm,
                ),
                decoration: design.cardDecoration(
                  SurfaceLevel.compact,
                  active: state == StepRunState.running,
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: design.accentWash,
                      foregroundColor: design.accent,
                      child: Icon(step.kind.icon, size: 20),
                    ),
                    SizedBox(width: design.spaceSm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            step.enabled
                                ? s.stepKindLabel(step.kind)
                                : '${s.stepKindLabel(step.kind)} · '
                                      '${s.sequenceStepOff}',
                            style: design.textStyle(TypeRole.body),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (subtitle.isNotEmpty)
                            Text(
                              subtitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: design.textStyle(
                                TypeRole.caption,
                                color: error != null
                                    ? design.danger
                                    : design.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                    PopupMenuButton<String>(
                      icon: const Icon(Icons.more_vert),
                      onSelected: onMenu,
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'toggle',
                          child: Text(
                            step.enabled
                                ? s.sequenceStepDisable
                                : s.sequenceStepEnable,
                          ),
                        ),
                        PopupMenuItem(
                          value: 'duplicate',
                          child: Text(s.sequenceStepDuplicate),
                        ),
                        PopupMenuItem(
                          value: 'delete',
                          child: Text(s.deleteBlock),
                        ),
                      ],
                    ),
                    ReorderableDragStartListener(
                      index: index,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: design.spaceSm,
                          vertical: design.spaceSm,
                        ),
                        child: Icon(
                          Icons.drag_handle,
                          color: design.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How the run started with "try it" is going, along the bottom.
class _RunBar extends StatelessWidget {
  const _RunBar({required this.run, required this.s});

  final SequenceRun run;
  final AppStrings s;

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    final failedAt = run.states.indexOf(StepRunState.failed);
    final (IconData? icon, Color color, String text) = switch (run.ok) {
      null => (null, design.accent, s.sequenceRunning),
      true => (Icons.check_circle, Colors.green.shade600, s.sequenceDone),
      false => (
        Icons.error_outline,
        design.danger,
        failedAt >= 0 ? s.sequenceFailedAt(failedAt + 1) : s.sequenceStopped,
      ),
    };
    return SafeArea(
      child: Container(
        margin: EdgeInsets.all(design.spaceSm),
        padding: EdgeInsets.symmetric(
          horizontal: design.spaceMd,
          vertical: design.spaceSm,
        ),
        decoration: design.cardDecoration(SurfaceLevel.compact),
        child: Row(
          children: [
            if (icon == null)
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: color),
              )
            else
              Icon(icon, color: color),
            SizedBox(width: design.spaceSm),
            Expanded(child: Text(text)),
            if (!run.finished)
              TextButton(
                onPressed: () => SequenceRunner.instance.cancel(run),
                child: Text(s.sequenceStop),
              ),
          ],
        ),
      ),
    );
  }
}
