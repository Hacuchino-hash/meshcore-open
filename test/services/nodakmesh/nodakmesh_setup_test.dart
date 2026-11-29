import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/l10n/app_localizations_en.dart';
import 'package:meshcore_open/models/channel.dart';
import 'package:meshcore_open/services/nodakmesh/nodakmesh_setup.dart';
import 'package:meshcore_open/services/nodakmesh/prizm_heard.dart';

void main() {
  group('preset', () {
    test('the US preset is done', () {
      expect(
        presetState(freq: 910525, bwHz: 62500, sf: 7, cr: 5),
        SetupState.done,
      );
    });

    test('anything else needs fixing', () {
      expect(
        presetState(freq: 910525, bwHz: 250000, sf: 11, cr: 5),
        SetupState.todo,
      );
      expect(
        presetState(freq: 915800, bwHz: 62500, sf: 7, cr: 5),
        SetupState.todo,
      );
      expect(
        presetState(freq: 910525, bwHz: 62500, sf: 7, cr: 8),
        SetupState.todo,
      );
    });

    test('unknown until the radio reported', () {
      expect(
        presetState(freq: null, bwHz: 62500, sf: 7, cr: 5),
        SetupState.unknown,
      );
    });
  });

  group('#nodakmesh channel', () {
    final psk = Channel.derivePskFromHashtag('#nodakmesh');

    test('found by key, under any name', () {
      final channels = [
        Channel(index: 0, name: 'Public', psk: Uint8List(16)),
        Channel(index: 3, name: 'ND', psk: psk),
      ];
      expect(channelState(channels: channels, loaded: true), SetupState.done);
    });

    test('missing once loaded, unknown before', () {
      final other = [
        Channel(
          index: 0,
          name: '#nodakmesh',
          psk: Channel.derivePskFromHashtag('#other'),
        ),
      ];
      expect(channelState(channels: other, loaded: true), SetupState.todo);
      expect(channelState(channels: other, loaded: false), SetupState.unknown);
    });

    test('the first free slot skips used and unconfirmed slots', () {
      final channels = [
        Channel(index: 0, name: 'Public', psk: Uint8List(16)),
        Channel(index: 1, name: 'x', psk: psk),
      ];
      expect(freeChannelSlot(channels, 8, {2}), 3);
      expect(freeChannelSlot(channels, 2, {}), isNull);
    });
  });

  test('a status needs set-up only when something is known wrong', () {
    const unknown = NodakMeshSetupStatus(
      preset: SetupState.unknown,
      channel: SetupState.unknown,
      advert: SetupState.todo,
      observer: SetupState.todo,
    );
    expect(unknown.radioNeedsSetup, isFalse);
    const wrong = NodakMeshSetupStatus(
      preset: SetupState.todo,
      channel: SetupState.done,
      advert: SetupState.done,
      observer: SetupState.done,
    );
    expect(wrong.radioNeedsSetup, isTrue);
  });

  group('72-hour rule', () {
    final l10n = AppLocalizationsEn();
    final now = DateTime(2026, 11, 29, 12);

    test('never down before 72 hours of silence', () {
      for (final hours in [0, 1, 24, 48, 71]) {
        final heard = now.subtract(Duration(hours: hours));
        expect(prizmCallsDown(heard, now), isFalse, reason: '$hours h');
        expect(prizmHeardLabel(l10n, heard, now), startsWith('Last heard'));
      }
      final almost = now.subtract(
        const Duration(hours: 71, minutes: 59, seconds: 59),
      );
      expect(prizmCallsDown(almost, now), isFalse);
      expect(prizmHeardLabel(l10n, almost, now), isNot(contains('Down')));
    });

    test('down from 72 hours on', () {
      final heard = now.subtract(const Duration(hours: 72));
      expect(prizmCallsDown(heard, now), isTrue);
      expect(prizmHeardLabel(l10n, heard, now), 'Down: last heard 3d ago');
    });

    test('never heard is not down', () {
      expect(prizmCallsDown(null, now), isFalse);
      expect(prizmHeardLabel(l10n, null, now), l10n.hub_notHeardYet);
    });

    test('times read naturally', () {
      expect(
        prizmHeardLabel(l10n, now.subtract(const Duration(minutes: 5)), now),
        'Last heard 5m ago',
      );
      expect(
        prizmHeardLabel(l10n, now.subtract(const Duration(hours: 30)), now),
        'Last heard 1d ago',
      );
    });
  });
}
