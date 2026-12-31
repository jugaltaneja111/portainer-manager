import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:ptmanager/app/env_providers.dart';
import 'package:ptmanager/app/providers.dart';
import 'package:ptmanager/core/http_client.dart';
import 'package:ptmanager/data/api/portainer_api.dart';
import 'package:ptmanager/data/models/models.dart';
import 'package:ptmanager/features/stacks/stack_editor_screen.dart';

import '../support/stub_adapter.dart';

/// A Portainer with one stack that others can change behind the app's back.
class _Server {
  String file = 'services:\n  web:\n    image: nginx:1\n';
  List<Map<String, String>> env = [
    {'name': 'A', 'value': '1'},
  ];
  bool prune = true;
  bool failNextUpdate = false;
  final List<Map<String, dynamic>> updates = [];

  late final StubAdapter adapter = StubAdapter(_handle);

  ResponseBody _handle(RequestOptions options) {
    if (options.path == '/api/stacks/7/file') {
      return jsonBody({'StackFileContent': file});
    }
    if (options.path != '/api/stacks/7') return jsonBody([]);
    if (options.method == 'PUT') {
      final data = options.data as Map<String, dynamic>;
      updates.add(data);
      file = data['stackFileContent'] as String;
      prune = data['prune'] as bool;
      if (failNextUpdate) {
        failNextUpdate = false;
        return errorBody(500, message: 'deploy failed');
      }
    }
    return jsonBody({
      'Id': 7,
      'Name': 'demo',
      'Type': 2,
      'EndpointId': 1,
      'Status': 1,
      'Env': env,
      'Option': {'Prune': prune},
      'UpdatedBy': 'sam',
      'UpdateDate': 1790000000,
    });
  }

  ActiveConnection get connection {
    final session = PortainerSession(
      baseUrl: 'http://ptr.test',
      mode: AuthMode.token,
      username: '',
      secret: 'x',
      allowBadCertificate: false,
    );
    final dio = createDio(session, adapter: adapter);
    return ActiveConnection(
      profile: const ServerProfile(
          id: 'p', name: 'Home', baseUrl: 'http://ptr.test'),
      session: session,
      dio: dio,
      api: PortainerApi(dio),
    );
  }
}

/// Opens the editor from a page that, like the real stack page, already shows
/// the stack and its file.
Future<void> _open(WidgetTester tester, _Server server,
    {void Function()? beforeOpening}) async {
  tester.view.physicalSize = const Size(1200, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(routes: [
    GoRoute(
      path: '/',
      builder: (context, _) => Scaffold(
        body: Consumer(builder: (context, ref, _) {
          ref
            ..watch(stackDetailsProvider(7))
            ..watch(stackFileProvider(7));
          return const Text('stack page');
        }),
      ),
    ),
    GoRoute(
      path: '/edit',
      builder: (context, _) => const StackEditorScreen(stackId: 7),
    ),
  ]);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      activeConnectionProvider.overrideWith((ref) async => server.connection),
      activeEnvironmentProvider.overrideWith((ref) async =>
          Environment.fromJson({'Id': 1, 'Name': 'local', 'Type': 1})),
    ],
    retry: (retryCount, error) => null,
    child: MaterialApp.router(routerConfig: router),
  ));
  await tester.pumpAndSettle();
  beforeOpening?.call();
  router.push('/edit');
  await tester.pumpAndSettle();
}

Finder get _compose => find.byWidgetPredicate((widget) =>
    widget is EditableText && widget.controller.text.contains('services:'));

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(TextButton, 'Update'));
  await tester.pumpAndSettle();
}

const _mine = 'services:\n  web:\n    image: nginx:mine\n';
const _theirs = 'services:\n  web:\n    image: nginx:theirs\n';

void main() {
  testWidgets('opens the current file, not the one the page had',
      (tester) async {
    final server = _Server();
    await _open(tester, server, beforeOpening: () => server.file = _theirs);
    expect(tester.widget<EditableText>(_compose).controller.text, _theirs);
  });

  testWidgets('saves without questions and keeps prune on', (tester) async {
    final server = _Server();
    await _open(tester, server);
    await tester.enterText(_compose, _mine);
    await _save(tester);
    expect(server.updates.single['stackFileContent'], _mine);
    expect(server.updates.single['prune'], isTrue);
    expect(find.text('stack page'), findsOneWidget);
  });

  testWidgets('prune can still be switched off', (tester) async {
    final server = _Server();
    await _open(tester, server);
    await tester.tap(find.text('Prune services'));
    await tester.pumpAndSettle();
    await _save(tester);
    expect(server.updates.single['prune'], isFalse);
  });

  testWidgets('a newer version is not overwritten without asking',
      (tester) async {
    final server = _Server();
    await _open(tester, server);
    await tester.enterText(_compose, _mine);
    server.file = _theirs;
    await _save(tester);
    expect(find.text('This stack was changed elsewhere'), findsOneWidget);
    expect(find.textContaining('by sam'), findsOneWidget);
    expect(server.updates, isEmpty);

    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(server.updates, isEmpty);
    expect(tester.widget<EditableText>(_compose).controller.text, _mine);

    await _save(tester);
    await tester.tap(find.text('Load newer'));
    await tester.pumpAndSettle();
    expect(server.updates, isEmpty);
    expect(tester.widget<EditableText>(_compose).controller.text, _theirs);

    await _save(tester);
    expect(server.updates.single['stackFileContent'], _theirs);
  });

  testWidgets('"Save mine" overwrites on purpose', (tester) async {
    final server = _Server();
    await _open(tester, server);
    await tester.enterText(_compose, _mine);
    server.env = [
      {'name': 'A', 'value': 'changed'},
    ];
    await _save(tester);
    await tester.tap(find.text('Save mine'));
    await tester.pumpAndSettle();
    expect(server.updates.single['stackFileContent'], _mine);
    expect(server.updates.single['env'], [
      {'name': 'A', 'value': '1'},
    ]);
  });

  testWidgets('a retry after a failed deploy is not a conflict',
      (tester) async {
    final server = _Server()..failNextUpdate = true;
    await _open(tester, server);
    await tester.enterText(_compose, _mine);
    await _save(tester);
    expect(find.textContaining('deploy failed'), findsOneWidget);
    await tester.enterText(_compose, '$_mine# fixed\n');
    await _save(tester);
    expect(find.text('This stack was changed elsewhere'), findsNothing);
    expect(server.updates, hasLength(2));
  });
}
