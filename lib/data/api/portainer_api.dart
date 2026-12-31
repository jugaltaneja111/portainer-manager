import 'dart:typed_data';

import '../../core/http_client.dart';
import '../models/models.dart';
import 'api_base.dart';
import 'docker_api.dart';

/// Portainer's own REST API (`/api/...`). Docker calls for one environment
/// go through [docker].
class PortainerApi extends ApiBase {
  PortainerApi(super.dio);

  DockerApi docker(int environmentId) => DockerApi(dio, environmentId);

  // ---- system / session ----

  Future<SystemStatus> status() async =>
      SystemStatus.fromJson(await getJson('/api/system/status'));

  Future<SystemVersion> version() async =>
      SystemVersion.fromJson(await getJson('/api/system/version'));

  Future<PortainerUser> me() async =>
      PortainerUser.fromJson(await getJson('/api/users/me'));

  // ---- environments ----

  Future<List<Environment>> environments() async {
    final list = await getJsonList('/api/endpoints');
    return list
        .map((item) => Environment.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<Environment> environment(int id) async =>
      Environment.fromJson(await getJson('/api/endpoints/$id'));

  Future<void> snapshotEnvironment(int id) =>
      post('/api/endpoints/$id/snapshot');

  Future<void> snapshotAll() => post('/api/endpoints/snapshot');

  Future<void> updateEnvironment(
    int id, {
    String? name,
    String? publicUrl,
    int? groupId,
    List<int>? tagIds,
  }) =>
      put('/api/endpoints/$id', data: {
        if (name != null) 'name': name,
        if (publicUrl != null) 'publicURL': publicUrl,
        if (groupId != null) 'groupID': groupId,
        if (tagIds != null) 'tagIDs': tagIds,
      });

  Future<void> deleteEnvironment(int id) => delete('/api/endpoints/$id');

  Future<List<EnvironmentGroup>> environmentGroups() async {
    final list = await getJsonList('/api/endpoint_groups');
    return list
        .map((item) => EnvironmentGroup.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<void> createEnvironmentGroup(String name, {String description = ''}) =>
      post('/api/endpoint_groups', data: {
        'Name': name,
        'Description': description,
        'AssociatedEndpoints': <int>[],
        'TagIDs': <int>[],
      });

  Future<void> deleteEnvironmentGroup(int id) =>
      delete('/api/endpoint_groups/$id');

  Future<List<Tag>> tags() async {
    final list = await getJsonList('/api/tags');
    return list
        .map((item) => Tag.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<void> createTag(String name) =>
      post('/api/tags', data: {'name': name});

  Future<void> deleteTag(int id) => delete('/api/tags/$id');

  // ---- stacks ----

  Future<List<PortainerStack>> stacks() async {
    final list = await getJsonList('/api/stacks');
    return list
        .map((item) => PortainerStack.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<PortainerStack> stack(int id) async =>
      PortainerStack.fromJson(await getJson('/api/stacks/$id'));

  Future<String> stackFile(int id) async =>
      asString((await getJson('/api/stacks/$id/file'))['StackFileContent']);

  Future<PortainerStack> createComposeStack({
    required int environmentId,
    required String name,
    required String composeFile,
    List<EnvVar> env = const [],
    bool fromAppTemplate = false,
  }) async =>
      PortainerStack.fromJson(await postJson(
        '/api/stacks/create/standalone/string',
        receiveTimeout: kLongOperationTimeout,
        query: {'endpointId': environmentId},
        data: {
          'name': name,
          'stackFileContent': composeFile,
          'env': env.map((item) => item.toJson()).toList(),
          'fromAppTemplate': fromAppTemplate,
        },
      ));

  Future<PortainerStack> createGitStack({
    required int environmentId,
    required String name,
    required String repositoryUrl,
    required String reference,
    required String composeFilePath,
    List<EnvVar> env = const [],
    String? username,
    String? password,
    String? webhookId,
  }) async =>
      PortainerStack.fromJson(await postJson(
        '/api/stacks/create/standalone/repository',
        receiveTimeout: kLongOperationTimeout,
        query: {'endpointId': environmentId},
        data: {
          'name': name,
          'repositoryURL': repositoryUrl,
          'repositoryReferenceName': reference,
          'composeFile': composeFilePath,
          'repositoryAuthentication': username != null && username.isNotEmpty,
          'repositoryUsername': username ?? '',
          'repositoryPassword': password ?? '',
          'env': env.map((item) => item.toJson()).toList(),
          'autoUpdate': webhookId == null
              ? null
              : {
                  'interval': '',
                  'webhook': webhookId,
                  'forcePullImage': false,
                  'forceUpdate': false,
                },
        },
      ));

  Future<PortainerStack> updateStack(
    int id, {
    required int environmentId,
    required String composeFile,
    required List<EnvVar> env,
    bool prune = false,
    bool pullImage = false,
  }) async =>
      PortainerStack.fromJson(await putJson(
        '/api/stacks/$id',
        query: {'endpointId': environmentId},
        receiveTimeout: kLongOperationTimeout,
        data: {
          'stackFileContent': composeFile,
          'env': env.map((item) => item.toJson()).toList(),
          'prune': prune,
          'pullImage': pullImage,
        },
      ));

  Future<PortainerStack> redeployGitStack(
    int id, {
    required int environmentId,
    required String reference,
    required List<EnvVar> env,
    bool prune = false,
    bool pullImage = false,
    String? username,
    String? password,
  }) async =>
      PortainerStack.fromJson(await putJson(
        '/api/stacks/$id/git/redeploy',
        receiveTimeout: kLongOperationTimeout,
        query: {'endpointId': environmentId},
        data: {
          'repositoryReferenceName': reference,
          'env': env.map((item) => item.toJson()).toList(),
          'prune': prune,
          'pullImage': pullImage,
          'repositoryAuthentication': username != null && username.isNotEmpty,
          'repositoryUsername': username ?? '',
          'repositoryPassword': password ?? '',
        },
      ));

  Future<void> startStack(int id, {required int environmentId}) => post(
        '/api/stacks/$id/start',
        query: {'endpointId': environmentId},
        receiveTimeout: kLongOperationTimeout,
      );

  Future<void> stopStack(int id, {required int environmentId}) => post(
        '/api/stacks/$id/stop',
        query: {'endpointId': environmentId},
        receiveTimeout: kLongOperationTimeout,
      );

  Future<void> deleteStack(int id, {required int environmentId}) => delete(
        '/api/stacks/$id',
        query: {'endpointId': environmentId},
        receiveTimeout: kLongOperationTimeout,
      );

  /// Triggers a stack's redeploy webhook. The webhook URL needs no auth.
  Future<void> triggerStackWebhook(String webhookId) =>
      post('/api/stacks/webhooks/$webhookId');

  String stackWebhookUrl(String webhookId) =>
      '${dio.options.baseUrl}/api/stacks/webhooks/$webhookId';

  // ---- templates ----

  Future<List<AppTemplate>> appTemplates() async {
    final json = await getJson('/api/templates');
    return asList(json['templates'])
        .map((item) => AppTemplate.fromJson(asMap(item)))
        .toList(growable: false);
  }

  /// The compose file of a stack template, fetched from its git repository.
  Future<String> appTemplateFile(int id) async =>
      asString((await postJson('/api/templates/$id/file'))['FileContent']);

  Future<List<CustomTemplate>> customTemplates() async {
    final list = await getJsonList('/api/custom_templates');
    return list
        .map((item) => CustomTemplate.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<String> customTemplateFile(int id) async => asString(
      (await getJson('/api/custom_templates/$id/file'))['FileContent']);

  Future<void> createCustomTemplate({
    required String title,
    required String description,
    required String composeFile,
    String note = '',
    String logo = '',
  }) =>
      post('/api/custom_templates/create/string', data: {
        'Title': title,
        'Description': description,
        'Note': note,
        'Logo': logo,
        'FileContent': composeFile,
        'Platform': 1,
        'Type': 2,
        'Variables': <Object>[],
      });

  Future<void> deleteCustomTemplate(int id) =>
      delete('/api/custom_templates/$id');

  // ---- registries ----

  Future<List<Registry>> registries() async {
    final list = await getJsonList('/api/registries');
    return list
        .map((item) => Registry.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<void> createRegistry({
    required String name,
    required int type,
    required String url,
    String? username,
    String? password,
  }) =>
      post('/api/registries', data: {
        'Name': name,
        'Type': type,
        'URL': url,
        'Authentication': username != null && username.isNotEmpty,
        'Username': username ?? '',
        'Password': password ?? '',
      });

  Future<void> updateRegistry(
    int id, {
    required String name,
    required String url,
    String? username,
    String? password,
  }) =>
      put('/api/registries/$id', data: {
        'Name': name,
        'URL': url,
        'Authentication': username != null && username.isNotEmpty,
        'Username': username ?? '',
        if (password != null && password.isNotEmpty) 'Password': password,
      });

  Future<void> deleteRegistry(int id) => delete('/api/registries/$id');

  // ---- users, teams, access tokens ----

  Future<List<PortainerUser>> users() async {
    final list = await getJsonList('/api/users');
    return list
        .map((item) => PortainerUser.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<void> createUser({
    required String username,
    required String password,
    required bool admin,
  }) =>
      post('/api/users', data: {
        'username': username,
        'password': password,
        'role': admin ? 1 : 2,
      });

  Future<void> updateUserRole(int id, {required bool admin}) =>
      put('/api/users/$id', data: {'role': admin ? 1 : 2});

  Future<void> resetUserPassword(int id, String newPassword) =>
      put('/api/users/$id', data: {'newPassword': newPassword});

  Future<void> changeOwnPassword(
    int id, {
    required String current,
    required String next,
  }) =>
      put('/api/users/$id/passwd', data: {
        'password': current,
        'newPassword': next,
      });

  Future<void> deleteUser(int id) => delete('/api/users/$id');

  Future<List<Team>> teams() async {
    final list = await getJsonList('/api/teams');
    return list
        .map((item) => Team.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<void> createTeam(String name) =>
      post('/api/teams', data: {'name': name});

  Future<void> deleteTeam(int id) => delete('/api/teams/$id');

  Future<List<TeamMembership>> teamMemberships(int teamId) async {
    final list = await getJsonList('/api/teams/$teamId/memberships');
    return list
        .map((item) => TeamMembership.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<void> addTeamMember(int teamId, int userId, {bool leader = false}) =>
      post('/api/team_memberships', data: {
        'userID': userId,
        'teamID': teamId,
        'role': leader ? 1 : 2,
      });

  Future<void> removeTeamMembership(int membershipId) =>
      delete('/api/team_memberships/$membershipId');

  Future<List<ApiKey>> apiKeys(int userId) async {
    final list = await getJsonList('/api/users/$userId/tokens');
    return list
        .map((item) => ApiKey.fromJson(asMap(item)))
        .toList(growable: false);
  }

  /// Returns the raw key; the server never shows it again.
  Future<String> createApiKey(
    int userId, {
    required String description,
    required String password,
  }) async {
    final json = await postJson(
      '/api/users/$userId/tokens',
      data: {'description': description, 'password': password},
    );
    return asString(json['rawAPIKey']);
  }

  Future<void> deleteApiKey(int userId, int keyId) =>
      delete('/api/users/$userId/tokens/$keyId');

  // ---- settings / backup ----

  Future<Map<String, dynamic>> settings() => getJson('/api/settings');

  Future<void> updateSettings(Map<String, dynamic> changes) =>
      put('/api/settings', data: changes);

  /// A gzip archive of Portainer's data, optionally encrypted.
  Future<Uint8List> backup({String password = ''}) =>
      postBytes('/api/backup', data: {'password': password});
}
