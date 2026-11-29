import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../connector/meshcore_connector.dart';
import '../../connector/meshcore_protocol.dart';
import '../../models/channel.dart';
import '../../models/contact.dart';
import '../../utils/app_logger.dart';
import '../prizm/prizm_api_client.dart';
import '../prizm/prizm_observer_service.dart';
import 'nodakmesh_setup.dart';
import 'repeater_claim_flow.dart';
import 'repeater_hardware.dart';

enum ChannelJoinResult {
  joined,
  alreadyJoined,
  waitForSync,
  noFreeSlot,
  offline,
}

/// Prizm keeps at most 60 characters per profile field; cut here so the
/// cached value compares equal to what Prizm stored.
String? prizmFieldLimit(String? text) {
  if (text == null) return null;
  final runes = text.runes;
  return runes.length <= 60 ? text : String.fromCharCodes(runes.take(60));
}

/// Reads a repeater's `board` and `ver`. Fields it couldn't read stay null.
Future<RepeaterHardware> detectRepeaterHardware(
  RepeaterCli cli,
  DateTime now,
) async {
  String? hardware;
  String? firmware;
  try {
    hardware = parseBoardReply(await cli.send('board'));
  } catch (e) {
    appLogger.warn('Hub: board got no reply: $e', tag: 'Prizm');
  }
  try {
    firmware = parseVerReply(await cli.send('ver'))?.display;
  } catch (e) {
    appLogger.warn('Hub: ver got no reply: $e', tag: 'Prizm');
  }
  return RepeaterHardware(
    hardware: prizmFieldLimit(hardware),
    firmware: prizmFieldLimit(firmware),
    detectedAt: now,
  );
}

/// Whether [detected] has something Prizm's profile doesn't have yet.
bool hardwareDiffers(RepeaterHardware detected, PrizmRepeaterProfile profile) {
  if (detected.isEmpty) return false;
  return (detected.hardware != null && detected.hardware != profile.hardware) ||
      (detected.firmware != null && detected.firmware != profile.firmware);
}

/// The NodakMesh hub: network numbers and the user's nodes from Prizm, the
/// set-up checklist for the connected radio, and the per-repeater hardware
/// cache and claim restores. Prizm calls go through
/// [PrizmObserverService]'s client and sign-in.
class NodakMeshHubService extends ChangeNotifier {
  static const _kStats = 'nodakmesh_network_stats';
  static const _kNodes = 'nodakmesh_node_status';
  static const _kAdverts = 'nodakmesh_flood_advert_sent';
  static const _kDismissed = 'nodakmesh_setup_dismissed';
  static const Duration statsMaxAge = Duration(minutes: 5);

  final MeshCoreConnector _connector;
  final PrizmObserverService _prizm;
  final SharedPreferences _prefs;
  final DateTime Function() _now;
  late final RepeaterHardwareStore hardwareStore = RepeaterHardwareStore(
    _prefs,
  );
  late final PendingNameRestoreStore restoreStore = PendingNameRestoreStore(
    _prefs,
  );

  NodakMeshHubService({
    required MeshCoreConnector connector,
    required PrizmObserverService prizm,
    required SharedPreferences prefs,
    DateTime Function()? now,
  }) : _connector = connector,
       _prizm = prizm,
       _prefs = prefs,
       _now = now ?? DateTime.now {
    _stats = PrizmNetworkStats.fromJson(_decode(_kStats));
    final nodes = _decode(_kNodes);
    if (nodes is Map) {
      for (final e in nodes.entries) {
        final status = PrizmNodeStatus.fromJson(e.value);
        if (status != null) _nodes[status.pk] = status;
      }
    }
    // The connector's own notifications are not relayed: widgets that show
    // radio state watch the connector themselves.
    _prizm.addListener(_onChanged);
  }

  /// The service when the app provides one (tests of other screens don't).
  static NodakMeshHubService? maybeWatch(BuildContext context) {
    try {
      return context.watch<NodakMeshHubService>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  Object? _decode(String key) {
    try {
      return jsonDecode(_prefs.getString(key) ?? 'null');
    } catch (_) {
      return null;
    }
  }

  DateTime now() => _now();

  void _onChanged() => notifyListeners();

  // ---- Network ----

  PrizmNetworkStats? _stats;
  bool _statsLoading = false;
  bool _statsFailed = false;

  PrizmNetworkStats? get networkStats => _stats;
  bool get networkLoading => _statsLoading;

  /// The last refresh failed; [networkStats] is the cached copy.
  bool get networkFailed => _statsFailed;

  Future<void> refreshNetwork({bool force = false}) async {
    final stats = _stats;
    if (_statsLoading) return;
    if (!force &&
        stats != null &&
        !_statsFailed &&
        _now().difference(stats.fetchedAt) < statsMaxAge) {
      return;
    }
    _statsLoading = true;
    notifyListeners();
    try {
      _stats = await _prizm.api.networkStats(now: _now());
      _statsFailed = false;
      await _prefs.setString(_kStats, jsonEncode(_stats!.toJson()));
    } catch (e) {
      appLogger.warn('Hub: network stats failed: $e', tag: 'Prizm');
      _statsFailed = true;
    } finally {
      _statsLoading = false;
      notifyListeners();
    }
  }

  // ---- Your nodes ----

  final Map<String, PrizmNodeStatus> _nodes = {};
  final Set<String> _nodesUnknown = {};
  bool _nodesLoading = false;
  bool _nodesFailed = false;

  bool get nodesLoading => _nodesLoading;
  bool get nodesFailed => _nodesFailed;

  /// What Prizm last heard from [pk] (cached between runs), or null.
  PrizmNodeStatus? nodeStatus(String pk) => _nodes[pk.toLowerCase()];

  /// Prizm answered that it doesn't know [pk].
  bool nodeUnknown(String pk) => _nodesUnknown.contains(pk.toLowerCase());

  /// The keys of the user's claimed radios and maintained repeaters, plus
  /// the connected radio (for the advert check).
  List<String> get _watchedKeys => {
    for (final n in _prizm.claimedNodes) n.pk,
    for (final n in _prizm.maintainedNodes) n.pk,
    ?_prizm.nodePk,
  }.toList();

  Future<void> refreshMyNodes() async {
    if (_nodesLoading) return;
    _nodesLoading = true;
    notifyListeners();
    if (_prizm.isSignedIn) await _prizm.refreshClaims();
    var failed = false;
    await Future.wait([
      for (final pk in _watchedKeys)
        _prizm.api
            .nodeStatus(pk)
            .then(
              (status) {
                if (status == null) {
                  _nodesUnknown.add(pk);
                  _nodes.remove(pk);
                } else {
                  _nodesUnknown.remove(pk);
                  _nodes[pk] = status;
                }
              },
              onError: (Object e) {
                failed = true;
                appLogger.warn('Hub: node status failed: $e', tag: 'Prizm');
              },
            ),
    ]);
    _nodesFailed = failed;
    _nodesLoading = false;
    await _prefs.setString(
      _kNodes,
      jsonEncode({for (final e in _nodes.entries) e.key: e.value.toJson()}),
    );
    notifyListeners();
  }

  Future<void> refresh({bool force = false}) => Future.wait([
    refreshNetwork(force: force),
    refreshMyNodes(),
  ]).then((_) {});

  // ---- Set up for NodakMesh ----

  /// Lowercase key of the connected radio, or null.
  String? get radioPk {
    final key = _connector.selfPublicKey;
    if (!_connector.isConnected || key == null || key.isEmpty) return null;
    return pubKeyToHex(key).toLowerCase();
  }

  Map<String, dynamic> _map(String key) {
    final decoded = _decode(key);
    return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
  }

  /// When the app last sent a flood advert from [pk] (the checklist's).
  DateTime? advertSentAt(String pk) {
    final ms = _map(_kAdverts)[pk.toLowerCase()];
    return ms is int ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
  }

  NodakMeshSetupStatus get setupStatus {
    final c = _connector;
    final pk = radioPk;
    final heard = pk == null ? null : nodeStatus(pk)?.lastHeard;
    final now = _now();
    final advertDone =
        pk != null &&
        (advertSentAt(pk) != null ||
            (heard != null && now.difference(heard).inDays < 7));
    return NodakMeshSetupStatus(
      preset: presetState(
        freq: c.currentFreqHz,
        bwHz: c.currentBwHz,
        sf: c.currentSf,
        cr: c.currentCr,
      ),
      channel: channelState(
        channels: c.channels,
        loaded: c.hasLoadedChannels && !c.isSyncingChannels,
      ),
      advert: pk == null
          ? SetupState.unknown
          : (advertDone ? SetupState.done : SetupState.todo),
      observer: _prizm.sharing && _prizm.claimState == PrizmClaimState.claimed
          ? SetupState.done
          : SetupState.todo,
    );
  }

  bool _busy = false;
  bool get setupBusy => _busy;

  Future<T> _run<T>(Future<T> Function() action) async {
    _busy = true;
    notifyListeners();
    try {
      return await action();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Puts the radio on the NodakMesh preset. TX power and repeat stay.
  Future<bool> applyNodakMeshPreset() => _run(() async {
    final p = nodakMeshPreset;
    final ok = await _connector.setRadioParams(
      p.frequencyHz,
      p.bandwidth.hz,
      p.spreadingFactor.value,
      p.codingRate.value,
    );
    if (ok) await _connector.refreshDeviceInfo();
    return ok;
  });

  /// Adds `#nodakmesh` in the first free channel slot.
  Future<ChannelJoinResult> joinNodakMeshChannel() => _run(() async {
    final c = _connector;
    if (!c.isConnected) return ChannelJoinResult.offline;
    if (c.isSyncingChannels || !c.hasLoadedChannels) {
      return ChannelJoinResult.waitForSync;
    }
    if (channelState(channels: c.channels, loaded: true) == SetupState.done) {
      return ChannelJoinResult.alreadyJoined;
    }
    final slot = freeChannelSlot(
      c.channels,
      c.maxChannels,
      c.unconfirmedChannelSlots,
    );
    if (slot == null) return ChannelJoinResult.noFreeSlot;
    await c.setChannel(
      slot,
      nodakMeshChannelName,
      Channel.derivePskFromHashtag(nodakMeshChannelName),
    );
    return ChannelJoinResult.joined;
  });

  /// Sends one flood advert from the connected radio.
  Future<bool> sendFloodAdvert() => _run(() async {
    final pk = radioPk;
    if (pk == null) return false;
    await _connector.sendSelfAdvert(flood: true);
    final map = _map(_kAdverts)..[pk] = _now().millisecondsSinceEpoch;
    await _prefs.setString(_kAdverts, jsonEncode(map));
    return true;
  });

  // ---- First connect ----

  bool setupPromptDismissed(String pk) =>
      _map(_kDismissed)[pk.toLowerCase()] == true;

  /// Show the "Set up for NodakMesh" card: a real radio is connected, its
  /// settings have loaded, it is wrong for NodakMesh, and the card was not
  /// closed for it.
  bool get showSetupPrompt {
    final pk = radioPk;
    if (pk == null || _connector.isReviewMode) return false;
    if (setupPromptDismissed(pk)) return false;
    return setupStatus.radioNeedsSetup;
  }

  Future<void> dismissSetupPrompt() async {
    final pk = radioPk;
    if (pk == null) return;
    final map = _map(_kDismissed)..[pk] = true;
    await _prefs.setString(_kDismissed, jsonEncode(map));
    notifyListeners();
  }

  // ---- Repeaters ----

  final Set<String> _detectedThisRun = {};

  /// Whether `board` and `ver` already ran for [pk] since the app started.
  bool detectedThisRun(String pk) =>
      _detectedThisRun.contains(pk.toLowerCase());

  /// Runs `board` and `ver` once per app run per repeater and caches what
  /// it read (keeping a previous value the repeater didn't answer for).
  Future<RepeaterHardware?> detectHardware(
    Contact repeater,
    RepeaterCli cli, {
    bool force = false,
  }) async {
    final pk = repeater.publicKeyHex.toLowerCase();
    if (!force && !_detectedThisRun.add(pk)) return hardwareStore.get(pk);
    _detectedThisRun.add(pk);
    final read = await detectRepeaterHardware(cli, _now());
    final cached = hardwareStore.get(pk);
    if (read.isEmpty) return cached;
    final merged = (cached ?? read).copyWith(
      hardware: read.hardware,
      firmware: read.firmware,
      detectedAt: read.detectedAt,
    );
    await hardwareStore.put(pk, merged);
    notifyListeners();
    return merged;
  }

  /// Sends [pk]'s detected hardware to its Prizm profile (maintainers only)
  /// and remembers what was sent. Throws the Prizm error on failure.
  Future<void> shareHardware(String pk) async {
    final hw = hardwareStore.get(pk);
    if (hw == null || hw.isEmpty) return;
    await _prizm.authed(
      (api, token) => api.putRepeaterHardware(
        token,
        pk,
        hardware: hw.hardware ?? '',
        firmware: hw.firmware ?? '',
      ),
    );
    await hardwareStore.put(
      pk,
      hw.copyWith(sharedHardware: hw.hardware, sharedFirmware: hw.firmware),
    );
    notifyListeners();
  }

  Future<PrizmRepeaterProfile> repeaterProfile(String pk) =>
      _prizm.authed((api, token) => api.repeaterProfile(token, pk));

  /// The Prizm side of a claim for the signed-in user.
  RepeaterClaimApi get claimApi => _PrizmClaimApi(_prizm);

  @override
  void dispose() {
    _prizm.removeListener(_onChanged);
    super.dispose();
  }
}

class _PrizmClaimApi implements RepeaterClaimApi {
  final PrizmObserverService _prizm;

  _PrizmClaimApi(this._prizm);

  @override
  Future<PrizmRepeaterClaim> start(String pk) =>
      _prizm.authed((api, token) => api.repeaterClaimStart(token, pk));

  @override
  Future<PrizmRepeaterClaim> check(String pk) =>
      _prizm.authed((api, token) => api.repeaterClaimCheck(token, pk));

  @override
  Future<void> cancel(String pk) =>
      _prizm.authed((api, token) => api.repeaterClaimCancel(token, pk));
}
