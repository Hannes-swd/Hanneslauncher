import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hanneslauncher/clock_ticker.dart';
import 'package:hanneslauncher/clock_widget.dart';
import 'package:hanneslauncher/folders_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('the clock ticks, pauses only while hidden and resumes at once',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Center(child: DigitalClock()))),
    );
    expect(ClockTicker.instance.debugIsRunning, isTrue);

    // Notification shade pulled down: the clock is still visible behind it.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(ClockTicker.instance.debugIsRunning, isTrue);

    // Another app on top, screen off: nothing to draw for.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(ClockTicker.instance.debugIsRunning, isFalse);

    // Back on the home screen: running again straight away.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(ClockTicker.instance.debugIsRunning, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(ClockTicker.instance.debugIsRunning, isTrue);

    await tester.pump(const Duration(seconds: 2));
    expect(ClockTicker.instance.debugIsRunning, isTrue);

    // Gone from the screen: no timer left behind.
    await tester.pumpWidget(const SizedBox());
    expect(ClockTicker.instance.debugIsRunning, isFalse);
  });

  test('a second load waits for the first instead of seeing nothing',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({
      'folders': [
        jsonEncode({'id': 'f1', 'name': 'Spiele', 'itemKeys': <String>[]}),
      ],
    });
    final folders = FoldersController.instance;
    folders.debugResetLoadedForTest();
    final first = folders.load();
    // Before the first read has had a chance to finish.
    await folders.load();
    expect(folders.value, isNotEmpty);
    await first;
  });
}
