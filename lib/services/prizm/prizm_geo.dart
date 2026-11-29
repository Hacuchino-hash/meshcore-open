import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart' show rootBundle;

/// Asset holding the North Dakota and Minnesota outline: a byte-for-byte copy
/// of the Prizm server's `cmd/ingestor/fences/nd-mn.json`.
const String prizmFenceAsset = 'assets/prizm/nd-mn.json';

/// The server's buffer outside the outline (`geoFenceBufferKm`).
const double prizmFenceBufferKm = 2.0;

/// The upload area: inside any outline, or within [bufferKm] of an edge.
/// Uses the server's own math (`internal/geofilter`), so both make the same
/// call for a point near a state line.
class PrizmGeofence {
  final List<List<(double, double)>> polygons;
  final double bufferKm;

  const PrizmGeofence(this.polygons, {this.bufferKm = prizmFenceBufferKm});

  /// `{"source": ..., "polygons": {"<name>": [[lat, lon], ...]}}`.
  factory PrizmGeofence.fromJson(String source) {
    final data = jsonDecode(source) as Map<String, dynamic>;
    final polygons = <List<(double, double)>>[];
    for (final ring in (data['polygons'] as Map<String, dynamic>).values) {
      final points = [
        for (final p in ring as List)
          (((p as List)[0] as num).toDouble(), (p[1] as num).toDouble()),
      ];
      if (points.length >= 3) polygons.add(points);
    }
    return PrizmGeofence(polygons);
  }

  static Future<PrizmGeofence> load() async =>
      PrizmGeofence.fromJson(await rootBundle.loadString(prizmFenceAsset));

  /// (0,0) never passes: it is a missing fix, not a place.
  bool contains(double lat, double lon) {
    if (!lat.isFinite || !lon.isFinite) return false;
    if (lat == 0 && lon == 0) return false;
    for (final polygon in polygons) {
      if (_pointInPolygon(lat, lon, polygon)) return true;
    }
    for (final polygon in polygons) {
      final n = polygon.length;
      for (var i = 0; i < n; i++) {
        if (_distToSegmentKm(lat, lon, polygon[i], polygon[(i + 1) % n]) <=
            bufferKm) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _pointInPolygon(
    double lat,
    double lon,
    List<(double, double)> polygon,
  ) {
    var inside = false;
    var j = polygon.length - 1;
    for (var i = 0; i < polygon.length; i++) {
      final (yi, xi) = polygon[i];
      final (yj, xj) = polygon[j];
      if ((yi > lat) != (yj > lat) &&
          lon < (xj - xi) * (lat - yi) / (yj - yi) + xi) {
        inside = !inside;
      }
      j = i;
    }
    return inside;
  }

  static double _distToSegmentKm(
    double lat,
    double lon,
    (double, double) a,
    (double, double) b,
  ) {
    final cosLat = math.cos((a.$1 + b.$1) / 2.0 * math.pi / 180.0);
    final ax = (a.$2 - lon) * 111.0 * cosLat;
    final ay = (a.$1 - lat) * 111.0;
    final bx = (b.$2 - lon) * 111.0 * cosLat;
    final by = (b.$1 - lat) * 111.0;
    final abx = bx - ax;
    final aby = by - ay;
    final abSq = abx * abx + aby * aby;
    if (abSq == 0) return math.sqrt(ax * ax + ay * ay);
    final t = (-(ax * abx + ay * aby) / abSq).clamp(0.0, 1.0);
    final px = ax + t * abx;
    final py = ay + t * aby;
    return math.sqrt(px * px + py * py);
  }
}

/// Great-circle distance in metres.
double prizmDistanceMeters(double lat1, double lon1, double lat2, double lon2) {
  const earthRadius = 6371008.8;
  double rad(double d) => d * math.pi / 180.0;
  final dLat = rad(lat2 - lat1);
  final dLon = rad(lon2 - lon1);
  final h =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(lat1)) *
          math.cos(rad(lat2)) *
          math.pow(math.sin(dLon / 2), 2);
  return 2 * earthRadius * math.asin(math.min(1.0, math.sqrt(h)));
}

/// A user-defined circle (home, work) where nothing is uploaded.
class PrizmPrivacyZone {
  static const double defaultRadiusMeters = 300;
  static const List<double> radiusChoices = [150, 300, 500, 1000];

  final String name;
  final double lat;
  final double lon;
  final double radiusMeters;

  const PrizmPrivacyZone({
    required this.name,
    required this.lat,
    required this.lon,
    this.radiusMeters = defaultRadiusMeters,
  });

  /// True when the fix, widened by its accuracy circle, touches this zone,
  /// so a poor fix just outside never reveals a position that may be inside.
  bool covers(double lat, double lon, {double accuracyMeters = 0}) {
    final slack = accuracyMeters.isFinite && accuracyMeters > 0
        ? accuracyMeters
        : 0.0;
    return prizmDistanceMeters(lat, lon, this.lat, this.lon) <=
        radiusMeters + slack;
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'lat': lat,
    'lon': lon,
    'r': radiusMeters,
  };

  static PrizmPrivacyZone? fromJson(Object? json) {
    if (json is! Map) return null;
    final lat = json['lat'];
    final lon = json['lon'];
    final r = json['r'];
    if (lat is! num || lon is! num || r is! num || r <= 0) return null;
    if (lat.abs() > 90 || lon.abs() > 180) return null;
    return PrizmPrivacyZone(
      name: json['name'] is String ? json['name'] as String : '',
      lat: lat.toDouble(),
      lon: lon.toDouble(),
      radiusMeters: r.toDouble(),
    );
  }
}
