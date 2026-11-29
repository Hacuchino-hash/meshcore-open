import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:meshcore_open/connector/meshcore_protocol.dart';

/// A 0x88 frame: `[0x88][snr x4][rssi][header][codes?][path len][path][payload]`.
Uint8List logRxFrame({
  required int routeType,
  required int payloadType,
  List<int> path = const [],
  int hashSize = 1,
  List<int>? transportCodes,
  List<int> payload = const [],
  double snr = -3.25,
  int rssi = -110,
}) {
  final hops = hashSize == 0 ? 0 : path.length ~/ hashSize;
  return Uint8List.fromList([
    pushCodeLogRxData,
    (snr * 4).round() & 0xFF,
    rssi & 0xFF,
    (payloadType << 2) | routeType,
    ...?transportCodes,
    ((hashSize - 1) << 6) | hops,
    ...path,
    ...payload,
  ]);
}

/// A GRP_TXT payload that authenticates under [psk]: `[hash][mac x2][ct]`.
List<int> channelPayload(List<int> psk, {int blocks = 1}) {
  final ciphertext = List<int>.generate(16 * blocks, (i) => (i * 7) & 0xFF);
  final key = Uint8List(32)..setRange(0, psk.length, psk);
  final mac = crypto.Hmac(crypto.sha256, key).convert(ciphertext).bytes;
  return [crypto.sha256.convert(psk).bytes[0], mac[0], mac[1], ...ciphertext];
}
