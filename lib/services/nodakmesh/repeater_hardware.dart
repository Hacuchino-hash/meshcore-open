import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Replies that mean the firmware doesn't know the command, or failed it.
final RegExp _cliError = RegExp(
  r'^(unknown|error|err\b|err -|\?\?|command timeout)',
  caseSensitive: false,
);

String _clean(String reply) {
  var text = reply.trim();
  // `get` replies start with "> "; `board` and `ver` don't, but be lenient.
  if (text.startsWith('>')) text = text.substring(1).trim();
  return text;
}

/// The board name from a `board` reply (`MainBoard::getManufacturerName`,
/// such as "Heltec V3" or "RAK 4631"), or null when the reply isn't one.
String? parseBoardReply(String reply) {
  final text = _clean(reply);
  if (text.isEmpty || text.length > 60 || text.contains('\n')) return null;
  if (_cliError.hasMatch(text)) return null;
  return text;
}

/// The `ver` reply (`"<version> (Build: <date>)"`, e.g.
/// `v1.18.0 (Build: 15 Oct 2026)`), or null when the reply isn't one.
RepeaterFirmware? parseVerReply(String reply) {
  final text = _clean(reply);
  if (text.isEmpty || text.length > 80 || text.contains('\n')) return null;
  if (_cliError.hasMatch(text)) return null;
  final match = RegExp(r'^(.*?)\s*\(Build:\s*([^)]*)\)\s*$').firstMatch(text);
  final version = (match?.group(1) ?? text).trim();
  if (version.isEmpty || !RegExp(r'\d').hasMatch(version)) return null;
  final build = match?.group(2)?.trim();
  return RepeaterFirmware(
    version: version,
    build: build == null || build.isEmpty ? null : build,
  );
}

class RepeaterFirmware {
  final String version;
  final String? build;

  const RepeaterFirmware({required this.version, this.build});

  /// As the firmware prints it, which is also what Prizm shows for its
  /// fixed observers.
  String get display => build == null ? version : '$version (Build: $build)';
}

/// What a repeater or room said it is, and what of it was last shared to
/// Prizm.
class RepeaterHardware {
  final String? hardware;
  final String? firmware;
  final DateTime detectedAt;

  /// The values last accepted by Prizm, so a change is shared once.
  final String? sharedHardware;
  final String? sharedFirmware;

  const RepeaterHardware({
    this.hardware,
    this.firmware,
    required this.detectedAt,
    this.sharedHardware,
    this.sharedFirmware,
  });

  bool get isEmpty => hardware == null && firmware == null;

  bool get sharedCurrent =>
      !isEmpty && sharedHardware == hardware && sharedFirmware == firmware;

  RepeaterHardware copyWith({
    String? hardware,
    String? firmware,
    DateTime? detectedAt,
    String? sharedHardware,
    String? sharedFirmware,
  }) => RepeaterHardware(
    hardware: hardware ?? this.hardware,
    firmware: firmware ?? this.firmware,
    detectedAt: detectedAt ?? this.detectedAt,
    sharedHardware: sharedHardware ?? this.sharedHardware,
    sharedFirmware: sharedFirmware ?? this.sharedFirmware,
  );

  Map<String, dynamic> toJson() => {
    'hw': ?hardware,
    'fw': ?firmware,
    'at': detectedAt.millisecondsSinceEpoch,
    'shw': ?sharedHardware,
    'sfw': ?sharedFirmware,
  };

  static RepeaterHardware? fromJson(Object? json) {
    if (json is! Map || json['at'] is! int) return null;
    String? text(String key) =>
        json[key] is String ? json[key] as String : null;
    return RepeaterHardware(
      hardware: text('hw'),
      firmware: text('fw'),
      detectedAt: DateTime.fromMillisecondsSinceEpoch(json['at'] as int),
      sharedHardware: text('shw'),
      sharedFirmware: text('sfw'),
    );
  }
}

/// Per-repeater cache of [RepeaterHardware], kept across app runs so the
/// hub shows the last answer at once.
class RepeaterHardwareStore {
  static const _key = 'nodakmesh_repeater_hardware';

  final SharedPreferences _prefs;

  RepeaterHardwareStore(this._prefs);

  Map<String, RepeaterHardware> _all() {
    try {
      final decoded = jsonDecode(_prefs.getString(_key) ?? '{}') as Map;
      return {
        for (final e in decoded.entries)
          e.key as String: ?RepeaterHardware.fromJson(e.value),
      };
    } catch (_) {
      return {};
    }
  }

  RepeaterHardware? get(String pk) => _all()[pk.toLowerCase()];

  Future<void> put(String pk, RepeaterHardware hardware) {
    final all = _all()..[pk.toLowerCase()] = hardware;
    return _prefs.setString(
      _key,
      jsonEncode({for (final e in all.entries) e.key: e.value.toJson()}),
    );
  }
}
