import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/providers.dart';
import 'app/router.dart';
import 'app/theme.dart';
import 'core/app_info.dart';
import 'core/secure_store.dart';
import 'core/settings.dart';
import 'data/repositories/profile_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final preferences = await SharedPreferences.getInstance();
  final secureStore = FlutterSecureStore();
  final repository = ProfileRepository(
    secureStore: secureStore,
    preferences: preferences,
  );
  final profiles = repository.loadAll();

  runApp(
    ProviderScope(
      overrides: [
        settingsStoreProvider.overrideWithValue(SettingsStore(preferences)),
        secureStoreProvider.overrideWithValue(secureStore),
        initialProfilesProvider.overrideWithValue(profiles),
      ],
      // Riverpod 3 retries failed providers by default. A wrong password or an
      // offline server should surface immediately, and every screen already
      // offers pull-to-refresh and a retry button.
      retry: (retryCount, error) => null,
      child: const PortainerManagerApp(),
    ),
  );
}

class PortainerManagerApp extends ConsumerWidget {
  const PortainerManagerApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(settingsProvider.select((s) => s.theme));
    final router = ref.watch(routerProvider);

    return MaterialApp.router(
      title: kAppName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: theme.themeMode,
      routerConfig: router,
      scaffoldMessengerKey: scaffoldMessengerKey,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en')],
    );
  }
}
