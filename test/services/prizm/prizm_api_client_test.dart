import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshcore_open/services/prizm/prizm_api_client.dart';

void main() {
  final requests = <http.Request>[];
  PrizmApiClient client(int status, Object body) {
    requests.clear();
    return PrizmApiClient(
      baseUrl: 'https://prizm.test',
      client: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode(body), status);
      }),
    );
  }

  Map<String, dynamic> sentBody() =>
      jsonDecode(requests.single.body) as Map<String, dynamic>;

  test('swaps the code and verifier for an app token', () async {
    final api = client(200, {
      'token': 'pza_secret',
      'expiresAt': 1810000000,
      'user': {'name': 'Josh'},
    });
    final session = await api.exchangeCode('code1', 'v' * 43);
    expect(session.token, 'pza_secret');
    expect(session.userName, 'Josh');
    expect(session.expiresAt.millisecondsSinceEpoch, 1810000000000);
    expect(requests.single.url.path, '/api/prizm/app/token');
    expect(sentBody(), {'code': 'code1', 'codeVerifier': 'v' * 43});
    expect(requests.single.headers.containsKey('Authorization'), isFalse);
  });

  test('401 means sign in again', () async {
    final api = client(401, {'error': 'not signed in'});
    await expectLater(
      api.claimStart('pza_x', 'ab' * 32),
      throwsA(isA<PrizmUnauthorizedException>()),
    );
    expect(requests.single.headers['Authorization'], 'Bearer pza_x');
  });

  test('/me without a user is a lost sign-in too', () async {
    final api = client(200, {'enabled': true});
    await expectLater(
      api.me('pza_x'),
      throwsA(isA<PrizmUnauthorizedException>()),
    );
  });

  test('/me lists claimed nodes', () async {
    final api = client(200, {
      'user': {
        'name': 'Josh',
        'nodes': [
          {
            'pk': 'AB' * 32,
            'name': 'Truck',
            'nodeType': 'vehicle',
            'online': true,
            'lastData': '2026-11-27T18:00:00Z',
          },
          'junk',
        ],
      },
    });
    final me = await api.me('pza_x');
    expect(me.name, 'Josh');
    expect(me.nodes.single.pk, 'ab' * 32);
    expect(me.nodes.single.nodeType, 'vehicle');
    expect(me.nodes.single.online, isTrue);
    expect(me.nodes.single.lastData, DateTime.utc(2026, 11, 27, 18));
  });

  group('claim finish', () {
    final device = {
      'name': 'Truck',
      'model': 'Heltec V3',
      'fwVersion': 'v1.18.0',
      'fwBuild': '13 Nov 2026',
      'fwVerCode': 12,
      'txPowerDbm': 22,
      'maxTxPowerDbm': 22,
      'radio': {'freqMHz': 910.525, 'bwKHz': 62.5, 'sf': 7, 'cr': 5},
      'clientRepeat': false,
      'pathHashMode': 1,
    };

    Future<PrizmClaimResult> finish(int status, Object body) =>
        client(status, body).claimFinish(
          'pza_x',
          pk: 'AB' * 32,
          nonce: 'n' * 32,
          signatureHex: 'cd' * 64,
          nodeType: 'vehicle',
          device: device,
          takeOver: false,
        );

    test('sends exactly the contract body', () async {
      final result = await finish(200, {'claimed': true});
      expect(result.status, PrizmClaimStatus.claimed);
      expect(requests.single.url.path, '/api/prizm/app/claim/finish');
      expect(sentBody(), {
        'pk': 'ab' * 32,
        'nonce': 'n' * 32,
        'signature': 'cd' * 64,
        'nodeType': 'vehicle',
        'device': device,
        'takeOver': false,
      });
      expect(requests.single.body.toLowerCase(), isNot(contains('pin')));
    });

    test('409 owned says by whom', () async {
      final result = await finish(409, {'error': 'owned', 'ownedBy': 'Sam'});
      expect(result.status, PrizmClaimStatus.owned);
      expect(result.ownedBy, 'Sam');
    });

    test('410 is an expired nonce and 400 a rejection', () async {
      expect((await finish(410, {})).status, PrizmClaimStatus.expired);
      final rejected = await finish(400, {
        'error': "the signature doesn't match this node",
      });
      expect(rejected.status, PrizmClaimStatus.rejected);
      expect(rejected.message, "the signature doesn't match this node");
    });
  });

  test('stop claiming and delete use the contract routes', () async {
    var api = client(200, {'ok': true});
    await api.deleteNode('pza_x', 'AB' * 32);
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '/api/prizm/app/node/${'ab' * 32}');
    api = client(200, {'queued': true, 'nodes': 2});
    expect(await api.deleteData('pza_x'), 2);
    expect(requests.single.url.path, '/api/prizm/app/data/delete');
  });

  test('broker config falls back to the production broker', () async {
    var api = client(200, {
      'enabled': true,
      'host': 'broker.test',
      'port': 8443,
      'audience': 'aud.test',
    });
    var config = await api.brokerConfig();
    expect(config.uri.toString(), 'wss://broker.test:8443/');
    expect(config.audience, 'aud.test');
    api = client(500, {});
    config = await api.brokerConfig();
    expect(config.uri.toString(), 'wss://mqtt.nodakmesh.org/');
    expect(config.audience, 'mqtt.nodakmesh.org');
  });
}
