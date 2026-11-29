import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshcore_open/services/prizm/prizm_api_client.dart';

void main() {
  final pk = 'AB' * 32;
  final requests = <http.Request>[];

  PrizmApiClient client(http.Response Function(http.Request) handler) {
    requests.clear();
    return PrizmApiClient(
      baseUrl: 'https://prizm.test',
      client: MockClient((request) async {
        requests.add(request);
        return handler(request);
      }),
    );
  }

  http.Response json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  test('claim start returns the code, lower-case key, bearer', () async {
    final api = client(
      (_) =>
          json({'code': 'PZ7K3Q', 'expires': 1795990000, 'status': 'waiting'}),
    );
    final claim = await api.repeaterClaimStart('pza_x', pk);
    expect(claim.code, 'PZ7K3Q');
    expect(claim.waiting, isTrue);
    expect(claim.expiresAt!.millisecondsSinceEpoch, 1795990000000);
    expect(requests.single.method, 'POST');
    expect(
      requests.single.url.path,
      '/api/prizm/app/repeaters/${pk.toLowerCase()}/claim',
    );
    expect(requests.single.headers['Authorization'], 'Bearer pza_x');
  });

  test('claim start keeps the status of a refusal', () async {
    for (final status in [409, 429, 400]) {
      final api = client((_) => json({'error': 'nope'}, status));
      await expectLater(
        api.repeaterClaimStart('pza_x', pk),
        throwsA(
          isA<PrizmApiException>().having(
            (e) => e.statusCode,
            'status',
            status,
          ),
        ),
      );
    }
  });

  test('claim check: verified, waiting, and none on 404', () async {
    var api = client(
      (_) => json({'code': '', 'expires': 0, 'status': 'verified'}),
    );
    expect((await api.repeaterClaimCheck('pza_x', pk)).verified, isTrue);
    api = client((_) => json({'error': 'no claim in progress'}, 404));
    final none = await api.repeaterClaimCheck('pza_x', pk);
    expect(none.status, 'none');
    expect(none.verified || none.waiting, isFalse);
  });

  test('cancel is a DELETE', () async {
    final api = client((_) => json({'canEdit': false}));
    await api.repeaterClaimCancel('pza_x', pk);
    expect(requests.single.method, 'DELETE');
  });

  test('profile: hardware fields, canEdit and a waiting claim', () async {
    final api = client(
      (_) => json({
        'antenna': 'Rokland 5.8 dBi',
        'hardware': 'Heltec V3',
        'firmware': 'v1.18.0 (Build: 15 Oct 2026)',
        'hardwareSource': 'app',
        'hardwareAt': '2026-11-29T18:00:00Z',
        'canEdit': true,
        'maintainer': true,
        'maintainers': ['Josh'],
        'claim': {'code': 'PZ7K3Q', 'expires': 1795990000, 'status': 'waiting'},
      }),
    );
    final p = await api.repeaterProfile('pza_x', pk);
    expect(p.hardware, 'Heltec V3');
    expect(p.firmware, startsWith('v1.18.0'));
    expect(p.hardwareSource, 'app');
    expect(p.hardwareAt, isNotNull);
    expect(p.canEdit, isTrue);
    expect(p.maintainers, ['Josh']);
    expect(p.claim?.code, 'PZ7K3Q');
  });

  test('hardware PUT sends only hardware, firmware and source', () async {
    final api = client((_) => json({'ok': true}));
    await api.putRepeaterHardware(
      'pza_x',
      pk,
      hardware: 'Heltec V3',
      firmware: 'v1.18.0',
    );
    expect(requests.single.method, 'PUT');
    expect(jsonDecode(requests.single.body), {
      'hardware': 'Heltec V3',
      'firmware': 'v1.18.0',
      'source': 'app',
    });
  });

  test('hardware PUT by a non-maintainer is a 403', () async {
    final api = client(
      (_) =>
          json({'error': "only this repeater's maintainers can edit it"}, 403),
    );
    await expectLater(
      api.putRepeaterHardware('pza_x', pk, hardware: 'a', firmware: 'b'),
      throwsA(isA<PrizmApiException>().having((e) => e.statusCode, 's', 403)),
    );
  });

  test('/me lists maintained repeaters', () async {
    final api = client(
      (_) => json({
        'user': {
          'name': 'Josh',
          'maintains': [
            {'pk': pk, 'name': 'Fargo Tower'},
          ],
          'nodes': [],
        },
      }),
    );
    final me = await api.me('pza_x');
    expect(me.maintains.single.pk, pk.toLowerCase());
    expect(me.maintains.single.name, 'Fargo Tower');
  });

  test('network stats from /api/stats, observers and phones', () async {
    final now = DateTime.utc(2026, 11, 29, 21, 30);
    final api = client((request) {
      switch (request.url.path) {
        case '/api/stats':
          return json({
            'counts': {'repeaters': 67, 'rooms': 5, 'companions': 32},
          });
        case '/api/observers':
          return json({
            'observers': [
              {'last_seen': '2026-11-29T21:23:18Z'},
              {'last_seen': '2026-11-29T20:00:00Z'},
              {'last_seen': null},
            ],
          });
        default:
          return json({'online': 1, 'today': 2});
      }
    });
    final stats = await api.networkStats(now: now);
    expect(stats.repeaters, 67);
    expect(stats.rooms, 5);
    expect(stats.observersNow, 1);
    expect(stats.phonesNow, 1);
    final back = PrizmNetworkStats.fromJson(stats.toJson())!;
    expect(back.repeaters, 67);
    expect(back.fetchedAt.isAtSameMomentAs(stats.fetchedAt), isTrue);
  });

  test('network stats work without the phone count', () async {
    final api = client((request) {
      if (request.url.path == '/api/stats') {
        return json({
          'counts': {'repeaters': 3},
        });
      }
      if (request.url.path == '/api/observers') {
        return json({'observers': []});
      }
      return json({'error': 'not found'}, 404);
    });
    final stats = await api.networkStats();
    expect(stats.repeaters, 3);
    expect(stats.phonesNow, isNull);
  });

  test('node status: last heard and battery; null when unknown', () async {
    var api = client((request) {
      if (request.url.path.endsWith('/battery')) {
        return json({'latest_mv': 3987, 'latest_ts': '2026-11-29T20:00:00Z'});
      }
      return json({
        'node': {
          'name': 'Fargo Tower',
          'role': 'repeater',
          'last_heard': '2026-11-29T21:18:35Z',
          'last_seen': '2026-11-29T21:00:00Z',
          'battery_mv': null,
        },
      });
    });
    final status = (await api.nodeStatus(pk))!;
    expect(status.pk, pk.toLowerCase());
    expect(
      status.lastHeard!.isAtSameMomentAs(
        DateTime.utc(2026, 11, 29, 21, 18, 35),
      ),
      isTrue,
    );
    expect(status.batteryMv, 3987);
    expect(
      requests.map((r) => r.url.path),
      contains('/api/nodes/${pk.toLowerCase()}'),
    );

    api = client((_) => json({'error': 'Not found'}, 404));
    expect(await api.nodeStatus(pk), isNull);
  });

  test('antenna catalog: groups, gain (null when unknown) and kind', () async {
    final api = client(
      (_) => json({
        'groups': [
          {
            'name': 'Outdoor and base station',
            'antennas': [
              {
                'name': 'RAK 5.8 dBi Fiberglass Antenna',
                'gainDbi': 5.8,
                'kind': 'base',
              },
              {'name': 'Mystery whip', 'gainDbi': null, 'kind': 'handheld'},
            ],
          },
        ],
      }),
    );
    final groups = await api.antennaCatalog();
    expect(requests.single.url.path, '/api/prizm/antennas/catalog');
    expect(requests.single.headers.containsKey('Authorization'), isFalse);
    expect(groups.single.name, 'Outdoor and base station');
    expect(groups.single.antennas.first.gainDbi, 5.8);
    expect(groups.single.antennas.last.gainDbi, isNull);
    expect(groups.single.antennas.last.kind, 'handheld');
  });

  test('node profile: empty, read and partial PUT', () async {
    var api = client((_) => json({}));
    final empty = await api.nodeProfile('pza_x', pk);
    expect(empty.antenna, '');
    expect(
      requests.single.url.path,
      '/api/prizm/app/node/${pk.toLowerCase()}/profile',
    );

    api = client((_) => json({'antenna': 'A', 'gainDbi': 3, 'heightFt': 20}));
    final p = await api.nodeProfile('pza_x', pk);
    expect(p.gainDbi, 3.0);
    expect(p.heightFt, 20.0);

    api = client((_) => json({'ok': true}));
    await api.putNodeProfile('pza_x', pk, {'heightFt': 25});
    expect(jsonDecode(requests.single.body), {'heightFt': 25});

    api = client(
      (_) => json({'error': 'that node is a maintained repeater'}, 409),
    );
    await expectLater(
      api.putNodeProfile('pza_x', pk, {'antenna': 'A'}),
      throwsA(isA<PrizmApiException>().having((e) => e.statusCode, 's', 409)),
    );
  });
}
