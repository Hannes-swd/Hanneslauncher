import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_dialogs.dart';
import 'app_row_settings_screen.dart';
import 'app_widget_block_settings_screen.dart';
import 'app_widget_picker_screen.dart';
import 'app_strings.dart';
import 'calendar_block_settings_screen.dart';
import 'code_widget_editor_screen.dart';
import 'data_packages_controller.dart';
import 'data_sources_controller.dart';
import 'design_tokens.dart';
import 'device_stats_controller.dart';
import 'haptics.dart';
import 'locale_controller.dart';
import 'location_controller.dart';
import 'note_block_settings_screen.dart';
import 'note_editor_screen.dart';
import 'notifications_block_settings_screen.dart';
import 'panel_block_card.dart';
import 'panel_blocks_controller.dart';
import 'panel_refresh.dart';
import 'panel_visibility.dart';
import 'settings_screen.dart';
import 'text_prompt_dialog.dart';
import 'update_screen.dart';
import 'users_settings_screen.dart';
import 'widget_editor_screen.dart';
import 'widget_element.dart';

/// Contents of the panel that pulls down from the top: a fixed header with
/// the add and settings buttons, and below it the user's blocks - app rows
/// and widgets - stacked in their chosen order.
class PanelView extends StatefulWidget {
  const PanelView({
    super.key,
    required this.onHandleDragStart,
    required this.onHandleDragUpdate,
    required this.onHandleDragEnd,
    required this.onCloseRequested,
    required this.scrollController,
    required this.reveal,
  });

  /// Dragging the header closes/opens the panel. The block list moves it too,
  /// but only once it is pushed up past its end - see [scrollController] -
  /// so an ordinary drag inside it still scrolls instead of fighting the
  /// panel for the same gesture.
  final GestureDragStartCallback onHandleDragStart;
  final GestureDragUpdateCallback onHandleDragUpdate;
  final GestureDragEndCallback onHandleDragEnd;

  /// A tap on the header closes the panel.
  final VoidCallback onCloseRequested;

  /// Owned by the launcher root rather than by this state: the panel stays
  /// alive off-screen, so something outside it has to know when it was
  /// closed in order to send the list back to the top for the next open.
  /// It is also what hands a push past the end of the list on to the panel.
  final ScrollController scrollController;

  /// How far the panel is down, 0 shut to 1 open - the panel's own position,
  /// finger and spring alike. The cards fan out along it, see [_CardReveal].
  final Animation<double> reveal;

  @override
  State<PanelView> createState() => _PanelViewState();
}

class _PanelViewState extends State<PanelView> {
  // Set as soon as a drag actually moves a block, so releasing without
  // moving can be told apart from a finished reorder.
  bool _reordered = false;

  // Keeps the built-in {{zeit}} / {{datum}} values honest. Half a minute is
  // enough for a clock down to the minute and costs nothing measurable.
  // Runs only while the panel is (at least partly) down: shut, nobody sees
  // these values, and the tick used to rebuild every card - and ask the
  // media session - twice a minute all day long, screen off included.
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _loadSources();
    PanelVisibility.instance.addListener(_onPanelVisibility);
    _syncTick(initial: true);
  }

  void _onPanelVisibility() => _syncTick();

  void _syncTick({bool initial = false}) {
    final open = PanelVisibility.instance.value;
    if (!open) {
      _tick?.cancel();
      _tick = null;
      return;
    }
    if (_tick != null) return;
    // Coming down: whatever was drawn when it last shut may be minutes old,
    // so it is brought up to date at once rather than on the next tick.
    // Skipped on the very first build, which is fresh anyway.
    if (!initial) _refreshTick();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => _refreshTick());
  }

  void _refreshTick() {
    if (!mounted) return;
    setState(() {});
    // Same tick the clock rides on; a title or a play/pause status is
    // worth refetching just as much as the battery percent already is.
    if (_usesMedia()) {
      DataSourcesController.instance.refreshMedia().then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    PanelVisibility.instance.removeListener(_onPanelVisibility);
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _loadSources() async {
    // The blocks first: whether a position is needed at all is read off
    // their elements, so checking before they are loaded would always come
    // back "no" and nothing would ever fetch one.
    await PanelBlocksController.instance.load();
    // The stored position next, so a source following the location has
    // something to work with before any permission dialog appears.
    await LocationController.instance.load();
    await DataSourcesController.instance.load();
    await DeviceDataController.instance.load();
    // A card may name the place without any source asking for coordinates,
    // and then nothing else would ever fetch a position.
    if (_usesLocation()) await LocationController.instance.ensureFresh();
    // Cached values show immediately; anything past its interval is fetched
    // once here rather than on a timer, so a panel nobody opens costs
    // nothing.
    await DataSourcesController.instance.refreshStale();
    await DeviceStatsController.instance.ensureFresh(
      wantsSteps: DeviceDataController.instance.value,
      wantsMostUsedApp: DeviceDataController.instance.value,
    );
    if (_usesMedia()) await DataSourcesController.instance.refreshMedia();
  }

  /// What pulling the list down does - see panel_refresh.dart. The cards
  /// redraw at the end as well, so the {{zeit}} kind of value is current
  /// too, not only what came in from outside.
  Future<void> _pullRefresh(PanelRefreshCancel cancel) async {
    await refreshPanelNow(
      cancel: cancel,
      usesLocation: _usesLocation(),
      usesMedia: _usesMedia(),
      wantsDeviceData: DeviceDataController.instance.value,
    );
    if (mounted) setState(() {});
  }

  /// Whether anything about to be drawn reads what's playing - a text or
  /// icon element following a `musik_*`/`media_*` placeholder, or a button
  /// set to send a transport command. Same idea as [_usesLocation]: nothing
  /// pays for a media-session read it never asked for.
  bool _usesMedia() {
    for (final block in PanelBlocksController.instance.value) {
      for (final element in block.elements) {
        if (DataSourcesController.templateNeedsMedia(element.template)) {
          return true;
        }
        if (element.type == WidgetElementType.action &&
            element.actionKind == WidgetActionKind.media) {
          return true;
        }
      }
    }
    return false;
  }

  /// Whether anything about to be drawn needs a position, so that one is
  /// fetched before it is asked for.
  ///
  /// Which placeholders those are is [DataSourcesController]'s to know -
  /// this used to keep its own list of four, which silently left out
  /// sunrise and sunset.
  bool _usesLocation() {
    for (final block in PanelBlocksController.instance.value) {
      for (final element in block.elements) {
        if (DataSourcesController.templateNeedsLocation(element.template)) {
          return true;
        }
      }
    }
    return DataSourcesController.instance.value.any(
      (source) => DataSourcesController.templateNeedsLocation(source.url),
    );
  }

  Future<void> _add(AppStrings s) async {
    final choice = await showAppDialog<PanelBlockType>(
      context: context,
      builder: (context) {
        return SimpleDialog(
          title: Text(s.addBlock),
          children: [
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(PanelBlockType.appRow),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.apps),
                title: Text(s.blockAppRow),
                subtitle: Text(s.blockAppRowTitle),
              ),
            ),
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(PanelBlockType.widget),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.widgets_outlined),
                title: Text(s.blockWidget),
              ),
            ),
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(PanelBlockType.notes),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.sticky_note_2_outlined),
                title: Text(s.blockNotes),
                subtitle: Text(s.blockNotesTitle),
              ),
            ),
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.of(context).pop(PanelBlockType.calendar),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.calendar_month),
                title: Text(s.blockCalendar),
                subtitle: Text(s.blockCalendarTitle),
              ),
            ),
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.of(context).pop(PanelBlockType.notifications),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.notifications_none),
                // Just the name. What the block does, and the part about
                // what it reads and does not keep, is worth a paragraph -
                // and a paragraph in a list you are picking from is only in
                // the way. It is on the block's own screen instead, which is
                // where somebody is actually reading rather than choosing.
                title: Text(s.notifications),
              ),
            ),
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(PanelBlockType.code),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.code),
                title: Text(s.blockCode),
                subtitle: Text(s.blockCodeTitle),
              ),
            ),
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.of(context).pop(PanelBlockType.appWidget),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.dashboard_customize_outlined),
                title: Text(s.blockAppWidget),
                subtitle: Text(s.blockAppWidgetTitle),
              ),
            ),
          ],
        );
      },
    );
    if (choice == null || !mounted) return;

    final controller = PanelBlocksController.instance;
    switch (choice) {
      case PanelBlockType.appRow:
        final block = await controller.addAppRow();
        if (!mounted) return;
        // Straight into the picker: a new row is empty and would otherwise
        // just sit there as a blank strip.
        await _edit(block);
      case PanelBlockType.widget:
        await controller.addWidget(s.blockWidget);
      case PanelBlockType.calendar:
        final block = await controller.addCalendar();
        if (!mounted) return;
        // Straight into settings: this is also where the calendar
        // permission gets asked for the first time.
        await _edit(block);
      case PanelBlockType.notes:
        // Asked for straight away: the card carries the name, so an unnamed
        // note would be an unlabelled box on the panel.
        final name = await showAppDialog<String>(
          context: context,
          builder: (context) => TextPromptDialog(
            title: s.blockNotes,
            label: s.noteName,
            initialValue: s.blockNotes,
            s: s,
          ),
        );
        if (name == null || !mounted) return;
        final block = await controller.addNotes(
          name.trim().isEmpty ? s.blockNotes : name,
        );
        if (!mounted) return;
        // Straight into the note itself - writing in it is the whole point.
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (context) => NoteEditorScreen(blockId: block.id),
          ),
        );
      case PanelBlockType.notifications:
        final block = await controller.addNotifications();
        if (!mounted) return;
        // Straight into settings: this is also where the notification
        // access gets asked for, if it isn't granted yet.
        await _edit(block);
      case PanelBlockType.code:
        // The template picker creates the block, so nothing is added here
        // when it is dismissed - an empty code widget on the panel would be
        // a blank card with no hint where the code goes.
        final block = await createCodeWidget(context, s);
        if (block == null || !mounted) return;
        await _edit(block);
      case PanelBlockType.appWidget:
        // Picked, bound and set up first; nothing lands on the panel if
        // any of that was cancelled. No settings screen afterwards - the
        // widget starts at the height it asks for, which is usually right.
        await addAppWidgetBlock(context, s);
    }
  }

  Future<void> _edit(PanelBlock block) async {
    final builder = switch (block.type) {
      PanelBlockType.appRow => (context) => AppRowSettingsScreen(
        blockId: block.id,
      ),
      PanelBlockType.widget => (context) => WidgetEditorScreen(
        blockId: block.id,
      ),
      PanelBlockType.calendar => (context) => CalendarBlockSettingsScreen(
        blockId: block.id,
      ),
      PanelBlockType.notes => (context) => NoteBlockSettingsScreen(
        blockId: block.id,
      ),
      PanelBlockType.notifications => (context) =>
          NotificationsBlockSettingsScreen(blockId: block.id),
      PanelBlockType.code => (context) => CodeWidgetEditorScreen(
        blockId: block.id,
      ),
      PanelBlockType.appWidget => (context) =>
          AppWidgetBlockSettingsScreen(blockId: block.id),
    };
    await Navigator.of(context).push(MaterialPageRoute(builder: builder));
  }

  String _blockName(PanelBlock block, AppStrings s) {
    if (block.title.trim().isNotEmpty) return block.title;
    return switch (block.type) {
      PanelBlockType.appRow => s.blockAppRowTitle,
      PanelBlockType.widget => s.blockWidget,
      PanelBlockType.calendar => s.blockCalendar,
      PanelBlockType.notes => s.blockNotes,
      PanelBlockType.notifications => s.notifications,
      PanelBlockType.code => s.blockCode,
      PanelBlockType.appWidget => s.blockAppWidget,
    };
  }

  /// What holding a card opens: the things that used to need the editor's
  /// own screen (or a drag) to reach, one tap away.
  Future<void> _showBlockMenu(PanelBlock block, AppStrings s) async {
    final blocks = PanelBlocksController.instance.value;
    final index = blocks.indexWhere((b) => b.id == block.id);
    if (index < 0) return;
    final choice = await showAppBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                _blockName(block, s),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              subtitle: Text(s.blockMenuHint),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(s.editBlock),
              onTap: () => Navigator.of(context).pop('edit'),
            ),
            if (index > 0)
              ListTile(
                leading: const Icon(Icons.arrow_upward),
                title: Text(s.moveUp),
                onTap: () => Navigator.of(context).pop('up'),
              ),
            if (index < blocks.length - 1)
              ListTile(
                leading: const Icon(Icons.arrow_downward),
                title: Text(s.moveDown),
                onTap: () => Navigator.of(context).pop('down'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(s.deleteBlock),
              onTap: () => Navigator.of(context).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    final controller = PanelBlocksController.instance;
    switch (choice) {
      case 'edit':
        await _edit(block);
      case 'up':
        await controller.reorder(index, index - 1);
      case 'down':
        // reorder takes the raw target slot, with the block still counted.
        await controller.reorder(index, index + 2);
      case 'delete':
        // Asked first: a code widget takes its files with it, and a note
        // its text - a mis-tap in a menu may not cost that.
        final confirmed = await showAppDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(s.deleteBlockQuestion),
            content: Text(s.deleteBlockWarning),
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
        if (confirmed == true) await controller.remove(block.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppLanguage>(
      valueListenable: LocaleController.instance,
      builder: (context, language, child) {
        final s = AppStrings(language);
        return GestureDetector(
          // Tapping next to a card puts the keyboard away. Nothing in
          // Flutter does this by itself, so once a card's input field had
          // been tapped there was no way left to get rid of the keyboard.
          //
          // Translucent rather than opaque: a tap that lands on something -
          // a card, a button, the field itself - is that thing's, because
          // its recogniser sits deeper. Only taps on the empty space in
          // between reach this one.
          behavior: HitTestBehavior.translucent,
          onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
          child: Column(
            children: [
              _header(s),
              Expanded(child: _blockList(s)),
            ],
          ),
        );
      },
    );
  }

  Widget _header(AppStrings s) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: widget.onHandleDragStart,
      onVerticalDragUpdate: widget.onHandleDragUpdate,
      onVerticalDragEnd: widget.onHandleDragEnd,
      // A tap anywhere on the bar closes the panel as well. Dragging is the
      // gesture this was built around, but it asks for a 48-pixel strip to
      // be found first - with a mouse that is a real aim, and there was
      // nothing on screen saying the strip was there at all.
      onTap: widget.onCloseRequested,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // The grab bar. Says "this edge moves" without a word, the way
          // every sheet on the phone does.
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: context.design.textSecondary.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Row(
            children: [
              // Opposite the add button: who is active, and one tap to any
              // other user - only once there are others. At most three
              // round icons wide, which keeps it clear of the grab bar in
              // the middle on any phone.
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: UserQuickSwitch(s: s),
              ),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.add),
                tooltip: s.addBlock,
                onPressed: () => _add(s),
              ),
              // Badged rather than plain: this button is the only way into
              // the settings, so it's also the only place an available
              // update can be announced without the panel growing a row of
              // its own.
              UpdateDotBadge(
                child: IconButton(
                  icon: const Icon(Icons.settings),
                  tooltip: s.settings,
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (context) => const SettingsScreen(),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _blockList(AppStrings s) {
    return ValueListenableBuilder<List<PanelBlock>>(
      valueListenable: PanelBlocksController.instance,
      builder: (context, blocks, child) {
        if (blocks.isEmpty) {
          return GestureDetector(
            // Nothing to scroll yet, so the empty area keeps working as a
            // drag handle for the panel.
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: widget.onHandleDragStart,
            onVerticalDragUpdate: widget.onHandleDragUpdate,
            onVerticalDragEnd: widget.onHandleDragEnd,
            child: Center(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: context.design.spaceXl,
                ),
                child: Text(
                  s.emptyPanel,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: context.design.textSecondary),
                ),
              ),
            ),
          );
        }

        // Pushed further up while the list has nothing left to scroll, the
        // panel itself follows the finger out - the controller passes that
        // part of the drag on. See panel_scroll.dart.
        //
        // Pulled down from its top, it loads everything again - see
        // panel_refresh.dart for why that cannot catch the other gestures.
        return PanelPullToRefresh(
          onRefresh: _pullRefresh,
          child: ReorderableListView.builder(
            scrollController: widget.scrollController,
            // A panel with only a card or two has nothing to scroll, and a
            // list with nothing to scroll ignores drags altogether - so the
            // panel could not be pushed up from its cards at all. Always
            // scrollable, the drag arrives and is handed on.
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              context.design.spaceSm,
              0,
              context.design.spaceSm,
              context.design.spaceXl * 0.75,
            ),
            // Own handles: the whole card is the handle, but only after a
            // long press, so ordinary dragging still scrolls the list.
            buildDefaultDragHandles: false,
            itemCount: blocks.length,
            onReorderStart: (_) {
              _reordered = false;
              // The card has come off the panel and is in the hand now -
              // the one moment the long press is felt rather than seen.
              Haptics.fire(HapticEvent.grab);
              // A card being carried around must not leave the keyboard up
              // behind it, and anything the field had focused is one more
              // thing living in the overlay the drag copy goes into.
              FocusManager.instance.primaryFocus?.unfocus();
            },
            onReorderItem: (oldIndex, newIndex) {
              _reordered = true;
              // onReorderItem already accounts for the item being lifted out
              // of the list; the controller expects the raw target slot, so
              // the shift is added back here.
              PanelBlocksController.instance.reorder(
                oldIndex,
                newIndex >= oldIndex ? newIndex + 1 : newIndex,
              );
            },
            onReorderEnd: (index) {
              // Held and released without moving: the menu for that card.
              if (_reordered) return;
              final blocks = PanelBlocksController.instance.value;
              if (index < blocks.length) _showBlockMenu(blocks[index], s);
            },
            itemBuilder: (context, index) {
              final block = blocks[index];
              return ReorderableDelayedDragStartListener(
                key: ValueKey(block.id),
                index: index,
                child: _CardReveal(
                  reveal: widget.reveal,
                  index: index,
                  // Each card its own layer: the reveal moves every card on
                  // every frame of the pull-down, and without this the whole
                  // panel - text, calendar, notes - was painted again for each
                  // of them just to land a few pixels lower.
                  child: RepaintBoundary(
                    child: PanelBlockCard(block: block, s: s),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

/// The cards come down with the panel one after another rather than as one
/// slab: each hangs back a little further than the one above it while the
/// panel is on its way, and they close up into place as it arrives. On the
/// way up they gather the same way.
///
/// Read straight off the panel's position, so it follows the finger exactly
/// and costs nothing once the panel is open - at 1 every offset is zero.
///
/// Always the same wrapper, motion or none, with the offset set to nothing
/// when motion is off: putting the card in and out of a wrapper would give
/// it a new state, and a code widget's page would load again.
class _CardReveal extends StatelessWidget {
  const _CardReveal({
    required this.reveal,
    required this.index,
    required this.child,
  });

  final Animation<double> reveal;
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // The sixth card and below hang back no further: by then they are under
    // the fold, and the spread would only be a gap nobody sees.
    final lag = context.design.motionless
        ? 0.0
        : 14.0 * math.min(index + 1, 6);
    return AnimatedBuilder(
      animation: reveal,
      child: child,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, -lag * (1 - reveal.value)),
        child: child,
      ),
    );
  }
}
