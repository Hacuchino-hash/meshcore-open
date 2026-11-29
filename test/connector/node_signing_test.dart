import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/connector/meshcore_connector.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/connector/pending_command_replies.dart';
import 'package:meshcore_open/review_mode/review_radio.dart';
import 'package:meshcore_open/services/message_retry_service.dart';
import 'package:meshcore_open/services/path_history_service.dart';
import 'package:meshcore_open/services/storage_service.dart';
import 'package:meshcore_open/storage/prefs_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A radio that signs like companion MyMesh.cpp: SIGN_START opens a buffer,
/// SIGN_DATA appends (OK, or ERR BAD_STATE without a buffer), SIGN_FINISH
/// answers RESP_CODE_SIGNATURE with an Ed25519 signature over the buffer.
class _SigningRadio extends ReviewRadio {
  _SigningRadio(this.keyPair)
    : super(
        scheduledMessageInterval: const Duration(hours: 1),
        ackDelay: const Duration(milliseconds: 50),
        replyDelay: const Duration(hours: 1),
      );

  final SimpleKeyPair keyPair;
  List<int>? buffer;
  final List<int> chunkSizes = [];
  bool failFinish = false;

  @override
  void handle(Uint8List frame) {
    switch (frame[0]) {
      case cmdSignStart:
        buffer = [];
        emitForTest(Uint8List.fromList([respCodeSignStart, 0, 0, 0x20, 0, 0]));
        return;
      case cmdSignData:
        if (buffer == null) {
          emitForTest(Uint8List.fromList([respCodeErr, 4]));
          return;
        }
        chunkSizes.add(frame.length - 1);
        buffer!.addAll(frame.sublist(1));
        emitForTest(Uint8List.fromList([respCodeOk]));
        return;
      case cmdSignFinish:
        final data = buffer;
        buffer = null;
        if (data == null || failFinish) {
          emitForTest(Uint8List.fromList([respCodeErr, 4]));
          return;
        }
        Ed25519().sign(data, keyPair: keyPair).then((sig) {
          emitForTest(Uint8List.fromList([respCodeSignature, ...sig.bytes]));
        });
        return;
    }
    super.handle(frame);
  }
}

Future<void> _waitFor(bool Function() condition) async {
  final end = DateTime.now().add(const Duration(seconds: 8));
  while (!condition()) {
    if (DateTime.now().isAfter(end)) fail('Timed out waiting for condition');
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sign frames match companion MyMesh.cpp', () {
    expect(buildSignStartFrame(), [33]);
    expect(buildSignDataFrame([1, 2, 3]), [34, 1, 2, 3]);
    expect(buildSignFinishFrame(), [35]);
    expect(replyCodeForCommand(buildSignStartFrame()), respCodeSignStart);
    expect(replyCodeForCommand(buildSignDataFrame([1])), respCodeOk);
    expect(replyCodeForCommand(buildSignFinishFrame()), respCodeSignature);
    expect(1 + signDataChunkSize, lessThanOrEqualTo(maxFrameSize));
  });

  group('signWithNode', () {
    // NotificationService is a process-wide singleton, so the tests share
    // one connector and reconnect it to a fresh radio.
    late MeshCoreConnector connector;
    late SimpleKeyPair keyPair;
    late _SigningRadio radio;

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      PrefsManager.reset();
      await PrefsManager.initialize();
      connector = MeshCoreConnector();
      connector.initialize(
        retryService: MessageRetryService(),
        pathHistoryService: PathHistoryService(StorageService()),
      );
    });

    setUp(() async {
      keyPair = await Ed25519().newKeyPair();
      radio = _SigningRadio(keyPair);
      connector.reviewRadioFactoryForTest = () => radio;
      await connector.connectReview();
      await _waitFor(() => connector.selfName != null);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });

    tearDown(() => connector.disconnect());

    test(
      'sends the data in bounded chunks and returns a valid signature',
      () async {
        final data = Uint8List.fromList(List.generate(400, (i) => i & 0xFF));
        final signature = await connector.signWithNode(data);
        expect(signature, hasLength(64));
        expect(radio.chunkSizes, [160, 160, 80]);
        final publicKey = await keyPair.extractPublicKey();
        expect(
          await Ed25519().verify(
            data,
            signature: Signature(signature, publicKey: publicKey),
          ),
          isTrue,
        );
      },
    );

    test('an ERR on SIGN_FINISH fails the signing', () async {
      radio.failFinish = true;
      await expectLater(
        connector.signWithNode(Uint8List.fromList([1, 2, 3])),
        throwsA(isA<FirmwareCommandException>()),
      );
      radio.failFinish = false;
      // The next signing is not blocked by the failed one.
      expect(
        await connector.signWithNode(Uint8List.fromList([4])),
        hasLength(64),
      );
    });
  });
}
