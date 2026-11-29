import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/services/prizm/prizm_availability.dart';
import 'package:meshcore_open/services/prizm/prizm_geo.dart';
import 'package:meshcore_open/services/prizm/prizm_location_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _fargo = (lat: 46.8772, lon: -96.7898);
const _denver = (lat: 39.7392, lon: -104.9903);

void main() {
  final fence = PrizmGeofence.fromJson(
    File('assets/prizm/nd-mn.json').readAsStringSync(),
  );
  late SharedPreferences prefs;
  late DateTime clock;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    clock = DateTime(2026, 11, 29, 12);
  });

  PrizmAvailability gate({
    ({double lat, double lon})? phone,
    ({double lat, double lon})? radio,
    bool signedIn = false,
    void Function()? onAsk,
    void Function()? onPhone,
  }) => PrizmAvailability(
    prefs: prefs,
    fence: fence,
    phonePosition: () async {
      onPhone?.call();
      return phone;
    },
    askLocation: () async {
      onAsk?.call();
      return PrizmLocationAccess.granted;
    },
    radioPosition: () => radio,
    signedIn: () => signedIn,
    now: () => clock,
  );

  test('the phone in North Dakota shows Prizm', () async {
    final g = gate(phone: _fargo);
    await g.refresh();
    expect(g.region, PrizmRegion.inside);
    expect(g.source, PrizmRegionSource.phone);
    expect(g.showPrizm, isTrue);
    expect(g.showAccount, isTrue);
  });

  test('the phone elsewhere hides Prizm', () async {
    final g = gate(phone: _denver, radio: _fargo);
    await g.refresh();
    expect(g.region, PrizmRegion.outside);
    expect(g.showPrizm, isFalse);
    expect(g.showAccount, isFalse);
  });

  test('without the phone, the radio advert position decides', () async {
    final inside = gate(radio: _fargo);
    await inside.refresh();
    expect(inside.region, PrizmRegion.inside);
    expect(inside.source, PrizmRegionSource.radio);

    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    final outside = gate(radio: _denver);
    await outside.refresh();
    expect(outside.region, PrizmRegion.outside);
  });

  test('a 0,0 position is no position', () async {
    final g = gate(phone: (lat: 0, lon: 0), radio: (lat: 0, lon: 0));
    await g.refresh();
    expect(g.unknown, isTrue);
    expect(g.showPrizm, isFalse);
  });

  test('neither known: unknown, and the check asks for location', () async {
    var asked = 0;
    final g = gate(onAsk: () => asked++);
    await g.refresh();
    expect(g.unknown, isTrue);
    expect(asked, 0, reason: 'never asks on its own');
    await g.checkWithPermission();
    expect(asked, 1);
  });

  test('a signed-in user keeps the account screens when away', () async {
    final g = gate(phone: _denver, signedIn: true);
    await g.refresh();
    expect(g.showPrizm, isFalse);
    expect(g.showAccount, isTrue);
  });

  test('remembers the decision and re-checks only every few hours', () async {
    var reads = 0;
    final first = gate(phone: _fargo, onPhone: () => reads++);
    await first.refresh();
    expect(reads, 1);

    // Next start: decided at once from preferences, no flicker.
    final second = gate(phone: _denver, onPhone: () => reads++);
    expect(second.region, PrizmRegion.inside);
    expect(second.source, PrizmRegionSource.remembered);
    await second.refresh();
    expect(reads, 1, reason: 'decided less than 4 hours ago');

    clock = clock.add(PrizmAvailability.recheckEvery);
    await second.refresh();
    expect(reads, 2);
    expect(second.region, PrizmRegion.outside);
  });

  test('an unknown phone keeps the remembered decision', () async {
    await gate(phone: _fargo).refresh();
    clock = clock.add(const Duration(hours: 5));
    final g = gate();
    await g.refresh();
    expect(g.region, PrizmRegion.inside);
  });
}
