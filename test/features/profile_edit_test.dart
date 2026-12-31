import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/app/providers.dart';
import 'package:ptmanager/app/router.dart';
import 'package:ptmanager/core/access_token.dart';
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

Future<ProviderContainer> pumpWithProfile(
  WidgetTester tester, {
  ServerProfile profile = _profile,
  InMemorySecureStore? secureStore,
}) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final store = secureStore ??
      InMemorySecureStore({ProfileRepository.secretKey('p1'): 'pw'});
  final repository =
      ProfileRepository(secureStore: store, preferences: preferences);
  await repository.saveAll([profile]);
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

const _token =
    AccessServiceToken(clientId: 'id.access', clientSecret: 'cfast_s3cret');

Future<void> _tapSave(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(TextButton, 'Save'));
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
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

  group('Cloudflare Access', () {
    final profile = _profile.copyWith(baseUrl: 'https://ptr.example.com');

    void tall(WidgetTester tester) {
      tester.view.physicalSize = const Size(1200, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    InMemorySecureStore storeWith(AccessServiceToken? token) =>
        InMemorySecureStore({
          ProfileRepository.secretKey('p1'): 'pw',
          if (token != null) ProfileRepository.accessKey('p1'): token.encode(),
        });

    testWidgets('a new token goes to secure storage only', (tester) async {
      tall(tester);
      final store = storeWith(null);
      final container =
          await pumpWithProfile(tester, profile: profile, secureStore: store);
      await tester.tap(find.text('Use a service token'));
      await tester.pump(const Duration(seconds: 1));
      await tester.enterText(find.widgetWithText(TextField, 'Client ID'),
          'CF-Access-Client-Id: id.access');
      await _tapSave(tester);
      expect(find.textContaining('Enter the client secret'), findsOneWidget);

      await tester.enterText(
          find.widgetWithText(TextField, 'Client secret'), ' cfast_s3cret ');
      await _tapSave(tester);
      expect(find.text('Edit server'), findsNothing);
      final saved = AccessServiceToken.decode(
          await store.read(ProfileRepository.accessKey('p1')))!;
      expect(saved.headers, _token.headers);
      expect(await store.read(ProfileRepository.secretKey('p1')), 'pw');

      final preferences = await SharedPreferences.getInstance();
      for (final key in preferences.getKeys()) {
        expect('${preferences.get(key)}', isNot(contains('s3cret')));
        expect('${preferences.get(key)}', isNot(contains('id.access')));
      }
      final connection = await container.read(activeConnectionProvider.future);
      expect(connection!.session.access!.headers, _token.headers);
    });

    testWidgets('other edits keep the stored token, switching off drops it',
        (tester) async {
      tall(tester);
      final store = storeWith(_token);
      final container =
          await pumpWithProfile(tester, profile: profile, secureStore: store);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('id.access'), findsOneWidget);
      expect(find.textContaining('s3cret'), findsNothing);
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Home 2');
      await _tapSave(tester);
      expect(
          await store.read(ProfileRepository.accessKey('p1')), _token.encode());

      container.read(routerProvider).push('/profiles/p1/edit');
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Use a service token'));
      await tester.pump(const Duration(seconds: 1));
      await _tapSave(tester);
      expect(await store.read(ProfileRepository.accessKey('p1')), isNull);
    });

    testWidgets('a plain http address is refused', (tester) async {
      tall(tester);
      final store = storeWith(null);
      await pumpWithProfile(tester, secureStore: store);
      await tester.tap(find.text('Use a service token'));
      await tester.pump(const Duration(seconds: 1));
      await _tapSave(tester);
      expect(find.textContaining('needs an https:// address'), findsOneWidget);
      expect(await store.read(ProfileRepository.accessKey('p1')), isNull);
    });

    test('removing a server removes its token', () async {
      SharedPreferences.setMockInitialValues({});
      final store = storeWith(_token);
      final controller = ProfilesController(
        ProfileRepository(
          secureStore: store,
          preferences: await SharedPreferences.getInstance(),
        ),
        [profile],
      );
      await controller.remove('p1');
      expect(await store.read(ProfileRepository.accessKey('p1')), isNull);
    });
  });
}
