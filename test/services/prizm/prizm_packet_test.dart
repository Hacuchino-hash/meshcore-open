import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/models/channel.dart';
import 'package:meshcore_open/services/prizm/prizm_packet.dart';

import 'prizm_test_support.dart';

void main() {
  group('capture HARD RULE: only the node heard directly', () {
    test('a flood packet credits its last hop', () {
      final packet = PrizmHeardPacket.fromLogFrame(
        logRxFrame(
          routeType: routeTypeFlood,
          payloadType: payloadTypeGRPTXT,
          hashSize: 2,
          path: [0xAA, 0xBB, 0xCC, 0xDD],
          payload: [1, 2, 3],
        ),
      )!;
      expect(packet.hopCount, 2);
      expect(packet.directlyHeardKey, 'ccdd');
    });

    test('a transport flood credits its last hop too', () {
      final packet = PrizmHeardPacket.fromLogFrame(
        logRxFrame(
          routeType: routeTypeTransportFlood,
          payloadType: payloadTypeTXTMSG,
          transportCodes: [1, 2, 3, 4],
          hashSize: 3,
          path: [1, 2, 3, 4, 5, 6],
        ),
      )!;
      expect(packet.directlyHeardKey, '040506');
    });

    test('1-byte path hashes are excluded', () {
      final packet = PrizmHeardPacket.fromLogFrame(
        logRxFrame(
          routeType: routeTypeFlood,
          payloadType: payloadTypeGRPTXT,
          path: [0x11, 0x22],
        ),
      )!;
      expect(packet.directlyHeardKey, isNull);
    });

    test('direct packets add nothing to coverage', () {
      for (final route in [routeTypeDirect, routeTypeTransportDirect]) {
        final packet = PrizmHeardPacket.fromLogFrame(
          logRxFrame(
            routeType: route,
            payloadType: payloadTypeTXTMSG,
            transportCodes: route == routeTypeTransportDirect
                ? [9, 9, 9, 9]
                : null,
            hashSize: 2,
            path: [0xAA, 0xBB, 0xCC, 0xDD],
          ),
        )!;
        expect(packet.directlyHeardKey, isNull, reason: 'route $route');
      }
    });

    test('a 0-hop advert credits the advertiser key', () {
      final key = List<int>.generate(32, (i) => i);
      final packet = PrizmHeardPacket.fromLogFrame(
        logRxFrame(
          routeType: routeTypeFlood,
          payloadType: payloadTypeADVERT,
          payload: [...key, ...List.filled(70, 0)],
        ),
      )!;
      expect(packet.directlyHeardKey, prizmHex(key));
    });

    test('a 0-hop node-discover reply credits its 8 or 32-byte key', () {
      final key = List<int>.generate(32, (i) => 0xA0 + i % 16);
      final full = PrizmHeardPacket.fromLogFrame(
        logRxFrame(
          routeType: routeTypeDirect,
          payloadType: payloadTypeCONTROL,
          payload: [0x92, 0x10, 1, 2, 3, 4, ...key],
        ),
      )!;
      expect(full.directlyHeardKey, prizmHex(key));
      final prefix = PrizmHeardPacket.fromLogFrame(
        logRxFrame(
          routeType: routeTypeDirect,
          payloadType: payloadTypeCONTROL,
          payload: [0x92, 0x10, 1, 2, 3, 4, ...key.take(8)],
        ),
      )!;
      expect(prefix.directlyHeardKey, prizmHex(key.take(8).toList()));
    });

    test('TRACE path bytes are SNRs, never hashes', () {
      final packet = PrizmHeardPacket.fromLogFrame(
        logRxFrame(
          routeType: routeTypeFlood,
          payloadType: payloadTypeTRACE,
          hashSize: 2,
          path: [1, 2, 3, 4],
        ),
      )!;
      expect(packet.directlyHeardKey, isNull);
    });
  });

  group('parsing', () {
    test('reads SNR in quarter dB and RSSI as signed', () {
      final packet = PrizmHeardPacket.fromLogFrame(
        logRxFrame(
          routeType: routeTypeFlood,
          payloadType: payloadTypeACK,
          snr: -4.5,
          rssi: -118,
          payload: [1, 2, 3, 4],
        ),
      )!;
      expect(packet.snr, -4.5);
      expect(packet.rssi, -118);
    });

    test('rejects other frames, truncated paths and reserved lengths', () {
      expect(
        PrizmHeardPacket.fromLogFrame(
          logRxFrame(
            routeType: routeTypeFlood,
            payloadType: payloadTypeACK,
          ).sublist(0, 3),
        ),
        isNull,
      );
      final truncated = logRxFrame(
        routeType: routeTypeFlood,
        payloadType: payloadTypeACK,
        hashSize: 2,
        path: [1, 2, 3, 4],
      );
      expect(
        PrizmHeardPacket.fromLogFrame(
          truncated.sublist(0, truncated.length - 1),
        ),
        isNull,
      );
      final reserved = logRxFrame(
        routeType: routeTypeFlood,
        payloadType: payloadTypeACK,
      )..[4] = 0xC1;
      expect(PrizmHeardPacket.fromLogFrame(reserved), isNull);
    });
  });

  group('meta records', () {
    test('keep the header, transport codes, path byte and path only', () {
      final frame = logRxFrame(
        routeType: routeTypeTransportFlood,
        payloadType: payloadTypeTXTMSG,
        transportCodes: [0xC1, 0xC2, 0xC3, 0xC4],
        hashSize: 2,
        path: [0xAA, 0xBB],
        payload: List<int>.generate(40, (i) => 0xE0 + i % 16),
      );
      final packet = PrizmHeardPacket.fromLogFrame(frame)!;
      expect(
        prizmHex(packet.metaRaw),
        '${prizmHex([frame[3]])}c1c2c3c4'
        '41'
        'aabb',
      );
      // Not one payload byte reaches the meta record.
      expect(packet.metaRaw.length, frame.length - 3 - 40);
    });

    test('a 0-hop packet keeps just header and path byte', () {
      final packet = PrizmHeardPacket.fromLogFrame(
        logRxFrame(
          routeType: routeTypeDirect,
          payloadType: payloadTypeREQ,
          payload: [9, 9, 9],
        ),
      )!;
      expect(packet.metaRaw, [packet.header, 0]);
    });
  });

  group('privacy filter', () {
    final hashtag = Channel(
      index: 1,
      name: '#nodak',
      psk: Channel.derivePskFromHashtag('#nodak'),
    );
    final private = Channel.fromHex(
      2,
      'Family',
      '00112233445566778899aabbccddeeff',
    );
    final allow = PrizmChannelAllowList.from([hashtag, private]);

    PrizmHeardPacket packet(int type, [List<int> payload = const [1, 2]]) =>
        PrizmHeardPacket.fromLogFrame(
          logRxFrame(
            routeType: routeTypeFlood,
            payloadType: type,
            payload: payload,
          ),
        )!;

    test('public-by-design types are full', () {
      for (final type in [
        payloadTypeADVERT,
        payloadTypeTRACE,
        payloadTypePATH,
        payloadTypeACK,
        payloadTypeCONTROL,
      ]) {
        expect(allow.modeFor(packet(type)), PrizmRecordMode.full);
      }
    });

    test('direct messages, requests and logins are meta', () {
      for (final type in [
        payloadTypeTXTMSG,
        payloadTypeREQ,
        payloadTypeRESPONSE,
        payloadTypeANONREQ,
        payloadTypeMULTIPART,
        payloadTypeRawCustom,
      ]) {
        expect(allow.modeFor(packet(type)), PrizmRecordMode.meta);
      }
    });

    test('Public and hashtag channel traffic is full', () {
      final public = Channel.parsePskHex(Channel.publicChannelPsk);
      expect(
        allow.modeFor(packet(payloadTypeGRPTXT, channelPayload(public))),
        PrizmRecordMode.full,
      );
      expect(
        allow.modeFor(packet(payloadTypeGRPDATA, channelPayload(hashtag.psk))),
        PrizmRecordMode.full,
      );
    });

    test('private channels and unknown keys are meta', () {
      expect(
        allow.modeFor(packet(payloadTypeGRPTXT, channelPayload(private.psk))),
        PrizmRecordMode.meta,
      );
      final forged = channelPayload(hashtag.psk)..[1] ^= 0xFF;
      expect(
        allow.modeFor(packet(payloadTypeGRPTXT, forged)),
        PrizmRecordMode.meta,
      );
    });

    test('a #name channel with some other key is not public', () {
      final fake = Channel.fromHex(3, '#nodak2', private.pskHex);
      expect(PrizmChannelAllowList.isPublicByDesign(fake), isFalse);
      expect(PrizmChannelAllowList.isPublicByDesign(hashtag), isTrue);
    });

    test('channels the user excluded are meta', () {
      final excluded = PrizmChannelAllowList.from(
        [hashtag],
        excludedPskHex: {hashtag.pskHex, Channel.publicChannelPsk},
      );
      final public = Channel.parsePskHex(Channel.publicChannelPsk);
      expect(
        excluded.modeFor(packet(payloadTypeGRPTXT, channelPayload(public))),
        PrizmRecordMode.meta,
      );
      expect(
        excluded.modeFor(
          packet(payloadTypeGRPTXT, channelPayload(hashtag.psk)),
        ),
        PrizmRecordMode.meta,
      );
    });
  });
}
