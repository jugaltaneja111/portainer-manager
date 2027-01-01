import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/data/models/models.dart';
import 'package:ptmanager/features/updates/update_entry.dart';
import 'package:ptmanager/features/updates/update_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_engine.dart';
import '../support/stub_adapter.dart';

/// Answers a recreate only when told to, like Portainer during a download.
class _SlowAdapter implements HttpClientAdapter {
  _SlowAdapter(this.inner);

  final StubAdapter inner;
  final Map<String, Completer<ResponseBody>> open = {};

  /// No connection for a recreate at all.
  bool refuse = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final match =
        RegExp(r'containers/(\w+)/recreate$').firstMatch(options.path);
    if (match == null) return inner.fetch(options, requestStream, cancelFuture);
    if (refuse) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'refused',
      );
    }
    await requestStream?.drain<void>();
    return (open[match.group(1)!] = Completer<ResponseBody>()).future;
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late SharedPreferences preferences;
  late FakeEngine engine;
  late _SlowAdapter wire;
  late DateTime now;
  final queues = <UpdateQueue>[];

  final t0 = DateTime(2027, 1, 1, 9);

  Map<String, dynamic> container(
    String id,
    String name, {
    String image = 'nginx:1',
    bool running = true,
    DateTime? startedAt,
    Map<String, dynamic> hostConfig = const {},
  }) =>
      {
        'Id': id,
        'Name': '/$name',
        'RestartCount': 0,
        'State': {
          'Status': running ? 'running' : 'exited',
          'Running': running,
          'StartedAt': (startedAt ?? t0.subtract(const Duration(days: 1)))
              .toUtc()
              .toIso8601String(),
        },
        'Config': {'Image': image, 'StopTimeout': 1},
        'HostConfig': hostConfig,
      };

  UpdateQueue queue({bool portainerDownloads = true, String profile = 'p'}) {
    final docker = engine.docker;
    docker.dio.httpClientAdapter = wire;
    final created = UpdateQueue(
      journal: UpdateJournal(preferences),
      scope: () async => UpdateScope(
        profileId: profile,
        docker: docker,
        portainerDownloads: portainerDownloads,
      ),
      clock: () => now,
      // Looks are made by hand.
      timings: const UpdateTimings(look: Duration(hours: 1)),
    );
    queues.add(created);
    return created;
  }

  UpdateEntry entry(UpdateQueue queue, String name) =>
      queue.state.entries.singleWhere((e) => e.name == name);

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 20));

  /// What Portainer does on the server, whoever is listening.
  void replace(String id, {bool running = true}) {
    final old = engine.containers.remove(id)!;
    final name = (old['Name'] as String).substring(1);
    engine.containers['$id-new'] = container('$id-new', name, running: running);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    now = t0;
    engine = FakeEngine()
      ..containers['a'] = container('a', 'web')
      ..containers['b'] = container('b', 'db', image: 'postgres:16')
      ..containers['c'] =
          container('c', 'tunnel', image: 'cloudflare/cloudflared')
      ..images['nginx:1'] = 'old-nginx'
      ..images['postgres:16'] = 'old-postgres';
    wire = _SlowAdapter(engine.adapter);
  });

  tearDown(() {
    for (final queue in queues) {
      queue.dispose();
    }
    queues.clear();
  });

  test('hands the whole list over at once, proxy and tunnel last', () async {
    final updates = queue();
    final seen = <List<String>>[];
    engine.intercept = (call, options) {
      if (call == 'GET /containers/json') seen.add(wire.open.keys.toList());
      return null;
    };
    await updates.start(['c', 'a', 'b']);
    // None has been answered, and nobody waits for one.
    expect(wire.open.keys, unorderedEquals(['a', 'b', 'c']));
    // A web server may be the proxy the app comes through, so it waits too.
    expect(wire.open.keys.first, 'b');
    expect(seen[1], ['b']);
    expect(updates.state.handingOver, isFalse);
    expect(updates.state.entries.every((e) => e.isActive), isTrue);
    // And the app pulls nothing itself.
    expect(engine.calls, isNot(contains('POST /images/create')));
  });

  test('takes Portainer\'s answers while it is there to hear them', () async {
    final updates = queue();
    await updates.start(['a', 'b']);
    wire.open['a']!.complete(jsonBody(container('a-new', 'web')));
    wire.open['b']!.complete(
      errorBody(500, message: 'Error recreating container'),
    );
    await settle();
    expect(entry(updates, 'web').phase, UpdatePhase.done);
    expect(entry(updates, 'web').newId, 'a-new');
    expect(entry(updates, 'db').phase, UpdatePhase.failed);
    expect(entry(updates, 'db').message, contains('Error recreating'));
    expect(entry(updates, 'db').inferred, isFalse);
  });

  test('after the app was killed, the containers tell what happened', () async {
    await queue().start(['a', 'b']);
    replace('a');

    now = t0.add(const Duration(minutes: 10));
    final reopened = queue();
    expect(reopened.state.entries, hasLength(2));
    engine.intercept = (call, options) => call == 'POST /images/create'
        ? ResponseBody.fromString(
            '{"id":"l","status":"Downloading",'
            '"progressDetail":{"current":1,"total":4}}\n'
            '{"error":"manifest unknown"}\n',
            200,
          )
        : null;
    await reopened.look();
    await settle();
    expect(entry(reopened, 'web').phase, UpdatePhase.done);
    // Still itself and no new image: asking for it again says why.
    expect(entry(reopened, 'db').phase, UpdatePhase.failed);
    expect(entry(reopened, 'db').message, contains('manifest unknown'));
    expect(entry(reopened, 'db').message, contains('left alone'));
  });

  test('shows a download that is still going on', () async {
    await queue().start(['a']);
    final reopened = queue();
    final body = StreamController<Uint8List>();
    engine.intercept = (call, options) =>
        call == 'POST /images/create' ? ResponseBody(body.stream, 200) : null;
    await reopened.look();
    body.add(Uint8List.fromList(
      '{"id":"l","status":"Downloading",'
              '"progressDetail":{"current":1,"total":4}}\n'
          .codeUnits,
    ));
    await settle();
    expect(entry(reopened, 'web').phase, UpdatePhase.running);
    expect(entry(reopened, 'web').progress, 'Downloading… 25%');
    await body.close();
    await settle();
    expect(entry(reopened, 'web').stage, UpdateStage.downloaded);
    replace('a');
    await reopened.look();
    expect(entry(reopened, 'web').phase, UpdatePhase.done);
  });

  test('a container that was started again has been put back', () async {
    await queue().start(['a']);
    now = t0.add(const Duration(minutes: 5));
    engine.containers['a'] =
        container('a', 'web', startedAt: t0.add(const Duration(minutes: 1)));
    final reopened = queue();
    await reopened.look();
    expect(entry(reopened, 'web').phase, UpdatePhase.failed);
    expect(entry(reopened, 'web').message, contains('back and running'));
  });

  test('a downloaded image without a replacement fails after a while',
      () async {
    await queue().start(['a']);
    engine.images['nginx:1'] = 'new-nginx';
    final reopened = queue();
    await reopened.look();
    expect(entry(reopened, 'web').stage, UpdateStage.downloaded);
    now = now.add(const Duration(minutes: 2));
    await reopened.look();
    expect(entry(reopened, 'web').phase, UpdatePhase.failed);

    // Worked out, not told: if it finishes after all, that counts.
    replace('a');
    await reopened.look();
    expect(entry(reopened, 'web').phase, UpdatePhase.done);
  });

  test('a proxy giving up is not a failure', () async {
    final updates = queue();
    await updates.start(['a', 'b']);
    wire.open['a']!.complete(ResponseBody.fromString('<html></html>', 524));
    wire.open['b']!.complete(ResponseBody.fromString('<html></html>', 502));
    await settle();
    expect(updates.state.entries.every((e) => e.isActive), isTrue);
    replace('a');
    replace('b');
    await updates.look();
    expect(
      updates.state.entries.every((e) => e.phase == UpdatePhase.done),
      isTrue,
    );
  });

  test('reports a request that never left', () async {
    final updates = queue();
    wire.refuse = true;
    await updates.start(['a']);
    await settle();
    expect(entry(updates, 'web').phase, UpdatePhase.failed);
    expect(entry(updates, 'web').message, contains('nothing was changed'));
  });

  test('doesn\'t call the list handed over when the server goes quiet',
      () async {
    final updates = queue();
    engine.intercept = (call, options) =>
        call == 'GET /containers/json' && wire.open.isNotEmpty
            ? errorBody(502)
            : null;
    await updates.start(['a']);
    expect(updates.state.handingOver, isFalse);
    expect(updates.state.unconfirmed, isTrue);
    engine.intercept = null;
    await updates.look();
    expect(updates.state.unconfirmed, isFalse);
  });

  test('refuses what Portainer could not bring back', () async {
    engine.containers['r'] =
        container('r', 'once', hostConfig: {'AutoRemove': true});
    engine.containers['o'] = container('o', 'web-old', running: false);
    final updates = queue();
    await updates.start(['a', 'r']);
    expect(wire.open, isEmpty);
    expect(entry(updates, 'web').message, contains('web-old'));
    expect(entry(updates, 'once').message, contains('--rm'));
  });

  test('says when nothing could be started', () async {
    engine.intercept = (call, options) =>
        call == 'GET /containers/json' ? errorBody(500, message: 'down') : null;
    final updates = queue();
    await updates.start(['a']);
    expect(updates.state.error.toString(), contains('down'));
    expect(updates.state.entries, isEmpty);
    expect(updates.state.handingOver, isFalse);
  });

  test('a retry finds the container by name', () async {
    final updates = queue();
    await updates.start(['a']);
    wire.open['a']!.complete(errorBody(500, message: 'nope'));
    await settle();
    engine.containers['a2'] = engine.containers.remove('a')!..['Id'] = 'a2';
    await updates.retry(entry(updates, 'web'));
    expect(wire.open.keys, contains('a2'));
    expect(entry(updates, 'web').containerId, 'a2');
    expect(entry(updates, 'web').isActive, isTrue);
  });

  test('another server\'s updates are left alone', () async {
    await queue().start(['a']);
    replace('a');
    final other = queue(profile: 'q');
    await other.look();
    expect(other.state.entries.single.phase, UpdatePhase.running);
  });

  test('over TCP or an agent, the app downloads one after another', () async {
    final updates = queue(portainerDownloads: false);
    await updates.start(['a', 'b']);
    await settle();
    expect(updates.state.needsApp, isTrue);
    expect(wire.open.keys, ['a']);
    expect(entry(updates, 'db').phase, UpdatePhase.waiting);
    replace('a');
    wire.open['a']!.complete(jsonBody(container('a-new', 'web')));
    await settle();
    expect(wire.open.keys, ['a', 'b']);
    wire.open['b']!.complete(jsonBody(container('b-new', 'db')));
    await settle();
    expect(updates.state.needsApp, isFalse);
    expect(
      updates.state.entries.every((e) => e.phase == UpdatePhase.done),
      isTrue,
    );
    expect(
      engine.calls.where((call) => call == 'POST /images/create'),
      hasLength(2),
    );
  });

  test('one that waited for its turn when the app closed was not touched',
      () async {
    final updates = queue(portainerDownloads: false);
    await updates.start(['a', 'b']);
    await settle();
    final reopened = queue(portainerDownloads: false);
    expect(entry(reopened, 'db').phase, UpdatePhase.failed);
    expect(entry(reopened, 'db').message, contains('nothing was changed'));
  });

  group('judgeUpdate', () {
    const timings = UpdateTimings();
    final running = UpdateEntry(
      profileId: 'p',
      environmentId: 1,
      containerId: 'a',
      name: 'web',
      image: 'nginx:1',
      oldImageId: 'old',
      wasRunning: true,
      requestedAt: t0,
    );

    ContainerSummary summary(String id, String name, String state) =>
        ContainerSummary.fromJson({
          'Id': id,
          'Names': ['/$name'],
          'State': state,
          'Status': state == 'exited' ? 'Exited (1) 2 seconds ago' : '',
        });

    UpdateEntry judge(UpdateEntry entry, List<ContainerSummary> list,
            [Duration later = Duration.zero]) =>
        judgeUpdate(entry, list, t0.add(later), timings);

    test('a new container that ends at once needs attention', () {
      final next = judge(running, [summary('n', 'web', 'exited')]);
      expect(next.phase, UpdatePhase.done);
      expect(next.needsAttention, isTrue);
      expect(next.message, contains('Exited (1)'));
      // And it goes quiet again when it recovers.
      expect(judge(next, [summary('n', 'web', 'running')]).message, isNull);
    });

    test('halfway is fine for a moment, then names where the original is', () {
      final list = [summary('a', 'web-old', 'exited')];
      final first = judge(running, list);
      expect(first.phase, UpdatePhase.running);
      expect(first.stage, UpdateStage.parked);
      final later = judge(first, list, const Duration(minutes: 4));
      expect(later.phase, UpdatePhase.failed);
      expect(later.message, contains('web-old'));
    });

    test('an old container that stays behind is mentioned', () {
      final list = [
        summary('a', 'web-old', 'exited'),
        summary('n', 'web', 'running'),
      ];
      final first = judge(running, list);
      expect(first.stage, UpdateStage.replacing);
      final later = judge(first, list, const Duration(minutes: 4));
      expect(later.phase, UpdatePhase.done);
      expect(later.message, contains('web-old'));
    });
  });

  test('the journal survives a round trip and drops old results', () async {
    final journal = UpdateJournal(preferences);
    UpdateEntry make(String id, UpdatePhase phase, Duration age) => UpdateEntry(
          profileId: 'p',
          environmentId: 1,
          containerId: id,
          name: id,
          image: 'nginx',
          oldImageId: 'i',
          wasRunning: true,
          requestedAt: t0.subtract(age),
          phase: phase,
          stage: UpdateStage.downloaded,
          stageSince: t0,
          startedAt: t0,
        );
    await journal.save([
      make('fresh', UpdatePhase.running, Duration.zero),
      make('yesterday', UpdatePhase.done, const Duration(days: 2)),
      make('failed', UpdatePhase.failed, const Duration(days: 2)),
      make('ancient', UpdatePhase.failed, const Duration(days: 8)),
    ]);
    final loaded = journal.load(now: t0);
    expect(loaded.map((e) => e.name), ['fresh', 'failed']);
    expect(loaded.first.stage, UpdateStage.downloaded);
    expect(loaded.first.stageSince, t0);
    expect(loaded.first.startedAt, t0);

    await preferences.setString('updates.journal', 'broken');
    expect(journal.load(), isEmpty);
  });

  test('the same image under different names', () {
    expect(
      sameImageReference('nginx:latest', 'docker.io/library/nginx'),
      isTrue,
    );
    expect(sameImageReference('nginx:1', 'nginx:2'), isFalse);
    expect(sameImageReference('ghcr.io/a/b:1', 'a/b:1'), isFalse);
  });

  test('finds containers that live in another one\'s network', () {
    ContainerSummary c(String id, String name, String mode) =>
        ContainerSummary.fromJson({
          'Id': id,
          'Names': ['/$name'],
          'HostConfig': {'NetworkMode': mode},
        });
    final vpn = c('v', 'gluetun', 'bridge');
    final all = [vpn, c('s', 'sonarr', 'container:v'), c('w', 'web', 'bridge')];
    expect(networkGuests(vpn, all).map((g) => g.name), ['sonarr']);
  });
}
