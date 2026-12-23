import 'dart:convert';
import 'dart:math';

import 'api_exception.dart';
import 'runtime_snapshot.dart';

/// The caller must retire this session before accepting further writes.
class RuntimeUncertain extends ApiException {
  RuntimeUncertain([super.message = '无法确认运行配置，需从已保存的配置恢复内核']);
}

class ControlClient {
  ControlClient({required this.read, required this.send});

  final Future<RuntimeSnapshot> Function() read;
  final Future<ControlState> Function(Map<String, dynamic>) send;

  Future<RuntimeSnapshot> snapshot({
    String? revision,
    RuntimeHost? host,
  }) async {
    final state = await read();
    final expectedHost = revision == null ? host : RuntimeHost.web;
    if (expectedHost != null && state.host != expectedHost) {
      throw ApiException('运行快照与当前平台不匹配');
    }
    if (state.recoveryRequired) throw RuntimeUncertain();
    if (revision != null && state.revision != revision) {
      throw ApiException('服务器配置已更改', statusCode: 409);
    }
    return state;
  }

  Future<RuntimeVersion> replace(String payload, {RuntimeVersion? expected}) =>
      _execute({'payload': payload}, expected);

  Future<void> setMode(String mode) async {
    await _execute({'mode': mode}, null);
  }

  Future<RuntimeVersion> _execute(
    Map<String, dynamic> change,
    RuntimeVersion? expected,
  ) async {
    if (expected == null) {
      final before = await snapshot();
      if (before.host != RuntimeHost.desktop) {
        throw ApiException('运行配置由宿主管理');
      }
      expected = before.version;
    }
    final random = Random.secure();
    final id = base64Url.encode(List.generate(18, (_) => random.nextInt(256)));
    final next = (
      sessionId: expected.sessionId,
      sequence: expected.sequence + 1,
    );
    try {
      final result = await send({
        ...change,
        'id': id,
        'sessionId': expected.sessionId,
        'expectedSequence': expected.sequence,
      });
      if (result.version == next &&
          result.lastOperation == (id: id, outcome: CommandOutcome.applied)) {
        return next;
      }
    } on ApiException catch (error) {
      final code = error.statusCode;
      if (code != null && code >= 400 && code < 500) rethrow;
    } on FormatException {
      // An invalid receipt can still follow a successful write.
    }

    // Never replay a write on timeout. A read may even overtake the write,
    // so an absent receipt cannot prove that the command was rejected.
    final RuntimeSnapshot observed;
    try {
      observed = await snapshot();
    } on Exception {
      throw RuntimeUncertain();
    }
    final last = observed.lastOperation;
    if (observed.host != RuntimeHost.desktop ||
        observed.version != next ||
        last == null ||
        last.id != id) {
      throw RuntimeUncertain();
    }
    switch (last.outcome) {
      case CommandOutcome.applied:
        return next;
      case CommandOutcome.rejected:
        throw ApiException('内核未接受变更，已保留原配置');
      case CommandOutcome.unknown:
        throw RuntimeUncertain();
    }
  }
}
