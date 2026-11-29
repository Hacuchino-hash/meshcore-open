import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/services/prizm/prizm_auth.dart';
import 'package:meshcore_open/services/prizm/prizm_mqtt.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

/// A scripted broker on the other end of an in-memory WebSocket.
class _FakeBroker {
  _FakeBroker({this.connackCode = 0, this.ackPublishes = true}) {
    final (client, server) = fakes(protocol: 'mqtt');
    this.client = client;
    this.server = server;
    server.events.listen((event) {
      if (event is! BinaryDataReceived) return;
      for (final packet in _reader.add(event.data)) {
        received.add(packet);
        switch (packet.type) {
          case 1: // CONNECT
            server.sendBytes(Uint8List.fromList([0x20, 2, 0, connackCode]));
          case 3: // PUBLISH QoS 1
            if (!ackPublishes) break;
            final topicLength = packet.body[0] << 8 | packet.body[1];
            final id = packet.body.sublist(2 + topicLength, 4 + topicLength);
            // Split the PUBACK across two messages on purpose.
            server.sendBytes(Uint8List.fromList([0x40]));
            server.sendBytes(Uint8List.fromList([2, ...id]));
        }
      }
    });
  }

  final int connackCode;
  final bool ackPublishes;
  late final WebSocket client;
  late final WebSocket server;
  final PrizmMqttReader _reader = PrizmMqttReader();
  final List<PrizmMqttPacket> received = [];

  PrizmWebSocketFactory get factory =>
      (uri, protocols) => AdapterWebSocketChannel(client);
}

final _login = PrizmBrokerLogin('v1_AB', 'h.p.sig', DateTime.utc(2030));

void main() {
  group('codec', () {
    test('CONNECT is MQTT 3.1.1 with clean session and credentials', () {
      final bytes = PrizmMqttCodec.connect(
        clientId: 'c',
        username: 'u',
        password: 'p',
        keepAliveSeconds: 60,
      );
      expect(bytes, [
        0x10, 19, //
        0, 4, ...ascii.encode('MQTT'), 4, 0xC2, 0, 60,
        0, 1, ...ascii.encode('c'),
        0, 1, ...ascii.encode('u'),
        0, 1, ...ascii.encode('p'),
      ]);
    });

    test('PUBLISH is QoS 1, not retained, with a packet id', () {
      final bytes = PrizmMqttCodec.publish(
        topic: 't/x',
        payload: [1, 2],
        packetId: 0x0102,
      );
      expect(bytes, [0x32, 9, 0, 3, ...ascii.encode('t/x'), 1, 2, 1, 2]);
    });

    test('long payloads use a multi-byte remaining length', () {
      final bytes = PrizmMqttCodec.publish(
        topic: 't',
        payload: List.filled(200, 0),
        packetId: 1,
      );
      // 2 + 1 + 2 + 200 = 205 = 0xCD 0x01
      expect(bytes.sublist(0, 3), [0x32, 0xCD, 0x01]);
      expect(PrizmMqttReader().add(bytes).single.body.length, 205);
    });

    test('the reader buffers packets split across messages', () {
      final reader = PrizmMqttReader();
      expect(reader.add([0x20]), isEmpty);
      expect(reader.add([2, 0]), isEmpty);
      final packets = reader.add([0, 0xD0, 0]);
      expect(packets.map((p) => p.type), [2, 13]);
    });
  });

  group('connection', () {
    test('connects, publishes and waits for each PUBACK', () async {
      final broker = _FakeBroker();
      final connection = await PrizmMqttConnection.open(
        uri: Uri.parse('wss://broker.test/'),
        clientId: 'nodakmesh-app-ab',
        login: _login,
        factory: broker.factory,
      );
      expect(
        await connection.publish('meshcore/client/ab/packets', '{}'),
        isTrue,
      );
      expect(
        await connection.publish('meshcore/client/ab/rf', '{"a":1}'),
        isTrue,
      );
      final connect = broker.received.first;
      expect(connect.type, 1);
      expect(
        utf8.decode(connect.body, allowMalformed: true),
        contains('v1_AB'),
      );
      final publishes = broker.received.where((p) => p.type == 3).toList();
      expect(publishes, hasLength(2));
      await connection.close();
      expect(connection.isOpen, isFalse);
    });

    test('a refused login throws with the CONNACK code', () async {
      final broker = _FakeBroker(connackCode: 5);
      await expectLater(
        PrizmMqttConnection.open(
          uri: Uri.parse('wss://broker.test/'),
          clientId: 'c',
          login: _login,
          factory: broker.factory,
        ),
        throwsA(isA<PrizmMqttRefused>().having((e) => e.code, 'code', 5)),
      );
    });

    test('a lost link fails waiting publishes and completes done', () async {
      final broker = _FakeBroker(ackPublishes: false);
      final connection = await PrizmMqttConnection.open(
        uri: Uri.parse('wss://broker.test/'),
        clientId: 'c',
        login: _login,
        factory: broker.factory,
      );
      final pending = connection.publish('t', 'x');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await broker.server.close();
      expect(await pending, isFalse);
      await connection.done.timeout(const Duration(seconds: 2));
      expect(await connection.publish('t', 'y'), isFalse);
    });
  });
}
