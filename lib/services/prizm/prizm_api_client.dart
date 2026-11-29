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
  Future<({String name, List<PrizmClaimedNode> nodes})> me(String token) async {
    final response = await _send('GET', '/api/prizm/me', token: token);
    if (response.statusCode != 200) throw _error(response);
    final user = _json(response)['user'];
    if (user is! Map) throw const PrizmUnauthorizedException();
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
