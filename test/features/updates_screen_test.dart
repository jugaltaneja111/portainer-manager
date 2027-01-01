import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/app/providers.dart';
import 'package:ptmanager/core/settings.dart';
import 'package:ptmanager/features/updates/update_entry.dart';
import 'package:ptmanager/features/updates/update_queue.dart';
import 'package:ptmanager/features/updates/updates_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

UpdateEntry _entry(String name, UpdatePhase phase, {String? message}) =>
    UpdateEntry(
      profileId: 'p',
      environmentId: 1,
      containerId: name,
      name: name,
      image: '$name:1',
      oldImageId: 'i',
      wasRunning: true,
      requestedAt: DateTime.now(),
      phase: phase,
      message: message,
      newId: phase == UpdatePhase.done ? '$name-new' : null,
      finishedAt: DateTime.now(),
    );

void main() {
  Future<void> show(WidgetTester tester, List<UpdateEntry> entries) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(SettingsStore(preferences)),
          currentUpdatesProvider.overrideWithValue(entries),
        ],
        retry: (retryCount, error) => null,
        child: const MaterialApp(home: UpdatesScreen()),
      ),
    );
    await tester.pump();
  }

  testWidgets('says that the app can be closed, and what is going on',
      (tester) async {
    await show(tester, [
      _entry('web', UpdatePhase.running),
      _entry('db', UpdatePhase.done),
      _entry('api', UpdatePhase.failed, message: 'manifest unknown'),
    ]);
    expect(find.textContaining('You can close the app'), findsOneWidget);
    expect(find.textContaining('Downloading the new image'), findsOneWidget);
    expect(find.textContaining('Updated just now'), findsOneWidget);
    expect(find.textContaining('manifest unknown'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('sums up when everything has ended', (tester) async {
    await show(tester, [
      _entry('db', UpdatePhase.done),
      _entry('api', UpdatePhase.failed, message: 'manifest unknown'),
    ]);
    expect(find.text('Finished: 1 updated, 1 not updated.'), findsOneWidget);
    expect(find.textContaining('You can close the app'), findsNothing);
  });

  testWidgets('has an empty state', (tester) async {
    await show(tester, const []);
    expect(find.text('No updates'), findsOneWidget);
  });
}
