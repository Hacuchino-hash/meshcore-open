import 'dart:async';
import 'dart:convert';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../connector/meshcore_connector.dart';
import '../../connector/meshcore_protocol.dart';
import '../../connector/pending_command_replies.dart';
import '../../models/channel.dart';
import '../../storage/prefs_manager.dart';
import '../../utils/app_logger.dart';
import '../../utils/platform_info.dart';
import '../background_service.dart';
import 'prizm_api_client.dart';
import 'prizm_auth.dart';
import 'prizm_geo.dart';
import 'prizm_location_source.dart';
import 'prizm_mqtt.dart';
import 'prizm_packet.dart';
import 'prizm_position.dart';
import 'prizm_settings.dart';
import 'prizm_upload_queue.dart';
import 'prizm_wire.dart';

enum PrizmBrokerState { offline, connecting, connected, refused }

enum PrizmClaimState { unknown, checking, claimed, notClaimed }

/// How a claim attempt ended.
enum PrizmClaimOutcome {
  claimed,

  /// Someone else owns the node; [PrizmObserverService.pendingOwner] says
  /// who. Ask, then call [PrizmObserverService.confirmTakeOver].
  ownedByOther,
  expired,
  rejected,
  signingFailed,
  failed,
}

/// The Prizm mobile observer: signs in with Discord, claims the connected
/// radio, and publishes what it hears, tagged with the phone's position, to
/// the NodakMesh Prizm broker.
///
/// It runs while signed in, sharing is on, a claimed radio is connected and
/// location is allowed. It lives in the app process next to the radio link,
/// so the foreground service that keeps the link alive keeps it running with
/// the screen off.
class PrizmObserverService extends ChangeNotifier {
  static const _kSessionKey = 'prizm_session';
  static const _kPendingAuthKey = 'prizm_pending_auth';
  static const Duration _tickInterval = Duration(seconds: 5);
  static const Duration _flushInterval = Duration(seconds: 15);
  static const Duration _healthInterval = Duration(minutes: 5);
  static const Duration _noFixWarning = Duration(minutes: 10);
  static const Duration _pendingFixWait = Duration(seconds: 3);
  static const int _flushAtRecords = 50;

  final MeshCoreConnector _connector;
  final PrizmApiClient _api;
  final PrizmLocationSource _location;
  final FlutterSecureStorage _secure;
  final BackgroundService? _background;
  final DateTime Function() _now;
  final PrizmSettings _settings;
  final PrizmWebSocketFactory? _webSocketFactory;
  PrizmGeofence? _fence;
  PrizmUploadQueue? _queue;

  PrizmObserverService({
    required MeshCoreConnector connector,
    PrizmApiClient? api,
    PrizmLocationSource location = const PrizmLocationSource(),
    FlutterSecureStorage secureStorage = const FlutterSecureStorage(),
    BackgroundService? backgroundService,
    PrizmGeofence? geofence,
    PrizmUploadQueue? queue,
    PrizmSettings? settings,
    DateTime Function()? now,
    PrizmWebSocketFactory? webSocketFactory,
  }) : _connector = connector,
       _webSocketFactory = webSocketFactory,
       _api = api ?? PrizmApiClient(),
       _location = location,
       _secure = secureStorage,
       _background = backgroundService,
       _fence = geofence,
       _queue = queue,
       _settings = settings ?? PrizmSettings(PrefsManager.instance),
       _now = now ?? DateTime.now {
    _connector.addListener(_onConnectorChanged);
  }

  /// The service when the app provides one (tests of other screens don't).
  static PrizmObserverService? maybeWatch(BuildContext context) {
    try {
      return context.watch<PrizmObserverService>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  // ---- State ----

  bool _loaded = false;
  PrizmSession? _session;
  bool _sessionExpired = false;
  PrizmAuthRequest? _pendingAuth;
  bool _signInBusy = false;
  String? _signInError;
  StreamSubscription<Uri>? _linkSub;

  final Map<String, PrizmClaimedNode> _claimed = {};
  List<PrizmMaintainedNode> _maintained = const [];
  bool _reportingDevice = false;
  final Set<String> _deviceReportTried = {};
  PrizmClaimState _claimState = PrizmClaimState.unknown;
  String? _meCheckedForPk;
  bool _claimBusy = false;
  ({
    String pk,
    String nonce,
    String signature,
    String nodeType,
    DateTime expiresAt,
  })?
  _pendingClaim;
  String? _pendingOwner;
  String? _claimMessage;

  PrizmLocationAccess _access = PrizmLocationAccess.unknown;

  bool _active = false;
  String? _activePk;
  StreamSubscription<Uint8List>? _frameSub;
  StreamSubscription<PrizmFix>? _fixSub;
  Duration? _fixInterval;
  Timer? _tickTimer;
  DateTime? _activeSince;
  DateTime? _lastFlushAt;
  DateTime? _lastHealthAt;
  int _sinceFlush = 0;
  bool _draining = false;

  final PrizmPositionResolver _resolver = PrizmPositionResolver();
  final List<(PrizmHeardPacket, PrizmRecordMode, DateTime)> _awaitingFix = [];
  PrizmChannelAllowList? _allowList;
  String _allowListKey = '';

  PrizmBrokerState _brokerState = PrizmBrokerState.offline;
  PrizmMqttConnection? _mqtt;
  bool _connecting = false;
  Timer? _reconnectTimer;
  Duration _retryDelay = const Duration(seconds: 2);
  PrizmBrokerConfig? _brokerConfig;
  PrizmBrokerLogin? _brokerLogin;
  String? _brokerLoginPk;

  PrizmPauseReason? _gateReason;
  int _queued = 0;
  int _heardToday = 0;
  int _withheld = 0;
  final Set<String> _directNodes = {};
  String _countersDay = '';

  // ---- Getters for the UI ----

  bool get isLoaded => _loaded;
  bool get isSignedIn => _session != null;
  String? get userName => _session?.userName;
  bool get sessionExpired => _sessionExpired;
  bool get signInBusy => _signInBusy;
  String? get signInError => _signInError;
  bool get sharing => _settings.sharing;
  List<PrizmPrivacyZone> get zones => _settings.zones;
  Set<String> get excludedChannels => _settings.excludedChannels;
  PrizmClaimState get claimState => _claimState;
  bool get claimBusy => _claimBusy;
  String? get pendingOwner => _pendingOwner;
  String? get claimMessage => _claimMessage;
  PrizmClaimedNode? get claimedNode => _claimed[nodePk];
  List<PrizmClaimedNode> get claimedNodes => _claimed.values.toList();

  /// Repeaters and rooms this user maintains on Prizm.
  List<PrizmMaintainedNode> get maintainedNodes => _maintained;

  /// The Prizm client, for public calls that need no sign-in.
  PrizmApiClient get api => _api;
  PrizmLocationAccess get locationAccess => _access;
  bool get isActive => _active;
  PrizmBrokerState get brokerState => _brokerState;
  int get queuedRecords => _queued;
  int get sentToday => _settings.sentToday(_now());
  DateTime? get lastUploadAt => _settings.lastUploadAt;
  int get heardToday => _heardToday;
  int get withheldToday => _withheld;
  int get directNodesToday => _directNodes.length;
  PrizmFix? get latestFix => _resolver.latest;

  /// The store-review demo radio is simulated; its traffic must not reach
  /// the real map. Tests drive the observer through it.
  @visibleForTesting
  bool allowReviewRadio = false;

  ({bool connected, String pk, String name})? _debugRadio;

  bool get radioConnected =>
      _debugRadio?.connected ??
      (_connector.isConnected &&
          (allowReviewRadio || !_connector.isReviewMode));

  /// Lowercase hex key of the connected radio, or null.
  String? get nodePk {
    final debug = _debugRadio;
    if (debug != null) return debug.connected ? debug.pk : null;
    final key = _connector.selfPublicKey;
    if (!radioConnected || key == null || key.length != pubKeySize) {
      return null;
    }
    return prizmHex(key);
  }

  String? get nodeName => _debugRadio?.name ?? _connector.selfName;

  String get nodeType {
    final pk = nodePk;
    final local = pk == null ? null : _settings.nodeType(pk);
    final server = claimedNode?.nodeType;
    return local ??
        (prizmNodeTypes.contains(server) ? server! : prizmNodeTypes.first);
  }

  /// Why nothing is uploading right now, most important first; empty while
  /// uploading.
  List<PrizmPauseReason> get pauseReasons {
    final reasons = <PrizmPauseReason>[];
    if (!isSignedIn) reasons.add(PrizmPauseReason.notSignedIn);
    if (!radioConnected) {
      reasons.add(PrizmPauseReason.noRadio);
    } else if (isSignedIn && _claimState == PrizmClaimState.notClaimed) {
      reasons.add(PrizmPauseReason.notClaimed);
    }
    if (!sharing) {
      reasons.add(PrizmPauseReason.sharingOff);
    } else {
      final access = _accessReason;
      if (access != null) reasons.add(access);
    }
    if (_active && _gateReason != null) reasons.add(_gateReason!);
    if (!_active && reasons.isEmpty) reasons.add(PrizmPauseReason.starting);
    return reasons;
  }

  bool get isUploading => _active && pauseReasons.isEmpty;

  PrizmPauseReason? get _accessReason => switch (_access) {
    PrizmLocationAccess.granted => null,
    PrizmLocationAccess.unknown => null,
    PrizmLocationAccess.approximate => PrizmPauseReason.locationApproximate,
    PrizmLocationAccess.serviceOff => PrizmPauseReason.locationServiceOff,
    _ => PrizmPauseReason.locationDenied,
  };

  /// Whether the foreground service should declare the `location` type.
  bool get wantsLocationService =>
      isSignedIn && sharing && _access == PrizmLocationAccess.granted;

  // ---- Start-up ----

  Future<void> load() async {
    try {
      _session = PrizmSession.fromJson(
        jsonDecode(await _secure.read(key: _kSessionKey) ?? 'null'),
      );
      final pending = jsonDecode(
        await _secure.read(key: _kPendingAuthKey) ?? 'null',
      );
      if (pending is Map) {
        _pendingAuth = PrizmAuthRequest.restore(
          verifier: pending['v'] as String,
          state: pending['s'] as String,
        );
      }
    } catch (e) {
      appLogger.warn('Prizm: could not read the sign-in: $e', tag: 'Prizm');
    }
    _fence ??= await PrizmGeofence.load();
    _queue ??= await PrizmUploadQueue.open();
    _queued = await _queue!.count();
    if (sharing) _access = await _location.check();
    _loaded = true;
    _listenForCallbacks();
    _onConnectorChanged();
    notifyListeners();
    // The radio link's service may have started before the sign-in was read.
    await _refreshBackgroundService();
  }

  void _listenForCallbacks() {
    if (!(PlatformInfo.isAndroid || PlatformInfo.isIOS)) return;
    try {
      final links = AppLinks();
      _linkSub = links.uriLinkStream.listen(
        (uri) => unawaited(handleCallback(uri)),
        onError: (_) {},
      );
    } catch (e) {
      appLogger.warn('Prizm: no App Link support: $e', tag: 'Prizm');
    }
  }

  // ---- Sign-in ----

  /// Opens the Discord sign-in in a Custom Tab. The result comes back through
  /// the App Link `https://mqtt.nodakmesh.org/app/callback`.
  Future<void> signIn() async {
    _signInError = null;
    final request = PrizmAuthRequest.create(baseUrl: _api.baseUrl);
    _pendingAuth = request;
    // Kept so a sign-in survives Android ending the app while the browser
    // is open. Without a keyring (some desktops) it lives in memory only.
    await _secureTry(
      () => _secure.write(
        key: _kPendingAuthKey,
        value: jsonEncode({'v': request.pkce.verifier, 's': request.state}),
      ),
    );
    _signInBusy = true;
    notifyListeners();
    final opened = await launchUrl(
      request.url,
      mode: LaunchMode.inAppBrowserView,
    ).catchError((Object _) => false);
    if (!opened) {
      _signInBusy = false;
      _signInError = 'browser';
      notifyListeners();
    }
  }

  /// Stops waiting for the browser (the user came back without signing in).
  void cancelSignIn() {
    if (!_signInBusy) return;
    _signInBusy = false;
    notifyListeners();
  }

  /// Finishes a sign-in from the callback App Link. Returns false for a link
  /// that is not ours or does not match the sign-in in progress.
  Future<bool> handleCallback(Uri uri) async {
    if (!PrizmAuthRequest.isCallback(uri)) return false;
    final request = _pendingAuth;
    if (request == null) return false;
    _pendingAuth = null;
    await _secureTry(() => _secure.delete(key: _kPendingAuthKey));
    _signInBusy = true;
    _signInError = null;
    notifyListeners();
    try {
      final code = request.codeFrom(uri);
      final session = await _api.exchangeCode(code, request.pkce.verifier);
      await _secure.write(
        key: _kSessionKey,
        value: jsonEncode(session.toJson()),
      );
      _session = session;
      _sessionExpired = false;
      _meCheckedForPk = null;
      await _refreshClaims();
      return true;
    } catch (e) {
      appLogger.warn('Prizm sign-in failed: $e', tag: 'Prizm');
      _signInError = e is PrizmAuthException ? 'state' : 'exchange';
      return false;
    } finally {
      _signInBusy = false;
      _sync();
      notifyListeners();
    }
  }

  Future<void> signOut() async {
    final session = _session;
    await _clearSession();
    if (session != null) await _api.logout(session.token);
  }

  Future<void> _clearSession({bool expired = false}) async {
    _session = null;
    _sessionExpired = expired;
    _claimed.clear();
    _maintained = const [];
    _claimState = PrizmClaimState.unknown;
    _meCheckedForPk = null;
    _pendingClaim = null;
    await _secureTry(() => _secure.delete(key: _kSessionKey));
    _sync();
    notifyListeners();
  }

  Future<void> _secureTry(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      appLogger.warn('Prizm: secure storage failed: $e', tag: 'Prizm');
    }
  }

  /// Runs [call] with this sign-in's client and token. Like every Prizm call
  /// in the app, a 401 signs out and asks the user to sign in again; without
  /// a sign-in it throws [PrizmUnauthorizedException].
  Future<T> authed<T>(
    Future<T> Function(PrizmApiClient api, String token) call,
  ) => _authed((token) => call(_api, token));

  /// Runs [call] with the session token; a 401 signs out and asks the user
  /// to sign in again.
  Future<T> _authed<T>(Future<T> Function(String token) call) async {
    final session = _session;
    if (session == null) throw const PrizmUnauthorizedException();
    try {
      return await call(session.token);
    } on PrizmUnauthorizedException {
      await _clearSession(expired: true);
      rethrow;
    }
  }

  // ---- Claim ----

  Future<void> refreshClaims() => _refreshClaims();

  Future<void> _refreshClaims() async {
    if (!isSignedIn) return;
    final pk = nodePk;
    if (pk != null) {
      _claimState = _claimed.containsKey(pk)
          ? PrizmClaimState.claimed
          : PrizmClaimState.checking;
      notifyListeners();
    }
    try {
      final me = await _authed(_api.me);
      _claimed
        ..clear()
        ..addEntries(me.nodes.map((n) => MapEntry(n.pk, n)));
      _maintained = me.maintains;
      _meCheckedForPk = pk;
      _updateClaimState();
      unawaited(_reportDeviceIfChanged());
    } on PrizmUnauthorizedException {
      return;
    } catch (e) {
      appLogger.warn('Prizm: could not load claimed nodes: $e', tag: 'Prizm');
      if (_claimState == PrizmClaimState.checking) {
        _claimState = PrizmClaimState.unknown;
      }
    }
    _sync();
    notifyListeners();
  }

  void _updateClaimState() {
    final pk = nodePk;
    if (pk == null || !isSignedIn) {
      _claimState = PrizmClaimState.unknown;
    } else if (_claimed.containsKey(pk)) {
      _claimState = PrizmClaimState.claimed;
    } else if (_meCheckedForPk == pk) {
      _claimState = PrizmClaimState.notClaimed;
    }
  }

  /// What the radio reported about itself, for the claim. Never the BLE PIN
  /// (the app does not read it) and nothing from the private key.
  Map<String, dynamic> deviceInfo() {
    final c = _connector;
    final freq = c.currentFreqHz;
    final bw = c.currentBwHz;
    final radio = {
      if (freq != null) 'freqMHz': freq / 1000.0,
      if (bw != null) 'bwKHz': bw / 1000.0,
      'sf': ?c.currentSf,
      'cr': ?c.currentCr,
    };
    return {
      'name': ?c.selfName,
      'model': ?c.manufacturerName,
      'fwVersion': ?c.firmwareVersionString,
      'fwBuild': ?c.firmwareBuildDate,
      'fwVerCode': ?c.firmwareVerCode,
      'txPowerDbm': ?c.currentTxPower,
      'maxTxPowerDbm': ?c.maxTxPower,
      if (radio.isNotEmpty) 'radio': radio,
      'clientRepeat': ?c.clientRepeat,
      if (c.supportsPathHashMode) 'pathHashMode': c.pathHashByteWidth - 1,
    };
  }

  /// `model|version|build` of the connected radio, or null before the
  /// radio has said what it is.
  String? get _deviceSignature {
    final c = _connector;
    if (c.manufacturerName == null && c.firmwareVersionString == null) {
      return null;
    }
    return '${c.manufacturerName ?? ''}|${c.firmwareVersionString ?? ''}|'
        '${c.firmwareBuildDate ?? ''}';
  }

  /// Quietly sends the claimed radio's device info again when its model or
  /// firmware changed since the last report (a firmware update, or a key
  /// moved to new hardware). Tried once per change per app run.
  Future<void> _reportDeviceIfChanged() async {
    final pk = nodePk;
    final signature = _deviceSignature;
    if (pk == null ||
        signature == null ||
        _reportingDevice ||
        _claimBusy ||
        _claimState != PrizmClaimState.claimed ||
        _settings.reportedDevice(pk) == signature ||
        !_deviceReportTried.add('$pk|$signature')) {
      return;
    }
    _reportingDevice = true;
    try {
      await _authed(
        (t) => _api.updateNode(
          t,
          pk: pk,
          nodeType: nodeType,
          device: deviceInfo(),
        ),
      );
      await _settings.setReportedDevice(pk, signature);
      appLogger.info(
        'Prizm: sent the radio\'s new model or firmware',
        tag: 'Prizm',
      );
    } catch (e) {
      appLogger.warn('Prizm device update failed: $e', tag: 'Prizm');
    } finally {
      _reportingDevice = false;
    }
  }

  /// Claims the connected radio: the server sends a message, the radio
  /// signs it, the server checks the signature.
  Future<PrizmClaimOutcome> claim(String nodeType) async {
    final pk = nodePk;
    if (pk == null || !isSignedIn || _claimBusy) {
      return PrizmClaimOutcome.failed;
    }
    _claimBusy = true;
    _claimMessage = null;
    _pendingOwner = null;
    _pendingClaim = null;
    notifyListeners();
    try {
      final challenge = await _authed((t) => _api.claimStart(t, pk));
      if (!prizmClaimMessageValid(challenge.message, pk, challenge.nonce)) {
        return PrizmClaimOutcome.rejected;
      }
      final Uint8List signature;
      try {
        signature = await _connector.signWithNode(
          prizmClaimMessageBytes(challenge.message),
        );
      } on FirmwareCommandException {
        return PrizmClaimOutcome.signingFailed;
      } on TimeoutException {
        return PrizmClaimOutcome.signingFailed;
      } on RadioNotConnectedException {
        return PrizmClaimOutcome.signingFailed;
      }
      if (!_now().isBefore(challenge.expiresAt)) {
        return PrizmClaimOutcome.expired;
      }
      _pendingClaim = (
        pk: pk,
        nonce: challenge.nonce,
        signature: prizmHex(signature),
        nodeType: nodeType,
        expiresAt: challenge.expiresAt,
      );
      return await _finishClaim(takeOver: false);
    } on PrizmUnauthorizedException {
      return PrizmClaimOutcome.failed;
    } catch (e) {
      appLogger.warn('Prizm claim failed: $e', tag: 'Prizm');
      return PrizmClaimOutcome.failed;
    } finally {
      _claimBusy = false;
      notifyListeners();
    }
  }

  /// Takes over a node someone else claimed, after the user confirmed. The
  /// server keeps the nonce, so the same signature is sent again.
  Future<PrizmClaimOutcome> confirmTakeOver() async {
    if (_pendingClaim == null || _claimBusy) return PrizmClaimOutcome.failed;
    _claimBusy = true;
    notifyListeners();
    try {
      return await _finishClaim(takeOver: true);
    } catch (e) {
      appLogger.warn('Prizm take-over failed: $e', tag: 'Prizm');
      return PrizmClaimOutcome.failed;
    } finally {
      _claimBusy = false;
      notifyListeners();
    }
  }

  Future<PrizmClaimOutcome> _finishClaim({required bool takeOver}) async {
    final pending = _pendingClaim!;
    if (!_now().isBefore(pending.expiresAt)) {
      _pendingClaim = null;
      return PrizmClaimOutcome.expired;
    }
    final result = await _authed(
      (t) => _api.claimFinish(
        t,
        pk: pending.pk,
        nonce: pending.nonce,
        signatureHex: pending.signature,
        nodeType: pending.nodeType,
        device: deviceInfo(),
        takeOver: takeOver,
      ),
    );
    switch (result.status) {
      case PrizmClaimStatus.claimed:
        _pendingClaim = null;
        await _settings.setNodeType(pending.pk, pending.nodeType);
        final signature = _deviceSignature;
        if (signature != null) {
          await _settings.setReportedDevice(pending.pk, signature);
        }
        _claimed[pending.pk] = PrizmClaimedNode(
          pk: pending.pk,
          name: _connector.selfName ?? '',
          nodeType: pending.nodeType,
        );
        _updateClaimState();
        _sync();
        unawaited(_refreshClaims());
        return PrizmClaimOutcome.claimed;
      case PrizmClaimStatus.owned:
        _pendingOwner = result.ownedBy ?? '';
        return PrizmClaimOutcome.ownedByOther;
      case PrizmClaimStatus.expired:
        _pendingClaim = null;
        return PrizmClaimOutcome.expired;
      case PrizmClaimStatus.rejected:
        _pendingClaim = null;
        _claimMessage = result.message;
        return PrizmClaimOutcome.rejected;
    }
  }

  void cancelTakeOver() {
    _pendingClaim = null;
    _pendingOwner = null;
    notifyListeners();
  }

  /// Changes the node type; a claimed node is updated on the server too.
  Future<bool> setNodeType(String type) async {
    final pk = nodePk;
    if (pk == null || !prizmNodeTypes.contains(type)) return false;
    await _settings.setNodeType(pk, type);
    notifyListeners();
    if (_claimState != PrizmClaimState.claimed) return true;
    try {
      await _authed(
        (t) => _api.updateNode(t, pk: pk, nodeType: type, device: deviceInfo()),
      );
      return true;
    } catch (e) {
      appLogger.warn('Prizm node update failed: $e', tag: 'Prizm');
      return false;
    }
  }

  /// Stops claiming the connected radio. Its uploads stop; its data stays
  /// until deleted.
  Future<bool> stopClaiming() async {
    final pk = nodePk;
    if (pk == null) return false;
    try {
      await _authed((t) => _api.deleteNode(t, pk));
      _claimed.remove(pk);
      _meCheckedForPk = pk;
      _updateClaimState();
      final queue = _queue;
      if (queue != null) {
        await queue.clear();
        _queued = 0;
      }
      _sync();
      notifyListeners();
      return true;
    } catch (e) {
      appLogger.warn('Prizm stop claiming failed: $e', tag: 'Prizm');
      return false;
    }
  }

  /// Asks Prizm to delete everything this user's nodes uploaded. Returns the
  /// number of nodes covered, or null on failure.
  Future<int?> deleteMyData() async {
    try {
      final nodes = await _authed(_api.deleteData);
      final queue = _queue;
      if (queue != null) {
        await queue.clear();
        _queued = 0;
        notifyListeners();
      }
      return nodes;
    } catch (e) {
      appLogger.warn('Prizm delete failed: $e', tag: 'Prizm');
      return null;
    }
  }

  // ---- Switches ----

  /// Turns sharing on or off. Turning it on asks for location in context
  /// (the screen explains first) and returns the resulting access.
  Future<PrizmLocationAccess> setSharing(bool value) async {
    if (value) {
      _access = await _location.request();
      await _settings.setSharing(true);
      await _refreshBackgroundService();
    } else {
      await _settings.setSharing(false);
    }
    _sync();
    notifyListeners();
    return _access;
  }

  /// Re-reads location access, e.g. after returning from system settings.
  Future<void> recheckLocation() async {
    final access = await _location.check();
    if (access == _access) return;
    _access = access;
    await _refreshBackgroundService();
    _sync();
    notifyListeners();
  }

  Future<void> openLocationSettings() => _location.openSettings(_access);

  Future<void> _refreshBackgroundService() async {
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    await _background?.refreshServiceTypes();
  }

  Future<void> setZones(List<PrizmPrivacyZone> zones) async {
    await _settings.setZones(zones);
    notifyListeners();
  }

  Future<void> setChannelShared(Channel channel, bool shared) async {
    final excluded = _settings.excludedChannels;
    if (shared) {
      excluded.remove(channel.pskHex);
    } else {
      excluded.add(channel.pskHex);
    }
    await _settings.setExcludedChannels(excluded);
    _allowListKey = '';
    notifyListeners();
  }

  /// Public channels on the radio (plus Public), for the sharing list.
  List<Channel> get publicChannels {
    final list = <Channel>[];
    final seen = <String>{};
    for (final channel in _connector.channels) {
      if (!PrizmChannelAllowList.isPublicByDesign(channel)) continue;
      if (seen.add(channel.pskHex)) list.add(channel);
    }
    if (!seen.contains(Channel.publicChannelPsk)) {
      list.insert(0, Channel.fromHex(-1, 'Public', Channel.publicChannelPsk));
    }
    return list;
  }

  // ---- Running ----

  void _onConnectorChanged() {
    if (!_loaded) return;
    final pk = nodePk;
    if (pk != null && isSignedIn && _meCheckedForPk != pk && !_claimBusy) {
      _meCheckedForPk = pk;
      unawaited(_refreshClaims());
    }
    final before = _claimState;
    _updateClaimState();
    _sync();
    if (before != _claimState) notifyListeners();
    unawaited(_reportDeviceIfChanged());
  }

  bool get _shouldRun =>
      _loaded &&
      isSignedIn &&
      sharing &&
      _access == PrizmLocationAccess.granted &&
      _claimState == PrizmClaimState.claimed &&
      nodePk != null;

  void _sync() {
    if (_disposed) return;
    final run = _shouldRun;
    if (run && (!_active || _activePk != nodePk)) {
      if (_active) _stop();
      _start();
    } else if (!run && _active) {
      _stop();
    }
  }

  void _start() {
    _active = true;
    _activePk = nodePk;
    _activeSince = _now();
    _lastFlushAt = _now();
    _lastHealthAt = null;
    _gateReason = null;
    _resolver.clear();
    _awaitingFix.clear();
    _frameSub = _connector.receivedFrames.listen(_onFrame);
    _listenForFixes(const Duration(seconds: 1));
    _tickTimer = Timer.periodic(_tickInterval, (_) => unawaited(_tick()));
    unawaited(_connectBroker());
    unawaited(_queue?.prune(_now()));
    appLogger.info('Prizm observer started for $_activePk', tag: 'Prizm');
    notifyListeners();
  }

  void _stop() {
    _active = false;
    _activePk = null;
    unawaited(_frameSub?.cancel());
    _frameSub = null;
    unawaited(_fixSub?.cancel());
    _fixSub = null;
    _fixInterval = null;
    _tickTimer?.cancel();
    _tickTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _awaitingFix.clear();
    final mqtt = _mqtt;
    _mqtt = null;
    unawaited(mqtt?.close());
    _brokerState = PrizmBrokerState.offline;
    appLogger.info('Prizm observer stopped', tag: 'Prizm');
    notifyListeners();
  }

  void _listenForFixes(Duration interval) {
    if (_fixInterval == interval) return;
    unawaited(_fixSub?.cancel());
    _fixInterval = interval;
    _fixSub = _location
        .fixes(interval)
        .listen(
          _onFix,
          onError: (Object e) {
            appLogger.warn('Prizm location error: $e', tag: 'Prizm');
          },
        );
  }

  void _onFix(PrizmFix fix) {
    if (!_active || !_resolver.add(fix)) return;
    final ready = _awaitingFix
        .where((p) => !p.$3.isAfter(fix.time))
        .toList(growable: false);
    for (final p in ready) {
      _awaitingFix.remove(p);
      unawaited(_record(p.$1, p.$2, p.$3));
    }
    _listenForFixes(_resolver.samplingInterval(_now()));
  }

  void _onFrame(Uint8List frame) {
    if (!_active || frame.isEmpty || frame[0] != pushCodeLogRxData) return;
    final packet = PrizmHeardPacket.fromLogFrame(frame);
    if (packet == null) return;
    final now = _now();
    _rollCounters(now);
    _heardToday++;
    final heard = packet.directlyHeardKey;
    if (heard != null) _directNodes.add(heard);
    final mode = _currentAllowList().modeFor(packet);
    if (_resolver.hasFixAfter(now)) {
      unawaited(_record(packet, mode, now));
    } else {
      // Wait briefly for the next fix so the position can be interpolated.
      _awaitingFix.add((packet, mode, now));
      if (_awaitingFix.length > 500) _awaitingFix.removeAt(0);
    }
  }

  PrizmChannelAllowList _currentAllowList() {
    final excluded = _settings.excludedChannels;
    final key =
        '${_connector.channels.map((c) => c.pskHex).join()}|${excluded.join()}';
    if (_allowList == null || key != _allowListKey) {
      _allowList = PrizmChannelAllowList.from(
        _connector.channels,
        excludedPskHex: excluded,
      );
      _allowListKey = key;
    }
    return _allowList!;
  }

  bool get _noFixForLong {
    final last = _resolver.latest?.time ?? _activeSince;
    return last != null && _now().difference(last) > _noFixWarning;
  }

  Future<void> _record(
    PrizmHeardPacket packet,
    PrizmRecordMode mode,
    DateTime heardAt,
  ) async {
    final pk = _activePk;
    final queue = _queue;
    final fence = _fence;
    if (!_active || pk == null || queue == null || fence == null) return;
    final location = _resolver.resolve(heardAt);
    final reason = PrizmUploadGate(fence).check(
      sharing: sharing,
      location: location,
      zones: zones,
      noFixForLong: _noFixForLong,
    );
    _setGateReason(reason);
    if (reason != null) {
      if (reason == PrizmPauseReason.privacyZone) _withheld++;
      return;
    }
    final json = jsonEncode(
      prizmPacketRecord(
        packet: packet,
        mode: mode,
        heardAt: heardAt,
        location: location!,
      ),
    );
    await queue.add(pk, heardAt, json);
    _queued++;
    if (++_sinceFlush >= _flushAtRecords) unawaited(_flush());
  }

  void _setGateReason(PrizmPauseReason? reason) {
    if (reason == _gateReason) return;
    _gateReason = reason;
    notifyListeners();
  }

  Future<void> _tick() async {
    if (!_active) return;
    final now = _now();
    final stale = _awaitingFix
        .where((p) => now.difference(p.$3) >= _pendingFixWait)
        .toList(growable: false);
    for (final p in stale) {
      _awaitingFix.remove(p);
      await _record(p.$1, p.$2, p.$3);
    }
    // Keep the status current without waiting for a packet.
    final fence = _fence;
    if (fence != null) {
      final latest = _resolver.latest;
      _setGateReason(
        PrizmUploadGate(fence).check(
          sharing: sharing,
          location: latest == null ? null : _resolver.resolve(now),
          zones: zones,
          noFixForLong: _noFixForLong,
        ),
      );
    }
    if (now.difference(_lastFlushAt ?? now) >= _flushInterval) {
      await _flush();
    }
    final lastHealth = _lastHealthAt;
    if (lastHealth == null || now.difference(lastHealth) >= _healthInterval) {
      _lastHealthAt = now;
      await _sendHealth();
    }
    if (_mqtt == null && !_connecting && _reconnectTimer == null) {
      unawaited(_connectBroker());
    }
    notifyListeners();
  }

  Future<void> _flush() async {
    final pk = _activePk;
    final queue = _queue;
    final mqtt = _mqtt;
    _lastFlushAt = _now();
    _sinceFlush = 0;
    if (pk == null || queue == null || mqtt == null || _draining) return;
    _draining = true;
    try {
      final sent = await prizmDrainQueue(
        queue: queue,
        pk: pk,
        origin: _connector.selfName ?? '',
        publish: mqtt.publish,
      );
      if (sent > 0) await _settings.recordUpload(sent, _now());
      _queued = await queue.count();
    } catch (e) {
      appLogger.warn('Prizm upload failed: $e', tag: 'Prizm');
    } finally {
      _draining = false;
      notifyListeners();
    }
  }

  /// One RF sample (noise floor, airtime, counters) at the current position.
  /// Never queued: a stale reading is worse than none.
  Future<void> _sendHealth() async {
    final pk = _activePk;
    final mqtt = _mqtt;
    final fence = _fence;
    if (pk == null || mqtt == null || fence == null) return;
    if (!_connector.supportsCompanionRadioStats) return;
    final now = _now();
    final location = _resolver.resolve(now);
    if (PrizmUploadGate(
          fence,
        ).check(sharing: sharing, location: location, zones: zones) !=
        null) {
      return;
    }
    final health = PrizmRadioHealth();
    for (final type in [statsTypeCore, statsTypeRadio, statsTypePackets]) {
      final frame = await _requestStats(type);
      if (frame != null) health.addStatsFrame(frame);
    }
    final json = prizmRfSampleJson(
      at: now,
      location: location!,
      health: health,
      stationary: _resolver.isStationary(now),
    );
    if (json != null) await mqtt.publish(prizmRfTopic(pk), json);
  }

  Future<Uint8List?> _requestStats(int type) async {
    final reply = Completer<Uint8List>();
    final sub = _connector.receivedFrames.listen((frame) {
      if (frame.length >= 2 &&
          frame[0] == respCodeStats &&
          frame[1] == type &&
          !reply.isCompleted) {
        reply.complete(frame);
      }
    });
    try {
      await _connector.sendFrame(buildGetStatsFrame(type));
      return await reply.future.timeout(const Duration(seconds: 5));
    } catch (_) {
      return null;
    } finally {
      await sub.cancel();
    }
  }

  // ---- Broker ----

  Future<PrizmBrokerLogin> _loginFor(String pk, String audience) async {
    final cached = _brokerLogin;
    if (cached != null &&
        _brokerLoginPk == pk &&
        _now().add(PrizmBrokerToken.refreshMargin).isBefore(cached.expiresAt)) {
      return cached;
    }
    final login = await PrizmBrokerToken.build(
      pkHex: pk,
      audience: audience,
      now: _now(),
      sign: _connector.signWithNode,
    );
    _brokerLogin = login;
    _brokerLoginPk = pk;
    return login;
  }

  Future<void> _connectBroker() async {
    final pk = _activePk;
    if (!_active || pk == null || _mqtt != null || _connecting) return;
    _connecting = true;
    _reconnectTimer = null;
    _brokerState = PrizmBrokerState.connecting;
    notifyListeners();
    var retry = _retryDelay;
    try {
      final config = _brokerConfig ??= await _api.brokerConfig();
      final login = await _loginFor(pk, config.audience);
      final connection = await PrizmMqttConnection.open(
        uri: config.uri,
        clientId: 'nodakmesh-app-${pk.substring(0, 16)}',
        login: login,
        factory: _webSocketFactory,
      );
      if (!_active || _activePk != pk) {
        await connection.close();
        return;
      }
      _mqtt = connection;
      _brokerState = PrizmBrokerState.connected;
      _retryDelay = const Duration(seconds: 2);
      unawaited(
        connection.done.then((_) {
          if (_mqtt != connection) return;
          _mqtt = null;
          _brokerState = PrizmBrokerState.offline;
          _scheduleReconnect(_retryDelay);
          notifyListeners();
        }),
      );
      // Everything heard while offline goes first, oldest first.
      unawaited(_flush());
      return;
    } on PrizmMqttRefused catch (e) {
      appLogger.warn('Prizm broker refused the login: $e', tag: 'Prizm');
      _brokerState = PrizmBrokerState.refused;
      _brokerLogin = null;
      _brokerConfig = null;
      retry = const Duration(minutes: 5);
    } catch (e) {
      appLogger.warn('Prizm broker connect failed: $e', tag: 'Prizm');
      _brokerState = PrizmBrokerState.offline;
      final doubled = _retryDelay * 2;
      _retryDelay = doubled > const Duration(minutes: 1)
          ? const Duration(minutes: 1)
          : doubled;
    } finally {
      _connecting = false;
      notifyListeners();
    }
    _scheduleReconnect(retry);
  }

  void _scheduleReconnect(Duration delay) {
    if (!_active) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      unawaited(_connectBroker());
    });
  }

  void _rollCounters(DateTime now) {
    final day = '${now.year}-${now.month}-${now.day}';
    if (day == _countersDay) return;
    _countersDay = day;
    _heardToday = 0;
    _withheld = 0;
    _directNodes.clear();
  }

  @visibleForTesting
  Future<void> debugFlush() => _flush();

  @visibleForTesting
  void debugSetState({
    PrizmSession? session,
    bool? sessionExpired,
    PrizmClaimState? claimState,
    List<PrizmClaimedNode>? claimed,
    List<PrizmMaintainedNode>? maintained,
    PrizmLocationAccess? access,
    PrizmBrokerState? brokerState,
    PrizmPauseReason? gateReason,
    bool? active,
    int? queued,
    int? heardToday,
    ({bool connected, String pk, String name})? radio,
    bool loaded = true,
  }) {
    _loaded = loaded;
    if (radio != null) _debugRadio = radio;
    if (session != null) _session = session;
    if (sessionExpired != null) _sessionExpired = sessionExpired;
    if (claimState != null) _claimState = claimState;
    if (claimed != null) {
      _claimed
        ..clear()
        ..addEntries(claimed.map((n) => MapEntry(n.pk, n)));
    }
    if (maintained != null) _maintained = maintained;
    if (access != null) _access = access;
    if (brokerState != null) _brokerState = brokerState;
    _gateReason = gateReason;
    if (active != null) {
      _active = active;
      _activePk = active ? nodePk : null;
    }
    if (queued != null) _queued = queued;
    if (heardToday != null) _heardToday = heardToday;
    notifyListeners();
  }

  // Sign-in, claim and upload calls can finish after the service is gone.
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _connector.removeListener(_onConnectorChanged);
    if (_active) _stop();
    unawaited(_linkSub?.cancel());
    _api.close();
    super.dispose();
  }
}
