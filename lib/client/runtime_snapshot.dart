enum RuntimeHost { desktop, android, web }

enum CommandOutcome { applied, rejected, unknown }

typedef RuntimeVersion = ({String sessionId, int sequence});
typedef CommandReceipt = ({String id, CommandOutcome outcome});

/// This is the public control protocol. Upstream Mihomo JSON and OS leases
/// deliberately do not cross this boundary.
class RuntimeSnapshot {
  const RuntimeSnapshot({
    required this.host,
    required this.version,
    required this.mode,
    required this.mixedPort,
    required this.tunEnabled,
    required this.unifiedDelay,
    required this.lanIps,
    this.revision,
    this.lastOperation,
    this.recoveryRequired = false,
  });

  final RuntimeHost host;
  final RuntimeVersion version;
  final String mode;
  final int mixedPort;
  final bool tunEnabled;
  final bool unifiedDelay;
  final List<String> lanIps;
  final String? revision;
  final CommandReceipt? lastOperation;
  final bool recoveryRequired;

  factory RuntimeSnapshot.fromJson(Object? json) {
    const invalid = FormatException('内核运行快照格式或协议版本不正确');
    if (json
        case {
          'protocol': 1,
          'host': String hostName,
          'mode': String mode,
          'mixedPort': int port,
          'tunEnabled': bool tun,
          'unifiedDelay': bool delay,
          'lanIps': List ips,
          'recoveryRequired': bool recovery,
        }
        when const {'rule', 'global', 'direct'}.contains(mode) &&
            port >= 0 &&
            port <= 65535 &&
            ips.every((ip) => ip is String)) {
      final host = RuntimeHost.values.asNameMap()[hostName];
      if (host == null) throw invalid;
      final revision = json['catalogRevision'];
      if (host == RuntimeHost.web &&
          (revision is! String || revision.isEmpty)) {
        throw invalid;
      }
      final control = parseControl(json);
      return RuntimeSnapshot(
        host: host,
        version: control.version,
        mode: mode,
        mixedPort: port,
        tunEnabled: tun,
        unifiedDelay: delay,
        lanIps: List<String>.unmodifiable(ips),
        revision: host == RuntimeHost.web ? revision as String : null,
        lastOperation: control.lastOperation,
        recoveryRequired: recovery,
      );
    }
    throw invalid;
  }
}

typedef ControlState = ({
  RuntimeVersion version,
  CommandReceipt? lastOperation,
});

ControlState parseControl(Object? json) {
  const invalid = FormatException('运行版本或命令结果无效');
  if (json case {
    'sessionId': String session,
    'sequence': int sequence,
  } when session.isNotEmpty && sequence >= 0) {
    CommandReceipt? receipt;
    final last = json['lastOperation'];
    if (last != null) {
      if (last case {
        'id': String id,
        'outcome': String name,
      } when id.isNotEmpty) {
        final outcome = CommandOutcome.values.asNameMap()[name];
        if (outcome == null) throw invalid;
        receipt = (id: id, outcome: outcome);
      } else {
        throw invalid;
      }
    }
    return (
      version: (sessionId: session, sequence: sequence),
      lastOperation: receipt,
    );
  }
  throw invalid;
}
