import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

class _SeenRequest {
  const _SeenRequest({required this.method, required this.path, required this.authorization, required this.body});

  final String method;
  final String path;
  final String? authorization;
  final String body;
}

class _JoinFixture {
  _JoinFixture._(this.server);

  final HttpServer server;
  final requestSeen = Completer<_SeenRequest>();
  int statusCode = HttpStatus.ok;
  String responseBody = '{}';
  Future<void>? responseGate;

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  static Future<_JoinFixture> start() async {
    final fixture = _JoinFixture._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    fixture.server.listen(fixture._handle);
    return fixture;
  }

  Future<void> _handle(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    if (!requestSeen.isCompleted) {
      requestSeen.complete(
        _SeenRequest(
          method: request.method,
          path: request.uri.path,
          authorization: request.headers.value(HttpHeaders.authorizationHeader),
          body: body,
        ),
      );
    }
    final gate = responseGate;
    if (gate != null) await gate;
    request.response.statusCode = statusCode;
    request.response.headers.contentType = ContentType.json;
    request.response.write(responseBody);
    await request.response.close();
  }

  Future<void> close() => server.close(force: true);
}

Future<void> expectJoinError(Future<GatewayPairLink> operation, String code) async {
  try {
    await operation;
    fail('Expected GatewayJoinDiscoveryException($code)');
  } on GatewayJoinDiscoveryException catch (error) {
    expect(error.code, code);
  }
}

String _pairLink(String relay, String key) {
  return GatewayPairLink(
    key: key,
    secret: 'c2VjcmV0',
    name: 'Desk',
    relay: relay,
  ).toUri().toString();
}

String _successBody({required String relay, required String key, bool online = true}) {
  return jsonEncode({
    'joinProtocol': 'dsh-go-join/1',
    'relay': {'baseUrl': relay},
    'target': {'keyHash': gatewayRelayKeyHash(key), 'online': online},
    'pairing': {
      'available': true,
      'pairLink': _pairLink(relay, key),
      'expiresAt': DateTime.now().millisecondsSinceEpoch + 60 * 1000,
    },
  });
}

void main() {
  group('discoverGatewayPairLink', () {
    test('sends an authenticated POST and parses a valid pair link', () async {
      final fixture = await _JoinFixture.start();
      addTearDown(fixture.close);
      final key = X25519KeyPair.generate().publicKeyBase64Url;
      fixture.responseBody = _successBody(relay: fixture.baseUrl, key: key);

      final pair = await discoverGatewayPairLink(fixture.baseUrl, relayToken: 'relay-token');
      final request = await fixture.requestSeen.future;

      expect(request.method, 'POST');
      expect(request.path, '/v1/join');
      expect(request.authorization, 'Bearer relay-token');
      expect(jsonDecode(request.body), {'v': 1});
      expect(pair.key, key);
      expect(pair.secret, 'c2VjcmV0');
      expect(pair.name, 'Desk');
      expect(pair.relay, fixture.baseUrl);
    });

    test('maps an unauthorized response to auth-required', () async {
      final fixture = await _JoinFixture.start();
      addTearDown(fixture.close);
      fixture.statusCode = HttpStatus.unauthorized;
      fixture.responseBody = jsonEncode({'error': 'unauthorized', 'message': 'invalid token'});

      await expectJoinError(
        discoverGatewayPairLink(fixture.baseUrl, relayToken: 'bad-token'),
        'auth-required',
      );
    });

    test('rejects an offline target as a host mismatch', () async {
      final fixture = await _JoinFixture.start();
      addTearDown(fixture.close);
      final key = X25519KeyPair.generate().publicKeyBase64Url;
      fixture.responseBody = _successBody(relay: fixture.baseUrl, key: key, online: false);

      await expectJoinError(discoverGatewayPairLink(fixture.baseUrl), 'host-mismatch');
    });

    test('rejects a non-object response as invalid-response', () async {
      final fixture = await _JoinFixture.start();
      addTearDown(fixture.close);
      fixture.responseBody = jsonEncode(['not', 'an', 'object']);

      await expectJoinError(discoverGatewayPairLink(fixture.baseUrl), 'invalid-response');
    });

    test('rejects a malformed pair link as invalid-invitation', () async {
      final fixture = await _JoinFixture.start();
      addTearDown(fixture.close);
      final key = X25519KeyPair.generate().publicKeyBase64Url;
      fixture.responseBody = jsonEncode({
        'joinProtocol': 'dsh-go-join/1',
        'relay': {'baseUrl': fixture.baseUrl},
        'target': {'keyHash': gatewayRelayKeyHash(key), 'online': true},
        'pairing': {
          'available': true,
          'pairLink': 'dshgo://pair?v=1&k=bad&s=bad&a=127.0.0.1:1',
          'expiresAt': DateTime.now().millisecondsSinceEpoch + 60 * 1000,
        },
      });

      await expectJoinError(discoverGatewayPairLink(fixture.baseUrl), 'invalid-invitation');
    });

    test('maps bad JSON to invalid-response', () async {
      final fixture = await _JoinFixture.start();
      addTearDown(fixture.close);
      fixture.responseBody = '{not-json';

      await expectJoinError(discoverGatewayPairLink(fixture.baseUrl), 'invalid-response');
    });

    test('maps a stalled response to timeout', () async {
      final fixture = await _JoinFixture.start();
      final release = Completer<void>();
      fixture.responseGate = release.future;
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await fixture.close();
      });

      await expectJoinError(
        discoverGatewayPairLink(fixture.baseUrl, timeout: const Duration(milliseconds: 40)),
        'timeout',
      );
    });
  });
}
