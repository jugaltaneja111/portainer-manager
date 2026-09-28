import 'json_utils.dart';

class TemplateEnvOption {
  const TemplateEnvOption({
    required this.text,
    required this.value,
    required this.isDefault,
  });

  final String text;
  final String value;
  final bool isDefault;

  factory TemplateEnvOption.fromJson(Map<String, dynamic> json) =>
      TemplateEnvOption(
        text: asString(json['text']),
        value: asString(json['value']),
        isDefault: asBool(json['default']),
      );
}

class TemplateEnv {
  const TemplateEnv({
    required this.name,
    required this.label,
    required this.description,
    required this.defaultValue,
    required this.preset,
    required this.options,
  });

  final String name;
  final String label;
  final String description;
  final String defaultValue;

  /// A preset variable is filled in by the template and not shown.
  final bool preset;
  final List<TemplateEnvOption> options;

  String get initialValue {
    for (final option in options) {
      if (option.isDefault) return option.value;
    }
    return defaultValue;
  }

  factory TemplateEnv.fromJson(Map<String, dynamic> json) => TemplateEnv(
        name: asString(json['name']),
        label: asString(json['label'], asString(json['name'])),
        description: asString(json['description']),
        defaultValue: asString(json['default']),
        preset: asBool(json['preset']),
        options: asList(json['select'])
            .map((item) => TemplateEnvOption.fromJson(asMap(item)))
            .toList(growable: false),
      );
}

class TemplateVolume {
  const TemplateVolume({
    required this.container,
    this.bind,
    this.readOnly = false,
  });

  final String container;
  final String? bind;
  final bool readOnly;

  factory TemplateVolume.fromJson(Map<String, dynamic> json) => TemplateVolume(
        container: asString(json['container']),
        bind: asTrimmedOrNull(json['bind']),
        readOnly: asBool(json['readonly']),
      );
}

/// An app template (v3 format). Type 1 = container, 2 = Swarm stack,
/// 3 = Compose stack.
class AppTemplate {
  const AppTemplate({
    required this.id,
    required this.type,
    required this.title,
    required this.description,
    required this.note,
    required this.categories,
    required this.platform,
    required this.logo,
    required this.image,
    required this.name,
    required this.repositoryUrl,
    required this.stackFile,
    required this.env,
    required this.ports,
    required this.volumes,
    required this.restartPolicy,
    required this.administratorOnly,
  });

  final int id;
  final int type;
  final String title;
  final String description;
  final String note;
  final List<String> categories;
  final String platform;
  final String logo;
  final String image;
  final String name;
  final String repositoryUrl;
  final String stackFile;
  final List<TemplateEnv> env;
  final List<String> ports;
  final List<TemplateVolume> volumes;
  final String restartPolicy;
  final bool administratorOnly;

  bool get isContainer => type == 1;

  bool get isComposeStack => type == 3;

  bool get isSwarmStack => type == 2;

  String get typeLabel => switch (type) {
        1 => 'Container',
        2 => 'Swarm stack',
        3 => 'Compose stack',
        _ => 'Template',
      };

  factory AppTemplate.fromJson(Map<String, dynamic> json) {
    final repository = asMap(json['repository']);
    return AppTemplate(
      id: asInt(json['id']),
      type: asInt(json['type'], 1),
      title: asString(json['title']),
      description: asString(json['description']),
      note: asString(json['note']),
      categories: asStringList(json['categories']),
      platform: asString(json['platform']),
      logo: asString(json['logo']),
      image: asString(json['image']),
      name: asString(json['name']),
      repositoryUrl: asString(repository['url']),
      stackFile: asString(repository['stackfile']),
      env: asList(json['env'])
          .map((item) => TemplateEnv.fromJson(asMap(item)))
          .toList(growable: false),
      ports: asStringList(json['ports']),
      volumes: asList(json['volumes'])
          .map((item) => TemplateVolume.fromJson(asMap(item)))
          .toList(growable: false),
      restartPolicy: asString(json['restart_policy'], 'always'),
      administratorOnly: asBool(json['administrator_only']),
    );
  }
}

class CustomTemplate {
  const CustomTemplate({
    required this.id,
    required this.title,
    required this.description,
    required this.note,
    required this.logo,
    required this.type,
    required this.createdByUserId,
    required this.variables,
  });

  final int id;
  final String title;
  final String description;
  final String note;
  final String logo;

  /// 1 Swarm, 2 Compose, 3 Kubernetes.
  final int type;
  final int createdByUserId;
  final List<TemplateEnv> variables;

  bool get isCompose => type == 2;

  factory CustomTemplate.fromJson(Map<String, dynamic> json) => CustomTemplate(
        id: asInt(json['Id']),
        title: asString(json['Title']),
        description: asString(json['Description']),
        note: asString(json['Note']),
        logo: asString(json['Logo']),
        type: asInt(json['Type'], 2),
        createdByUserId: asInt(json['CreatedByUserId']),
        variables: asList(json['Variables']).map((item) {
          final map = asMap(item);
          return TemplateEnv(
            name: asString(map['name']),
            label: asString(map['label'], asString(map['name'])),
            description: asString(map['description']),
            defaultValue: asString(map['defaultValue']),
            preset: false,
            options: const [],
          );
        }).toList(growable: false),
      );
}
