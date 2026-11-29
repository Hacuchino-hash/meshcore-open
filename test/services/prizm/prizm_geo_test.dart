import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/services/prizm/prizm_geo.dart';

void main() {
  final fence = PrizmGeofence.fromJson(
    File('assets/prizm/nd-mn.json').readAsStringSync(),
  );

  group('ND/MN geofence', () {
    test('cities in North Dakota and Minnesota are inside', () {
      const inside = {
        'Fargo': (46.8772, -96.7898),
        'Moorhead': (46.8738, -96.7678),
        'Bismarck': (46.8083, -100.7837),
        'Minot': (48.2325, -101.2963),
        'Williston': (48.1470, -103.6180),
        'Minneapolis': (44.9778, -93.2650),
        'Duluth': (46.7867, -92.1005),
      };
      inside.forEach((name, p) {
        expect(fence.contains(p.$1, p.$2), isTrue, reason: name);
      });
    });

    test('places outside are outside, and so is (0,0)', () {
      const outside = {
        'Sioux Falls': (43.5446, -96.7311),
        'Billings': (45.7833, -108.5007),
        'Winnipeg': (49.8951, -97.1384),
        'Des Moines': (41.5868, -93.6250),
        'Null Island': (0.0, 0.0),
      };
      outside.forEach((name, p) {
        expect(fence.contains(p.$1, p.$2), isFalse, reason: name);
      });
    });

    test('the 2 km buffer holds at the Minnesota-Iowa line', () {
      // The outline's southern edge near lon -94 is lat 43.5.
      expect(fence.contains(43.5 - 1.0 / 111.0, -94.0), isTrue);
      expect(fence.contains(43.5 - 10.0 / 111.0, -94.0), isFalse);
      final strict = PrizmGeofence(fence.polygons, bufferKm: 0);
      expect(strict.contains(43.5 - 1.0 / 111.0, -94.0), isFalse);
    });

    test('the asset is the server file with both states', () {
      final source = File('assets/prizm/nd-mn.json').readAsStringSync();
      expect(source, contains('cb_2023_us_state_5m'));
      expect(source, contains('"North Dakota"'));
      expect(source, contains('"Minnesota"'));
      expect(fence.polygons, hasLength(2));
    });

    test('NaN is outside', () {
      expect(fence.contains(double.nan, -96.8), isFalse);
    });
  });

  group('privacy zones', () {
    const home = PrizmPrivacyZone(
      name: 'Home',
      lat: 46.8772,
      lon: -96.7898,
      radiusMeters: 300,
    );

    test('covers points inside the circle', () {
      expect(home.covers(46.8772, -96.7898), isTrue);
      // About 200 m north.
      expect(home.covers(46.8790, -96.7898), isTrue);
    });

    test('does not cover points well outside', () {
      // About 1.1 km north.
      expect(home.covers(46.8872, -96.7898), isFalse);
    });

    test('a poor fix that could be inside is withheld', () {
      // About 450 m north: outside the 300 m circle, but a 200 m accuracy
      // circle reaches into it.
      expect(home.covers(46.8812, -96.7898), isFalse);
      expect(home.covers(46.8812, -96.7898, accuracyMeters: 200), isTrue);
    });

    test('survives a JSON round trip and rejects bad entries', () {
      final back = PrizmPrivacyZone.fromJson(home.toJson())!;
      expect(back.name, 'Home');
      expect(back.lat, home.lat);
      expect(back.radiusMeters, 300);
      expect(PrizmPrivacyZone.fromJson({'lat': 95, 'lon': 0, 'r': 1}), isNull);
      expect(PrizmPrivacyZone.fromJson({'lat': 1, 'lon': 0, 'r': 0}), isNull);
      expect(PrizmPrivacyZone.fromJson('x'), isNull);
    });
  });

  test('distance is great-circle metres', () {
    // Fargo to Bismarck is about 302 km.
    final d = prizmDistanceMeters(46.8772, -96.7898, 46.8083, -100.7837);
    expect(d, closeTo(302000, 3000));
  });
}
