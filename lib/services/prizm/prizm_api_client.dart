import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'prizm_auth.dart';

/// The app token is missing, expired or revoked: sign in again.
class PrizmUnauthorizedException implements Exception {
  const PrizmUnauthorizedException();
  @override
  String toString() => 'Not signed in';
}

/// Any other failure. [message] is the server's short error text when it
/// sent one.
class PrizmApiException implements Exception {
  final int? statusCode;
  final String? message;
  const PrizmApiException(this.statusCode, this.message);
  @override
  String toString() => 'Prizm request failed ($statusCode): $message';
}

class PrizmSession {
  final String token;
  final String userName;
  final DateTime expiresAt;

  const PrizmSession({
    required this.token,
    required this.userName,
    required this.expiresAt,
  });

  Map<String, dynamic> toJson() => {
    'token': token,
    'user': userName,
    'exp': expiresAt.millisecondsSinceEpoch ~/ 1000,
  };

  static PrizmSession? fromJson(Object? json) {
    if (json is! Map) return null;
    final token = json['token'];
    final exp = json['exp'];
    if (token is! String || !token.startsWith('pza_') || exp is! int) {
      return null;
    }
    return PrizmSession(
      token: token,
      userName: json['user'] is String ? json['user'] as String : '',
      expiresAt: DateTime.fromMillisecondsSinceEpoch(exp * 1000),
    );
  }
}

/// A node this user claimed, from `GET /api/prizm/me` (`user.nodes`).
class PrizmClaimedNode {
  final String pk;
  final String name;
  final String nodeType;
  final bool online;
  final DateTime? lastData;

  const PrizmClaimedNode({
    required this.pk,
    required this.name,
    required this.nodeType,
    this.online = false,
    this.lastData,
  });
}

/// A repeater or room this user maintains, from `GET /api/prizm/me`
/// (`user.maintains`).
class PrizmMaintainedNode {
  final String pk;
  final String name;

  const PrizmMaintainedNode({required this.pk, required this.name});
}

/// A mesh-proof repeater claim (`/api/prizm/app/repeaters/<pk>/claim`).
class PrizmRepeaterClaim {
  /// The code that goes into the repeater's name, e.g. `PZ7K3Q`. Empty once
  /// verified.
  final String code;
  final DateTime? expiresAt;

  /// `waiting`, `verified` (the server's word; `claimed` is accepted too) or
  /// `none` when the server has no claim in progress.
  final String status;

  const PrizmRepeaterClaim({
    this.code = '',
    this.expiresAt,
    required this.status,
  });

  bool get verified => status == 'verified' || status == 'claimed';
  bool get waiting => status == 'waiting';
}

/// A repeater's Prizm profile, as far as the app uses it.
class PrizmRepeaterProfile {
  final String hardware;
  final String firmware;
  final String hardwareSource;
  final DateTime? hardwareAt;

  /// The signed-in user may change it (a maintainer or a Prizm admin).
  final bool canEdit;
  final bool maintainer;
  final List<String> maintainers;
  final PrizmRepeaterClaim? claim;

  const PrizmRepeaterProfile({
    this.hardware = '',
    this.firmware = '',
    this.hardwareSource = '',
    this.hardwareAt,
    this.canEdit = false,
    this.maintainer = false,
    this.maintainers = const [],
    this.claim,
  });
}

/// What Prizm last heard from one node (public node API).
class PrizmNodeStatus {
  final String pk;
  final String name;
  final String role;
  final DateTime? lastHeard;
  final int? batteryMv;
  final DateTime? batteryAt;

  const PrizmNodeStatus({
    required this.pk,
    this.name = '',
    this.role = '',
    this.lastHeard,
    this.batteryMv,
    this.batteryAt,
  });

  Map<String, dynamic> toJson() => {
    'pk': pk,
    'name': name,
    'role': role,
    'lastHeard': ?lastHeard?.toUtc().toIso8601String(),
    'batteryMv': ?batteryMv,
    'batteryAt': ?batteryAt?.toUtc().toIso8601String(),
  };

  static PrizmNodeStatus? fromJson(Object? json) {
    if (json is! Map || json['pk'] is! String) return null;
    return PrizmNodeStatus(
      pk: json['pk'] as String,
      name: json['name'] is String ? json['name'] as String : '',
      role: json['role'] is String ? json['role'] as String : '',
      lastHeard: PrizmApiClient._time(json['lastHeard']),
      batteryMv: json['batteryMv'] is int ? json['batteryMv'] as int : null,
      batteryAt: PrizmApiClient._time(json['batteryAt']),
    );
  }
}

/// Network numbers for the NodakMesh hub, from Prizm's public API.
class PrizmNetworkStats {
  /// Repeaters and rooms heard in the last 7 days (`/api/stats` counts).
  final int repeaters;
  final int rooms;
  final int companions;

  /// Fixed observers that reported in the last hour.
  final int observersNow;

  /// Phones running the Prizm observer right now.
  final int? phonesNow;
  final DateTime fetchedAt;

  const PrizmNetworkStats({
    required this.repeaters,
    required this.rooms,
    required this.companions,
    required this.observersNow,
    required this.fetchedAt,
    this.phonesNow,
  });

  Map<String, dynamic> toJson() => {
    'repeaters': repeaters,
    'rooms': rooms,
    'companions': companions,
    'observersNow': observersNow,
    'phonesNow': ?phonesNow,
    'fetchedAt': fetchedAt.millisecondsSinceEpoch,
  };

  static PrizmNetworkStats? fromJson(Object? json) {
    if (json is! Map) return null;
    int? n(String key) => json[key] is int ? json[key] as int : null;
    final at = n('fetchedAt');
    final repeaters = n('repeaters');
    final observers = n('observersNow');
    if (at == null || repeaters == null || observers == null) return null;
    return PrizmNetworkStats(
      repeaters: repeaters,
      rooms: n('rooms') ?? 0,
      companions: n('companions') ?? 0,
      observersNow: observers,
      phonesNow: n('phonesNow'),
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(at),
    );
  }
}

/// One antenna in Prizm's catalog. Its [name] is the value to store in a
/// profile's `antenna`; anything else shows as "Other" on the website.
class PrizmAntenna {
  final String name;
  final double? gainDbi;
  final String? connector;

  /// `base` or `handheld`.
  final String kind;

  const PrizmAntenna({
    required this.name,
    this.gainDbi,
    this.connector,
    this.kind = '',
  });
}

class PrizmAntennaGroup {
  final String name;
  final List<PrizmAntenna> antennas;

  const PrizmAntennaGroup(this.name, this.antennas);
}

/// The antenna set-up of a node this user claimed
/// (`/api/prizm/app/node/<pk>/profile`). Empty when nothing is set.
class PrizmNodeProfile {
  final String antenna;
  final double? gainDbi;
  final double? heightFt;

  const PrizmNodeProfile({this.antenna = '', this.gainDbi, this.heightFt});
}

class PrizmClaimChallenge {
  final String nonce;
  final String message;
  final DateTime expiresAt;

  const PrizmClaimChallenge(this.nonce, this.message, this.expiresAt);
}

enum PrizmClaimStatus { claimed, owned, expired, rejected }

class PrizmClaimResult {
  final PrizmClaimStatus status;

  /// Who owns the node, for [PrizmClaimStatus.owned].
  final String? ownedBy;
  final String? message;

  const PrizmClaimResult(this.status, {this.ownedBy, this.message});
}

class PrizmBrokerConfig {
  final String host;
  final int port;
  final String audience;

  const PrizmBrokerConfig({
    this.host = prizmCallbackHost,
    this.port = 443,
    this.audience = prizmCallbackHost,
  });

  Uri get uri => Uri(
    scheme: 'wss',
    host: host,
    port: port == 443 ? null : port,
    path: '/',
  );
}

/// Prizm's app endpoints (`cmd/server/prizm_app_*.go`).
class PrizmApiClient {
  final http.Client _client;
  final String baseUrl;
  static const Duration _timeout = Duration(seconds: 20);

  PrizmApiClient({http.Client? client, this.baseUrl = prizmBaseUrl})
    : _client = client ?? http.Client();

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Map<String, String> _headers(String? token) => {
    'Accept': 'application/json',
    'Content-Type': 'application/json',
    if (token != null) 'Authorization': 'Bearer $token',
  };

  Future<http.Response> _send(
    String method,
    String path, {
    String? token,
    Object? body,
  }) async {
    final request = http.Request(method, _uri(path))
      ..headers.addAll(_headers(token));
    if (body != null) request.body = jsonEncode(body);
    final streamed = await _client.send(request).timeout(_timeout);
    final response = await http.Response.fromStream(streamed).timeout(_timeout);
    if (response.statusCode == 401) throw const PrizmUnauthorizedException();
    return response;
  }

  static Map<String, dynamic> _json(http.Response response) {
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : const {};
    } catch (_) {
      return const {};
    }
  }

  static PrizmApiException _error(http.Response response) {
    final message = _json(response)['error'];
    return PrizmApiException(
      response.statusCode,
      message is String && message.length <= 200 ? message : null,
    );
  }

  /// A time sent as unix seconds, unix milliseconds or RFC 3339.
  static DateTime? _time(Object? value) {
    if (value is num) return _unix(value, DateTime(0));
    if (value is String) return DateTime.tryParse(value)?.toLocal();
    return null;
  }

  static DateTime _unix(Object? value, DateTime fallback) {
    if (value is! num) return fallback;
    final ms = value > 1e11 ? value.toInt() : (value * 1000).toInt();
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// `POST /api/prizm/app/token`: swaps the one-time code for an app token.
  Future<PrizmSession> exchangeCode(String code, String verifier) async {
    final response = await _send(
      'POST',
      '/api/prizm/app/token',
      body: {'code': code, 'codeVerifier': verifier},
    );
    if (response.statusCode != 200) throw _error(response);
    final json = _json(response);
    final token = json['token'];
    if (token is! String || !token.startsWith('pza_')) {
      throw const PrizmApiException(200, null);
    }
    final user = json['user'];
    return PrizmSession(
      token: token,
      userName: user is Map && user['name'] is String
          ? user['name'] as String
          : '',
      expiresAt: _unix(
        json['expiresAt'],
        DateTime.now().add(const Duration(days: 180)),
      ),
    );
  }

  /// `GET /api/prizm/me`: the user's claimed nodes. A response without a
  /// user means the token is no longer valid.
  Future<
    ({
      String name,
      List<PrizmClaimedNode> nodes,
      List<PrizmMaintainedNode> maintains,
    })
  >
  me(String token) async {
    final response = await _send('GET', '/api/prizm/me', token: token);
    if (response.statusCode != 200) throw _error(response);
    final user = _json(response)['user'];
    if (user is! Map) throw const PrizmUnauthorizedException();
    final maintains = <PrizmMaintainedNode>[];
    final maintained = user['maintains'];
    if (maintained is List) {
      for (final m in maintained) {
        if (m is! Map || m['pk'] is! String) continue;
        maintains.add(
          PrizmMaintainedNode(
            pk: (m['pk'] as String).toLowerCase(),
            name: m['name'] is String ? m['name'] as String : '',
          ),
        );
      }
    }
    final nodes = <PrizmClaimedNode>[];
    final list = user['nodes'];
    if (list is List) {
      for (final n in list) {
        if (n is! Map || n['pk'] is! String) continue;
        final lastData = n['lastData'];
        nodes.add(
          PrizmClaimedNode(
            pk: (n['pk'] as String).toLowerCase(),
            name: n['name'] is String ? n['name'] as String : '',
            nodeType: n['nodeType'] is String ? n['nodeType'] as String : '',
            online: n['online'] == true,
            lastData: lastData is String ? DateTime.tryParse(lastData) : null,
          ),
        );
      }
    }
    return (
      name: user['name'] is String ? user['name'] as String : '',
      nodes: nodes,
      maintains: maintains,
    );
  }

  Future<PrizmClaimChallenge> claimStart(String token, String pk) async {
    final response = await _send(
      'POST',
      '/api/prizm/app/claim/start',
      token: token,
      body: {'pk': pk.toLowerCase()},
    );
    if (response.statusCode != 200) throw _error(response);
    final json = _json(response);
    final nonce = json['nonce'];
    final message = json['message'];
    if (nonce is! String || message is! String) {
      throw const PrizmApiException(200, null);
    }
    return PrizmClaimChallenge(
      nonce,
      message,
      _unix(json['expiresAt'], DateTime.now().add(const Duration(minutes: 5))),
    );
  }

  Future<PrizmClaimResult> claimFinish(
    String token, {
    required String pk,
    required String nonce,
    required String signatureHex,
    required String nodeType,
    required Map<String, dynamic> device,
    required bool takeOver,
  }) async {
    final response = await _send(
      'POST',
      '/api/prizm/app/claim/finish',
      token: token,
      body: {
        'pk': pk.toLowerCase(),
        'nonce': nonce,
        'signature': signatureHex,
        'nodeType': nodeType,
        'device': device,
        'takeOver': takeOver,
      },
    );
    final json = _json(response);
    switch (response.statusCode) {
      case 200:
        return const PrizmClaimResult(PrizmClaimStatus.claimed);
      case 409:
        return PrizmClaimResult(
          PrizmClaimStatus.owned,
          ownedBy: json['ownedBy'] is String ? json['ownedBy'] as String : null,
        );
      case 410:
        return const PrizmClaimResult(PrizmClaimStatus.expired);
      case 400:
        return PrizmClaimResult(
          PrizmClaimStatus.rejected,
          message: _error(response).message,
        );
    }
    throw _error(response);
  }

  /// `PUT /api/prizm/app/node`: new node type or device info, no signature.
  Future<void> updateNode(
    String token, {
    required String pk,
    required String nodeType,
    required Map<String, dynamic> device,
  }) async {
    final response = await _send(
      'PUT',
      '/api/prizm/app/node',
      token: token,
      body: {'pk': pk.toLowerCase(), 'nodeType': nodeType, 'device': device},
    );
    if (response.statusCode != 200) throw _error(response);
  }

  /// `DELETE /api/prizm/app/node/<pk>`: stop claiming (ends broker access).
  Future<void> deleteNode(String token, String pk) async {
    final response = await _send(
      'DELETE',
      '/api/prizm/app/node/${pk.toLowerCase()}',
      token: token,
    );
    if (response.statusCode != 200) throw _error(response);
  }

  /// `POST /api/prizm/app/data/delete`: queues deletion of everything the
  /// user's claimed nodes uploaded. Returns how many nodes it covers.
  Future<int> deleteData(String token) async {
    final response = await _send(
      'POST',
      '/api/prizm/app/data/delete',
      token: token,
    );
    if (response.statusCode != 200) throw _error(response);
    final nodes = _json(response)['nodes'];
    return nodes is int ? nodes : 0;
  }

  /// `POST /api/prizm/app/logout`: revokes the token. Best effort.
  Future<void> logout(String token) async {
    try {
      await _send('POST', '/api/prizm/app/logout', token: token);
    } catch (_) {}
  }

  // ---- Repeater claims and profiles (mesh proof) ----

  static String _repeaterPath(String pk, String what) =>
      '/api/prizm/app/repeaters/${pk.toLowerCase()}/$what';

  static PrizmRepeaterClaim _claimFrom(Map<String, dynamic> json) =>
      PrizmRepeaterClaim(
        code: json['code'] is String ? json['code'] as String : '',
        expiresAt: _time(json['expires']),
        status: json['status'] is String ? json['status'] as String : '',
      );

  /// `POST .../claim`: starts a claim and returns the code for the name.
  /// Errors keep their status: 409 already a maintainer or too many
  /// maintainers, 429 too many claims today, 400 not a repeater or room.
  Future<PrizmRepeaterClaim> repeaterClaimStart(String token, String pk) async {
    final response = await _send(
      'POST',
      _repeaterPath(pk, 'claim'),
      token: token,
    );
    if (response.statusCode != 200) throw _error(response);
    final claim = _claimFrom(_json(response));
    if (!claim.verified && claim.code.isEmpty) {
      throw const PrizmApiException(200, null);
    }
    return claim;
  }

  /// `GET .../claim`: whether an observer heard the code yet. A 404 means
  /// no claim is in progress (`status: none`).
  Future<PrizmRepeaterClaim> repeaterClaimCheck(String token, String pk) async {
    final response = await _send(
      'GET',
      _repeaterPath(pk, 'claim'),
      token: token,
    );
    if (response.statusCode == 404) {
      return const PrizmRepeaterClaim(status: 'none');
    }
    if (response.statusCode != 200) throw _error(response);
    return _claimFrom(_json(response));
  }

  /// `DELETE .../claim`: cancels a claim in progress. The server also ends
  /// maintainership with this call, so only use it while the claim is still
  /// waiting.
  Future<void> repeaterClaimCancel(String token, String pk) async {
    final response = await _send(
      'DELETE',
      _repeaterPath(pk, 'claim'),
      token: token,
    );
    if (response.statusCode != 200) throw _error(response);
  }

  /// `GET .../profile`: the profile and whether this user may edit it.
  Future<PrizmRepeaterProfile> repeaterProfile(String token, String pk) async {
    final response = await _send(
      'GET',
      _repeaterPath(pk, 'profile'),
      token: token,
    );
    if (response.statusCode != 200) throw _error(response);
    final json = _json(response);
    String text(String key) => json[key] is String ? json[key] as String : '';
    final claim = json['claim'];
    final maintainers = json['maintainers'];
    return PrizmRepeaterProfile(
      hardware: text('hardware'),
      firmware: text('firmware'),
      hardwareSource: text('hardwareSource'),
      hardwareAt: _time(json['hardwareAt']),
      canEdit: json['canEdit'] == true,
      maintainer: json['maintainer'] == true,
      maintainers: [
        if (maintainers is List)
          for (final m in maintainers)
            if (m is String) m,
      ],
      claim: claim is Map<String, dynamic> ? _claimFrom(claim) : null,
    );
  }

  /// `PUT .../profile` with only [fields]: every field left out keeps its
  /// stored value (and `null` clears `gainDbi` or `heightFt`). Fields the
  /// server takes: `hardware`, `firmware`, `source`, `antenna`, `gainDbi`,
  /// `heightFt`, `changedOn`. 403 for a non-maintainer.
  Future<void> putRepeaterProfile(
    String token,
    String pk,
    Map<String, Object?> fields,
  ) async {
    final response = await _send(
      'PUT',
      _repeaterPath(pk, 'profile'),
      token: token,
      body: fields,
    );
    if (response.statusCode != 200) throw _error(response);
  }

  /// The detected hardware only, so the antenna, power and notes stay as
  /// the maintainers wrote them.
  Future<void> putRepeaterHardware(
    String token,
    String pk, {
    required String hardware,
    required String firmware,
  }) => putRepeaterProfile(token, pk, {
    'hardware': hardware,
    'firmware': firmware,
    'source': 'app',
  });

  // ---- Antennas ----

  static double? _double(Object? value) =>
      value is num ? value.toDouble() : null;

  /// `GET /api/prizm/antennas/catalog` (public, cacheable for a day).
  Future<List<PrizmAntennaGroup>> antennaCatalog() async {
    final response = await _send('GET', '/api/prizm/antennas/catalog');
    if (response.statusCode != 200) throw _error(response);
    final groups = _json(response)['groups'];
    return [
      if (groups is List)
        for (final g in groups)
          if (g is Map && g['name'] is String)
            PrizmAntennaGroup(g['name'] as String, [
              if (g['antennas'] is List)
                for (final a in g['antennas'] as List)
                  if (a is Map && a['name'] is String)
                    PrizmAntenna(
                      name: a['name'] as String,
                      gainDbi: _double(a['gainDbi']),
                      connector: a['connector'] is String
                          ? a['connector'] as String
                          : null,
                      kind: a['kind'] is String ? a['kind'] as String : '',
                    ),
            ]),
    ];
  }

  /// `GET /api/prizm/app/node/<pk>/profile`: a claimed node's antenna. 403
  /// when this user hasn't claimed it.
  Future<PrizmNodeProfile> nodeProfile(String token, String pk) async {
    final response = await _send(
      'GET',
      '/api/prizm/app/node/${pk.toLowerCase()}/profile',
      token: token,
    );
    if (response.statusCode != 200) throw _error(response);
    final json = _json(response);
    return PrizmNodeProfile(
      antenna: json['antenna'] is String ? json['antenna'] as String : '',
      gainDbi: _double(json['gainDbi']),
      heightFt: _double(json['heightFt']),
    );
  }

  /// `PUT /api/prizm/app/node/<pk>/profile` with only [fields] (`antenna`,
  /// `gainDbi`, `heightFt`, `changedOn`); the rest are kept. 403 not
  /// claimed by this user, 409 a maintained repeater (use
  /// [putRepeaterProfile]).
  Future<void> putNodeProfile(
    String token,
    String pk,
    Map<String, Object?> fields,
  ) async {
    final response = await _send(
      'PUT',
      '/api/prizm/app/node/${pk.toLowerCase()}/profile',
      token: token,
      body: fields,
    );
    if (response.statusCode != 200) throw _error(response);
  }

  // ---- Public network data (no sign-in) ----

  /// The hub's network numbers: `/api/stats` (nodes heard in the last 7
  /// days), `/api/observers` (fixed observers seen in the last hour) and
  /// `/api/prizm/mobile-observers` (phones observing now, optional).
  Future<PrizmNetworkStats> networkStats({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final results = await Future.wait([
      _send('GET', '/api/stats'),
      _send('GET', '/api/observers'),
      _send(
        'GET',
        '/api/prizm/mobile-observers',
      ).then<http.Response?>((r) => r, onError: (Object _) => null),
    ]);
    final stats = results[0]!;
    final observers = results[1]!;
    if (stats.statusCode != 200) throw _error(stats);
    if (observers.statusCode != 200) throw _error(observers);
    final counts = _json(stats)['counts'];
    int count(String key) =>
        counts is Map && counts[key] is int ? counts[key] as int : 0;
    if (counts is! Map) throw const PrizmApiException(200, null);
    var observersNow = 0;
    final list = _json(observers)['observers'];
    if (list is List) {
      for (final o in list) {
        if (o is! Map) continue;
        final seen = _time(o['last_seen']);
        if (seen != null && at.difference(seen) <= const Duration(hours: 1)) {
          observersNow++;
        }
      }
    }
    final mobile = results[2];
    final online = mobile != null && mobile.statusCode == 200
        ? _json(mobile)['online']
        : null;
    return PrizmNetworkStats(
      repeaters: count('repeaters'),
      rooms: count('rooms'),
      companions: count('companions'),
      observersNow: observersNow,
      phonesNow: online is int ? online : null,
      fetchedAt: at,
    );
  }

  /// When Prizm last heard [pk] (`/api/nodes/<pk>`) and its latest battery
  /// reading (`/api/nodes/<pk>/battery`). Null when Prizm doesn't know it.
  Future<PrizmNodeStatus?> nodeStatus(String pk) async {
    final key = pk.toLowerCase();
    final results = await Future.wait([
      _send('GET', '/api/nodes/$key'),
      _send(
        'GET',
        '/api/nodes/$key/battery?days=7',
      ).then<http.Response?>((r) => r, onError: (Object _) => null),
    ]);
    final detail = results[0]!;
    if (detail.statusCode == 404) return null;
    if (detail.statusCode != 200) throw _error(detail);
    final node = _json(detail)['node'];
    if (node is! Map) return null;
    final battery = results[1];
    final batteryJson = battery != null && battery.statusCode == 200
        ? _json(battery)
        : const <String, dynamic>{};
    final latest = batteryJson['latest_mv'];
    final nodeMv = node['battery_mv'];
    return PrizmNodeStatus(
      pk: key,
      name: node['name'] is String ? node['name'] as String : '',
      role: node['role'] is String ? node['role'] as String : '',
      lastHeard: _time(node['last_heard']) ?? _time(node['last_seen']),
      batteryMv: latest is int ? latest : (nodeMv is int ? nodeMv : null),
      batteryAt: latest is int ? _time(batteryJson['latest_ts']) : null,
    );
  }

  /// `GET /api/config/observer-join`: where the broker is. Falls back to the
  /// production broker when the request fails.
  Future<PrizmBrokerConfig> brokerConfig() async {
    try {
      final response = await _send('GET', '/api/config/observer-join');
      final json = _json(response);
      final host = json['host'];
      final port = json['port'];
      final audience = json['audience'];
      if (response.statusCode == 200 && json['enabled'] == true) {
        return PrizmBrokerConfig(
          host: host is String && host.isNotEmpty ? host : prizmCallbackHost,
          port: port is int ? port : 443,
          audience: audience is String && audience.isNotEmpty
              ? audience
              : prizmCallbackHost,
        );
      }
    } catch (_) {}
    return const PrizmBrokerConfig();
  }

  void close() => _client.close();
}
