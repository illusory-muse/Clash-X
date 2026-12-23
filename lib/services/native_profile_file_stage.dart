import '../client/control_client.dart';

/// The disk no longer proves which catalog is authoritative. Do not start
/// another engine from the in-memory copy until the store is reloaded.
class ProfilePublicationUncertain extends RuntimeUncertain {
  ProfilePublicationUncertain() : super('配置库发布结果无法确认，请重新加载后再启动内核');
}

/// Desktop publishes under the writer lock after engine verification.
/// Android hands the path to its service, which owns the final rename.
class StagedProfile {
  const StagedProfile(this.path, this.publish);

  // Service-owned publications cannot invoke the desktop rename.
  const StagedProfile.service(this.path) : publish = _serviceOnly;

  static Future<void> _serviceOnly() => throw StateError('配置由服务发布');

  final String path;
  final Future<void> Function() publish;
}

typedef PublishStagedProfile = Future<void> Function(StagedProfile stage);
