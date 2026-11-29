import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import 'prizm_position.dart';

enum PrizmLocationAccess {
  unknown,
  granted,

  /// Android "approximate" only: fixes are kilometres off, so every record
  /// would fail the server's 50 m accuracy limit.
  approximate,
  denied,
  deniedForever,
  serviceOff,
}

/// The phone's location service. Tests replace it with a fake.
class PrizmLocationSource {
  const PrizmLocationSource();

  Future<PrizmLocationAccess> check() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return PrizmLocationAccess.serviceOff;
      }
      return await _fromPermission(await Geolocator.checkPermission());
    } catch (_) {
      return PrizmLocationAccess.unknown;
    }
  }

  /// Shows the system prompt (only when it can still be shown).
  Future<PrizmLocationAccess> request() async {
    try {
      final current = await Geolocator.checkPermission();
      if (current == LocationPermission.denied) {
        await Geolocator.requestPermission();
      }
    } catch (_) {}
    return check();
  }

  Future<void> openSettings(PrizmLocationAccess access) async {
    try {
      if (access == PrizmLocationAccess.serviceOff) {
        await Geolocator.openLocationSettings();
      } else {
        await Geolocator.openAppSettings();
      }
    } catch (_) {}
  }

  Future<PrizmLocationAccess> _fromPermission(LocationPermission p) async {
    switch (p) {
      case LocationPermission.always:
      case LocationPermission.whileInUse:
        try {
          final accuracy = await Geolocator.getLocationAccuracy();
          if (accuracy == LocationAccuracyStatus.reduced) {
            return PrizmLocationAccess.approximate;
          }
        } catch (_) {}
        return PrizmLocationAccess.granted;
      case LocationPermission.deniedForever:
        return PrizmLocationAccess.deniedForever;
      case LocationPermission.denied:
        return PrizmLocationAccess.denied;
      case LocationPermission.unableToDetermine:
        return PrizmLocationAccess.unknown;
    }
  }

  /// A rough position (approximate access is enough), for deciding whether
  /// the phone is in North Dakota or Minnesota. Never shows a permission
  /// prompt; null without access or a fix.
  Future<({double lat, double lon})?> coarsePosition() async {
    try {
      final access = await check();
      if (access != PrizmLocationAccess.granted &&
          access != PrizmLocationAccess.approximate) {
        return null;
      }
      final position =
          await Geolocator.getLastKnownPosition() ??
          await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.low,
              timeLimit: Duration(seconds: 15),
            ),
          );
      return (lat: position.latitude, lon: position.longitude);
    } catch (_) {
      return null;
    }
  }

  /// Fixes every [interval], best accuracy, from the fused provider when the
  /// phone has one. Keeps running in the background while the app's
  /// foreground service (type `location`) runs.
  Stream<PrizmFix> fixes(Duration interval) {
    final settings = defaultTargetPlatform == TargetPlatform.android
        ? AndroidSettings(
            accuracy: LocationAccuracy.best,
            intervalDuration: interval,
            distanceFilter: 0,
          )
        : const LocationSettings(accuracy: LocationAccuracy.best);
    return Geolocator.getPositionStream(
      locationSettings: settings,
    ).map(prizmFixFromPosition);
  }
}

@visibleForTesting
PrizmFix prizmFixFromPosition(Position p, {DateTime? receivedAt}) {
  final now = receivedAt ?? DateTime.now();
  // A cached fix carries its own (older) time; never one in the future.
  final time = p.timestamp.isAfter(now) ? now : p.timestamp;
  return PrizmFix(
    lat: p.latitude,
    lon: p.longitude,
    accuracyMeters: p.accuracy,
    time: time,
    altitudeMeters: p.hasAltitude ? p.altitude : null,
    verticalAccuracyMeters: p.hasAltitudeAccuracy ? p.altitudeAccuracy : null,
    speedMps: p.hasSpeed && p.speed >= 0 ? p.speed : null,
    bearingDegrees: p.hasHeading && p.heading >= 0 ? p.heading % 360 : null,
  );
}
