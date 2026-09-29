import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppThemeSetting { system, light, dark }

extension AppThemeSettingX on AppThemeSetting {
  ThemeMode get themeMode => switch (this) {
        AppThemeSetting.system => ThemeMode.system,
        AppThemeSetting.light => ThemeMode.light,
        AppThemeSetting.dark => ThemeMode.dark,
      };

  String get label => switch (this) {
        AppThemeSetting.system => 'System',
        AppThemeSetting.light => 'Light',
        AppThemeSetting.dark => 'Dark',
      };
}

const List<Duration> kRefreshOptions = [
  Duration(seconds: 5),
  Duration(seconds: 10),
  Duration(seconds: 30),
  Duration(minutes: 1),
  Duration(minutes: 5),
  Duration.zero,
];

const List<int> kLogTailOptions = [100, 500, 1000, 5000];

String describeInterval(Duration duration) {
  if (duration == Duration.zero) return 'Off';
  if (duration.inSeconds < 60) return '${duration.inSeconds}s';
  return '${duration.inMinutes}m';
}

class AppSettings {
  const AppSettings({
    this.theme = AppThemeSetting.system,
    this.autoRefresh = const Duration(seconds: 10),
    this.activeProfileId,
    this.activeEnvironments = const {},
    this.logTail = 500,
    this.logTimestamps = false,
    this.healthAlerts = true,
    this.imageUpdateChecks = true,
  });

  final AppThemeSetting theme;

  /// How often lists and the dashboard refresh while they are visible.
  final Duration autoRefresh;
  final String? activeProfileId;

  /// Selected environment id per server profile id.
  final Map<String, int> activeEnvironments;
  final int logTail;
  final bool logTimestamps;
  final bool healthAlerts;

  /// Ask registries whether containers' images have newer versions.
  final bool imageUpdateChecks;

  int? environmentFor(String? profileId) =>
      profileId == null ? null : activeEnvironments[profileId];

  AppSettings copyWith({
    AppThemeSetting? theme,
    Duration? autoRefresh,
    String? activeProfileId,
    bool clearActiveProfile = false,
    Map<String, int>? activeEnvironments,
    int? logTail,
    bool? logTimestamps,
    bool? healthAlerts,
    bool? imageUpdateChecks,
  }) {
    return AppSettings(
      theme: theme ?? this.theme,
      autoRefresh: autoRefresh ?? this.autoRefresh,
      activeProfileId:
          clearActiveProfile ? null : (activeProfileId ?? this.activeProfileId),
      activeEnvironments: activeEnvironments ?? this.activeEnvironments,
      logTail: logTail ?? this.logTail,
      logTimestamps: logTimestamps ?? this.logTimestamps,
      healthAlerts: healthAlerts ?? this.healthAlerts,
      imageUpdateChecks: imageUpdateChecks ?? this.imageUpdateChecks,
    );
  }
}

class SettingsStore {
  SettingsStore(this._prefs);

  final SharedPreferences _prefs;

  SharedPreferences get preferences => _prefs;

  static const _themeKey = 'settings.theme';
  static const _autoRefreshKey = 'settings.autoRefreshSeconds';
  static const _activeProfileKey = 'settings.activeProfileId';
  static const _activeEnvironmentsKey = 'settings.activeEnvironments';
  static const _logTailKey = 'settings.logTail';
  static const _logTimestampsKey = 'settings.logTimestamps';
  static const _healthAlertsKey = 'settings.healthAlerts';
  static const _imageUpdateChecksKey = 'settings.imageUpdateChecks';

  AppSettings load() {
    final environments = <String, int>{};
    try {
      final raw = _prefs.getString(_activeEnvironmentsKey);
      if (raw != null) {
        (jsonDecode(raw) as Map).forEach((key, value) {
          if (value is int) environments[key.toString()] = value;
        });
      }
    } catch (_) {
      // A corrupt value only loses the remembered environment.
    }
    return AppSettings(
      theme: AppThemeSetting.values.firstWhere(
        (value) => value.name == _prefs.getString(_themeKey),
        orElse: () => AppThemeSetting.system,
      ),
      autoRefresh: Duration(seconds: _prefs.getInt(_autoRefreshKey) ?? 10),
      activeProfileId: _prefs.getString(_activeProfileKey),
      activeEnvironments: environments,
      logTail: _prefs.getInt(_logTailKey) ?? 500,
      logTimestamps: _prefs.getBool(_logTimestampsKey) ?? false,
      healthAlerts: _prefs.getBool(_healthAlertsKey) ?? true,
      imageUpdateChecks: _prefs.getBool(_imageUpdateChecksKey) ?? true,
    );
  }

  Future<void> save(AppSettings settings) async {
    await _prefs.setString(_themeKey, settings.theme.name);
    await _prefs.setInt(_autoRefreshKey, settings.autoRefresh.inSeconds);
    await _prefs.setString(
      _activeEnvironmentsKey,
      jsonEncode(settings.activeEnvironments),
    );
    await _prefs.setInt(_logTailKey, settings.logTail);
    await _prefs.setBool(_logTimestampsKey, settings.logTimestamps);
    await _prefs.setBool(_healthAlertsKey, settings.healthAlerts);
    await _prefs.setBool(_imageUpdateChecksKey, settings.imageUpdateChecks);
    if (settings.activeProfileId == null) {
      await _prefs.remove(_activeProfileKey);
    } else {
      await _prefs.setString(_activeProfileKey, settings.activeProfileId!);
    }
  }
}

class SettingsController extends StateNotifier<AppSettings> {
  SettingsController(this._store) : super(_store.load());

  final SettingsStore _store;

  Future<void> _update(AppSettings settings) async {
    state = settings;
    await _store.save(settings);
  }

  Future<void> setTheme(AppThemeSetting theme) =>
      _update(state.copyWith(theme: theme));

  Future<void> setAutoRefresh(Duration duration) =>
      _update(state.copyWith(autoRefresh: duration));

  Future<void> setLogTail(int lines) => _update(state.copyWith(logTail: lines));

  Future<void> setLogTimestamps(bool value) =>
      _update(state.copyWith(logTimestamps: value));

  Future<void> setHealthAlerts(bool value) =>
      _update(state.copyWith(healthAlerts: value));

  Future<void> setImageUpdateChecks(bool value) =>
      _update(state.copyWith(imageUpdateChecks: value));

  Future<void> setActiveProfile(String? profileId) => _update(
        profileId == null
            ? state.copyWith(clearActiveProfile: true)
            : state.copyWith(activeProfileId: profileId),
      );

  Future<void> setActiveEnvironment(String profileId, int? environmentId) {
    final next = Map<String, int>.of(state.activeEnvironments);
    if (environmentId == null) {
      next.remove(profileId);
    } else {
      next[profileId] = environmentId;
    }
    return _update(state.copyWith(activeEnvironments: next));
  }
}
