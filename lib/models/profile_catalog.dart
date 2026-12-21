import 'models.dart';

class ProfileCatalog {
  const ProfileCatalog({
    required this.revision,
    required this.activeProfileId,
    required this.profiles,
  });

  final String revision;
  final String activeProfileId;
  final List<Profile> profiles;

  factory ProfileCatalog.fromJson(Object? data) {
    const invalid = FormatException('服务器配置列表格式错误');
    if (data case {
      'revision': String revision,
      'activeProfileId': String active,
      'profiles': List entries,
    } when revision.isNotEmpty) {
      final ids = <String>{};
      final profiles = <Profile>[];
      for (final entry in entries) {
        if (entry case {
          'id': String id,
          'name': String name,
          'rawYaml': String yaml,
          'url': String url,
          'updatedAt': String timestamp,
        }) {
          final updated = DateTime.tryParse(timestamp);
          if (id.isEmpty ||
              !ids.add(id) ||
              name.trim().isEmpty ||
              yaml.trim().isEmpty ||
              updated == null) {
            throw invalid;
          }
          profiles.add(
            Profile(
              id: id,
              name: name,
              rawYaml: yaml,
              url: url,
              updatedAt: updated.toLocal(),
            ),
          );
        } else {
          throw invalid;
        }
      }
      if (active.isNotEmpty && !ids.contains(active)) throw invalid;
      return ProfileCatalog(
        revision: revision,
        activeProfileId: active,
        profiles: profiles,
      );
    }
    throw invalid;
  }
}

/// One version-checked edit, optionally applied to the shared core in the same request.
class ProfileChange {
  const ProfileChange({
    required this.revision,
    required this.activeProfileId,
    this.profile,
    this.deleteId,
    required this.apply,
  });

  final String revision;
  final String activeProfileId;
  final Profile? profile;
  final String? deleteId;
  final bool apply;

  Map<String, dynamic> toJson(String? payload) => {
    'revision': revision,
    'activeProfileId': activeProfileId,
    if (profile case final entry?)
      'profile': {
        ...entry.toJson(),
        'updatedAt': entry.updatedAt.toUtc().toIso8601String(),
      },
    if (deleteId != null) 'deleteId': deleteId,
    if (payload != null) 'payload': payload,
  };
}
