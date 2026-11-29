import 'dart:async';
import 'dart:typed_data';

import '../../connector/meshcore_connector.dart';
import '../../connector/meshcore_protocol.dart';
import '../../models/contact.dart';
import '../repeater_command_service.dart';
import 'repeater_claim_flow.dart';

/// The logged-in admin CLI of one repeater or room, through the same
/// [RepeaterCommandService] the repeater screens use. Its own reply prefixes
/// start at 0xC0 so it can run beside an open repeater screen.
class RepeaterCliSession implements RepeaterCli {
  final MeshCoreConnector _connector;
  final Contact _repeater;
  late final RepeaterCommandService _service = RepeaterCommandService(
    _connector,
    prefixStart: 0xC0,
  );
  StreamSubscription<Uint8List>? _frames;

  RepeaterCliSession(this._connector, this._repeater) {
    _frames = _connector.receivedFrames.listen(_onFrame);
  }

  void _onFrame(Uint8List frame) {
    if (frame.isEmpty) return;
    if (frame[0] != respCodeContactMsgRecv &&
        frame[0] != respCodeContactMsgRecvV3) {
      return;
    }
    final parsed = parseContactMessageText(frame);
    if (parsed == null) return;
    final prefix = parsed.senderPrefix;
    final target = _repeater.publicKey;
    if (prefix.length < 6 || target.length < 6) return;
    for (var i = 0; i < 6; i++) {
      if (prefix[i] != target[i]) return;
    }
    _service.handleResponse(_repeater, parsed.text);
  }

  /// The contact as the connector has it now (its path may have changed).
  Contact get _current {
    for (final c in _connector.contacts) {
      if (c.publicKeyHex == _repeater.publicKeyHex) return c;
    }
    return _repeater;
  }

  @override
  Future<String> send(String command) {
    if (!_connector.isConnected) {
      return Future.error(StateError('radio not connected'));
    }
    return _service.sendCommand(_current, command, retries: 2);
  }

  void dispose() {
    unawaited(_frames?.cancel());
    _frames = null;
    _service.dispose();
  }
}
