import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/services/nodakmesh/repeater_hardware.dart';

void main() {
  group('board', () {
    test('reads the manufacturer name', () {
      expect(parseBoardReply('Heltec V3'), 'Heltec V3');
      expect(parseBoardReply('  RAK 4631\n'), 'RAK 4631');
      expect(parseBoardReply('> Station G2'), 'Station G2');
    });

    test('rejects errors and empty replies', () {
      expect(parseBoardReply(''), isNull);
      expect(parseBoardReply('Unknown command'), isNull);
      expect(parseBoardReply('Error: unsupported'), isNull);
      expect(parseBoardReply('ERR - nope'), isNull);
      expect(parseBoardReply('a\nb'), isNull);
      expect(parseBoardReply('x' * 61), isNull);
    });
  });

  group('ver', () {
    test('splits version and build date', () {
      final fw = parseVerReply('v1.18.0 (Build: 15 Oct 2026)')!;
      expect(fw.version, 'v1.18.0');
      expect(fw.build, '15 Oct 2026');
      expect(fw.display, 'v1.18.0 (Build: 15 Oct 2026)');
    });

    test('keeps forks and builds without a date', () {
      final fork = parseVerReply(
        '1.16.0-letsmesh.net-07a3ca9 (Build: 03-Jul-2026)',
      )!;
      expect(fork.version, '1.16.0-letsmesh.net-07a3ca9');
      expect(fork.build, '03-Jul-2026');
      final bare = parseVerReply('v1.11.0')!;
      expect(bare.build, isNull);
      expect(bare.display, 'v1.11.0');
    });

    test('rejects errors and text without a version number', () {
      expect(parseVerReply('Unknown command'), isNull);
      expect(parseVerReply('OK'), isNull);
      expect(parseVerReply(''), isNull);
    });
  });

  test('cached hardware survives a round trip', () {
    final hw = RepeaterHardware(
      hardware: 'Heltec V3',
      firmware: 'v1.18.0 (Build: 15 Oct 2026)',
      detectedAt: DateTime.fromMillisecondsSinceEpoch(1000),
      sharedHardware: 'Heltec V3',
    );
    final back = RepeaterHardware.fromJson(hw.toJson())!;
    expect(back.hardware, 'Heltec V3');
    expect(back.firmware, hw.firmware);
    expect(back.sharedHardware, 'Heltec V3');
    expect(back.sharedCurrent, isFalse);
    expect(back.copyWith(sharedFirmware: hw.firmware).sharedCurrent, isTrue);
  });
}
