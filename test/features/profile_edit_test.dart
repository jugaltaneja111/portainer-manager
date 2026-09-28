import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/app/providers.dart';
import 'package:ptmanager/app/router.dart';
import 'package:ptmanager/core/secure_store.dart';
import 'package:ptmanager/core/settings.dart';
import 'package:ptmanager/data/models/models.dart';
import 'package:ptmanager/data/repositories/profile_repository.dart';
import 'package:ptmanager/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _profile = ServerProfile(
  id: 'p1',
  name: 'Home',
  baseUrl: 'http://192.0.2.1:9000',
  username: 'admin',
);

Future<ProviderContainer> pumpWithProfile(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final store = InMemorySecureStore({ProfileRepository.secretKey('p1'): 'pw'});
  final repository =
      ProfileRepository(secureStore: store, preferences: preferences);
  await repository.saveAll([_profile]);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        settingsStoreProvider.overrideWithValue(SettingsStore(preferences)),
        secureStoreProvider.overrideWithValue(store),
        initialProfilesProvider.overrideWithValue(repository.loadAll()),
      ],
      retry: (retryCount, error) => null,
      child: const PortainerManagerApp(),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
  final container = ProviderScope.containerOf(
      tester.element(find.byType(PortainerManagerApp)));
  final router = container.read(routerProvider);
  router.push('/profiles');
  await tester.pump(const Duration(seconds: 1));
  router.push('/profiles/p1/edit');
  await tester.pump(const Duration(seconds: 1));
  return container;
}

void main() {
  testWidgets('saving an edited server returns to the list', (tester) async {
    final container = await pumpWithProfile(tester);
    expect(find.text('Edit server'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Home 2');
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('Edit server'), findsNothing);
    expect(container.read(profilesProvider).first.name, 'Home 2');
    expect(find.text('Server profiles'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a successful test (last-connected update) keeps the form usable',
      (tester) async {
    final container = await pumpWithProfile(tester);
    // What "Test connection" does after a successful check.
    await container
        .read(profilesProvider.notifier)
        .markConnected('p1', '2.45.1');
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(tester.takeException(), isNull);
    expect(find.text('Edit server'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Renamed');
    expect(find.text('Renamed'), findsOneWidget);
  });
}
