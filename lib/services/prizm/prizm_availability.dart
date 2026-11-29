import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../connector/meshcore_connector.dart';
import '../../utils/app_logger.dart';
import 'prizm_geo.dart';
import 'prizm_location_source.dart';

enum PrizmRegion { inside, outside, unknown }

/// Where the region decision came from.
enum PrizmRegionSource { phone, radio, remembered, none }

/// Decides whether Prizm features are offered: Prizm maps North Dakota and
/// Minnesota only, so everything Prizm (observer, claims, sharing, "View on
/// Prizm", the hub's network and node sections) is shown only there.
///
/// The decision uses the phone's location (approximate is enough) against
/// the observer's ND/MN fence (same outline and 2 km buffer), else the
/// connected radio's advert position. It is remembered between runs so the
/// screens don't flicker, and checked again at most every [recheckEvery].
///
/// Someone already signed in keeps their account screens when travelling
/// ([showAccount]); uploads stay paused outside the fence as before.
class PrizmAvailability extends ChangeNotifier {
  static const _kRegion = 'prizm_region';
  static const _kRegionAt = 'prizm_region_at';
  static const Duration recheckEvery = Duration(hours: 4);

  final MeshCoreConnector? _connector;
  final SharedPreferences _prefs;
  final Future<({double lat, double lon})?> Function() _phonePosition;
  final Future<PrizmLocationAccess> Function() _askLocation;
  final bool Function() _signedIn;
  final ({double lat, double lon})? Function()? _radioOverride;
  final DateTime Function() _now;
  PrizmGeofence? _fence;

  PrizmAvailability({
    required SharedPreferences prefs,
    MeshCoreConnector? connector,
    PrizmGeofence? fence,
    PrizmLocationSource location = const PrizmLocationSource(),
    Future<({double lat, double lon})?> Function()? phonePosition,
    Future<PrizmLocationAccess> Function()? askLocation,
    bool Function()? signedIn,
    ({double lat, double lon})? Function()? radioPosition,
    DateTime Function()? now,
  }) : _prefs = prefs,
       _radioOverride = radioPosition,
       _connector = connector,
       _fence = fence,
       _phonePosition = phonePosition ?? location.coarsePosition,
       _askLocation = askLocation ?? location.request,
       _signedIn = signedIn ?? (() => false),
       _now = now ?? DateTime.now {
    _region = switch (_prefs.getString(_kRegion)) {
      'inside' => PrizmRegion.inside,
      'outside' => PrizmRegion.outside,
      _ => PrizmRegion.unknown,
    };
    if (_region != PrizmRegion.unknown) _source = PrizmRegionSource.remembered;
    _connector?.addListener(_onConnector);
  }

  /// The availability when the app provides one. Trees without it (tests of
  /// other screens) treat Prizm as available.
  static PrizmAvailability? maybeWatch(BuildContext context) {
    try {
      return context.watch<PrizmAvailability>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  /// The one gate for Prizm UI. [account]: the observer and its account
  /// screens, which a signed-in user keeps outside the region.
  /// Pass `listen: false` from event handlers.
  static bool visible(
    BuildContext context, {
    bool account = false,
    bool listen = true,
  }) {
    final availability = Provider.of<PrizmAvailability?>(
      context,
      listen: listen,
    );
    if (availability == null) return true;
    return account ? availability.showAccount : availability.showPrizm;
  }

  PrizmRegion _region = PrizmRegion.unknown;
  PrizmRegionSource _source = PrizmRegionSource.none;
  bool _checking = false;

  PrizmRegion get region => _region;
  PrizmRegionSource get source => _source;
  bool get checking => _checking;

  /// Prizm features are offered.
  bool get showPrizm => _region == PrizmRegion.inside;

  /// The observer and account screens are offered.
  bool get showAccount => showPrizm || _signedIn();

  /// Neither the phone nor the radio has said where it is yet.
  bool get unknown => _region == PrizmRegion.unknown;

  DateTime? get decidedAt {
    final ms = _prefs.getInt(_kRegionAt);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<PrizmGeofence> _loadFence() async =>
      _fence ??= await PrizmGeofence.load();

  /// Checks again when the last decision is older than [recheckEvery] (or
  /// always with [force]). Never asks for location permission.
  Future<void> refresh({bool force = false}) async {
    final at = decidedAt;
    if (!force &&
        _region != PrizmRegion.unknown &&
        at != null &&
        _now().difference(at) < recheckEvery) {
      return;
    }
    await _decide();
  }

  /// The hub's "check if it's available" button: asks for location in
  /// context, then decides.
  Future<void> checkWithPermission() async {
    await _askLocation();
    await _decide();
  }

  Future<void> _decide() async {
    if (_checking) return;
    _checking = true;
    notifyListeners();
    try {
      final fence = await _loadFence();
      final phone = await _phonePosition();
      if (phone != null && !(phone.lat == 0 && phone.lon == 0)) {
        await _set(
          fence.contains(phone.lat, phone.lon)
              ? PrizmRegion.inside
              : PrizmRegion.outside,
          PrizmRegionSource.phone,
        );
        return;
      }
      _fromRadio(fence);
    } catch (e) {
      appLogger.warn('Prizm availability check failed: $e', tag: 'Prizm');
    } finally {
      _checking = false;
      notifyListeners();
    }
  }

  ({double lat, double lon})? get _radioPosition {
    final override = _radioOverride;
    final c = _connector;
    final position = override != null
        ? override()
        : (c?.selfLatitude == null || c?.selfLongitude == null)
        ? null
        : (lat: c!.selfLatitude!, lon: c.selfLongitude!);
    if (position == null || (position.lat == 0 && position.lon == 0)) {
      return null;
    }
    return position;
  }

  /// Uses the radio's position; false when it has none.
  bool _fromRadio(PrizmGeofence fence) {
    final radio = _radioPosition;
    if (radio == null) return false;
    unawaited(
      _set(
        fence.contains(radio.lat, radio.lon)
            ? PrizmRegion.inside
            : PrizmRegion.outside,
        PrizmRegionSource.radio,
      ),
    );
    return true;
  }

  /// Without a decision yet, a radio that reports its position decides.
  void _onConnector() {
    final fence = _fence;
    if (_region != PrizmRegion.unknown || _checking || fence == null) return;
    _fromRadio(fence);
  }

  Future<void> _set(PrizmRegion region, PrizmRegionSource source) async {
    final changed = region != _region || source != _source;
    _region = region;
    _source = source;
    await _prefs.setString(_kRegion, region.name);
    await _prefs.setInt(_kRegionAt, _now().millisecondsSinceEpoch);
    if (changed) notifyListeners();
  }

  @override
  void dispose() {
    _connector?.removeListener(_onConnector);
    super.dispose();
  }
}
