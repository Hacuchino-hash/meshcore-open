import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'prizm_geo.dart';

/// Node types the server accepts for a claimed node.
const List<String> prizmNodeTypes = ['handheld', 'vehicle', 'home', 'portable'];

/// The observer's switches, privacy zones and daily counters. The sign-in
/// token is not here: it lives in secure storage.
class PrizmSettings {
  static const _kSharing = 'prizm_sharing';
  static const _kZones = 'prizm_privacy_zones';
  static const _kExcluded = 'prizm_excluded_channels';
  static const _kNodeTypes = 'prizm_node_types';
  static const _kSentDay = 'prizm_sent_day';
  static const _kSentCount = 'prizm_sent_count';
  static const _kLastUpload = 'prizm_last_upload';
  static const _kReportedDevice = 'prizm_reported_device';

  final SharedPreferences _prefs;

  PrizmSettings(this._prefs);

  /// The master "share my location" switch: off pauses all uploads.
  bool get sharing => _prefs.getBool(_kSharing) ?? false;
  Future<void> setSharing(bool value) => _prefs.setBool(_kSharing, value);

  List<PrizmPrivacyZone> get zones {
    try {
      final list = jsonDecode(_prefs.getString(_kZones) ?? '[]') as List;
      return [for (final item in list) ?PrizmPrivacyZone.fromJson(item)];
    } catch (_) {
      return const [];
    }
  }

  Future<void> setZones(List<PrizmPrivacyZone> zones) => _prefs.setString(
    _kZones,
    jsonEncode([for (final z in zones) z.toJson()]),
  );

  /// Public channels the user chose not to share in full, by PSK hex.
  Set<String> get excludedChannels =>
      (_prefs.getStringList(_kExcluded) ?? const []).toSet();
  Future<void> setExcludedChannels(Set<String> pskHex) =>
      _prefs.setStringList(_kExcluded, pskHex.toList()..sort());

  String? nodeType(String pk) {
    final map = _nodeTypes();
    final type = map[pk.toLowerCase()];
    return prizmNodeTypes.contains(type) ? type : null;
  }

  Future<void> setNodeType(String pk, String type) {
    final map = _nodeTypes()..[pk.toLowerCase()] = type;
    return _prefs.setString(_kNodeTypes, jsonEncode(map));
  }

  Map<String, String> _nodeTypes() {
    try {
      final decoded = jsonDecode(_prefs.getString(_kNodeTypes) ?? '{}') as Map;
      return {
        for (final e in decoded.entries)
          if (e.value is String) e.key as String: e.value as String,
      };
    } catch (_) {
      return {};
    }
  }

  /// The model and firmware last sent to Prizm for a claimed node, as
  /// `model|version|build`.
  String? reportedDevice(String pk) => _stringMap(_kReportedDevice)[pk];

  Future<void> setReportedDevice(String pk, String signature) {
    final map = _stringMap(_kReportedDevice)..[pk.toLowerCase()] = signature;
    return _prefs.setString(_kReportedDevice, jsonEncode(map));
  }

  Map<String, String> _stringMap(String key) {
    try {
      final decoded = jsonDecode(_prefs.getString(key) ?? '{}') as Map;
      return {
        for (final e in decoded.entries)
          if (e.value is String) e.key as String: e.value as String,
      };
    } catch (_) {
      return {};
    }
  }

  static String _dayKey(DateTime t) => '${t.year}-${t.month}-${t.day}';

  int sentToday(DateTime now) => _prefs.getString(_kSentDay) == _dayKey(now)
      ? _prefs.getInt(_kSentCount) ?? 0
      : 0;

  DateTime? get lastUploadAt {
    final ms = _prefs.getInt(_kLastUpload);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<void> recordUpload(int records, DateTime now) async {
    final total = sentToday(now) + records;
    await _prefs.setString(_kSentDay, _dayKey(now));
    await _prefs.setInt(_kSentCount, total);
    await _prefs.setInt(_kLastUpload, now.millisecondsSinceEpoch);
  }
}
