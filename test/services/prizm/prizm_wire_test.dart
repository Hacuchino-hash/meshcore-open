import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/services/prizm/prizm_packet.dart';
import 'package:meshcore_open/services/prizm/prizm_position.dart';
import 'package:meshcore_open/services/prizm/prizm_wire.dart';

import 'prizm_test_support.dart';

Uint8List _stats(int type, List<int> Function(ByteData) fill, int length) {
  final data = ByteData(length)
    ..setUint8(0, respCodeStats)
    ..setUint8(1, type);
  fill(data);
  return data.buffer.asUint8List();
}

Uint8List _core({int mv = 3921, int uptime = 86400}) =>
    _stats(statsTypeCore, (d) {
      d.setUint16(2, mv, Endian.little);
      d.setUint32(4, uptime, Endian.little);
      d.setUint16(8, 0, Endian.little);
      d.setUint8(10, 2);
      return [];
    }, 11);

Uint8List _radio() => _stats(statsTypeRadio, (d) {
  d.setInt16(2, -112, Endian.little);
  d.setInt8(4, -96);
  d.setInt8(5, 29); // 7.25 dB
  d.setUint32(6, 41, Endian.little);
  d.setUint32(10, 932, Endian.little);
  return [];
}, 14);

Uint8List _packets({bool withErrors = true}) => _stats(statsTypePackets, (d) {
  final values = [5120, 37, 30, 7, 4000, 1120, if (withErrors) 12];
  for (var i = 0; i < values.length; i++) {
    d.setUint32(2 + i * 4, values[i], Endian.little);
  }
  return [];
}, withErrors ? 30 : 26);

void main() {
  const location = PrizmRecordLocation(
    lat: 46.8771864,
    lon: -96.7898031,
    accuracyMeters: 4.1,
    altitudeMeters: 274.2,
    verticalAccuracyMeters: 6.0,
    speedMps: 13.4,
    bearingDegrees: 271.0,
    fixAgeMs: 420,
  );

  test('timestamps are RFC 3339 UTC with milliseconds', () {
    expect(
      prizmTimestamp(DateTime.utc(2026, 11, 27, 18, 4, 5, 123)),
      '2026-11-27T18:04:05.123Z',
    );
    expect(
      prizmTimestamp(DateTime.utc(2026, 1, 2, 3, 4, 5)),
      '2026-01-02T03:04:05.000Z',
    );
    // A local time is written as UTC.
    final local = DateTime.utc(2026, 6, 1, 12).toLocal();
    expect(prizmTimestamp(local), '2026-06-01T12:00:00.000Z');
  });

  test('a full record has the contract fields, names and values', () {
    final frame = logRxFrame(
      routeType: routeTypeFlood,
      payloadType: payloadTypeADVERT,
      payload: List.filled(40, 7),
    );
    final packet = PrizmHeardPacket.fromLogFrame(frame)!;
    final record = prizmPacketRecord(
      packet: packet,
      mode: PrizmRecordMode.full,
      heardAt: DateTime.utc(2026, 11, 27, 18, 4, 5, 123),
      location: location,
    );
    expect(jsonDecode(jsonEncode(record)), {
      'mode': 'full',
      'raw': prizmHex(frame.sublist(3)),
      'SNR': -3.25,
      'RSSI': -110,
      'timestamp': '2026-11-27T18:04:05.123Z',
      'gps': {
        'lat': 46.877186,
        'lon': -96.789803,
        'acc_m': 4.1,
        'alt_m': 274.2,
        'v_acc_m': 6.0,
        'speed_mps': 13.4,
        'bearing_deg': 271.0,
        'fix_age_ms': 420,
        'interpolated': false,
      },
    });
  });

  test('a meta record carries only header and path', () {
    final frame = logRxFrame(
      routeType: routeTypeFlood,
      payloadType: payloadTypeTXTMSG,
      hashSize: 2,
      path: [0xAB, 0xCD],
      payload: List.filled(30, 0x55),
    );
    final record = prizmPacketRecord(
      packet: PrizmHeardPacket.fromLogFrame(frame)!,
      mode: PrizmRecordMode.meta,
      heardAt: DateTime.utc(2026),
      location: const PrizmRecordLocation(
        lat: 46.9,
        lon: -96.8,
        accuracyMeters: 3,
        interpolated: true,
      ),
    );
    expect(record['mode'], 'meta');
    expect(record['raw'], '${prizmHex([frame[3]])}41abcd');
    expect(record['raw'], isNot(contains('55')));
    final gps = record['gps'] as Map;
    expect(gps.keys, ['lat', 'lon', 'acc_m', 'interpolated']);
    expect(gps['interpolated'], isTrue);
  });

  test('the batch envelope wraps already-encoded records', () {
    final json = prizmBatchJson(
      origin: 'Josh "mobile"',
      originId: 'ABCDEF',
      records: ['{"mode":"full"}', '{"mode":"meta"}'],
    );
    expect(jsonDecode(json), {
      'origin': 'Josh "mobile"',
      'origin_id': 'abcdef',
      'direction': 'rx',
      'records': [
        {'mode': 'full'},
        {'mode': 'meta'},
      ],
    });
  });

  group('RF samples', () {
    final at = DateTime.utc(2026, 11, 27, 18, 5);

    test('carry every counter the radio reported', () {
      final health = PrizmRadioHealth()
        ..addStatsFrame(_core())
        ..addStatsFrame(_radio())
        ..addStatsFrame(_packets());
      final json = prizmRfSampleJson(
        at: at,
        location: location,
        health: health,
        stationary: false,
      )!;
      expect(jsonDecode(json), {
        'timestamp': '2026-11-27T18:05:00.000Z',
        'gps': {'lat': 46.877186, 'lon': -96.789803, 'acc_m': 4.1},
        'stationary': false,
        'uptime_secs': 86400,
        'battery_mv': 3921,
        'queue_len': 2,
        'errors': 0,
        'noise_floor': -112,
        'last_rssi': -96,
        'last_snr': 7.25,
        'tx_air_secs': 41,
        'rx_air_secs': 932,
        'recv': 5120,
        'sent': 37,
        'flood_rx': 4000,
        'direct_rx': 1120,
        'flood_tx': 30,
        'direct_tx': 7,
        'recv_errors': 12,
      });
    });

    test('are not sent without uptime_secs', () {
      final health = PrizmRadioHealth()..addStatsFrame(_radio());
      expect(
        prizmRfSampleJson(at: at, location: location, health: health),
        isNull,
      );
    });

    test('leave out what the firmware does not report, never 0', () {
      final health = PrizmRadioHealth()
        ..addStatsFrame(_core(mv: 0))
        ..addStatsFrame(_packets(withErrors: false));
      final sample =
          jsonDecode(
                prizmRfSampleJson(at: at, location: location, health: health)!,
              )
              as Map;
      expect(sample.containsKey('recv_errors'), isFalse);
      expect(sample.containsKey('battery_mv'), isFalse);
      expect(sample.containsKey('noise_floor'), isFalse);
      expect(sample.containsKey('stationary'), isFalse);
      expect(sample['recv'], 5120);
      expect(sample['uptime_secs'], 86400);
    });

    test('ignore short and foreign frames', () {
      final health = PrizmRadioHealth();
      expect(health.addStatsFrame(_core().sublist(0, 8)), isFalse);
      expect(health.addStatsFrame(Uint8List.fromList([respCodeOk])), isFalse);
      expect(health.uptimeSecs, isNull);
    });
  });
}
