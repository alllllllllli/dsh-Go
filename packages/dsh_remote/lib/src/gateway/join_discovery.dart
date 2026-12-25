// Authenticated HTTP bootstrap for a host's short-lived gateway pairing offer.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'pair_link.dart';
import 'relay_channel.dart';

const int _maxJoinResponseBytes = 256 * 1024;
const double _maxSafeMilliseconds = 9007199254740991;

/// Resolves a relay address to the current one-time host pairing link.
///
/// Pairing offers are secrets. The relay endpoint must require a bearer token
/// before returning one, and the caller verifies that the response belongs to
/// the relay address it entered before using the offer.
Future<GatewayPairLink> discoverGatewayPairLink(
  String relayAddress, {
  String? relayToken,
  Duration timeout = const Duration(seconds: 8),
}) async {
  if (timeout <= Duration.zero) {
    throw ArgumentError.value(timeout, 'timeout', 'must be greater than zero');
  }

  final String relay;
  try {
    relay = normalizeGatewayRelayUrl(relayAddress);
  } on ArgumentError catch (error) {
    throw GatewayJoinDiscoveryException('invalid-relay', _argumentMessage(error));
  }
  final uri = Uri.parse('$relay/v1/join');
  final token = relayToken?.trim();
  final client = HttpClient()..connectionTimeout = timeout;
  final deadline = Stopwatch()..start();
  try {
    final request = await _within(client.postUrl(uri), deadline, timeout, 'connect to relay');
    request.headers.contentType = ContentType.json;
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    if (token != null && token.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    request.write(jsonEncode({'v': 1}));
    final response = await _within(request.close(), deadline, timeout, 'read relay response');
    final responseText = await _readResponseText(response, deadline, timeout);

    final body = _tryDecodeObject(responseText);
    if (response.statusCode == HttpStatus.unauthorized) {
      throw GatewayJoinDiscoveryException('auth-required', _httpErrorMessage(response.statusCode, body));
    }
    if (response.statusCode == HttpStatus.forbidden && _stringField(body, 'error') == 'join-auth-not-configured') {
      throw GatewayJoinDiscoveryException('auth-not-configured', _httpErrorMessage(response.statusCode, body));
    }
    if (response.statusCode != HttpStatus.ok) {
      throw GatewayJoinDiscoveryException('relay-error', _httpErrorMessage(response.statusCode, body));
    }
    if (body == null) {
      throw const GatewayJoinDiscoveryException('invalid-response', 'relay returned invalid JSON');
    }
    if (_stringField(body, 'joinProtocol') != 'dsh-go-join/1') {
      throw const GatewayJoinDiscoveryException('unsupported-relay');
    }

    final relayInfo = _objectField(body, 'relay');
    final returnedBaseUrl = _stringField(relayInfo, 'baseUrl');
    if (returnedBaseUrl == null || returnedBaseUrl.trim().isEmpty) {
      throw const GatewayJoinDiscoveryException('invalid-response', 'relay.baseUrl is missing');
    }
    final returnedRelay = _normalizeResponseRelay(returnedBaseUrl);
    if (returnedRelay != relay) throw const GatewayJoinDiscoveryException('relay-mismatch');

    final pairing = _objectField(body, 'pairing');
    final pairLinkText = _stringField(pairing, 'pairLink');
    if (_boolField(pairing, 'available') != true || pairLinkText == null || pairLinkText.trim().isEmpty) {
      throw const GatewayJoinDiscoveryException('invitation-unavailable');
    }
    final link = GatewayPairLink.tryParse(pairLinkText);
    if (link == null) throw const GatewayJoinDiscoveryException('invalid-invitation');
    if (link.relay != null && link.relay != relay) {
      throw const GatewayJoinDiscoveryException('relay-mismatch');
    }

    final target = _objectField(body, 'target');
    if (_stringField(target, 'keyHash') != gatewayRelayKeyHash(link.key) || _boolField(target, 'online') != true) {
      throw const GatewayJoinDiscoveryException('host-mismatch');
    }
    final expiresAt = _numberField(pairing, 'expiresAt');
    if (expiresAt == null ||
        !expiresAt.isFinite ||
        expiresAt < 0 ||
        expiresAt > _maxSafeMilliseconds ||
        expiresAt != expiresAt.toInt()) {
      throw const GatewayJoinDiscoveryException('invalid-invitation', 'pairing.expiresAt is invalid');
    }
    if (expiresAt <= DateTime.now().millisecondsSinceEpoch) {
      throw const GatewayJoinDiscoveryException('invitation-expired');
    }
    return link.withRelay(relay);
  } on GatewayJoinDiscoveryException {
    rethrow;
  } on TimeoutException catch (error) {
    throw GatewayJoinDiscoveryException('timeout', error.message ?? 'relay request timed out');
  } on SocketException catch (error) {
    throw GatewayJoinDiscoveryException('network', error.message);
  } on HandshakeException catch (error) {
    throw GatewayJoinDiscoveryException('network', error.message);
  } on HttpException catch (error) {
    throw GatewayJoinDiscoveryException('network', error.message);
  } on FormatException catch (error) {
    throw GatewayJoinDiscoveryException('invalid-response', error.message);
  } finally {
    client.close(force: true);
  }
}

Future<T> _within<T>(Future<T> future, Stopwatch deadline, Duration timeout, String operation) {
  final remaining = timeout - deadline.elapsed;
  if (remaining <= Duration.zero) {
    return Future<T>.error(TimeoutException('$operation timed out'));
  }
  return future.timeout(remaining, onTimeout: () => throw TimeoutException('$operation timed out'));
}

Future<String> _readResponseText(HttpClientResponse response, Stopwatch deadline, Duration timeout) async {
  if (response.contentLength > _maxJoinResponseBytes) {
    throw const GatewayJoinDiscoveryException('invalid-response', 'relay response is too large');
  }
  final read = () async {
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > _maxJoinResponseBytes) {
        throw const GatewayJoinDiscoveryException('invalid-response', 'relay response is too large');
      }
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes);
  }();
  return _within(read, deadline, timeout, 'read relay response body');
}

Map<String, Object?>? _tryDecodeObject(String text) {
  try {
    final decoded = jsonDecode(text);
    return _jsonObject(decoded);
  } on FormatException {
    return null;
  }
}

Map<String, Object?>? _jsonObject(Object? value) {
  if (value is! Map) return null;
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    if (entry.key is! String) return null;
    result[entry.key as String] = entry.value;
  }
  return result;
}

Map<String, Object?>? _objectField(Map<String, Object?>? object, String key) => _jsonObject(object?[key]);

String? _stringField(Map<String, Object?>? object, String key) {
  final value = object?[key];
  return value is String ? value : null;
}

bool? _boolField(Map<String, Object?>? object, String key) {
  final value = object?[key];
  return value is bool ? value : null;
}

num? _numberField(Map<String, Object?>? object, String key) {
  final value = object?[key];
  return value is num ? value : null;
}

String _normalizeResponseRelay(String value) {
  try {
    return normalizeGatewayRelayUrl(value);
  } on ArgumentError catch (error) {
    throw GatewayJoinDiscoveryException(
      'invalid-response',
      'relay.baseUrl is invalid: ${_argumentMessage(error)}',
    );
  }
}

String _httpErrorMessage(int statusCode, Map<String, Object?>? body) {
  final code = _stringField(body, 'error');
  final detail = _stringField(body, 'message') ?? _stringField(body, 'detail');
  final fields = [
    if (code != null && code.isNotEmpty) code,
    if (detail != null && detail.isNotEmpty) detail,
  ];
  return fields.isEmpty ? 'HTTP $statusCode' : 'HTTP $statusCode: ${fields.join(' - ')}';
}

String _argumentMessage(ArgumentError error) {
  final message = error.message;
  return message is String && message.isNotEmpty ? message : 'invalid argument';
}

/// A safe, user-facing failure while resolving an authenticated join offer.
class GatewayJoinDiscoveryException implements Exception {
  const GatewayJoinDiscoveryException(this.code, [this.message = '']);

  final String code;
  final String message;

  @override
  String toString() => 'GatewayJoinDiscoveryException($code${message.isEmpty ? '' : ': $message'})';
}
