import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../../connector/meshcore_protocol.dart';
import '../../connector/raw_packet.dart';
import '../../models/channel.dart';

const int routeTypeTransportFlood = 0;
const int routeTypeFlood = 1;
const int routeTypeDirect = 2;
const int routeTypeTransportDirect = 3;

/// Firmware MAX_PATH_SIZE and MAX_PACKET_PAYLOAD.
const int _maxPathBytes = 64;
const int _maxPayloadBytes = 184;

/// One packet the radio heard, from a `PUSH_CODE_LOG_RX_DATA` (0x88) frame:
/// `[0x88][snr x4 int8][rssi int8][raw packet]`.
class PrizmHeardPacket {
  final double snr;
  final int rssi;
  final Uint8List raw;
  final int header;
  final Uint8List? transportCodes;
  final int pathLengthByte;
  final int hashSize;
  final Uint8List path;
  final Uint8List payload;

  PrizmHeardPacket._({
    required this.snr,
    required this.rssi,
    required this.raw,
    required this.header,
    required this.transportCodes,
    required this.pathLengthByte,
    required this.hashSize,
    required this.path,
    required this.payload,
  });

  int get routeType => header & 0x03;
  int get payloadType => (header >> 2) & 0x0F;
  int get hopCount => pathLengthByte & 63;
  bool get isFlood =>
      routeType == routeTypeFlood || routeType == routeTypeTransportFlood;

  /// Parses a 0x88 frame; null when it is not one or the packet is malformed.
  static PrizmHeardPacket? fromLogFrame(Uint8List frame) {
    if (frame.length < 5 || frame[0] != pushCodeLogRxData) return null;
    final snr = frame[1].toSigned(8) / 4.0;
    final rssi = frame[2].toSigned(8);
    final raw = Uint8List.fromList(frame.sublist(3));
    var i = 0;
    final header = raw[i++];
    final routeType = header & 0x03;
    Uint8List? codes;
    if (routeType == routeTypeTransportFlood ||
        routeType == routeTypeTransportDirect) {
      if (raw.length < i + 4) return null;
      codes = Uint8List.fromList(raw.sublist(i, i + 4));
      i += 4;
    }
    if (raw.length < i + 1) return null;
    final pathLengthByte = raw[i++];
    // 0xFF and hash size code 3 (4 bytes) are reserved by the firmware.
    if (pathLengthByte == 0xFF || (pathLengthByte >> 6) == 3) return null;
    final pathBytes = decodePathByteLen(pathLengthByte);
    if (pathBytes > _maxPathBytes || raw.length < i + pathBytes) return null;
    final path = Uint8List.fromList(raw.sublist(i, i + pathBytes));
    i += pathBytes;
    final payload = Uint8List.fromList(raw.sublist(i));
    if (payload.length > _maxPayloadBytes) return null;
    return PrizmHeardPacket._(
      snr: snr,
      rssi: rssi,
      raw: raw,
      header: header,
      transportCodes: codes,
      pathLengthByte: pathLengthByte,
      hashSize: decodePathHashWidth(pathLengthByte),
      path: path,
      payload: payload,
    );
  }

  /// Header, transport codes, path-length byte and path: never a payload
  /// byte. This is what a `meta` record carries.
  Uint8List get metaRaw =>
      Uint8List.fromList([header, ...?transportCodes, pathLengthByte, ...path]);

  /// The node the radio heard directly, by the capture HARD RULE, as
  /// lowercase hex; null when this packet names none.
  ///
  /// - FLOOD with a path: the last hop (each flood forwarder appends its
  ///   hash), only for 2-byte or longer hashes.
  /// - DIRECT with a path: nothing (direct forwarders consume the front of
  ///   the path, so the last entry is not who was heard).
  /// - No path: a 0-hop advert's key, or a node-discover reply's 8 or 32-byte
  ///   key. TRACE carries per-hop SNR in its path bytes, never hashes.
  String? get directlyHeardKey {
    if (payloadType == payloadTypeTRACE) return null;
    if (hopCount > 0) {
      if (!isFlood || hashSize < 2) return null;
      return _hex(path.sublist(path.length - hashSize));
    }
    if (payloadType == payloadTypeADVERT && payload.length >= pubKeySize) {
      return _hex(payload.sublist(0, pubKeySize));
    }
    if (payloadType == payloadTypeCONTROL &&
        payload.length >= 14 &&
        payload[0] & 0xF0 == 0x90) {
      final keyLength = payload.length - 6 >= 32 ? 32 : 8;
      return _hex(payload.sublist(6, 6 + keyLength));
    }
    return null;
  }
}

/// Whether a record carries the whole packet or only its routing header.
enum PrizmRecordMode { full, meta }

/// A channel whose traffic may be uploaded whole.
class PrizmAllowedChannel {
  final String name;
  final Uint8List psk;
  final int hashByte;

  PrizmAllowedChannel(this.name, this.psk)
    : hashByte = crypto.sha256.convert(psk).bytes[0];

  /// The firmware's MAC check: HMAC-SHA256 with the key zero-padded to 32
  /// bytes, over the ciphertext, first 2 bytes. Nothing is decrypted.
  bool verifies(Uint8List mac, Uint8List ciphertext) {
    final key = Uint8List(32)..setRange(0, psk.length, psk);
    final digest = crypto.Hmac(crypto.sha256, key).convert(ciphertext).bytes;
    return digest[0] == mac[0] && digest[1] == mac[1];
  }
}

/// Public channels whose traffic is uploaded in full: the Public channel and
/// `#name` channels whose key is derived from the name, minus any the user
/// switched off. Every other channel is private.
class PrizmChannelAllowList {
  final List<PrizmAllowedChannel> channels;

  const PrizmChannelAllowList(this.channels);

  static final Uint8List publicChannelPsk = Channel.parsePskHex(
    Channel.publicChannelPsk,
  );

  /// Whether [channel] is public by design (and so may be allow-listed).
  static bool isPublicByDesign(Channel channel) {
    if (channel.isEmpty) return false;
    if (channel.isPublicChannel) return true;
    if (channel.name.length < 2 || !channel.name.startsWith('#')) return false;
    final derived = Channel.derivePskFromHashtag(channel.name);
    return _sameBytes(derived, channel.psk);
  }

  /// From the radio's channel slots; [excludedPskHex] are the public channels
  /// the user chose not to share. Public is included even when the radio has
  /// no Public slot, unless excluded.
  factory PrizmChannelAllowList.from(
    Iterable<Channel> slots, {
    Set<String> excludedPskHex = const {},
  }) {
    final byPsk = <String, PrizmAllowedChannel>{};
    if (!excludedPskHex.contains(Channel.publicChannelPsk)) {
      byPsk[Channel.publicChannelPsk] = PrizmAllowedChannel(
        'Public',
        publicChannelPsk,
      );
    }
    for (final channel in slots) {
      if (!isPublicByDesign(channel)) continue;
      if (excludedPskHex.contains(channel.pskHex)) continue;
      byPsk.putIfAbsent(
        channel.pskHex,
        () => PrizmAllowedChannel(channel.name, channel.psk),
      );
    }
    return PrizmChannelAllowList(byPsk.values.toList());
  }

  /// The allow-listed channel a GRP_TXT/GRP_DATA payload
  /// `[channel hash][MAC x2][ciphertext]` belongs to, or null.
  PrizmAllowedChannel? match(Uint8List payload) {
    if (payload.length < 3 + 16) return null;
    final ciphertext = Uint8List.sublistView(payload, 3);
    if (ciphertext.length % 16 != 0) return null;
    final mac = Uint8List.sublistView(payload, 1, 3);
    for (final channel in channels) {
      if (channel.hashByte == payload[0] && channel.verifies(mac, ciphertext)) {
        return channel;
      }
    }
    return null;
  }

  /// Full for public-by-design traffic (adverts, traces, paths, acks,
  /// control, and allow-listed channels); meta for everything that may be
  /// private (direct messages, requests, logins, other channels).
  PrizmRecordMode modeFor(PrizmHeardPacket packet) {
    switch (packet.payloadType) {
      case payloadTypeADVERT:
      case payloadTypeTRACE:
      case payloadTypePATH:
      case payloadTypeACK:
      case payloadTypeCONTROL:
        return PrizmRecordMode.full;
      case payloadTypeGRPTXT:
      case payloadTypeGRPDATA:
        return match(packet.payload) == null
            ? PrizmRecordMode.meta
            : PrizmRecordMode.full;
      default:
        return PrizmRecordMode.meta;
    }
  }
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String _hex(List<int> bytes) => prizmHex(bytes);

/// Lowercase hex.
String prizmHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
