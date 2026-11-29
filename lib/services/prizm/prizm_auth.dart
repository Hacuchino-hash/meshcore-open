import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// The Prizm server.
const String prizmBaseUrl = 'https://mqtt.nodakmesh.org';
const String prizmCallbackHost = 'mqtt.nodakmesh.org';
const String prizmCallbackPath = '/app/callback';

/// The contributor's own trail (needs the website's Discord login) and the
/// public hex map.
const String prizmMyCoverageUrl = '$prizmBaseUrl/#/rx-coverage?mine=1';
const String prizmCoverageMapUrl = '$prizmBaseUrl/#/rx-coverage';

/// A node's page on Prizm; Prizm's links use the key in upper case.
String prizmNodeUrl(String pkHex) =>
    '$prizmBaseUrl/#/nodes/${pkHex.toUpperCase()}';

String _base64Url(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

/// RFC 7636 code verifier and S256 challenge.
class PrizmPkce {
  final String verifier;
  final String challenge;

  PrizmPkce(this.verifier) : challenge = challengeFor(verifier);

  /// 32 random bytes: 43 base64url characters, the RFC minimum.
  factory PrizmPkce.generate([Random? random]) {
    final r = random ?? Random.secure();
    return PrizmPkce(_base64Url(List<int>.generate(32, (_) => r.nextInt(256))));
  }

  /// BASE64URL(SHA256(ASCII(verifier))) without padding.
  static String challengeFor(String verifier) =>
      _base64Url(crypto.sha256.convert(ascii.encode(verifier)).bytes);
}

class PrizmAuthException implements Exception {
  final String message;
  const PrizmAuthException(this.message);
  @override
  String toString() => message;
}

/// A sign-in waiting for the browser to come back through the App Link.
class PrizmAuthRequest {
  final PrizmPkce pkce;
  final String state;
  final Uri url;

  PrizmAuthRequest._(this.pkce, this.state, this.url);

  factory PrizmAuthRequest.create({
    String baseUrl = prizmBaseUrl,
    Random? random,
  }) {
    final r = random ?? Random.secure();
    final pkce = PrizmPkce.generate(r);
    final state = _base64Url(List<int>.generate(16, (_) => r.nextInt(256)));
    final url = Uri.parse('$baseUrl/api/prizm/auth/app/login').replace(
      queryParameters: {
        'code_challenge': pkce.challenge,
        'code_challenge_method': 'S256',
        'state': state,
      },
    );
    return PrizmAuthRequest._(pkce, state, url);
  }

  /// A sign-in started before the app was restarted (the browser was open).
  factory PrizmAuthRequest.restore({
    required String verifier,
    required String state,
  }) => PrizmAuthRequest._(PrizmPkce(verifier), state, Uri());

  /// Whether [uri] is the sign-in callback App Link.
  static bool isCallback(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host == prizmCallbackHost &&
      uri.path == prizmCallbackPath;

  /// The one-time code from the callback; throws on a state mismatch (a
  /// callback this sign-in did not start) or a missing code.
  String codeFrom(Uri callback) {
    final q = callback.queryParameters;
    if (q['state'] != state) {
      throw const PrizmAuthException('state mismatch');
    }
    final code = q['code'];
    if (code == null || code.isEmpty) {
      throw const PrizmAuthException('no code');
    }
    return code;
  }
}

/// The claim message the node signs. The server builds it
/// (`prizm-claim:v1:<pk>:<discord id>:<nonce>`); the app only checks it has
/// exactly that shape for this node and nonce before the node signs it, so a
/// faulty server can never get the node to sign something else (such as a
/// broker token).
bool prizmClaimMessageValid(String message, String pkHex, String nonce) {
  if (message.length > 320) return false;
  if (!RegExp(r'^[A-Za-z0-9_-]{8,128}$').hasMatch(nonce)) return false;
  final prefix = 'prizm-claim:v1:${pkHex.toLowerCase()}:';
  if (!message.startsWith(prefix) || !message.endsWith(':$nonce')) {
    return false;
  }
  final id = message.substring(
    prefix.length,
    message.length - nonce.length - 1,
  );
  return RegExp(r'^[0-9]{1,32}$').hasMatch(id);
}

/// The bytes the node signs for a claim: the message's UTF-8, untouched.
Uint8List prizmClaimMessageBytes(String message) =>
    Uint8List.fromList(utf8.encode(message));

/// MQTT username and password for one node. The password is a node-signed
/// token: `<b64url(header)>.<b64url(payload)>.<hex(signature)>`.
class PrizmBrokerLogin {
  final String username;
  final String password;
  final DateTime expiresAt;

  const PrizmBrokerLogin(this.username, this.password, this.expiresAt);
}

class PrizmBrokerToken {
  static const String header = '{"alg":"Ed25519","typ":"JWT"}';
  static const Duration maxLifetime = Duration(hours: 168);
  static const Duration lifetime = Duration(hours: 24);

  /// Re-signed when it has less than this left.
  static const Duration refreshMargin = Duration(hours: 2);

  static String username(String pkHex) => 'v1_${pkHex.toUpperCase()}';

  /// The ASCII text the node signs.
  static String signingInput({
    required String pkHex,
    required DateTime issuedAt,
    required DateTime expiresAt,
    required String audience,
  }) {
    final life = expiresAt.difference(issuedAt);
    if (life <= Duration.zero || life > maxLifetime) {
      throw ArgumentError('token lifetime must be 1 s to 168 h');
    }
    final payload = jsonEncode({
      'publicKey': pkHex.toUpperCase(),
      'iat': issuedAt.millisecondsSinceEpoch ~/ 1000,
      'exp': expiresAt.millisecondsSinceEpoch ~/ 1000,
      'aud': audience,
    });
    return '${_base64Url(ascii.encode(header))}.${_base64Url(ascii.encode(payload))}';
  }

  /// Signs a new token with [sign] (the node, over BLE).
  static Future<PrizmBrokerLogin> build({
    required String pkHex,
    required String audience,
    required DateTime now,
    required Future<Uint8List> Function(Uint8List data) sign,
  }) async {
    final iat = DateTime.fromMillisecondsSinceEpoch(
      now.millisecondsSinceEpoch ~/ 1000 * 1000,
      isUtc: true,
    );
    final exp = iat.add(lifetime);
    final input = signingInput(
      pkHex: pkHex,
      issuedAt: iat,
      expiresAt: exp,
      audience: audience,
    );
    final signature = await sign(Uint8List.fromList(ascii.encode(input)));
    if (signature.length != 64) {
      throw StateError('node returned a ${signature.length}-byte signature');
    }
    final sigHex = signature
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return PrizmBrokerLogin(username(pkHex), '$input.$sigHex', exp);
  }
}
