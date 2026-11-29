import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/services/prizm/prizm_geo.dart';
import 'package:meshcore_open/services/prizm/prizm_position.dart';

final _t0 = DateTime.utc(2026, 11, 27, 18, 0, 0);

PrizmFix _fix(
  double lat,
  double lon,
  int ms, {
  double acc = 4,
  double? speed,
  double? bearing,
  double? alt,
}) => PrizmFix(
  lat: lat,
  lon: lon,
  accuracyMeters: acc,
  time: _t0.add(Duration(milliseconds: ms)),
  speedMps: speed,
  bearingDegrees: bearing,
  altitudeMeters: alt,
);

void main() {
  group('position resolver', () {
    test('interpolates between fixes under 5 s apart', () {
      final r = PrizmPositionResolver()
        ..add(_fix(46.0, -97.0, 0, acc: 3, speed: 10, bearing: 350, alt: 270))
        ..add(
          _fix(46.1, -96.8, 2000, acc: 6, speed: 20, bearing: 10, alt: 280),
        );
      final l = r.resolve(_t0.add(const Duration(milliseconds: 500)))!;
      expect(l.interpolated, isTrue);
      expect(l.fixAgeMs, isNull);
      expect(l.lat, closeTo(46.025, 1e-9));
      expect(l.lon, closeTo(-96.95, 1e-9));
      expect(l.accuracyMeters, 6);
      expect(l.speedMps, closeTo(12.5, 1e-9));
      expect(l.altitudeMeters, closeTo(272.5, 1e-9));
      // The short way round through north.
      expect(l.bearingDegrees, closeTo(355, 1e-9));
    });

    test('uses the nearest fix and its age when the gap is too wide', () {
      final r = PrizmPositionResolver()
        ..add(_fix(46.0, -97.0, 0))
        ..add(_fix(46.1, -96.8, 8000));
      final l = r.resolve(_t0.add(const Duration(milliseconds: 1500)))!;
      expect(l.interpolated, isFalse);
      expect(l.fixAgeMs, 1500);
      expect(l.lat, 46.0);
    });

    test('before any fix there is no position', () {
      expect(PrizmPositionResolver().resolve(_t0), isNull);
    });

    test('drops invalid fixes and keeps two minutes', () {
      final r = PrizmPositionResolver();
      expect(r.add(_fix(95, 0, 0)), isFalse);
      r.add(_fix(46, -97, 0));
      r.add(_fix(46, -97, 200000));
      expect(r.fixes, hasLength(1));
    });

    test('samples every second when moving, every 5 s when still', () {
      final moving = PrizmPositionResolver();
      final still = PrizmPositionResolver();
      for (var s = 0; s <= 40; s += 5) {
        moving.add(_fix(46, -97, s * 1000, speed: 12));
        still.add(_fix(46, -97, s * 1000, speed: 0.2));
      }
      final now = _t0.add(const Duration(seconds: 40));
      expect(moving.samplingInterval(now), const Duration(seconds: 1));
      expect(still.samplingInterval(now), const Duration(seconds: 5));
      expect(still.isStationary(now), isTrue);
    });
  });

  group('upload gate', () {
    final gate = PrizmUploadGate(
      PrizmGeofence.fromJson(
        File('assets/prizm/nd-mn.json').readAsStringSync(),
      ),
    );
    const fargo = PrizmRecordLocation(
      lat: 46.8772,
      lon: -96.7898,
      accuracyMeters: 5,
      fixAgeMs: 400,
    );

    PrizmPauseReason? check({
      bool sharing = true,
      PrizmRecordLocation? location = fargo,
      List<PrizmPrivacyZone> zones = const [],
      bool long = false,
    }) => gate.check(
      sharing: sharing,
      location: location,
      zones: zones,
      noFixForLong: long,
    );

    test('uploads inside ND/MN with a good fix', () {
      expect(check(), isNull);
    });

    test('the sharing switch pauses everything first', () {
      expect(
        check(sharing: false, location: null),
        PrizmPauseReason.sharingOff,
      );
    });

    test('no fix, and no fix for 10 minutes', () {
      expect(check(location: null), PrizmPauseReason.noFix);
      expect(check(location: null, long: true), PrizmPauseReason.noFixLong);
    });

    test('drops what the server would drop for GPS quality', () {
      expect(
        check(
          location: const PrizmRecordLocation(
            lat: 46.8772,
            lon: -96.7898,
            accuracyMeters: 51,
          ),
        ),
        PrizmPauseReason.poorFix,
      );
      expect(
        check(
          location: const PrizmRecordLocation(
            lat: 46.8772,
            lon: -96.7898,
            accuracyMeters: 5,
            fixAgeMs: 10001,
          ),
        ),
        PrizmPauseReason.poorFix,
      );
      expect(
        check(
          location: const PrizmRecordLocation(
            lat: 0,
            lon: 0,
            accuracyMeters: 5,
          ),
        ),
        PrizmPauseReason.poorFix,
      );
    });

    test('pauses outside North Dakota and Minnesota', () {
      expect(
        check(
          location: const PrizmRecordLocation(
            lat: 43.5446,
            lon: -96.7311,
            accuracyMeters: 5,
          ),
        ),
        PrizmPauseReason.outsideArea,
      );
    });

    test('withholds everything inside a privacy zone', () {
      const zone = PrizmPrivacyZone(name: 'Home', lat: 46.8775, lon: -96.79);
      expect(check(zones: [zone]), PrizmPauseReason.privacyZone);
      const far = PrizmPrivacyZone(name: 'Work', lat: 47.9, lon: -97.0);
      expect(check(zones: [far]), isNull);
    });
  });
}
