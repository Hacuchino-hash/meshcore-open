import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'prizm_auth.dart';

/// MQTT 3.1.1 packets for a publish-only client: CONNECT (clean session,
/// username and password, no will), PUBLISH at QoS 1, PINGREQ and DISCONNECT
/// out; CONNACK, PUBACK and PINGRESP in.
class PrizmMqttCodec {
  static const int connack = 2;
  static const int puback = 4;
  static const int pingresp = 13;

  static List<int> _remainingLength(int length) {
    final out = <int>[];
    do {
      var byte = length % 128;
      length ~/= 128;
      if (length > 0) byte |= 0x80;
      out.add(byte);
    } while (length > 0);
    return out;
  }

  static List<int> _string(String value) {
    final bytes = utf8.encode(value);
    return [bytes.length >> 8, bytes.length & 0xFF, ...bytes];
  }

  static Uint8List _packet(int firstByte, List<int> body) => Uint8List.fromList(
    [firstByte, ..._remainingLength(body.length), ...body],
  );

  static Uint8List connect({
    required String clientId,
    required String username,
    required String password,
    required int keepAliveSeconds,
  }) => _packet(0x10, [
    ..._string('MQTT'),
    4, // protocol level 3.1.1
    0xC2, // username, password, clean session
    keepAliveSeconds >> 8,
    keepAliveSeconds & 0xFF,
    ..._string(clientId),
    ..._string(username),
    ..._string(password),
  ]);

  static Uint8List publish({
    required String topic,
    required List<int> payload,
    required int packetId,
  }) => _packet(0x32, [
    ..._string(topic),
    packetId >> 8,
    packetId & 0xFF,
    ...payload,
  ]);

  static Uint8List pingreq() => Uint8List.fromList([0xC0, 0]);
  static Uint8List disconnect() => Uint8List.fromList([0xE0, 0]);
}

/// One packet read from the broker.
class PrizmMqttPacket {
  final int type;
  final Uint8List body;
  const PrizmMqttPacket(this.type, this.body);
}

/// Splits the broker's byte stream into packets. WebSocket messages need not
/// line up with MQTT packets, so bytes are buffered across messages.
class PrizmMqttReader {
  final List<int> _buffer = [];

  List<PrizmMqttPacket> add(List<int> bytes) {
    _buffer.addAll(bytes);
    final packets = <PrizmMqttPacket>[];
    while (true) {
      if (_buffer.length < 2) break;
      var length = 0;
      var multiplier = 1;
      var i = 1;
      var complete = false;
      while (i < _buffer.length && i <= 4) {
        final byte = _buffer[i++];
        length += (byte & 0x7F) * multiplier;
        multiplier *= 128;
        if (byte & 0x80 == 0) {
          complete = true;
          break;
        }
      }
      if (!complete) {
        if (i > 4) throw const FormatException('bad remaining length');
        break;
      }
      if (_buffer.length < i + length) break;
      packets.add(
        PrizmMqttPacket(
          _buffer[0] >> 4,
          Uint8List.fromList(_buffer.sublist(i, i + length)),
        ),
      );
      _buffer.removeRange(0, i + length);
    }
    return packets;
  }
}

/// The broker answered CONNECT with a refusal (4: bad username or password,
/// 5: not authorised).
class PrizmMqttRefused implements Exception {
  final int code;
  const PrizmMqttRefused(this.code);
  @override
  String toString() => 'Broker refused the login (code $code)';
}

typedef PrizmWebSocketFactory =
    WebSocketChannel Function(Uri uri, Iterable<String> protocols);

WebSocketChannel _defaultFactory(Uri uri, Iterable<String> protocols) =>
    WebSocketChannel.connect(uri, protocols: protocols);

/// A live MQTT session over a WebSocket (subprotocol `mqtt`). Publishes at
/// QoS 1 and waits for each PUBACK. [done] completes when the link is lost.
class PrizmMqttConnection {
  static const Duration keepAlive = Duration(seconds: 60);
  static const Duration ackTimeout = Duration(seconds: 15);

  final WebSocketChannel _channel;
  final PrizmMqttReader _reader = PrizmMqttReader();
  final Map<int, Completer<bool>> _pendingAcks = {};
  final Completer<void> _done = Completer<void>();
  Completer<int>? _connack;
  StreamSubscription<dynamic>? _sub;
  Timer? _pingTimer;
  DateTime _lastInbound = DateTime.now();
  int _nextPacketId = 1;

  PrizmMqttConnection._(this._channel);

  Future<void> get done => _done.future;
  bool get isOpen => !_done.isCompleted;

  static Future<PrizmMqttConnection> open({
    required Uri uri,
    required String clientId,
    required PrizmBrokerLogin login,
    PrizmWebSocketFactory? factory,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final channel = (factory ?? _defaultFactory)(uri, const ['mqtt']);
    final connection = PrizmMqttConnection._(channel);
    try {
      await channel.ready.timeout(timeout);
      connection._listen();
      final connack = connection._connack = Completer<int>();
      channel.sink.add(
        PrizmMqttCodec.connect(
          clientId: clientId,
          username: login.username,
          password: login.password,
          keepAliveSeconds: keepAlive.inSeconds,
        ),
      );
      final code = await connack.future.timeout(timeout);
      if (code != 0) throw PrizmMqttRefused(code);
      connection._startPings();
      return connection;
    } catch (_) {
      await connection.close();
      rethrow;
    }
  }

  void _listen() {
    _sub = _channel.stream.listen(
      (message) {
        if (message is! List<int>) return;
        _lastInbound = DateTime.now();
        final List<PrizmMqttPacket> packets;
        try {
          packets = _reader.add(message);
        } on FormatException {
          unawaited(close());
          return;
        }
        for (final packet in packets) {
          _onPacket(packet);
        }
      },
      onError: (_) => unawaited(close()),
      onDone: () => unawaited(close()),
      cancelOnError: true,
    );
  }

  void _onPacket(PrizmMqttPacket packet) {
    switch (packet.type) {
      case PrizmMqttCodec.connack:
        if (packet.body.length >= 2) _connack?.complete(packet.body[1]);
        _connack = null;
      case PrizmMqttCodec.puback:
        if (packet.body.length >= 2) {
          final id = packet.body[0] << 8 | packet.body[1];
          _pendingAcks.remove(id)?.complete(true);
        }
    }
  }

  void _startPings() {
    _pingTimer = Timer.periodic(keepAlive ~/ 2, (_) {
      if (DateTime.now().difference(_lastInbound) > keepAlive * 1.5) {
        unawaited(close());
        return;
      }
      _channel.sink.add(PrizmMqttCodec.pingreq());
    });
  }

  /// Publishes at QoS 1; true once the broker acknowledges it.
  Future<bool> publish(String topic, String payload) async {
    if (!isOpen) return false;
    final id = _nextPacketId;
    _nextPacketId = _nextPacketId == 0xFFFF ? 1 : _nextPacketId + 1;
    final ack = _pendingAcks[id] = Completer<bool>();
    _channel.sink.add(
      PrizmMqttCodec.publish(
        topic: topic,
        payload: utf8.encode(payload),
        packetId: id,
      ),
    );
    try {
      return await ack.future.timeout(ackTimeout);
    } on TimeoutException {
      _pendingAcks.remove(id);
      // A broker that stops answering is treated as gone.
      unawaited(close());
      return false;
    }
  }

  Future<void> close() async {
    if (_done.isCompleted) return;
    _pingTimer?.cancel();
    for (final ack in _pendingAcks.values) {
      if (!ack.isCompleted) ack.complete(false);
    }
    _pendingAcks.clear();
    final connack = _connack;
    if (connack != null && !connack.isCompleted) {
      connack.completeError(const PrizmMqttClosed());
    }
    _done.complete();
    try {
      _channel.sink.add(PrizmMqttCodec.disconnect());
    } catch (_) {}
    await _sub?.cancel();
    try {
      await _channel.sink.close().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }
}

class PrizmMqttClosed implements Exception {
  const PrizmMqttClosed();
  @override
  String toString() => 'Connection closed';
}
