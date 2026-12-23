import 'package:clashx/client/api_exception.dart';
import 'package:clashx/client/control_client.dart';
import 'package:clashx/client/runtime_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _snapshot({int sequence = 0}) => {
  'protocol': 1,
  'sessionId': 'current',
  'host': 'desktop',
  'sequence': sequence,
  'mode': 'rule',
  'mixedPort': 7890,
  'tunEnabled': false,
  'unifiedDelay': true,
  'lanIps': ['10.0.0.1'],
  'recoveryRequired': false,
};

void main() {
  test('invalid or incomplete runtime responses fail closed', () {
    for (final changes in [
      {'protocol': 2},
      {'host': 'web'},
      {'host': 'unknown'},
      {'sessionId': ''},
      {'mixedPort': 65536},
      {'mode': 'unexpected'},
      {'tunEnabled': 1},
      {
        'lanIps': [123],
      },
      {'sequence': -1},
      {
        'lastOperation': {'id': 'a', 'outcome': 'maybe'},
      },
    ]) {
      expect(
        () => RuntimeSnapshot.fromJson({..._snapshot(), ...changes}),
        throwsFormatException,
      );
    }
  });

  for (final scenario in [
    'applied',
    'rejected',
    'unknown',
    'unreachable',
    'missing',
    'new session',
    'new sequence',
    'other id',
    'unconfirmed',
  ]) {
    test(
      'lost reply with $scenario outcome never replays the command',
      () async {
        var writes = 0;
        String? id;
        final client = ControlClient(
          read: () async {
            if (writes == 0) return RuntimeSnapshot.fromJson(_snapshot());
            if (scenario == 'unreachable') throw ApiException.timeout();
            final json = _snapshot(
              sequence: scenario == 'new sequence' ? 2 : 1,
            );
            if (scenario == 'new session') json['sessionId'] = 'replacement';
            if (scenario == 'unconfirmed') json['recoveryRequired'] = true;
            if (scenario != 'missing') {
              json['lastOperation'] = {
                'id': scenario == 'other id' ? 'other' : id,
                'outcome': const {'rejected', 'unknown'}.contains(scenario)
                    ? scenario
                    : 'applied',
              };
            }
            return RuntimeSnapshot.fromJson(json);
          },
          send: (command) async {
            writes++;
            expect(command['sessionId'], 'current');
            expect(command['expectedSequence'], 0);
            id = command['id'] as String;
            throw ApiException.timeout();
          },
        );
        final write = client.replace('next');
        if (scenario == 'applied') {
          expect(await write, (sessionId: 'current', sequence: 1));
        } else if (scenario == 'rejected') {
          await expectLater(
            write,
            throwsA(allOf(isA<ApiException>(), isNot(isA<RuntimeUncertain>()))),
          );
        } else {
          await expectLater(write, throwsA(isA<RuntimeUncertain>()));
        }
        expect(writes, 1);
      },
    );
  }

  test(
    'a compensating write is fenced by the original accepted version',
    () async {
      final client = ControlClient(
        read: () => fail('compensation must never take a new baseline'),
        send: (command) async {
          expect(command['sessionId'], 'original');
          expect(command['expectedSequence'], 42);
          throw ApiException('stale', statusCode: 409);
        },
      );
      await expectLater(
        client.replace('old', expected: (sessionId: 'original', sequence: 42)),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 409)),
      );
    },
  );

  test(
    'Web catalog and live fields must come from the same revision',
    () async {
      final client = ControlClient(
        read: () async => RuntimeSnapshot.fromJson({
          ..._snapshot(),
          'host': 'web',
          'catalogRevision': 'B',
          'mixedPort': 0,
        }),
        send: (_) => fail('hosted mutations may not use desktop commands'),
      );
      expect((await client.snapshot(revision: 'B')).mixedPort, 0);
      await expectLater(
        client.snapshot(revision: 'A'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 409)),
      );
      await expectLater(client.setMode('global'), throwsA(isA<ApiException>()));
    },
  );
}
