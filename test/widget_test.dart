import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/app/providers.dart';
import 'package:ptmanager/core/secure_store.dart';
import 'package:ptmanager/core/settings.dart';
import 'package:ptmanager/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> pumpApp(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        settingsStoreProvider.overrideWithValue(SettingsStore(preferences)),
        secureStoreProvider.overrideWithValue(InMemorySecureStore()),
      ],
      retry: (retryCount, error) => null,
      child: const PortainerManagerApp(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('starts on the server list when nothing is saved',
      (tester) async {
    await pumpApp(tester);
    expect(find.text('Server profiles'), findsOneWidget);
    expect(find.text('No servers yet'), findsOneWidget);
  });

  testWidgets('the add form switches between password and token login',
      (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byIcon(Icons.add).first);
    await tester.pumpAndSettle();
    expect(find.text('Add server'), findsOneWidget);
    expect(find.text('User name'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);

    await tester.tap(find.text('Access token'));
    await tester.pumpAndSettle();
    expect(find.text('User name'), findsNothing);
    expect(find.widgetWithText(TextField, 'Access token'), findsOneWidget);

    // Saving without a token explains what is missing.
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Home');
    await tester.enterText(
        find.widgetWithText(TextField, 'Address'), 'https://192.168.1.10:9443');
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();
    expect(
      find.text('Paste an access token (it starts with ptr_).',
          skipOffstage: false),
      findsOneWidget,
    );
  });
}
