import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hanneslauncher/panel_refresh.dart';
import 'package:hanneslauncher/panel_scroll.dart';

/// Pulling the panel's list down from the top reloads everything - and
/// nothing else the panel's gestures do may set it off.
void main() {
  // Stands in for the launcher root: the panel's position, 1 fully open,
  // moved by whatever the list hands on.
  late double panel;
  late int refreshes;
  late PanelScrollController controller;
  // Set to hold the refresh open, the way a slow connection would.
  Completer<void>? hold;
  PanelRefreshCancel? lastCancel;

  const screen = 600.0;

  Future<void> pumpPanel(
    WidgetTester tester, {
    required int cards,
    bool holdOpen = false,
  }) async {
    // Made in here rather than in a setUp: a completer from outside the
    // test's fake clock completes on the real one, which pump never waits
    // for.
    hold = holdOpen ? Completer<void>() : null;
    panel = 1;
    refreshes = 0;
    lastCancel = null;
    controller = PanelScrollController(
      onPanelDrag: (delta) => panel = (panel + delta / screen).clamp(0.0, 1.0),
      onPanelRelease: (_) => panel = 1,
      isPanelPulled: () => panel < 1,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PanelPullToRefresh(
            onRefresh: (cancel) async {
              refreshes++;
              lastCancel = cancel;
              await hold?.future;
            },
            child: ListView.builder(
              controller: controller,
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: cards,
              itemBuilder: (context, index) =>
                  SizedBox(height: 100, child: Text('card $index')),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('pulling down from the top refreshes', (tester) async {
    await pumpPanel(tester, cards: 3);
    await tester.fling(find.text('card 0'), const Offset(0, 300), 1000);
    await tester.pumpAndSettle();
    expect(refreshes, 1);
    expect(panel, 1);
  });

  testWidgets('also on a long panel, from its top', (tester) async {
    await pumpPanel(tester, cards: 30);
    await tester.fling(find.text('card 0'), const Offset(0, 300), 1000);
    await tester.pumpAndSettle();
    expect(refreshes, 1);
  });

  testWidgets('scrolling back up into the top does not refresh', (
    tester,
  ) async {
    await pumpPanel(tester, cards: 30);
    controller.jumpTo(400);
    await tester.pump();
    // Starts below the top and runs well past it in the same drag.
    await tester.fling(find.text('card 5'), const Offset(0, 500), 1000);
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
    expect(refreshes, 0);
  });

  testWidgets('pushing the panel up moves the panel, not the refresh', (
    tester,
  ) async {
    await pumpPanel(tester, cards: 3);
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('card 1')),
    );
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -15));
      await tester.pump();
    }
    expect(panel, lessThan(1));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(refreshes, 0);
  });

  testWidgets('pushed up and brought back down past where it started, the '
      'drag stays with the panel', (tester) async {
    await pumpPanel(tester, cards: 3);
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('card 1')),
    );
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    expect(panel, lessThan(1));
    // Changed its mind: all the way back down and a good deal further.
    for (var i = 0; i < 30; i++) {
      await gesture.moveBy(const Offset(0, 20));
      await tester.pump();
    }
    expect(panel, 1);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(refreshes, 0);
    expect(controller.offset, 0);
  });

  group('swiping up while it loads', () {
    Future<void> startRefresh(WidgetTester tester) async {
      await tester.fling(find.text('card 0'), const Offset(0, 300), 1000);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(refreshes, 1);
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    }

    Future<void> swipe(WidgetTester tester, double dy) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('card 1')),
      );
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(Offset(0, dy / 8));
        await tester.pump();
      }
      await gesture.up();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('cancels it and takes the spinner away', (tester) async {
      await pumpPanel(tester, cards: 3, holdOpen: true);
      await startRefresh(tester);
      await swipe(tester, -120);
      expect(lastCancel!.isCancelled, isTrue);
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    });

    testWidgets('on a long panel too', (tester) async {
      await pumpPanel(tester, cards: 30, holdOpen: true);
      await startRefresh(tester);
      await swipe(tester, -120);
      expect(lastCancel!.isCancelled, isTrue);
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    });

    testWidgets('a tap or a swipe down leaves it running', (tester) async {
      await pumpPanel(tester, cards: 3, holdOpen: true);
      await startRefresh(tester);
      await tester.tap(find.text('card 2'));
      await swipe(tester, 120);
      expect(lastCancel!.isCancelled, isFalse);
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);
      hold!.complete();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    });
  });

  group('runPanelRefresh', () {
    test('runs every step and survives one that fails', () async {
      final ran = <String>[];
      await runPanelRefresh(
        steps: [
          () async => ran.add('a'),
          () async => throw StateError('offline'),
          () async => ran.add('c'),
        ],
      );
      expect(ran, ['a', 'c']);
    });

    test('ends as soon as it is cancelled, and starts nothing after', () async {
      final cancel = PanelRefreshCancel();
      final slow = Completer<void>();
      var later = false;
      final run = runPanelRefresh(
        steps: [
          () async {
            await slow.future;
            if (cancel.isCancelled) return;
            later = true;
          },
        ],
        cancel: cancel,
      );
      cancel.cancel();
      await run.timeout(const Duration(seconds: 2));
      slow.complete();
      await Future<void>.delayed(Duration.zero);
      expect(later, isFalse);
    });

    test('does not hold the spinner past its limit', () async {
      final slow = Completer<void>();
      final watch = Stopwatch()..start();
      await runPanelRefresh(
        steps: [() => slow.future],
        spinnerLimit: const Duration(milliseconds: 50),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(slow.isCompleted, isFalse);
    });
  });
}
