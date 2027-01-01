import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/errors.dart';
import '../../core/formatters.dart';
import '../../data/api/docker_api.dart';
import '../../data/models/models.dart';
import '../containers/container_deployer.dart';
import '../containers/container_updater.dart';
import 'update_entry.dart';

/// Where updates run: one environment of one saved server.
class UpdateScope {
  const UpdateScope({
    required this.profileId,
    required this.docker,
    required this.portainerDownloads,
  });

  final String profileId;
  final DockerApi docker;

  /// Portainer can download the images itself, however long that takes. Over
  /// TCP or an agent it gives up after 60 seconds, so the app has to do it.
  final bool portainerDownloads;

  bool owns(UpdateEntry entry) =>
      entry.profileId == profileId &&
      entry.environmentId == docker.environmentId;
}

class UpdateQueueState {
  const UpdateQueueState({
    this.entries = const [],
    this.handingOver = false,
    this.unconfirmed = false,
    this.needsApp = false,
    this.error,
  });

  final List<UpdateEntry> entries;

  /// Requests are on their way to Portainer: leaving now could lose some.
  final bool handingOver;

  /// The server went quiet during that, so some may not have arrived.
  final bool unconfirmed;

  /// The app itself works through the list, so it has to stay open.
  final bool needsApp;

  /// Why the last list could not be started at all.
  final Object? error;

  UpdateQueueState copyWith({
    List<UpdateEntry>? entries,
    bool? handingOver,
    bool? unconfirmed,
    bool? needsApp,
    Object? error,
    bool clearError = false,
  }) =>
      UpdateQueueState(
        entries: entries ?? this.entries,
        handingOver: handingOver ?? this.handingOver,
        unconfirmed: unconfirmed ?? this.unconfirmed,
        needsApp: needsApp ?? this.needsApp,
        error: clearError ? null : (error ?? this.error),
      );
}

class UpdateTimings {
  const UpdateTimings({
    this.look = const Duration(seconds: 4),
    this.handOver = const Duration(seconds: 20),
    this.replace = const Duration(seconds: 90),
    this.stuck = const Duration(minutes: 3),
    this.settle = const Duration(seconds: 15),
  });

  /// Between two looks at the container list while something is running.
  final Duration look;

  /// How long to wait until every request has left the phone.
  final Duration handOver;

  /// From the image being there to the container being replaced, on top of
  /// the time the container may take to stop.
  final Duration replace;

  /// How long a container may stay half replaced.
  final Duration stuck;

  /// How long a new container is watched after the update.
  final Duration settle;
}

/// Updates containers without needing the app to stay open.
///
/// Portainer's own "recreate" can pull the image, replace the container and
/// put the original back when the new one doesn't start, and it finishes even
/// when the caller is gone. So the whole list is handed to it at once. What
/// became of each one comes from Portainer's answer if the app is still there
/// to hear it, and otherwise from the containers themselves the next time the
/// app is open.
class UpdateQueue extends StateNotifier<UpdateQueueState> {
  UpdateQueue({
    required UpdateJournal journal,
    required Future<UpdateScope?> Function() scope,
    void Function()? onFinished,
    this.timings = const UpdateTimings(),
    DateTime Function()? clock,
  })  : _journal = journal,
        _scope = scope,
        _onFinished = onFinished,
        _clock = clock ?? DateTime.now,
        super(UpdateQueueState(entries: journal.load()));

  final UpdateJournal _journal;
  final Future<UpdateScope?> Function() _scope;
  final void Function()? _onFinished;
  final DateTime Function() _clock;
  final UpdateTimings timings;

  /// Entries whose answer from Portainer may still arrive.
  final Set<String> _answering = {};

  /// Entries the app is working on itself.
  final Set<String> _attended = {};

  /// Images whose download is being followed.
  final Map<String, CancelToken> _following = {};

  Timer? _timer;

  /// The look going on right now.
  Object? _looking;
  int _handingOver = 0;
  bool _foreground = true;

  @override
  void dispose() {
    _timer?.cancel();
    _stopFollowing();
    super.dispose();
  }

  // ---- state ----

  UpdateEntry? _find(String key) =>
      state.entries.where((entry) => entry.key == key).firstOrNull;

  Future<void> _put(UpdateEntry entry) async {
    if (!mounted) return;
    final before = _find(entry.key);
    if (before == null || identical(before, entry)) return;
    state = state.copyWith(entries: [
      for (final other in state.entries) other.key == entry.key ? entry : other,
    ]);
    if (before.isActive && !entry.isActive) _onFinished?.call();
    await _save();
  }

  Future<void> _save() => _journal.save(state.entries);

  /// Forgets everything that has ended.
  Future<void> clearFinished() async {
    state = state.copyWith(
      entries: state.entries.where((entry) => entry.isActive).toList(),
      clearError: true,
    );
    await _save();
  }

  // ---- starting ----

  /// Pulls the newest image of each container and replaces it. Never throws;
  /// see [UpdateQueueState.error].
  Future<void> start(Iterable<String> containerIds) async {
    if (!mounted) return;
    _handingOver++;
    state = state.copyWith(
      handingOver: true,
      unconfirmed: false,
      clearError: true,
    );
    try {
      final scope = await _scope();
      if (scope == null) throw AppError.noEnvironment();
      final present = await scope.docker.containers();
      final images = await scope.docker.images();
      final prepared = await Future.wait([
        for (final id in containerIds) _prepare(scope, id, present, images),
      ]);
      if (!mounted) return;
      final fresh = [
        for (final item in prepared)
          if (item != null) item,
      ];
      if (fresh.isEmpty) return;
      final names = {for (final item in fresh) item.entry.name};
      state = state.copyWith(entries: [
        for (final item in fresh) item.entry,
        // An older result of the same container is out of date now.
        for (final entry in state.entries)
          if (!(scope.owns(entry) && names.contains(entry.name))) entry,
      ]);
      // Written down first: the app may be gone a moment later.
      await _save();
      final ready = [
        for (final item in fresh)
          if (item.entry.isActive) item,
      ];
      if (scope.portainerDownloads) {
        await _handOver(scope, [
          for (final item in ready)
            if (!item.last) item.entry,
        ]);
        // The proxy, tunnel or DNS server goes last, once Portainer has all
        // the others: replacing it can cut the app off.
        await _handOver(scope, [
          for (final item in ready)
            if (item.last) item.entry,
        ]);
      } else {
        unawaited(_attend(scope, [
          for (final item in ready) item.entry,
        ]));
      }
    } catch (error) {
      if (mounted) state = state.copyWith(error: error);
    } finally {
      _handingOver--;
      if (mounted) {
        state = state.copyWith(handingOver: _handingOver > 0);
        _schedule();
      }
    }
  }

  /// Starts a failed one again, under whatever id it has now.
  Future<void> retry(UpdateEntry entry) async {
    var id = entry.containerId;
    try {
      final scope = await _scope();
      if (scope == null || !scope.owns(entry)) return;
      final present = await scope.docker.containers();
      id = present.where((c) => c.name == entry.name).firstOrNull?.id ?? id;
    } catch (_) {
      // [start] reports what is wrong.
    }
    await start([id]);
  }

  /// Checks that Portainer can replace this one without losing it, and notes
  /// what it looks like now. Null when it is being updated already.
  Future<({UpdateEntry entry, bool last})?> _prepare(
    UpdateScope scope,
    String id,
    List<ContainerSummary> present,
    List<ImageSummary> images,
  ) async {
    final now = _clock();
    final listed = present.where((c) => c.id == id).firstOrNull;
    final known = state.entries
        .where((e) => scope.owns(e) && e.containerId == id)
        .firstOrNull;
    if (known != null && known.isActive) return null;

    UpdateEntry blank(ContainerDetails? details) => UpdateEntry(
          profileId: scope.profileId,
          environmentId: scope.docker.environmentId,
          containerId: id,
          name: details?.name ?? listed?.name ?? known?.name ?? shortId(id),
          // The list shows a bare id once a tag has moved; inspect has the
          // name.
          image: details?.image ?? listed?.image ?? known?.image ?? '',
          // What the tag points to, from the same list it is compared with
          // later. Inspect may give another kind of id for the same image.
          oldImageId:
              details == null ? '' : _localImage(images, details.image) ?? '',
          wasRunning: details?.running ?? false,
          requestedAt: now,
          startedAt: details?.startedAt,
          restartCount: details?.restartCount ?? 0,
          stopTimeout: asInt(details?.config['StopTimeout'], 10),
          phase: scope.portainerDownloads
              ? UpdatePhase.running
              : UpdatePhase.waiting,
        );

    final ContainerDetails details;
    try {
      details = await scope.docker.inspectContainer(id);
    } catch (error) {
      return (
        entry: blank(null).failed(
          'Nothing was changed. ${_text(error)}',
          now,
        ),
        last: false,
      );
    }
    final entry = blank(details);
    final reason = _refusal(details, present);
    return (
      entry: reason == null ? entry : entry.failed(reason, now),
      last: ContainerDeployer.mayCarryConnection(details) ||
          ContainerDeployer.mayResolveNames(details),
    );
  }

  static String? _localImage(List<ImageSummary> images, String reference) =>
      images
          .where((image) =>
              image.tags.any((tag) => sameImageReference(tag, reference)))
          .firstOrNull
          ?.id;

  /// The cases in which Portainer's recreate would leave a container stopped
  /// or gone.
  static String? _refusal(
    ContainerDetails details,
    List<ContainerSummary> present,
  ) {
    if (details.isPortainer) {
      return 'Portainer can\'t update itself. Update it from the host.';
    }
    if (asBool(details.hostConfig['AutoRemove'])) {
      return 'Nothing was changed. This container deletes itself when it '
          'stops (--rm), so a failed update could not bring it back. Use '
          'Duplicate / edit and keep its name instead.';
    }
    final parked = '${details.name}-old';
    if (present.any((c) => c.name == parked)) {
      return 'Nothing was changed. Portainer needs the name $parked for the '
          'swap, and another container has it. Rename or remove that one, '
          'then try again.';
    }
    return null;
  }

  /// Sends every request at once and returns when Portainer should have them.
  Future<void> _handOver(UpdateScope scope, List<UpdateEntry> entries) async {
    if (entries.isEmpty) return;
    try {
      await Future.wait([for (final entry in entries) _send(scope, entry)])
          .timeout(timings.handOver);
      // A whole round trip on the same way, so the requests got through too.
      await scope.docker.containers().timeout(timings.handOver);
    } catch (_) {
      // Looking at the containers later decides.
      if (mounted) state = state.copyWith(unconfirmed: true);
    }
  }

  /// Completes once the request has left the phone or failed; the answer is
  /// dealt with whenever it comes.
  Future<void> _send(UpdateScope scope, UpdateEntry entry) {
    final left = Completer<void>();
    var sent = false;
    _answering.add(entry.key);
    unawaited(() async {
      try {
        final created = await scope.docker.recreateContainer(
          entry.containerId,
          pullImage: true,
          onSent: () {
            sent = true;
            if (!left.isCompleted) left.complete();
          },
        );
        await _settle(entry.key, (e) => e.done(created.id, _clock()));
      } catch (error) {
        if (!sent && _neverLeft(error)) {
          await _settle(
            entry.key,
            (e) => e.failed(
              'The request didn\'t reach the server, so nothing was changed. '
              '${_text(error)}',
              _clock(),
            ),
          );
        } else if (isPortainersAnswer(error)) {
          await _settle(entry.key, (e) => e.failed(_text(error), _clock()));
        }
        // Anything else: nobody heard the answer, and Portainer carries on.
      } finally {
        _answering.remove(entry.key);
        if (!left.isCompleted) left.complete();
        _schedule();
      }
    }());
    return left.future;
  }

  /// Portainer's word beats whatever was worked out meanwhile.
  Future<void> _settle(
    String key,
    UpdateEntry Function(UpdateEntry entry) result,
  ) async {
    final entry = _find(key);
    if (entry == null || entry.phase == UpdatePhase.done) return;
    await _put(result(entry));
  }

  static bool _neverLeft(Object error) =>
      error is! AppError || error.statusCode == null;

  /// Portainer (not a proxy in front of it) said no.
  static bool isPortainersAnswer(Object error) {
    if (error is! AppError) return false;
    if (error.kind == AppErrorKind.accessLogin) return true;
    final status = error.statusCode ?? 0;
    if (status >= 400 && status < 500) return status != 408 && status != 499;
    final cause = error.cause;
    final data = cause is DioException ? cause.response?.data : null;
    return status >= 500 && data is Map && data['message'] is String;
  }

  static String _text(Object error) =>
      error is AppError ? error.message : error.toString();

  /// For environments where Portainer can't wait for a long download: the app
  /// downloads, one container after another.
  Future<void> _attend(UpdateScope scope, List<UpdateEntry> entries) async {
    _attended.addAll(entries.map((entry) => entry.key));
    state = state.copyWith(needsApp: true);
    final updater = ContainerUpdater(scope.docker);
    for (final entry in entries) {
      if (!mounted) return;
      final key = entry.key;
      await _settle(key, (e) => e.copyWith(phase: UpdatePhase.running));
      try {
        final id = await updater.recreate(
          entry.containerId,
          pullImage: true,
          onStatus: (text) {
            final current = _find(key);
            if (current != null) _show(current.copyWith(progress: text));
          },
        );
        await _settle(key, (e) => e.done(id, _clock()));
      } catch (error) {
        final unknown = error is AppError && error.kind == AppErrorKind.timeout;
        if (!unknown) {
          await _settle(key, (e) => e.failed(_text(error), _clock()));
        }
      }
      _attended.remove(key);
    }
    if (!mounted) return;
    state = state.copyWith(needsApp: _attended.isNotEmpty);
    _schedule();
  }

  /// Progress only: on screen, but not worth writing down.
  void _show(UpdateEntry entry) {
    if (!mounted) return;
    state = state.copyWith(entries: [
      for (final other in state.entries) other.key == entry.key ? entry : other,
    ]);
  }

  // ---- finding out what happened ----

  /// Call with false when the app goes to the background. iOS then freezes
  /// it, and the open connections are lost without notice.
  void setForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (foreground) {
      _answering.clear();
      _looking = null;
      _stopFollowing();
      unawaited(look());
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _stopFollowing() {
    for (final token in _following.values) {
      token.cancel();
    }
    _following.clear();
  }

  bool _isWatched(UpdateEntry entry) =>
      entry.phase == UpdatePhase.running ||
      (entry.phase == UpdatePhase.done &&
          entry.finishedAt != null &&
          _clock().difference(entry.finishedAt!) < timings.settle);

  void _schedule() {
    if (!mounted || !_foreground || _timer != null) return;
    if (!state.entries.any(_isWatched)) return;
    _timer = Timer(timings.look, () {
      _timer = null;
      unawaited(look());
    });
  }

  /// Compares the unfinished updates with the containers on the server.
  Future<void> look() async {
    if (_looking != null || !mounted) return;
    final interesting = state.entries.any((entry) =>
        _isWatched(entry) ||
        (entry.phase == UpdatePhase.failed && entry.inferred));
    if (!interesting) return;
    final turn = _looking = Object();
    var again = false;
    try {
      final scope = await _scope();
      if (scope == null) return;
      // Updates of another server wait until it is selected again.
      final mine = state.entries.where(scope.owns).toList();
      again = mine.any(_isWatched);
      final containers = await scope.docker.containers();
      if (state.unconfirmed && _handingOver == 0) {
        state = state.copyWith(unconfirmed: false);
      }
      for (final entry in mine) {
        if (_attended.contains(entry.key)) continue;
        var next = judgeUpdate(entry, containers, _clock(), timings);
        if (next.phase == UpdatePhase.running &&
            !_answering.contains(entry.key) &&
            (next.stage == UpdateStage.untouched ||
                next.stage == UpdateStage.downloaded ||
                next.stage == UpdateStage.stopped)) {
          next = await _examine(scope, next);
        }
        if (!identical(_looking, turn)) return;
        final current = _find(entry.key);
        // Portainer may have answered while we looked.
        if (current == null || current.phase != entry.phase) continue;
        if (next.stage == current.stage) {
          next = next.copyWith(progress: current.progress);
        }
        if (!next.isActive) next = next.copyWith(progress: null);
        if (_differs(current, next)) await _put(next);
      }
    } catch (_) {
      // Out of reach for now, for example while the proxy is being replaced.
    } finally {
      if (identical(_looking, turn)) {
        _looking = null;
        if (again) _schedule();
      }
    }
  }

  static bool _differs(UpdateEntry a, UpdateEntry b) =>
      a.phase != b.phase ||
      a.stage != b.stage ||
      a.message != b.message ||
      a.newId != b.newId;

  /// A closer look at a container that still has its own name.
  Future<UpdateEntry> _examine(UpdateScope scope, UpdateEntry entry) async {
    final ContainerDetails details;
    try {
      details = await scope.docker.inspectContainer(entry.containerId);
    } on AppError catch (error) {
      if (error.isNotFound) return entry; // Replaced just now.
      rethrow;
    }
    final now = _clock();
    if (entry.wasRunning && !details.running) {
      final stopped = entry.at(UpdateStage.stopped, now);
      return stopped.inStage(now) < timings.stuck
          ? stopped
          : stopped.failed(
              'The container was stopped but not replaced. Start it again '
              'from the container list.',
              now,
              inferred: true,
            );
    }
    final startedAt = details.startedAt;
    final before = entry.startedAt;
    final startedAgain = details.running &&
        startedAt != null &&
        (before == null || startedAt.isAfter(before)) &&
        // Not one of Docker's own restarts of a crashing container.
        details.restartCount <= entry.restartCount;
    if (startedAgain) {
      return entry.failed(
        'Not updated: most likely the new container didn\'t start. The '
        'original is back and running.',
        now,
        inferred: true,
      );
    }

    var next = entry;
    if (next.stage != UpdateStage.downloaded) {
      final local = _localImage(await scope.docker.images(), entry.image);
      if (local != null && local != entry.oldImageId) {
        next = next.at(UpdateStage.downloaded, now);
      }
    }
    if (next.stage == UpdateStage.downloaded) {
      final limit = timings.replace + Duration(seconds: entry.stopTimeout);
      return next.inStage(now) < limit
          ? next
          : next.failed(
              'The new image is there, but the container was not replaced. '
              'It is unchanged and running. Try again.',
              now,
              inferred: true,
            );
    }
    unawaited(_follow(scope, entry.image));
    return next.at(UpdateStage.untouched, now);
  }

  /// Asks Docker for the same image that Portainer is downloading. Docker
  /// joins the two, so this shows how far it is. If Portainer's download has
  /// failed, this one says why.
  Future<void> _follow(UpdateScope scope, String image) async {
    final id = '${scope.profileId}/${scope.docker.environmentId}/$image';
    if (_following.containsKey(id)) return;
    final token = _following[id] = CancelToken();

    Iterable<UpdateEntry> waiting() => state.entries.where((entry) =>
        scope.owns(entry) &&
        entry.image == image &&
        entry.phase == UpdatePhase.running &&
        !_attended.contains(entry.key) &&
        (entry.stage == null || entry.stage == UpdateStage.untouched));

    try {
      final registryId = await scope.docker.registryIdFor(image);
      String? shown;
      await for (final progress in scope.docker.pullImage(
        image,
        cancelToken: token,
        registryId: registryId,
      )) {
        if (!mounted) return;
        final failure = progress.error;
        if (failure != null) {
          for (final entry in waiting().toList()) {
            await _put(entry.failed(
              'Downloading the new image failed, so the container was left '
              'alone. $failure',
              _clock(),
              inferred: true,
            ));
          }
          return;
        }
        final fraction = progress.fraction;
        final text = fraction == null
            ? 'Downloading…'
            : 'Downloading… ${(fraction * 100).round()}%';
        if (text == shown) continue;
        shown = text;
        for (final entry in waiting().toList()) {
          _show(entry.copyWith(progress: text));
        }
      }
      for (final entry in waiting().toList()) {
        await _put(entry.at(UpdateStage.downloaded, _clock()));
      }
    } catch (error) {
      if (isPortainersAnswer(error) && mounted) {
        for (final entry in waiting().toList()) {
          await _put(entry.failed(
            'Downloading the new image failed, so the container was left '
            'alone. ${_text(error)}',
            _clock(),
            inferred: true,
          ));
        }
      }
      // Otherwise the connection broke off; the next look tries again.
    } finally {
      if (identical(_following[id], token)) _following.remove(id);
      _schedule();
    }
  }
}

const String _leftover = 'Updated. The old container';

/// What the container list says about an update. Portainer stops the old
/// container, renames it to `<name>-old`, creates and starts the new one
/// under the old name, and removes the old one last.
UpdateEntry judgeUpdate(
  UpdateEntry entry,
  List<ContainerSummary> containers,
  DateTime now,
  UpdateTimings timings,
) {
  final old = containers.where((c) => c.id == entry.containerId).firstOrNull;
  final parkedName = '${entry.name}-old';

  String? afterwards(ContainerSummary fresh) =>
      entry.wasRunning && !fresh.isRunning && !fresh.isPaused
          ? 'Updated, but the new container is not running '
              '(${fresh.status.isEmpty ? fresh.state : fresh.status}). Its '
              'logs should say why.'
          : null;

  if (entry.phase == UpdatePhase.done) {
    final fresh = containers.where((c) => c.id == entry.newId).firstOrNull;
    if (fresh == null) return entry;
    final leftover = entry.message?.startsWith(_leftover) ?? false;
    return entry.copyWith(
      message: afterwards(fresh) ?? (leftover ? entry.message : null),
    );
  }

  final fresh = containers
      .where((c) => c.name == entry.name && c.id != entry.containerId)
      .firstOrNull;
  if (fresh != null && old == null) {
    return entry.done(fresh.id, now, message: afterwards(fresh));
  }
  // A failure stands unless the update turns out to be done after all.
  if (entry.phase != UpdatePhase.running) return entry;

  if (fresh != null) {
    final next = entry.at(UpdateStage.replacing, now);
    if (next.inStage(now) < timings.stuck) return next;
    return fresh.isRunning
        ? next.done(
            fresh.id,
            now,
            message: '$_leftover could not be removed and is still there as '
                '${old!.name}.',
          )
        : next.failed(
            'Portainer stopped halfway: the new container exists but is not '
            'running. The original is kept as ${old!.name}.',
            now,
            inferred: true,
          );
  }
  if (old == null) {
    return entry.failed(
      'There is no container called ${entry.name} any more.',
      now,
      inferred: true,
    );
  }
  if (old.name == parkedName) {
    final next = entry.at(UpdateStage.parked, now);
    return next.inStage(now) < timings.stuck
        ? next
        : next.failed(
            'Portainer stopped halfway. The original is kept, stopped, as '
            '$parkedName: rename it back and start it.',
            now,
            inferred: true,
          );
  }
  return entry.stage == UpdateStage.downloaded ||
          entry.stage == UpdateStage.stopped
      ? entry
      : entry.at(UpdateStage.untouched, now);
}

/// Whether two references name the same image: `nginx` and
/// `docker.io/library/nginx:latest`.
bool sameImageReference(String a, String b) {
  if (a == b) return true;
  return imageRepository(a) == imageRepository(b) &&
      splitImageReference(a).$2 == splitImageReference(b).$2;
}

final updateQueueProvider =
    StateNotifierProvider<UpdateQueue, UpdateQueueState>((ref) {
  final queue = UpdateQueue(
    journal: UpdateJournal(ref.watch(settingsStoreProvider).preferences),
    scope: () async {
      final connection = await ref.read(activeConnectionProvider.future);
      final environment = await ref.read(activeEnvironmentProvider.future);
      if (connection == null || environment == null) return null;
      return UpdateScope(
        profileId: connection.profile.id,
        docker: connection.api.docker(environment.id),
        portainerDownloads: environment.isLocalSocket,
      );
    },
    onFinished: () {
      ref.invalidate(dashboardProvider);
      ref.invalidate(containersProvider);
      ref.invalidate(imagesProvider);
    },
  );
  ref.listen(activeEnvironmentProvider, (previous, next) {
    if (next.value != null) unawaited(queue.look());
  }, fireImmediately: true);
  return queue;
});

/// The updates of the selected server and environment.
final currentUpdatesProvider = Provider<List<UpdateEntry>>((ref) {
  final profileId = ref.watch(activeProfileProvider.select((p) => p?.id));
  final environmentId =
      ref.watch(activeEnvironmentProvider.select((env) => env.value?.id));
  final entries = ref.watch(updateQueueProvider.select((s) => s.entries));
  return entries
      .where((entry) =>
          entry.profileId == profileId && entry.environmentId == environmentId)
      .toList(growable: false);
});
