import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../data/models/models.dart';

enum UpdatePhase {
  /// Its turn has not come. Only when the app itself runs the updates.
  waiting,
  running,
  done,
  failed,
}

/// How far a running update looks from the outside, when Portainer's own
/// answer can't be seen any more.
enum UpdateStage {
  /// The container is as it was: downloading, or failed and put back.
  untouched,

  /// The new image is there, the container has not been replaced yet.
  downloaded,

  /// Stopped under its own name.
  stopped,

  /// Renamed to `<name>-old`; the new one does not exist yet.
  parked,

  /// Old and new exist side by side.
  replacing,
}

const Object _keep = Object();

/// One container's image update, kept until the user clears it.
class UpdateEntry {
  const UpdateEntry({
    required this.profileId,
    required this.environmentId,
    required this.containerId,
    required this.name,
    required this.image,
    required this.oldImageId,
    required this.wasRunning,
    required this.requestedAt,
    this.startedAt,
    this.restartCount = 0,
    this.stopTimeout = 10,
    this.phase = UpdatePhase.running,
    this.stage,
    this.stageSince,
    this.progress,
    this.message,
    this.newId,
    this.finishedAt,
    this.inferred = false,
  });

  final String profileId;
  final int environmentId;

  /// The container as it was before the update.
  final String containerId;
  final String name;

  /// What to pull, e.g. `nginx:alpine`.
  final String image;
  final String oldImageId;
  final bool wasRunning;
  final DateTime requestedAt;

  /// When the old container last started, by the server's clock. A later start
  /// means that Portainer stopped it and brought it back.
  final DateTime? startedAt;
  final int restartCount;

  /// Seconds the container may take to stop.
  final int stopTimeout;

  final UpdatePhase phase;
  final UpdateStage? stage;
  final DateTime? stageSince;

  /// Not stored: what it is doing right now.
  final String? progress;

  /// Why it failed, or what to know although it worked.
  final String? message;
  final String? newId;
  final DateTime? finishedAt;

  /// The failure was worked out from the container list, because Portainer's
  /// answer was missed. A later look may still find the update done.
  final bool inferred;

  String get key => '$profileId/$environmentId/$containerId';

  bool get isActive =>
      phase == UpdatePhase.running || phase == UpdatePhase.waiting;

  bool get needsAttention => phase == UpdatePhase.failed || message != null;

  UpdateEntry copyWith({
    UpdatePhase? phase,
    Object? stage = _keep,
    Object? stageSince = _keep,
    Object? progress = _keep,
    Object? message = _keep,
    String? newId,
    Object? finishedAt = _keep,
    bool? inferred,
  }) =>
      UpdateEntry(
        profileId: profileId,
        environmentId: environmentId,
        containerId: containerId,
        name: name,
        image: image,
        oldImageId: oldImageId,
        wasRunning: wasRunning,
        requestedAt: requestedAt,
        startedAt: startedAt,
        restartCount: restartCount,
        stopTimeout: stopTimeout,
        phase: phase ?? this.phase,
        stage: identical(stage, _keep) ? this.stage : stage as UpdateStage?,
        stageSince: identical(stageSince, _keep)
            ? this.stageSince
            : stageSince as DateTime?,
        progress:
            identical(progress, _keep) ? this.progress : progress as String?,
        message: identical(message, _keep) ? this.message : message as String?,
        newId: newId ?? this.newId,
        finishedAt: identical(finishedAt, _keep)
            ? this.finishedAt
            : finishedAt as DateTime?,
        inferred: inferred ?? this.inferred,
      );

  /// In [stage] since [now], or since earlier if it already was.
  UpdateEntry at(UpdateStage stage, DateTime now) => this.stage == stage
      ? this
      : copyWith(stage: stage, stageSince: now, progress: null);

  Duration inStage(DateTime now) =>
      stageSince == null ? Duration.zero : now.difference(stageSince!);

  UpdateEntry done(String newId, DateTime now, {String? message}) => copyWith(
        phase: UpdatePhase.done,
        newId: newId,
        message: message,
        progress: null,
        finishedAt: now,
        inferred: false,
      );

  UpdateEntry failed(String message, DateTime now, {bool inferred = false}) =>
      copyWith(
        phase: UpdatePhase.failed,
        message: message,
        progress: null,
        finishedAt: now,
        inferred: inferred,
      );

  Map<String, dynamic> toJson() => {
        'profileId': profileId,
        'environmentId': environmentId,
        'containerId': containerId,
        'name': name,
        'image': image,
        'oldImageId': oldImageId,
        'wasRunning': wasRunning,
        'requestedAt': requestedAt.toUtc().toIso8601String(),
        if (startedAt != null)
          'startedAt': startedAt!.toUtc().toIso8601String(),
        'restartCount': restartCount,
        'stopTimeout': stopTimeout,
        'phase': phase.name,
        if (stage != null) 'stage': stage!.name,
        if (stageSince != null)
          'stageSince': stageSince!.toUtc().toIso8601String(),
        if (message != null) 'message': message,
        if (newId != null) 'newId': newId,
        if (finishedAt != null)
          'finishedAt': finishedAt!.toUtc().toIso8601String(),
        'inferred': inferred,
      };

  factory UpdateEntry.fromJson(Map<String, dynamic> json) => UpdateEntry(
        profileId: asString(json['profileId']),
        environmentId: asInt(json['environmentId']),
        containerId: asString(json['containerId']),
        name: asString(json['name']),
        image: asString(json['image']),
        oldImageId: asString(json['oldImageId']),
        wasRunning: asBool(json['wasRunning'], true),
        requestedAt: asDate(json['requestedAt']) ??
            DateTime.fromMillisecondsSinceEpoch(0),
        startedAt: asDate(json['startedAt']),
        restartCount: asInt(json['restartCount']),
        stopTimeout: asInt(json['stopTimeout'], 10),
        phase: UpdatePhase.values.asNameMap()[json['phase']] ??
            UpdatePhase.running,
        stage: UpdateStage.values.asNameMap()[json['stage']],
        stageSince: asDate(json['stageSince']),
        message: asTrimmedOrNull(json['message']),
        newId: asTrimmedOrNull(json['newId']),
        finishedAt: asDate(json['finishedAt']),
        inferred: asBool(json['inferred']),
      );
}

/// Keeps the updates on the phone, so that the app can tell what became of
/// them after it was closed. Names and ids only, no secrets.
class UpdateJournal {
  const UpdateJournal(this._preferences);

  final SharedPreferences _preferences;

  static const String _key = 'updates.journal';
  static const Duration _keepDone = Duration(days: 1);
  static const Duration _keepAny = Duration(days: 7);

  List<UpdateEntry> load({DateTime? now}) {
    final time = now ?? DateTime.now();
    final entries = <UpdateEntry>[];
    try {
      final raw = _preferences.getString(_key);
      if (raw == null) return entries;
      for (final item in jsonDecode(raw) as List) {
        final entry = UpdateEntry.fromJson(asMap(item));
        final age = time.difference(entry.requestedAt);
        if (age > _keepAny) continue;
        if (entry.phase == UpdatePhase.done && age > _keepDone) continue;
        entries.add(
          entry.phase == UpdatePhase.waiting
              ? entry.failed(
                  'The app was closed before its turn, so nothing was changed.',
                  time,
                )
              : entry,
        );
      }
    } catch (_) {
      // A corrupt value only loses the history.
    }
    return entries;
  }

  Future<void> save(List<UpdateEntry> entries) => _preferences.setString(
        _key,
        jsonEncode([for (final entry in entries) entry.toJson()]),
      );
}
