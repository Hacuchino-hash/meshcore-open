import 'prizm_geo.dart';

/// The server drops records with a worse accuracy or an older fix.
const double prizmMaxAccuracyMeters = 50;
const int prizmMaxFixAgeMs = 10000;

/// One reading from the phone's location service. [time] is when it was
/// measured, on the same clock as packet receive times.
class PrizmFix {
  final double lat;
  final double lon;
  final double accuracyMeters;
  final double? altitudeMeters;
  final double? verticalAccuracyMeters;
  final double? speedMps;
  final double? bearingDegrees;
  final DateTime time;

  const PrizmFix({
    required this.lat,
    required this.lon,
    required this.accuracyMeters,
    required this.time,
    this.altitudeMeters,
    this.verticalAccuracyMeters,
    this.speedMps,
    this.bearingDegrees,
  });

  bool get isValid =>
      lat.isFinite &&
      lon.isFinite &&
      lat.abs() <= 90 &&
      lon.abs() <= 180 &&
      accuracyMeters.isFinite &&
      accuracyMeters >= 0;
}

/// Where the phone was when a packet was heard: the record's `gps` object.
class PrizmRecordLocation {
  final double lat;
  final double lon;
  final double accuracyMeters;
  final double? altitudeMeters;
  final double? verticalAccuracyMeters;
  final double? speedMps;
  final double? bearingDegrees;

  /// Null for an interpolated position (exact for the receive instant).
  final int? fixAgeMs;
  final bool interpolated;

  const PrizmRecordLocation({
    required this.lat,
    required this.lon,
    required this.accuracyMeters,
    this.altitudeMeters,
    this.verticalAccuracyMeters,
    this.speedMps,
    this.bearingDegrees,
    this.fixAgeMs,
    this.interpolated = false,
  });
}

/// The last two minutes of fixes, and the position at any instant in them:
/// interpolated between the fixes either side when they are under 5 s apart,
/// otherwise the nearest fix with its age.
class PrizmPositionResolver {
  static const Duration retention = Duration(minutes: 2);
  static const Duration interpolationMaxGap = Duration(seconds: 5);

  final List<PrizmFix> _fixes = [];

  List<PrizmFix> get fixes => List.unmodifiable(_fixes);
  PrizmFix? get latest => _fixes.isEmpty ? null : _fixes.last;

  bool add(PrizmFix fix) {
    if (!fix.isValid) return false;
    _fixes.removeWhere((f) => f.time == fix.time);
    _fixes.add(fix);
    _fixes.sort((a, b) => a.time.compareTo(b.time));
    final cutoff = _fixes.last.time.subtract(retention);
    _fixes.removeWhere((f) => f.time.isBefore(cutoff));
    return true;
  }

  void clear() => _fixes.clear();

  /// True once a fix at or after [time] exists, so [resolve] can interpolate.
  bool hasFixAfter(DateTime time) =>
      _fixes.isNotEmpty && !_fixes.last.time.isBefore(time);

  PrizmRecordLocation? resolve(DateTime time) {
    PrizmFix? before;
    PrizmFix? after;
    for (final fix in _fixes) {
      if (!fix.time.isAfter(time)) before = fix;
      if (!fix.time.isBefore(time)) {
        after = fix;
        break;
      }
    }
    if (before != null && after != null && before.time != after.time) {
      final gap = after.time.difference(before.time);
      if (gap < interpolationMaxGap) return _interpolate(before, after, time);
    }
    final candidates = [?before, ?after];
    if (candidates.isEmpty) return null;
    int age(PrizmFix f) => f.time.difference(time).inMilliseconds.abs();
    candidates.sort((a, b) => age(a).compareTo(age(b)));
    final nearest = candidates.first;
    return PrizmRecordLocation(
      lat: nearest.lat,
      lon: nearest.lon,
      accuracyMeters: nearest.accuracyMeters,
      altitudeMeters: nearest.altitudeMeters,
      verticalAccuracyMeters: nearest.verticalAccuracyMeters,
      speedMps: nearest.speedMps,
      bearingDegrees: nearest.bearingDegrees,
      fixAgeMs: age(nearest),
    );
  }

  static PrizmRecordLocation _interpolate(PrizmFix a, PrizmFix b, DateTime t) {
    final f =
        t.difference(a.time).inMicroseconds /
        b.time.difference(a.time).inMicroseconds;
    double lerp(double x, double y) => x + (y - x) * f;
    double? both(double? x, double? y, double Function(double, double) g) =>
        x != null && y != null ? g(x, y) : null;
    double wrap(double d) => ((d + 180) % 360 + 360) % 360 - 180;
    return PrizmRecordLocation(
      lat: lerp(a.lat, b.lat),
      lon: wrap(a.lon + wrap(b.lon - a.lon) * f),
      // Interpolating does not make a position more precise.
      accuracyMeters: a.accuracyMeters > b.accuracyMeters
          ? a.accuracyMeters
          : b.accuracyMeters,
      altitudeMeters: both(a.altitudeMeters, b.altitudeMeters, lerp),
      verticalAccuracyMeters: both(
        a.verticalAccuracyMeters,
        b.verticalAccuracyMeters,
        (x, y) => x > y ? x : y,
      ),
      speedMps: both(a.speedMps, b.speedMps, lerp),
      bearingDegrees: both(
        a.bearingDegrees,
        b.bearingDegrees,
        (x, y) => (x + wrap(y - x) * f) % 360,
      ),
      interpolated: true,
    );
  }

  /// Seconds between fixes the location service should deliver: 1 s while
  /// moving, 5 s once the phone has been still (under 1 m/s) for 30 s. 5 s
  /// keeps a still phone's fixes inside the server's 10 s age limit. An
  /// unknown speed counts as moving.
  Duration samplingInterval(DateTime now) {
    final windowStart = now.subtract(const Duration(seconds: 30));
    final anchor = _fixes.lastIndexWhere((f) => !f.time.isAfter(windowStart));
    if (anchor < 0) return const Duration(seconds: 1);
    for (final fix in _fixes.skip(anchor)) {
      final speed = fix.speedMps;
      if (speed == null || speed >= 1) return const Duration(seconds: 1);
    }
    return const Duration(seconds: 5);
  }

  bool isStationary(DateTime now) =>
      samplingInterval(now) == const Duration(seconds: 5);
}

/// Why nothing is being uploaded right now. The gate decides the last six;
/// the observer service adds the rest.
enum PrizmPauseReason {
  notSignedIn,
  noRadio,
  notClaimed,
  locationDenied,
  locationApproximate,
  locationServiceOff,

  /// Everything is set but the observer is still starting (checking the
  /// claim, reading location access).
  starting,
  sharingOff,
  noFix,
  noFixLong,
  poorFix,
  outsideArea,
  privacyZone,
}

/// Decides whether a record (or an RF sample) at [location] may leave the
/// phone. The server keeps only records with a usable position, so anything
/// without one is not uploaded or queued at all.
class PrizmUploadGate {
  final PrizmGeofence fence;

  const PrizmUploadGate(this.fence);

  /// Null to upload, otherwise why not. Checked in this order: sharing
  /// switch, fix, server GPS limits, ND/MN area, privacy zones.
  PrizmPauseReason? check({
    required bool sharing,
    required PrizmRecordLocation? location,
    required List<PrizmPrivacyZone> zones,
    bool noFixForLong = false,
  }) {
    if (!sharing) return PrizmPauseReason.sharingOff;
    if (location == null) {
      return noFixForLong ? PrizmPauseReason.noFixLong : PrizmPauseReason.noFix;
    }
    if (location.accuracyMeters > prizmMaxAccuracyMeters ||
        (location.fixAgeMs ?? 0) > prizmMaxFixAgeMs ||
        (location.lat == 0 && location.lon == 0)) {
      return PrizmPauseReason.poorFix;
    }
    if (!fence.contains(location.lat, location.lon)) {
      return PrizmPauseReason.outsideArea;
    }
    for (final zone in zones) {
      if (zone.covers(
        location.lat,
        location.lon,
        accuracyMeters: location.accuracyMeters,
      )) {
        return PrizmPauseReason.privacyZone;
      }
    }
    return null;
  }
}
