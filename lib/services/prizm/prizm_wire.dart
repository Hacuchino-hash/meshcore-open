import 'dart:convert';
import 'dart:typed_data';

import '../../connector/meshcore_protocol.dart';
import 'prizm_packet.dart';
import 'prizm_position.dart';

/// Most records the server reads from one packets message.
const int prizmMaxBatchRecords = 500;

/// UTC RFC 3339 with exactly three fraction digits: `2026-11-27T18:04:05.123Z`.
String prizmTimestamp(DateTime time) {
  final t = time.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year.toString().padLeft(4, '0')}-${two(t.month)}-${two(t.day)}'
      'T${two(t.hour)}:${two(t.minute)}:${two(t.second)}'
      '.${t.millisecond.toString().padLeft(3, '0')}Z';
}

double _round(double value, int decimals) =>
    double.parse(value.toStringAsFixed(decimals));

/// A packet record's `gps` object. Absent values are left out.
Map<String, dynamic> prizmPacketGps(PrizmRecordLocation l) => {
  'lat': _round(l.lat, 6),
  'lon': _round(l.lon, 6),
  'acc_m': _round(l.accuracyMeters, 1),
  if (l.altitudeMeters != null) 'alt_m': _round(l.altitudeMeters!, 1),
  if (l.verticalAccuracyMeters != null)
    'v_acc_m': _round(l.verticalAccuracyMeters!, 1),
  if (l.speedMps != null) 'speed_mps': _round(l.speedMps!, 2),
  if (l.bearingDegrees != null) 'bearing_deg': _round(l.bearingDegrees!, 1),
  if (l.fixAgeMs != null) 'fix_age_ms': l.fixAgeMs,
  'interpolated': l.interpolated,
};

/// One record of a packets batch. A `full` record carries the whole packet;
/// a `meta` record only the header, transport codes, path byte and path.
Map<String, dynamic> prizmPacketRecord({
  required PrizmHeardPacket packet,
  required PrizmRecordMode mode,
  required DateTime heardAt,
  required PrizmRecordLocation location,
}) => {
  'mode': mode.name,
  'raw': prizmHex(mode == PrizmRecordMode.full ? packet.raw : packet.metaRaw),
  'SNR': packet.snr,
  'RSSI': packet.rssi,
  'timestamp': prizmTimestamp(heardAt),
  'gps': prizmPacketGps(location),
};

/// The packets message: `{"origin", "origin_id", "direction", "records"}`.
/// [records] are already-encoded record objects (as stored in the queue).
String prizmBatchJson({
  required String origin,
  required String originId,
  required List<String> records,
}) {
  final head = jsonEncode({
    'origin': origin,
    'origin_id': originId.toLowerCase(),
    'direction': 'rx',
  });
  return '${head.substring(0, head.length - 1)},"records":[${records.join(',')}]}';
}

/// What the radio reported for an RF sample. Every field is optional: older
/// firmware answers only some stats, and a value the radio did not report is
/// left out of the sample, never sent as 0.
class PrizmRadioHealth {
  int? batteryMv;
  int? uptimeSecs;
  int? errors;
  int? queueLen;
  int? noiseFloor;
  int? lastRssi;
  double? lastSnr;
  int? txAirSecs;
  int? rxAirSecs;
  int? recv;
  int? sent;
  int? floodTx;
  int? directTx;
  int? floodRx;
  int? directRx;
  int? recvErrors;

  /// Reads a RESP_CODE_STATS frame of any type into this. Returns false for
  /// a frame that is not one or is too short.
  bool addStatsFrame(Uint8List frame) {
    if (frame.length < 2 || frame[0] != respCodeStats) return false;
    final data = ByteData.sublistView(frame);
    switch (frame[1]) {
      case statsTypeCore:
        if (frame.length < 11) return false;
        final mv = data.getUint16(2, Endian.little);
        // Boards without a battery sensor report 0 mV: no reading.
        batteryMv = mv > 0 ? mv : null;
        uptimeSecs = data.getUint32(4, Endian.little);
        errors = data.getUint16(8, Endian.little);
        queueLen = frame[10];
        return true;
      case statsTypeRadio:
        if (frame.length < 14) return false;
        noiseFloor = data.getInt16(2, Endian.little);
        lastRssi = data.getInt8(4);
        lastSnr = data.getInt8(5) / 4.0;
        txAirSecs = data.getUint32(6, Endian.little);
        rxAirSecs = data.getUint32(10, Endian.little);
        return true;
      case statsTypePackets:
        if (frame.length < 26) return false;
        recv = data.getUint32(2, Endian.little);
        sent = data.getUint32(6, Endian.little);
        floodTx = data.getUint32(10, Endian.little);
        directTx = data.getUint32(14, Endian.little);
        floodRx = data.getUint32(18, Endian.little);
        directRx = data.getUint32(22, Endian.little);
        // recv_errors was added after the other counters.
        recvErrors = frame.length >= 30
            ? data.getUint32(26, Endian.little)
            : null;
        return true;
    }
    return false;
  }
}

/// The rf message, or null when it cannot be sent: the server drops a sample
/// without `uptime_secs`.
String? prizmRfSampleJson({
  required DateTime at,
  required PrizmRecordLocation location,
  required PrizmRadioHealth health,
  bool? stationary,
}) {
  final uptime = health.uptimeSecs;
  if (uptime == null) return null;
  return jsonEncode({
    'timestamp': prizmTimestamp(at),
    'gps': {
      'lat': _round(location.lat, 6),
      'lon': _round(location.lon, 6),
      'acc_m': _round(location.accuracyMeters, 1),
    },
    'stationary': ?stationary,
    'uptime_secs': uptime,
    'battery_mv': ?health.batteryMv,
    'queue_len': ?health.queueLen,
    'errors': ?health.errors,
    'noise_floor': ?health.noiseFloor,
    'last_rssi': ?health.lastRssi,
    'last_snr': ?health.lastSnr,
    'tx_air_secs': ?health.txAirSecs,
    'rx_air_secs': ?health.rxAirSecs,
    'recv': ?health.recv,
    'sent': ?health.sent,
    'flood_rx': ?health.floodRx,
    'direct_rx': ?health.directRx,
    'flood_tx': ?health.floodTx,
    'direct_tx': ?health.directTx,
    'recv_errors': ?health.recvErrors,
  });
}
