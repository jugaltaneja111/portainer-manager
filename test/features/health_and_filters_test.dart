import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/data/models/models.dart';
import 'package:ptmanager/features/containers/containers_screen.dart';
import 'package:ptmanager/features/health/health_alerts.dart';
import 'package:ptmanager/features/stacks/stack_editor_screen.dart';

ContainerSummary c(String name, String state, String status, {String? stack}) =>
    ContainerSummary.fromJson({
      'Id': '${name}0000000000000000',
      'Names': ['/$name'],
      'Image': 'img/$name',
      'State': state,
      'Status': status,
      'Labels': {if (stack != null) 'com.docker.compose.project': stack},
    });

void main() {
  final containers = [
    c('web', 'running', 'Up 2 hours (healthy)', stack: 'demo'),
    c('db', 'running', 'Up 2 hours (unhealthy)', stack: 'demo'),
    c('loop', 'restarting', 'Restarting (1) 3 seconds ago'),
    c('job', 'exited', 'Exited (0) 1 hour ago'),
    c('crash', 'exited', 'Exited (137) 5 minutes ago'),
    c('fresh', 'created', 'Created'),
  ];

  test('health alerts rank critical problems first', () {
    final alerts = computeHealthAlerts(
      environments: [
        Environment.fromJson({
          'Id': 1,
          'Name': 'home',
          'Type': 1,
          'URL': 'unix:///var/run/docker.sock',
          'Status': 2,
        }),
      ],
      containers: containers,
    );
    expect(alerts.map((a) => a.key), [
      'env-down-1',
      'unhealthy-db0000000000000000',
      'restarting-loop0000000000000000',
      'exited-crash0000000000000000',
    ]);
    expect(alerts.last.severity, HealthSeverity.warning);
  });

  test('container filters and search', () {
    List<String> names(ContainerFilter filter, [String query = '']) =>
        filterContainers(containers, filter: filter, query: query)
            .map((c) => c.name)
            .toList();
    expect(names(ContainerFilter.running), ['db', 'web']);
    expect(names(ContainerFilter.stopped), ['crash', 'fresh', 'job', 'loop']);
    expect(names(ContainerFilter.unhealthy), ['crash', 'db', 'loop']);
    expect(names(ContainerFilter.all, 'demo'), ['db', 'web']);
    expect(names(ContainerFilter.all, 'IMG/J'), ['job']);
    expect(
      filterContainers(
        containers,
        filter: ContainerFilter.updates,
        query: '',
        updates: {'web0000000000000000', 'job0000000000000000'},
      ).map((c) => c.name),
      ['job', 'web'],
    );
  });

  test('stack names follow compose rules', () {
    expect(validateStackName('media-server_2'), isNull);
    expect(validateStackName(''), isNotNull);
    expect(validateStackName('Media'), isNotNull);
    expect(validateStackName('-x'), isNotNull);
  });

  test('webhook ids are v4 UUIDs', () {
    final id = newWebhookId();
    expect(
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
          .hasMatch(id),
      isTrue,
      reason: id,
    );
  });
}
