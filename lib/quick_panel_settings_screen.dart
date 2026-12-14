import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_dialogs.dart';
import 'app_icon.dart';
import 'app_strings.dart';
import 'design_tokens.dart';
import 'design_widgets.dart';
import 'launcher_entries_controller.dart';
import 'launcher_entry.dart';
import 'locale_controller.dart';
import 'quick_panel_controller.dart';
import 'text_prompt_dialog.dart';

/// The quick panel: up to five buttons of the user's own that open at the
/// bottom of the screen in any app, from Android's accessibility shortcut
/// (both volume keys held). Setting the shortcut itself happens in Android's
/// settings - this screen says where, and checks whether it was done.
class QuickPanelSettingsScreen extends StatefulWidget {
  const QuickPanelSettingsScreen({super.key});

  @override
  State<QuickPanelSettingsScreen> createState() =>
      _QuickPanelSettingsScreenState();
}

class _QuickPanelSettingsScreenState extends State<QuickPanelSettingsScreen>
    with WidgetsBindingObserver {
  bool? _enabled;
  bool _canWriteSecure = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    QuickPanelController.instance.load();
    LauncherEntriesController.instance.load();
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Coming back from Android's settings is when the answer changes.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final enabled = await QuickPanelController.isServiceEnabled();
    final secure = await QuickPanelController.canWriteSecureSettings();
    if (!mounted) return;
    setState(() {
      _enabled = enabled;
      _canWriteSecure = secure;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        LocaleController.instance,
        QuickPanelController.instance,
        LauncherEntriesController.instance,
      ]),
      builder: (context, child) {
        final s = AppStrings(LocaleController.instance.value);
        final design = context.design;
        final config = QuickPanelController.instance.value;
        final actions = config.actions;
        final full = actions.length >= QuickPanelController.maxActions;
        final needsAdb =
            !_canWriteSecure &&
            actions.any((a) => a.kind == QuickActionKind.batterySaver);
        return Scaffold(
          appBar: AppBar(title: Text(s.quickPanel)),
          floatingActionButton: full
              ? null
              : FloatingActionButton.extended(
                  onPressed: () => _addAction(context, s),
                  icon: const Icon(Icons.add),
                  label: Text(s.quickPanelAdd),
                ),
          body: ReorderableListView(
            padding: const EdgeInsets.only(bottom: 96),
            buildDefaultDragHandles: false,
            header: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _StatusCard(
                  enabled: _enabled,
                  s: s,
                  onTry: () async {
                    if (!await QuickPanelController.showNow() &&
                        context.mounted) {
                      _refresh();
                    }
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.title),
                  title: Text(s.quickPanelTitleLabel),
                  subtitle: Text(
                    config.title.isEmpty
                        ? s.quickPanelDefaultTitle
                        : config.title,
                  ),
                  onTap: () => _editTitle(context, s, config),
                ),
                if (needsAdb) _AdbHint(s: s),
                const Divider(height: 24),
                SettingsHeading(
                  s.quickPanelActions(
                    actions.length,
                    QuickPanelController.maxActions,
                  ),
                ),
                if (actions.isEmpty)
                  Padding(
                    padding: EdgeInsets.all(design.spaceMd),
                    child: Text(
                      s.quickPanelNoActions,
                      style: TextStyle(color: design.textSecondary),
                    ),
                  ),
              ],
            ),
            onReorderItem: (from, to) {
              final list = [...actions];
              list.insert(to, list.removeAt(from));
              QuickPanelController.instance.update(
                config.copyWith(actions: list),
              );
            },
            children: [
              for (var i = 0; i < actions.length; i++)
                ListTile(
                  key: ValueKey('quick_action_$i'),
                  leading: _ActionIcon(action: actions[i]),
                  title: Text(actions[i].label),
                  subtitle: Text(_describe(actions[i], s)),
                  onTap: () => _editAction(context, s, i),
                  trailing: ReorderableDragStartListener(
                    index: i,
                    child: const Icon(Icons.drag_handle),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

String _describe(QuickAction action, AppStrings s) {
  switch (action.kind) {
    case QuickActionKind.app:
      return LauncherEntriesController.instance.byKey(action.target)?.name ??
          action.target;
    case QuickActionKind.openUrl:
    case QuickActionKind.httpRequest:
      return '${action.kind.label(s)} · ${action.target}';
    default:
      return action.kind.label(s);
  }
}

class _ActionIcon extends StatelessWidget {
  const _ActionIcon({required this.action});

  final QuickAction action;

  @override
  Widget build(BuildContext context) {
    if (action.kind == QuickActionKind.app) {
      final entry = LauncherEntriesController.instance.byKey(action.target);
      if (entry != null) return AppIcon(entry: entry, size: 36);
    }
    return CircleAvatar(radius: 18, child: Icon(action.kind.icon, size: 20));
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.enabled,
    required this.s,
    required this.onTry,
  });

  final bool? enabled;
  final AppStrings s;
  final VoidCallback onTry;

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    final on = enabled ?? false;
    return Card(
      margin: EdgeInsets.all(design.spaceMd),
      child: Padding(
        padding: EdgeInsets.all(design.spaceMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  on ? Icons.check_circle : Icons.info_outline,
                  color: on ? Colors.green : design.textSecondary,
                ),
                SizedBox(width: design.spaceSm),
                Expanded(
                  child: Text(
                    on ? s.quickPanelActive : s.quickPanelInactive,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            SizedBox(height: design.spaceSm),
            Text(
              s.quickPanelSetupSteps,
              style: TextStyle(color: design.textSecondary),
            ),
            SizedBox(height: design.spaceSm),
            Wrap(
              spacing: design.spaceSm,
              runSpacing: design.spaceSm,
              children: [
                OutlinedButton.icon(
                  onPressed: QuickPanelController.openAccessibilitySettings,
                  icon: const Icon(Icons.accessibility_new),
                  label: Text(s.quickPanelOpenSettings),
                ),
                if (on)
                  FilledButton.icon(
                    onPressed: onTry,
                    icon: const Icon(Icons.play_arrow),
                    label: Text(s.quickPanelTry),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AdbHint extends StatelessWidget {
  const _AdbHint({required this.s});

  final AppStrings s;

  static const command =
      'adb shell pm grant com.example.hanneslouncher '
      'android.permission.WRITE_SECURE_SETTINGS';

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: design.spaceMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.quickPanelBatterySaverHint,
            style: TextStyle(
              fontSize: design.typeLabel,
              color: design.textSecondary,
            ),
          ),
          SizedBox(height: design.spaceSm),
          InkWell(
            onTap: () {
              Clipboard.setData(const ClipboardData(text: command));
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(s.quickPanelCopied)));
            },
            child: Container(
              width: double.infinity,
              padding: EdgeInsets.all(design.spaceSm),
              decoration: BoxDecoration(
                color: design.textSecondary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text(
                command,
                style: TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> _editTitle(
  BuildContext context,
  AppStrings s,
  QuickPanelConfig config,
) async {
  final title = await showAppDialog<String>(
    context: context,
    builder: (context) => TextPromptDialog(
      title: s.quickPanelTitleLabel,
      label: s.nameLabel,
      initialValue: config.title,
      s: s,
    ),
  );
  if (title == null) return;
  await QuickPanelController.instance.update(
    config.copyWith(title: title.trim()),
  );
}

/// Kind, then whatever that kind needs, then the button's name.
Future<QuickAction?> _buildAction(
  BuildContext context,
  AppStrings s, {
  QuickAction? current,
}) async {
  final kind = await Navigator.of(context).push<QuickActionKind>(
    MaterialPageRoute(builder: (context) => const _KindPickerScreen()),
  );
  if (kind == null || !context.mounted) return null;

  var target = '';
  var suggestedLabel = kind.label(s);
  if (kind == QuickActionKind.app) {
    final key = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (context) => const _AppPickerScreen()),
    );
    if (key == null || !context.mounted) return null;
    target = key;
    suggestedLabel =
        LauncherEntriesController.instance.byKey(key)?.name ?? key;
  } else if (kind.needsTarget) {
    final address = await showAppDialog<String>(
      context: context,
      builder: (context) => TextPromptDialog(
        title: kind == QuickActionKind.httpRequest
            ? s.quickPanelHttpTitle
            : s.quickPanelUrlTitle,
        label: s.quickPanelAddressLabel,
        initialValue: current?.kind == kind ? current!.target : 'https://',
        s: s,
      ),
    );
    if (address == null || address.trim().isEmpty || !context.mounted) {
      return null;
    }
    target = address.trim();
  }

  final label = await showAppDialog<String>(
    context: context,
    builder: (context) => TextPromptDialog(
      title: s.quickPanelButtonName,
      label: s.nameLabel,
      initialValue: current?.kind == kind && current!.target == target
          ? current.label
          : suggestedLabel,
      s: s,
    ),
  );
  if (label == null || label.trim().isEmpty) return null;
  return QuickAction(label: label.trim(), kind: kind, target: target);
}

Future<void> _addAction(BuildContext context, AppStrings s) async {
  final action = await _buildAction(context, s);
  if (action == null) return;
  final config = QuickPanelController.instance.value;
  if (config.actions.length >= QuickPanelController.maxActions) return;
  await QuickPanelController.instance.update(
    config.copyWith(actions: [...config.actions, action]),
  );
}

Future<void> _editAction(BuildContext context, AppStrings s, int index) async {
  final choice = await showAppBottomSheet<String>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: Text(s.quickPanelRename),
            onTap: () => Navigator.of(context).pop('rename'),
          ),
          ListTile(
            leading: const Icon(Icons.swap_horiz),
            title: Text(s.quickPanelChangeAction),
            onTap: () => Navigator.of(context).pop('change'),
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: Text(s.quickPanelDelete),
            onTap: () => Navigator.of(context).pop('delete'),
          ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  final config = QuickPanelController.instance.value;
  if (index >= config.actions.length) return;
  final current = config.actions[index];
  final list = [...config.actions];
  switch (choice) {
    case 'rename':
      final label = await showAppDialog<String>(
        context: context,
        builder: (context) => TextPromptDialog(
          title: s.quickPanelButtonName,
          label: s.nameLabel,
          initialValue: current.label,
          s: s,
        ),
      );
      if (label == null || label.trim().isEmpty) return;
      list[index] = QuickAction(
        label: label.trim(),
        kind: current.kind,
        target: current.target,
      );
    case 'change':
      final action = await _buildAction(context, s, current: current);
      if (action == null) return;
      list[index] = action;
    case 'delete':
      list.removeAt(index);
  }
  await QuickPanelController.instance.update(config.copyWith(actions: list));
}

class _KindPickerScreen extends StatelessWidget {
  const _KindPickerScreen();

  @override
  Widget build(BuildContext context) {
    final s = AppStrings(LocaleController.instance.value);
    return Scaffold(
      appBar: AppBar(title: Text(s.quickPanelWhatHappens)),
      body: ListView(
        children: [
          for (final kind in QuickActionKind.values)
            ListTile(
              leading: Icon(kind.icon),
              title: Text(kind.label(s)),
              subtitle: Text(s.quickActionKindHint(kind)),
              onTap: () => Navigator.of(context).pop(kind),
            ),
        ],
      ),
    );
  }
}

/// Installed apps only: folders, web apps and the launcher's own screens all
/// need the launcher running, which the panel can't count on.
class _AppPickerScreen extends StatefulWidget {
  const _AppPickerScreen();

  @override
  State<_AppPickerScreen> createState() => _AppPickerScreenState();
}

class _AppPickerScreenState extends State<_AppPickerScreen> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<LauncherEntry> _entries() {
    final query = _search.text.trim().toLowerCase();
    return [
      for (final entry in LauncherEntriesController.instance.entries)
        if (entry.app != null &&
            (query.isEmpty || entry.name.toLowerCase().contains(query)))
          entry,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = AppStrings(LocaleController.instance.value);
    return ListenableBuilder(
      listenable: LauncherEntriesController.instance,
      builder: (context, child) {
        final entries = _entries();
        return Scaffold(
          appBar: AppBar(title: Text(s.whichApp)),
          body: !LauncherEntriesController.instance.isLoaded
              ? const Center(child: CircularProgressIndicator())
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: TextField(
                        controller: _search,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: s.searchApps,
                          prefixIcon: const Icon(Icons.search),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: entries.length,
                        itemBuilder: (context, index) {
                          final entry = entries[index];
                          return ListTile(
                            leading: AppIcon(entry: entry, size: 36),
                            title: Text(entry.name),
                            onTap: () => Navigator.of(context).pop(entry.key),
                          );
                        },
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}
