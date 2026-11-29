import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/services/prizm/prizm_auth.dart';
import 'package:meshcore_open/services/prizm/prizm_packet.dart';

/// The server's broker login check (`verifyMeshcoreToken` in
/// cmd/server/prizm_meshcore_auth.go), returning '' when valid.
Future<String> _serverVerify(
  String username,
  String password,
  SimplePublicKey key,
  DateTime now,
) async {
  if (!username.startsWith('v1_')) return 'username';
  final pk = username.substring(3).toUpperCase();
  if (!RegExp(r'^[0-9A-F]{64}$').hasMatch(pk)) return 'username';
  final parts = password.split('.');
  if (parts.length != 3) return 'shape';
  String decode(String s) =>
      utf8.decode(base64Url.decode(base64Url.normalize(s)));
  final header = jsonDecode(decode(parts[0])) as Map;
  if (header['alg'] != 'Ed25519') return 'alg';
  final payload = jsonDecode(decode(parts[1])) as Map;
  if ((payload['publicKey'] as String).toUpperCase() != pk) return 'pk';
  final sig = <int>[
    for (var i = 0; i < parts[2].length; i += 2)
      int.parse(parts[2].substring(i, i + 2), radix: 16),
  ];
  if (sig.length != 64) return 'sig length';
  final ok = await Ed25519().verify(
    ascii.encode('${parts[0]}.${parts[1]}'),
    signature: Signature(sig, publicKey: key),
  );
  if (!ok) return 'bad signature';
  final exp = payload['exp'] as int;
  final iat = payload['iat'] as int;
  if (now.millisecondsSinceEpoch ~/ 1000 > exp + 300) return 'expired';
  if (exp - iat > 168 * 3600) return 'lifetime';
  if (payload['aud'] != 'mqtt.nodakmesh.org') return 'aud';
  return '';
}

void main() {
  group('PKCE', () {
    test('S256 matches RFC 7636 Appendix B', () {
      expect(
        PrizmPkce.challengeFor('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
        'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
      );
    });

    test('generated verifiers meet the server rules', () {
      final pkce = PrizmPkce.generate(Random(1));
      expect(pkce.verifier, matches(RegExp(r'^[A-Za-z0-9._~-]{43,128}$')));
      expect(pkce.challenge, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    });

    test('the login URL has exactly the contract parameters', () {
      final request = PrizmAuthRequest.create(random: Random(2));
      expect(request.url.origin, 'https://mqtt.nodakmesh.org');
      expect(request.url.path, '/api/prizm/auth/app/login');
      expect(request.url.queryParameters.keys.toSet(), {
        'code_challenge',
        'code_challenge_method',
        'state',
      });
      expect(request.url.queryParameters['code_challenge_method'], 'S256');
      expect(
        request.url.queryParameters['code_challenge'],
        PrizmPkce.challengeFor(request.pkce.verifier),
      );
      expect(request.state, matches(RegExp(r'^[A-Za-z0-9_-]{8,128}$')));
    });

    test('the callback must carry this sign-in state and a code', () {
      final request = PrizmAuthRequest.create(random: Random(3));
      final good = Uri.parse(
        'https://mqtt.nodakmesh.org/app/callback?code=abc&state=${request.state}',
      );
      expect(PrizmAuthRequest.isCallback(good), isTrue);
      expect(request.codeFrom(good), 'abc');
      expect(
        () => request.codeFrom(
          Uri.parse('https://mqtt.nodakmesh.org/app/callback?code=abc&state=x'),
        ),
        throwsA(isA<PrizmAuthException>()),
      );
      expect(
        () => request.codeFrom(
          Uri.parse(
            'https://mqtt.nodakmesh.org/app/callback?state=${request.state}',
          ),
        ),
        throwsA(isA<PrizmAuthException>()),
      );
      expect(
        PrizmAuthRequest.isCallback(
          Uri.parse('https://evil.example/app/callback?code=a'),
        ),
        isFalse,
      );
    });
  });

  group('claim message', () {
    final pk = 'ab' * 32;
    const nonce = 'f00dfeedf00dfeedf00dfeedf00dfeed';

    test('accepts exactly the server shape', () {
      final message = 'prizm-claim:v1:$pk:123456789012345678:$nonce';
      expect(prizmClaimMessageValid(message, pk, nonce), isTrue);
      expect(prizmClaimMessageValid(message, pk.toUpperCase(), nonce), isTrue);
    });

    test('signs the UTF-8 bytes untouched', () {
      final message = 'prizm-claim:v1:$pk:42:$nonce';
      expect(prizmClaimMessageBytes(message), utf8.encode(message));
      expect(
        prizmHex(prizmClaimMessageBytes(message)),
        startsWith(prizmHex(ascii.encode('prizm-claim:v1:'))),
      );
    });

    test('refuses anything else, so the node never signs it', () {
      for (final bad in [
        'prizm-claim:v1:${'cd' * 32}:42:$nonce', // another node
        'prizm-claim:v1:$pk:42:other-nonce-1234', // another nonce
        'prizm-claim:v1:$pk:abc:$nonce', // not a Discord id
        'prizm-claim:v2:$pk:42:$nonce',
        'x prizm-claim:v1:$pk:42:$nonce',
        'eyJhbGciOiJFZDI1NTE5IiwidHlwIjoiSldUIn0.eyJ9',
      ]) {
        expect(prizmClaimMessageValid(bad, pk, nonce), isFalse, reason: bad);
      }
    });
  });

  group('broker token', () {
    test('signing input matches the contract encoding', () {
      final input = PrizmBrokerToken.signingInput(
        pkHex: 'ab' * 32,
        issuedAt: DateTime.fromMillisecondsSinceEpoch(1795000000000),
        expiresAt: DateTime.fromMillisecondsSinceEpoch(1795086400000),
        audience: 'mqtt.nodakmesh.org',
      );
      expect(
        input,
        'eyJhbGciOiJFZDI1NTE5IiwidHlwIjoiSldUIn0.'
        'eyJwdWJsaWNLZXkiOiJBQkFCQUJBQkFCQUJBQkFCQUJBQkFCQUJBQkFCQUJBQkFCQUJB'
        'QkFCQUJBQkFCQUJBQkFCQUJBQkFCQUJBQkFCIiwiaWF0IjoxNzk1MDAwMDAwLCJleHAi'
        'OjE3OTUwODY0MDAsImF1ZCI6Im1xdHQubm9kYWttZXNoLm9yZyJ9',
      );
      expect(input, isNot(contains('=')));
    });

    test('refuses lifetimes over 168 hours', () {
      final iat = DateTime.utc(2026);
      expect(
        () => PrizmBrokerToken.signingInput(
          pkHex: 'ab' * 32,
          issuedAt: iat,
          expiresAt: iat.add(const Duration(hours: 169)),
          audience: 'mqtt.nodakmesh.org',
        ),
        throwsArgumentError,
      );
    });

    test('a node-signed token passes the server check', () async {
      final keyPair = await Ed25519().newKeyPair();
      final publicKey = await keyPair.extractPublicKey();
      final pk = prizmHex(publicKey.bytes);
      final now = DateTime.utc(2026, 11, 27, 18);
      final login = await PrizmBrokerToken.build(
        pkHex: pk,
        audience: 'mqtt.nodakmesh.org',
        now: now,
        sign: (data) async => Uint8List.fromList(
          (await Ed25519().sign(data, keyPair: keyPair)).bytes,
        ),
      );
      expect(login.username, 'v1_${pk.toUpperCase()}');
      expect(login.expiresAt, now.add(const Duration(hours: 24)));
      expect(
        await _serverVerify(login.username, login.password, publicKey, now),
        '',
      );
      // A token signed by another key is refused.
      final other = await Ed25519().newKeyPair();
      final forged = await PrizmBrokerToken.build(
        pkHex: pk,
        audience: 'mqtt.nodakmesh.org',
        now: now,
        sign: (data) async => Uint8List.fromList(
          (await Ed25519().sign(data, keyPair: other)).bytes,
        ),
      );
      expect(
        await _serverVerify(forged.username, forged.password, publicKey, now),
        'bad signature',
      );
    });

    test('a short signature is an error', () async {
      expect(
        PrizmBrokerToken.build(
          pkHex: 'ab' * 32,
          audience: 'mqtt.nodakmesh.org',
          now: DateTime.utc(2026),
          sign: (_) async => Uint8List(10),
        ),
        throwsStateError,
      );
    });
  });
}
