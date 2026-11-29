import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshcore_open/connector/meshcore_connector.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/review_mode/review_radio.dart';
import 'package:meshcore_open/services/message_retry_service.dart';
import 'package:meshcore_open/services/path_history_service.dart';
import 'package:meshcore_open/services/prizm/prizm_api_client.dart';
import 'package:meshcore_open/services/prizm/prizm_geo.dart';
import 'package:meshcore_open/services/prizm/prizm_location_source.dart';
import 'package:meshcore_open/services/prizm/prizm_mqtt.dart';
import 'package:meshcore_open/services/prizm/prizm_observer_service.dart';
import 'package:meshcore_open/services/prizm/prizm_packet.dart';
import 'package:meshcore_open/services/prizm/prizm_position.dart';
import 'package:meshcore_open/services/prizm/prizm_settings.dart';
import 'package:meshcore_open/services/prizm/prizm_upload_queue.dart';
import 'package:meshcore_open/services/storage_service.dart';
import 'package:meshcore_open/storage/prefs_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

import 'prizm_test_support.dart';

/// Review radio that signs like companion MyMesh.cpp (CMD_SIGN_*).
class _SigningRadio extends ReviewRadio {
  _SigningRadio(this.keyPair)
    : super(
        scheduledMessageInterval: const Duration(hours: 1),
        ackDelay: const Duration(milliseconds: 50),
        replyDelay: const Duration(hours: 1),
      );

  final SimpleKeyPair keyPair;
  final List<int> _buffer = [];

  @override
  void handle(Uint8List frame) {
    switch (frame[0]) {
      case cmdSignStart:
        _buffer.clear();
        emitForTest(Uint8List.fromList([respCodeSignStart, 0, 0, 0x20, 0, 0]));
        return;
      case cmdSignData:
        _buffer.addAll(frame.sublist(1));
        emitForTest(Uint8List.fromList([respCodeOk]));
        return;
      case cmdSignFinish:
        final data = List<int>.of(_buffer);
        Ed25519().sign(data, keyPair: keyPair).then((sig) {
          emitForTest(Uint8List.fromList([respCodeSignature, ...sig.bytes]));
        });
        return;
    }
    super.handle(frame);
  }
}

class _FakeLocation extends PrizmLocationSource {
  final StreamController<PrizmFix> fixesController =
      StreamController<PrizmFix>.broadcast();

  @override
  Future<PrizmLocationAccess> check() async => PrizmLocationAccess.granted;

  @override
  Future<PrizmLocationAccess> request() async => PrizmLocationAccess.granted;

  @override
  Stream<PrizmFix> fixes(Duration interval) => fixesController.stream;

  void at(double lat, double lon, {DateTime? time}) => fixesController.add(
    PrizmFix(
      lat: lat,
      lon: lon,
      accuracyMeters: 4,
      speedMps: 10,
      time: time ?? DateTime.now(),
    ),
  );
}

/// A broker that accepts any login and acknowledges every publish.
class _Broker {
  _Broker() {
    final (client, server) = fakes(protocol: 'mqtt');
    _client = client;
    server.events.listen((event) {
      if (event is! BinaryDataReceived) return;
      for (final p in _reader.add(event.data)) {
        if (p.type == 1) {
          connects.add(p);
          server.sendBytes(Uint8List.fromList([0x20, 2, 0, 0]));
        } else if (p.type == 3) {
          final topicLength = p.body[0] << 8 | p.body[1];
          final topic = utf8.decode(p.body.sublist(2, 2 + topicLength));
          final id = p.body.sublist(2 + topicLength, 4 + topicLength);
          publishes.add((topic, utf8.decode(p.body.sublist(4 + topicLength))));
          server.sendBytes(Uint8List.fromList([0x40, 2, ...id]));
        }
      }
    });
  }

  late final WebSocket _client;
  final PrizmMqttReader _reader = PrizmMqttReader();
  final List<PrizmMqttPacket> connects = [];
  final List<(String, String)> publishes = [];

  PrizmWebSocketFactory get factory =>
      (uri, protocols) => AdapterWebSocketChannel(_client);
}

Future<void> _waitFor(bool Function() condition) async {
  final end = DateTime.now().add(const Duration(seconds: 8));
  while (!condition()) {
    if (DateTime.now().isAfter(end)) fail('Timed out waiting for condition');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MeshCoreConnector connector;
  late SimpleKeyPair keyPair;
  late String pk;
  final fence = PrizmGeofence.fromJson(
    File('assets/prizm/nd-mn.json').readAsStringSync(),
  );

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    PrefsManager.reset();
    await PrefsManager.initialize();
    connector = MeshCoreConnector();
    connector.initialize(
      retryService: MessageRetryService(),
      pathHistoryService: PathHistoryService(StorageService()),
    );
    keyPair = await Ed25519().newKeyPair();
    connector.reviewRadioFactoryForTest = () => _SigningRadio(keyPair);
    await connector.connectReview();
    await _waitFor(() => connector.selfPublicKey != null);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    pk = prizmHex(connector.selfPublicKey!);
  });

  tearDownAll(() => connector.disconnect());

  late List<http.Request> requests;
  late List<Map<String, dynamic>> claimedNodes;
  late _FakeLocation location;
  late _Broker broker;
  late MemoryPrizmUploadQueue queue;

  http.Client server({int meStatus = 200, bool ownedByOther = false}) {
    var owned = ownedByOther;
    return MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      if (path == '/api/prizm/me') {
        if (meStatus != 200) return http.Response('{}', meStatus);
        return http.Response(
          jsonEncode({
            'user': {'name': 'Josh', 'nodes': claimedNodes},
          }),
          200,
        );
      }
      if (path == '/api/config/observer-join') {
        return http.Response(
          jsonEncode({
            'enabled': true,
            'host': 'broker.test',
            'port': 443,
            'audience': 'mqtt.nodakmesh.org',
          }),
          200,
        );
      }
      if (path == '/api/prizm/app/claim/start') {
        return http.Response(
          jsonEncode({
            'nonce': 'n0nce0123456789abcdef',
            'message': 'prizm-claim:v1:$pk:4242:n0nce0123456789abcdef',
            'expiresAt':
                DateTime.now()
                    .add(const Duration(minutes: 5))
                    .millisecondsSinceEpoch ~/
                1000,
          }),
          200,
        );
      }
      if (path == '/api/prizm/app/claim/finish') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final sigHex = body['signature'] as String;
        final sig = [
          for (var i = 0; i < sigHex.length; i += 2)
            int.parse(sigHex.substring(i, i + 2), radix: 16),
        ];
        final valid = await Ed25519().verify(
          utf8.encode('prizm-claim:v1:$pk:4242:n0nce0123456789abcdef'),
          signature: Signature(
            sig,
            publicKey: await keyPair.extractPublicKey(),
          ),
        );
        if (!valid) {
          return http.Response('{"error":"bad signature"}', 400);
        }
        if (owned && body['takeOver'] != true) {
          return http.Response('{"error":"owned","ownedBy":"Sam"}', 409);
        }
        owned = false;
        claimedNodes = [
          {'pk': pk, 'name': 'x', 'nodeType': body['nodeType']},
        ];
        return http.Response('{"claimed":true}', 200);
      }
      return http.Response('{}', 404);
    });
  }

  Future<PrizmObserverService> start({
    bool claimed = true,
    bool sharing = true,
    int meStatus = 200,
    bool ownedByOther = false,
    List<PrizmPrivacyZone> zones = const [],
  }) async {
    requests = [];
    claimedNodes = claimed
        ? [
            {'pk': pk, 'name': 'Truck', 'nodeType': 'vehicle'},
          ]
        : [];
    FlutterSecureStorage.setMockInitialValues({
      'prizm_session': jsonEncode({
        'token': 'pza_test',
        'user': 'Josh',
        'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 86400,
      }),
    });
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = PrizmSettings(prefs);
    await settings.setSharing(sharing);
    await settings.setZones(zones);
    location = _FakeLocation();
    broker = _Broker();
    queue = MemoryPrizmUploadQueue();
    final service = PrizmObserverService(
      connector: connector,
      api: PrizmApiClient(
        client: server(meStatus: meStatus, ownedByOther: ownedByOther),
      ),
      location: location,
      geofence: fence,
      queue: queue,
      settings: settings,
      webSocketFactory: broker.factory,
    )..allowReviewRadio = true;
    addTearDown(service.dispose);
    await service.load();
    return service;
  }

  Uint8List advert() => logRxFrame(
    routeType: routeTypeFlood,
    payloadType: payloadTypeADVERT,
    payload: List<int>.generate(100, (i) => i),
  );

  void hear(Uint8List frame) => connector.handleFrameForTest(frame);

  test(
    'uploads what the radio hears, with its position, to its topic',
    () async {
      final service = await start();
      await _waitFor(() => service.brokerState == PrizmBrokerState.connected);
      expect(service.isActive, isTrue);

      // The broker login is a node-signed token for this radio.
      final connect = utf8.decode(
        broker.connects.single.body,
        allowMalformed: true,
      );
      expect(connect, contains('v1_${pk.toUpperCase()}'));

      location.at(46.8772, -96.7898);
      final frame = advert();
      hear(frame);
      // The next fix lets the packet's position be interpolated.
      location.at(
        46.8782,
        -96.7888,
        time: DateTime.now().add(const Duration(milliseconds: 500)),
      );
      await _waitFor(() => service.queuedRecords > 0);
      await service.debugFlush();
      await _waitFor(() => broker.publishes.isNotEmpty);

      final (topic, payload) = broker.publishes.first;
      expect(topic, 'meshcore/client/$pk/packets');
      final message = jsonDecode(payload) as Map<String, dynamic>;
      expect(message['origin_id'], pk);
      expect(message['direction'], 'rx');
      final records = (message['records'] as List).cast<Map<String, dynamic>>();
      final record = records.firstWhere(
        (r) => r['raw'] == prizmHex(frame.sublist(3)),
      );
      expect(record['mode'], 'full');
      expect(
        record['timestamp'],
        matches(RegExp(r'^\d{4}-\d\d-\d\dT[\d:]{8}\.\d{3}Z$')),
      );
      final gps = record['gps'] as Map<String, dynamic>;
      expect(gps['interpolated'], isTrue);
      expect(gps['lat'], closeTo(46.877, 0.002));
      expect(service.queuedRecords, 0);
      expect(service.sentToday, greaterThan(0));
      expect(service.isUploading, isTrue);
    },
  );

  test('nothing heard inside a privacy zone leaves the phone', () async {
    final service = await start(
      zones: const [
        PrizmPrivacyZone(name: 'Home', lat: 46.8772, lon: -96.7898),
      ],
    );
    await _waitFor(() => service.isActive);
    location.at(46.8772, -96.7898);
    hear(advert());
    location.at(
      46.8772,
      -96.7898,
      time: DateTime.now().add(const Duration(milliseconds: 500)),
    );
    await _waitFor(() => service.withheldToday > 0);
    expect(await queue.count(), 0);
    expect(service.pauseReasons, contains(PrizmPauseReason.privacyZone));
  });

  test('pauses outside North Dakota and Minnesota', () async {
    final service = await start();
    await _waitFor(() => service.isActive);
    location.at(43.5446, -96.7311); // Sioux Falls
    hear(advert());
    location.at(
      43.5447,
      -96.7311,
      time: DateTime.now().add(const Duration(milliseconds: 500)),
    );
    await _waitFor(
      () => service.pauseReasons.contains(PrizmPauseReason.outsideArea),
    );
    expect(await queue.count(), 0);
    expect(service.isUploading, isFalse);
  });

  test('sharing off pauses everything', () async {
    final service = await start(sharing: false);
    await _waitFor(() => service.claimState == PrizmClaimState.claimed);
    expect(service.isActive, isFalse);
    expect(service.pauseReasons, [PrizmPauseReason.sharingOff]);
  });

  test('claims the radio by signature and takes over after asking', () async {
    final service = await start(claimed: false, ownedByOther: true);
    await _waitFor(() => service.claimState == PrizmClaimState.notClaimed);
    expect(service.pauseReasons, contains(PrizmPauseReason.notClaimed));

    expect(await service.claim('vehicle'), PrizmClaimOutcome.ownedByOther);
    expect(service.pendingOwner, 'Sam');
    expect(await service.confirmTakeOver(), PrizmClaimOutcome.claimed);
    expect(service.claimState, PrizmClaimState.claimed);

    final finishes = requests
        .where((r) => r.url.path == '/api/prizm/app/claim/finish')
        .map((r) => jsonDecode(r.body) as Map<String, dynamic>)
        .toList();
    expect(finishes.map((f) => f['takeOver']), [false, true]);
    // Same nonce and signature both times: the server keeps the nonce.
    expect(finishes[0]['signature'], finishes[1]['signature']);
    expect(finishes[0]['nodeType'], 'vehicle');
    final device = finishes[0]['device'] as Map<String, dynamic>;
    expect(device['name'], connector.selfName);
    expect(
      device.keys.toSet().difference({
        'name',
        'model',
        'fwVersion',
        'fwBuild',
        'fwVerCode',
        'txPowerDbm',
        'maxTxPowerDbm',
        'radio',
        'clientRepeat',
        'pathHashMode',
      }),
      isEmpty,
    );
    await _waitFor(() => service.isActive);
  });

  test('a lost sign-in asks to sign in again', () async {
    final service = await start(meStatus: 401);
    await _waitFor(() => !service.isSignedIn);
    expect(service.sessionExpired, isTrue);
    expect(service.isActive, isFalse);
    expect(service.pauseReasons.first, PrizmPauseReason.notSignedIn);
  });
}
